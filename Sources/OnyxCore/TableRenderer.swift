#if canImport(AppKit)
import AppKit

/// Fonts, colors, and metrics for a table drawn in the editor (the app maps its Theme here).
public struct TableStyle {
    public var font: (_ bold: Bool, _ italic: Bool) -> NSFont
    public var codeFont: NSFont
    public var ink: NSColor, muted: NSColor, faint: NSColor
    public var rule: NSColor, codeBackground: NSColor, highlight: NSColor
    public var lineHeight: CGFloat
    public var padding = NSSize(width: 10, height: 5)
    /// Above and below the table (booktabs, as the reader draws it), and under the header.
    public var outerRule: CGFloat = 1.6, headerRule: CGFloat = 0.8
    /// Space between the table and the text around it.
    public var margin: CGFloat

    public init(font: @escaping (Bool, Bool) -> NSFont, codeFont: NSFont, ink: NSColor, muted: NSColor, faint: NSColor,
                rule: NSColor, codeBackground: NSColor, highlight: NSColor, lineHeight: CGFloat, margin: CGFloat) {
        self.font = font; self.codeFont = codeFont; self.ink = ink; self.muted = muted; self.faint = faint
        self.rule = rule; self.codeBackground = codeBackground; self.highlight = highlight
        self.lineHeight = lineHeight; self.margin = margin
    }
}

extension NSAttributedString.Key {
    /// The note offset (UTF-16) a drawn character came from.
    static let onyxTableSource = NSAttributedString.Key("onyxTableSource")
    /// A `[[link]]` target or URL under a drawn character.
    public static let onyxTableLink = NSAttributedString.Key("onyxTableLink")
}

/// One table laid out off screen with `NSTextTable` (one paragraph per cell), so AppKit does
/// column widths, wrapping, alignment, and rules. Drawn by the editor over the table's anchor
/// line; hit-tested to put the caret back in the source.
public final class RenderedTable {
    public let table: MarkdownTable
    /// The drawing's size, margins excluded.
    public let size: NSSize
    private let storage: NSTextStorage
    private let lm = NSLayoutManager()
    private let tc: NSTextContainer
    /// Each cell's rect in drawing coordinates, its characters here, and its source content.
    private var cells: [(rect: NSRect, chars: NSRange, source: NSRange)] = []

    /// A table that fits `measure` fills it, as in the reader; a wider one grows up to
    /// `maxWidth` (into the page margins), then wraps.
    public init(_ table: MarkdownTable, in text: NSString, style: TableStyle, measure: CGFloat, maxWidth: CGFloat) {
        self.table = table
        let cellText = table.rows.enumerated().flatMap { r, row in (0..<table.columnCount).map { TableCellText.render(text, row.cells[$0], style: style, header: r == 0) } }
        let columns = Self.columnWidths(cellText, columns: table.columnCount, style: style, measure: measure, maxWidth: maxWidth)
        let width = columns.reduce(0, +)
        let built = Self.build(table, cellText, style, columns: columns)
        storage = built.storage
        tc = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        storage.addLayoutManager(lm); lm.addTextContainer(tc)
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        size = NSSize(width: min(ceil(used.maxX), width), height: ceil(used.maxY))
        for (k, chars) in built.cells.enumerated() {
            let row = table.rows[k / table.columnCount]
            let g = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            var rect = NSRect.zero
            if let block = (storage.attribute(.paragraphStyle, at: chars.location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first {
                rect = lm.boundsRect(for: block, glyphRange: g)
            }
            cells.append((rect, chars, row.cells[k % table.columnCount]))
        }
    }

    /// Column widths, padding included, with the reader's policy (`TableLayout`): a column of
    /// compact cells (dates, numbers, short tokens) stays on one line; others never shrink below
    /// `TableLayout.minimumEm` or their longest word. Minimums that fit: the table fills the
    /// measure, extra room going to the wrapping columns. Minimums that don't: it bleeds to them,
    /// up to `maxWidth`, and past that squeezes (long words break). Widths are measured with the
    /// real fonts, not `TableLayout`'s character estimate, which is tuned for the reader's face.
    static func columnWidths(_ cells: [NSAttributedString], columns n: Int, style: TableStyle, measure: CGFloat, maxWidth: CGFloat) -> [CGFloat] {
        let pad = style.padding.width * 2 + 1
        let floor = CGFloat(TableLayout.minimumEm) * style.font(false, false).pointSize
        var natural = Array(repeating: CGFloat(0), count: n), word = Array(repeating: CGFloat(0), count: n)
        var compact = Array(repeating: true, count: n)
        func width(_ a: NSAttributedString) -> CGFloat {
            ceil(a.boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).width)
        }
        for (k, cell) in cells.enumerated() {
            let c = k % n
            natural[c] = max(natural[c], width(cell))
            if !TableLayout.isCompact(cell.string) { compact[c] = false }
            let ns = cell.string as NSString
            var i = 0
            while i < ns.length {   // the widest run without a space: where a line can't break
                let space = ns.rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: NSRange(location: i, length: ns.length - i))
                let end = space.location == NSNotFound ? ns.length : space.location
                if end > i { word[c] = max(word[c], width(cell.attributedSubstring(from: NSRange(location: i, length: end - i)))) }
                i = end + max(1, space.length)
            }
        }
        let wraps = (0..<n).map { !compact[$0] && natural[$0] > 0 }
        let least = (0..<n).map { c in (wraps[c] ? max(floor, word[c]) : natural[c]) + pad }
        let full = (0..<n).map { c in max(natural[c] + pad, least[c]) }
        let sumLeast = least.reduce(0, +)
        if sumLeast <= measure {
            // Room left over goes to the wrapping columns, by how much text they hold (all
            // columns when none wraps), each up to its unwrapped width first.
            var out = least
            var spare = measure - sumLeast
            let want = (0..<n).map { full[$0] - least[$0] }
            let sumWant = want.reduce(0, +)
            if sumWant > 0 {
                let share = min(1, spare / sumWant)
                for c in 0..<n { out[c] += want[c] * share }
                spare -= sumWant * share
            }
            let takers = wraps.contains(true) ? (0..<n).filter { wraps[$0] } : Array(0..<n)
            let weight = takers.map { full[$0] }.reduce(0, +)
            for c in takers { out[c] += spare * full[c] / weight }
            return out.map { $0.rounded(.down) }
        }
        let target = min(sumLeast, max(measure, maxWidth))
        return least.map { ($0 * target / sumLeast).rounded(.down) }
    }

    /// The anchor line's height: the drawing plus its margins.
    public func height(style: TableStyle) -> CGFloat { size.height + style.margin * 2 }

    /// The grid as one attributed string, and each cell's characters in it (row by row).
    static func build(_ t: MarkdownTable, _ cellText: [NSAttributedString], _ style: TableStyle, columns: [CGFloat]) -> (storage: NSTextStorage, cells: [NSRange]) {
        let grid = NSTextTable()
        grid.numberOfColumns = t.columnCount
        grid.collapsesBorders = true
        grid.hidesEmptyCells = false
        grid.layoutAlgorithm = .fixedLayoutAlgorithm
        grid.setContentWidth(columns.reduce(0, +), type: .absoluteValueType)
        let out = NSTextStorage()
        var cells: [NSRange] = []
        let last = t.rows.count - 1
        for (r, row) in t.rows.enumerated() {
            for c in 0..<t.columnCount {
                let block = NSTextTableBlock(table: grid, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setValue(columns[c] - style.padding.width * 2, type: .absoluteValueType, for: .width)
                block.setWidth(style.padding.width, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(style.padding.width, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(style.padding.height, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(style.padding.height, type: .absoluteValueType, for: .padding, edge: .maxY)
                block.setBorderColor(style.rule)
                if r == 0 { block.setWidth(style.outerRule, type: .absoluteValueType, for: .border, edge: .minY) }
                if r == last { block.setWidth(style.outerRule, type: .absoluteValueType, for: .border, edge: .maxY) }
                else if r == 0 { block.setWidth(style.headerRule, type: .absoluteValueType, for: .border, edge: .maxY) }
                let p = NSMutableParagraphStyle()
                p.textBlocks = [block]
                p.minimumLineHeight = style.lineHeight
                p.alignment = switch t.alignments[c] { case .center: .center; case .right: .right; case .left: .left; case .none: .natural }
                let cell = NSMutableAttributedString(attributedString: cellText[r * t.columnCount + c])
                cell.append(NSAttributedString(string: "\n", attributes: [.font: style.font(r == 0, false), .onyxTableSource: NSMaxRange(row.cells[c])]))
                cell.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: cell.length))
                cells.append(NSRange(location: out.length, length: cell.length))
                out.append(cell)
            }
        }
        return (out, cells)
    }

    /// Draw with the top-left corner at `origin`, in the current (flipped) context.
    public func draw(at origin: NSPoint) {
        let g = lm.glyphRange(for: tc)
        lm.drawBackground(forGlyphRange: g, at: origin)
        lm.drawGlyphs(forGlyphRange: g, at: origin)
    }

    private func cell(at p: NSPoint) -> Int? {
        if let i = cells.firstIndex(where: { $0.rect.contains(p) }) { return i }
        guard p.x >= 0, p.y >= 0, p.x <= size.width, p.y <= size.height else { return nil }
        // A rule or the space between rows: the nearest cell.
        return cells.indices.min { a, b in Self.distance(p, cells[a].rect) < Self.distance(p, cells[b].rect) }
    }

    private static func distance(_ p: NSPoint, _ r: NSRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    /// The source offset for a point in drawing coordinates: where a click there puts the caret.
    public func sourceLocation(at p: NSPoint) -> Int? {
        guard let i = cell(at: p) else { return nil }
        let c = cells[i]
        guard c.chars.length > 1 else { return c.source.location }
        var fraction: CGFloat = 0
        let gi = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        let ci = lm.characterIndexForGlyph(at: gi)
        // Outside this cell's text, or on its closing newline: the end of the cell.
        guard NSLocationInRange(ci, c.chars), ci < NSMaxRange(c.chars) - 1,
              let src = storage.attribute(.onyxTableSource, at: ci, effectiveRange: nil) as? Int else { return NSMaxRange(c.source) }
        return fraction > 0.5 ? src + 1 : src
    }

    /// The link under a point in drawing coordinates.
    public func link(at p: NSPoint) -> (target: String, rect: NSRect)? {
        guard let i = cell(at: p), cells[i].rect.contains(p) else { return nil }
        var fraction: CGFloat = 0
        let gi = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        let ci = lm.characterIndexForGlyph(at: gi)
        guard NSLocationInRange(ci, cells[i].chars) else { return nil }
        var run = NSRange()
        guard let target = storage.attribute(.onyxTableLink, at: ci, effectiveRange: &run) as? String else { return nil }
        let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: run, actualCharacterRange: nil), in: tc)
        guard rect.insetBy(dx: -2, dy: -2).contains(p) else { return nil }
        return (target, rect)
    }

    /// The drawn text, cells separated by tabs and rows by newlines (for tests).
    var plainText: String {
        var rows: [String] = [], k = 0
        for _ in table.rows {
            var cols: [String] = []
            for _ in 0..<table.columnCount {
                let c = cells[k]; k += 1
                cols.append((storage.string as NSString).substring(with: NSRange(location: c.chars.location, length: c.chars.length - 1)))
            }
            rows.append(cols.joined(separator: "\t"))
        }
        return rows.joined(separator: "\n")
    }
}

/// A cell's inline Markdown with its syntax taken out: bold, italic, strike, highlight, code,
/// links, tags, `<br>`, and backslash escapes. Every character keeps the note offset it came from.
enum TableCellText {
    static let code = try! NSRegularExpression(pattern: #"(`+)(.+?)\1"#)
    static let escape = try! NSRegularExpression(pattern: #"\\([!-/:-@\[-`{-~])"#)
    static let wiki = try! NSRegularExpression(pattern: #"(!?\[\[)([^\[\]\n]+?)(\]\])"#)
    static let mdLink = try! NSRegularExpression(pattern: #"(!?\[)([^\]\n]*)(\]\()([^)\n]*)(\))"#)
    static let bold = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    static let italic = try! NSRegularExpression(pattern: #"(?<![\*\w])(\*|_)(?=[^\s\*])(.+?)(?<=[^\s\*])\1(?![\*\w])"#)
    static let strike = try! NSRegularExpression(pattern: #"(~~)(.+?)(~~)"#)
    static let highlight = try! NSRegularExpression(pattern: #"(==)(?=\S)(.+?)(?<=\S)(==)"#)
    static let mark = try! NSRegularExpression(pattern: #"(<mark[^>]*>)(.+?)(</mark>)"#)
    static let br = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: .caseInsensitive)
    static let url = try! NSRegularExpression(pattern: #"https?://[^\s)>\]]+"#)
    static let footnote = try! NSRegularExpression(pattern: #"\[\^[^\]]+\]"#)

    private struct Char { var bold = false, italic = false, code = false, strike = false, mark = false, drop = false
        var color: Int = 0   // 0 ink, 1 muted, 2 faint
        var link: String?; var replacement: String? }

    static func render(_ text: NSString, _ range: NSRange, style: TableStyle, header: Bool) -> NSMutableAttributedString {
        let s = text.substring(with: range) as NSString
        let n = s.length
        var ch = Array(repeating: Char(bold: header), count: n)
        let all = NSRange(location: 0, length: n)
        var protected: [NSRange] = []
        func free(_ r: NSRange) -> Bool { !protected.contains { NSIntersectionRange($0, r).length > 0 || NSLocationInRange(r.location, $0) } }
        func each(_ re: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            for m in re.matches(in: s as String, range: all) where free(NSRange(location: m.range.location, length: 1)) && free(NSRange(location: NSMaxRange(m.range) - 1, length: 1)) { body(m) }
        }
        func set(_ r: NSRange, _ f: (inout Char) -> Void) { for i in r.location..<NSMaxRange(r) { f(&ch[i]) } }
        func drop(_ r: NSRange) { set(r) { $0.drop = true } }

        for m in escape.matches(in: s as String, range: all) {
            drop(NSRange(location: m.range.location, length: 1)); protected.append(m.range)
        }
        each(code) { m in
            drop(m.range(at: 1)); drop(NSRange(location: NSMaxRange(m.range(at: 2)), length: m.range(at: 1).length))
            set(m.range(at: 2)) { $0.code = true; $0.color = 1 }
            protected.append(m.range)
        }
        each(wiki) { m in
            let inner = m.range(at: 2), body = s.substring(with: inner)
            drop(m.range(at: 1)); drop(m.range(at: 3))
            var target = body, visible = inner
            if let bar = body.range(of: "|") {
                let off = (body as NSString).range(of: "|").location
                target = String(body[..<bar.lowerBound])
                drop(NSRange(location: inner.location, length: off + 1))
                visible = NSRange(location: inner.location + off + 1, length: inner.length - off - 1)
            }
            set(visible) { $0.link = target }
            protected.append(m.range)
        }
        each(mdLink) { m in
            let target = s.substring(with: m.range(at: 4))
            drop(m.range(at: 1)); drop(NSRange(location: m.range(at: 3).location, length: NSMaxRange(m.range(at: 5)) - m.range(at: 3).location))
            set(m.range(at: 2)) { $0.link = target }
            // Only the syntax is off limits: the link text can still be **bold**.
            protected.append(m.range(at: 1))
            protected.append(NSRange(location: m.range(at: 3).location, length: NSMaxRange(m.range(at: 5)) - m.range(at: 3).location))
        }
        each(url) { m in set(m.range) { $0.link = s.substring(with: m.range) }; protected.append(m.range) }
        each(br) { m in drop(m.range); ch[m.range.location].replacement = "\u{2028}" }
        each(bold) { m in
            drop(m.range(at: 1)); drop(NSRange(location: NSMaxRange(m.range) - m.range(at: 1).length, length: m.range(at: 1).length))
            set(m.range(at: 2)) { $0.bold = true }
        }
        each(italic) { m in
            drop(m.range(at: 1)); drop(NSRange(location: NSMaxRange(m.range) - 1, length: 1))
            set(m.range(at: 2)) { $0.italic = true }
        }
        each(strike) { m in drop(m.range(at: 1)); drop(m.range(at: 3)); set(m.range(at: 2)) { $0.strike = true; $0.color = 1 } }
        each(highlight) { m in drop(m.range(at: 1)); drop(m.range(at: 3)); set(m.range(at: 2)) { $0.mark = true } }
        each(mark) { m in drop(m.range(at: 1)); drop(m.range(at: 3)); set(m.range(at: 2)) { $0.mark = true } }
        each(footnote) { m in set(m.range) { $0.color = 2 } }
        for m in TagScanner.inlineRegex.matches(in: s as String, range: all) where free(m.range) { set(m.range) { $0.color = 1 } }

        let out = NSMutableAttributedString()
        var i = 0
        while i < n {
            let r = s.rangeOfComposedCharacterSequence(at: i)
            let c = ch[i]
            defer { i = NSMaxRange(r) }
            let piece: String
            if let rep = c.replacement { piece = rep } else if c.drop { continue } else { piece = s.substring(with: r) }
            var a: [NSAttributedString.Key: Any] = [
                .font: c.code ? style.codeFont : style.font(c.bold, c.italic),
                .foregroundColor: c.link != nil ? style.ink : [style.ink, style.muted, style.faint][c.color],
                .onyxTableSource: range.location + i,
            ]
            if c.code { a[.backgroundColor] = style.codeBackground }
            if c.strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if c.mark { a[.backgroundColor] = style.highlight }
            if let l = c.link { a[.onyxTableLink] = l; a[.underlineStyle] = NSUnderlineStyle.single.rawValue; a[.underlineColor] = style.faint }
            out.append(NSAttributedString(string: piece, attributes: a))
        }
        return out
    }
}
#endif
