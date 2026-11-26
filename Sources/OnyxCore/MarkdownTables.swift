import Foundation

/// A GFM pipe table in a note's source, as the editor draws it in place.
public struct MarkdownTable: Equatable, Sendable {
    public enum Align: Equatable, Sendable { case none, left, center, right }
    public struct Row: Equatable, Sendable {
        /// The line, without its line terminator.
        public var line: NSRange
        /// Each cell's content, trimmed of spaces. A short row is padded with empty ranges at
        /// its end; cells past the header's count are dropped.
        public var cells: [NSRange]
    }
    /// Every character of the table's lines, the last line's terminator included.
    public var range: NSRange
    /// `rows[0]` is the header; the delimiter row isn't a row.
    public var rows: [Row]
    public var delimiter: NSRange
    public var alignments: [Align]
    public var columnCount: Int { alignments.count }
    /// The end of the last row's text: caret positions `range.location...contentEnd` are on the
    /// table's lines.
    public var contentEnd: Int { rows.last.map { NSMaxRange($0.line) } ?? NSMaxRange(delimiter) }
    /// All source lines in order, the delimiter row included.
    public var lines: [NSRange] { [rows[0].line, delimiter] + rows.dropFirst().map(\.line) }
}

/// Finds pipe tables the way the reader's marked (GFM) does: a header row, then a delimiter row
/// with the same number of cells; body rows run to a blank line or the start of another block.
/// `\|` and a `|` inside `[[link|alias]]` don't split cells (see `escapeWikilinkPipesInTables`
/// in reader.js). Tables in frontmatter, fenced code, `%%` comments, quotes, callouts, and list
/// items are left out: the editor shows those as source.
public enum MarkdownTables {
    static let comment = try! NSRegularExpression(pattern: #"%%[\s\S]*?%%"#)

    public static func tables(in text: String) -> [MarkdownTable] {
        guard text.utf8.contains(0x7C) else { return [] }   // no `|`: no tables
        let u = Array(text.utf16)
        let ns = text as NSString
        let lines = lineRanges(u)
        let fm = Frontmatter.parse(text).bodyOffset
        let skipped = NoteParser.codeRanges(text) + comment.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        func isSkipped(_ i: Int) -> Bool { i < fm || skipped.contains { NSLocationInRange(i, $0) } }

        var out: [MarkdownTable] = []
        var i = 0
        while i + 1 < lines.count {
            let head = lines[i].content, delim = lines[i + 1].content
            guard !isSkipped(head.location), !isSkipped(delim.location),
                  indent(u, head) <= 3, indent(u, delim) <= 3, !startsOtherBlock(u, head),
                  let headerCells = split(u, head), let aligns = alignments(u, delim),
                  headerCells.count == aligns.count else { i += 1; continue }
            var rows = [MarkdownTable.Row(line: head, cells: headerCells)]
            var j = i + 2
            while j < lines.count {
                let l = lines[j].content
                if isBlank(u, l) || isSkipped(l.location) || startsOtherBlock(u, l) { break }
                let cells = split(u, l, requirePipe: false) ?? []
                let fitted = Array(cells.prefix(aligns.count)) + Array(repeating: NSRange(location: NSMaxRange(l), length: 0), count: max(0, aligns.count - cells.count))
                rows.append(MarkdownTable.Row(line: l, cells: fitted))
                j += 1
            }
            let start = lines[i].full.location, end = NSMaxRange(lines[j - 1].full)
            out.append(MarkdownTable(range: NSRange(location: start, length: end - start), rows: rows, delimiter: delim, alignments: aligns))
            i = j
        }
        return out
    }

    // MARK: Lines

    struct Line { var full: NSRange; var content: NSRange }

    static func lineRanges(_ u: [UInt16]) -> [Line] {
        var out: [Line] = [], start = 0, k = 0
        while k < u.count {
            if u[k] == 10 || u[k] == 13 {
                let contentEnd = k
                if u[k] == 13, k + 1 < u.count, u[k + 1] == 10 { k += 1 }
                out.append(Line(full: NSRange(location: start, length: k + 1 - start), content: NSRange(location: start, length: contentEnd - start)))
                start = k + 1
            }
            k += 1
        }
        if start < u.count { out.append(Line(full: NSRange(location: start, length: u.count - start), content: NSRange(location: start, length: u.count - start))) }
        return out
    }

    private static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 }

    private static func indent(_ u: [UInt16], _ l: NSRange) -> Int {
        var k = l.location, n = 0
        while k < NSMaxRange(l), isSpace(u[k]) { n += u[k] == 9 ? 4 : 1; k += 1 }
        return n
    }

    private static func isBlank(_ u: [UInt16], _ l: NSRange) -> Bool {
        (l.location..<NSMaxRange(l)).allSatisfy { isSpace(u[$0]) }
    }

    /// A heading, quote or callout, fence, list item, rule, or HTML block: it ends a table (and
    /// a line starting one is never a header row).
    private static func startsOtherBlock(_ u: [UInt16], _ l: NSRange) -> Bool {
        var k = l.location
        let end = NSMaxRange(l)
        while k < end, isSpace(u[k]) { k += 1 }
        guard k < end else { return false }
        let c = u[k]
        func next(_ o: Int) -> UInt16? { k + o < end ? u[k + o] : nil }
        switch c {
        case 0x23:   // # heading: hashes then a space or the end
            var n = 0
            while k + n < end, u[k + n] == 0x23 { n += 1 }
            return n <= 6 && (k + n == end || isSpace(u[k + n]))
        case 0x3E, 0x3C: return true   // > quote/callout, < html
        case 0x60, 0x7E:   // ``` or ~~~
            return next(1) == c && next(2) == c
        case 0x2D, 0x2A, 0x2B, 0x5F:   // - * + _ : a list marker or a rule
            if c != 0x5F, let n = next(1), isSpace(n) { return true }
            let rest = (k..<end).map { u[$0] }.filter { !isSpace($0) }
            return rest.count >= 3 && rest.allSatisfy { $0 == c } && c != 0x2B
        case 0x30...0x39:   // 1. or 1)
            var n = 0
            while k + n < end, (0x30...0x39).contains(u[k + n]) { n += 1 }
            guard n <= 9, k + n < end, u[k + n] == 0x2E || u[k + n] == 0x29 else { return false }
            return k + n + 1 == end || isSpace(u[k + n + 1])
        default: return false
        }
    }

    // MARK: Cells

    /// The cells of a row, trimmed. nil when `requirePipe` and the line has no splitting pipe.
    static func split(_ u: [UInt16], _ l: NSRange, requirePipe: Bool = true) -> [NSRange]? {
        var pipes: [Int] = []
        var k = l.location, wiki = 0
        let end = NSMaxRange(l)
        while k < end {
            let c = u[k]
            if c == 0x5C { k += 2; continue }   // \x: escaped
            if c == 0x5B, k + 1 < end, u[k + 1] == 0x5B { wiki += 1; k += 2; continue }
            if c == 0x5D, wiki > 0, k + 1 < end, u[k + 1] == 0x5D { wiki -= 1; k += 2; continue }
            if c == 0x7C, wiki == 0 { pipes.append(k) }
            k += 1
        }
        if requirePipe && pipes.isEmpty { return nil }
        var first = l.location, last = end
        while first < end, isSpace(u[first]) { first += 1 }
        while last > first, isSpace(u[last - 1]) { last -= 1 }
        var bounds = pipes
        var lo = first, hi = last
        if let p = bounds.first, p == first { bounds.removeFirst(); lo = p + 1 }
        if let p = bounds.last, p == last - 1, p >= lo { bounds.removeLast(); hi = p }
        if requirePipe && bounds.isEmpty && lo == first && hi == last { return nil }
        var cells: [NSRange] = [], s = lo
        for p in bounds + [hi] {
            var a = s, z = max(s, p)
            while a < z, isSpace(u[a]) { a += 1 }
            while z > a, isSpace(u[z - 1]) { z -= 1 }
            cells.append(NSRange(location: a, length: z - a))
            s = p + 1
        }
        return cells
    }

    /// The delimiter row's alignments, or nil if it isn't one (`:?-+:?` cells with a pipe).
    static func alignments(_ u: [UInt16], _ l: NSRange) -> [MarkdownTable.Align]? {
        guard let cells = split(u, l) else { return nil }
        var out: [MarkdownTable.Align] = []
        for c in cells {
            let s = (c.location..<NSMaxRange(c)).map { u[$0] }
            guard !s.isEmpty else { return nil }
            let left = s.first == 0x3A, right = s.count > 1 && s.last == 0x3A
            let dashes = s.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == 0x2D }) else { return nil }
            out.append(left && right ? .center : left ? .left : right ? .right : .none)
        }
        return out
    }
}
