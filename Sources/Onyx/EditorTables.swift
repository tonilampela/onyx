import AppKit
import OnyxCore

extension EditorPrefs {
    static let renderTables = "onyx.editor.renderTables"   // Settings ▸ Editor ▸ Render tables; default on
    static var renderTablesOn: Bool { UserDefaults.standard.object(forKey: renderTables) as? Bool ?? true }
}

/// Tables drawn as a grid in the editor, Obsidian-style: a table the selection isn't on shows
/// as a grid; one the caret enters shows its source. Display only, like folding: the text
/// storage is never touched (FoldLayoutManager nulls the source glyphs and sizes the line).
@MainActor
final class EditorTables {
    weak var tv: OnyxTextView?
    var lm: FoldLayoutManager? { tv?.layoutManager as? FoldLayoutManager }
    private(set) var tables: [MarkdownTable] = []
    /// `range.location` of the tables shown as source.
    private(set) var source = Set<Int>()
    /// The drawing for each drawn table, by `range.location`.
    private var drawn: [Int: RenderedTable] = [:]
    private var cache: [Key: RenderedTable] = [:]
    private var builtFor: (measure: CGFloat, view: CGFloat) = (0, 0)
    private(set) var enabled = EditorPrefs.renderTablesOn
    var loading = false
    /// The self-test's stand-in for an arrow key event.
    var testMove: TableSelection.Move?

    private struct Key: Hashable { var text: String; var measure: CGFloat; var maxWidth: CGFloat; var size: CGFloat; var dyslexic: Bool }

    func attach(_ tv: OnyxTextView) {
        self.tv = tv
        lm?.onTableEdit = { [weak self] edit, delta in
            MainActor.assumeIsolated { self?.storageEdited(edit, delta) }
        }
    }

    // MARK: Style

    private var style: TableStyle {
        let size = (Theme.editorBodySize * 0.95).rounded()
        let line = (Theme.editorBodySize * Theme.editorLineHeight).rounded()
        return TableStyle(font: { b, i in Theme.editorFont(size, bold: b, italic: i) }, codeFont: Theme.editorMonoFont(size * 0.95),
                          ink: Theme.ink, muted: Theme.muted, faint: Theme.faint, rule: Theme.ink,
                          codeBackground: Theme.paperAlt, highlight: Theme.highlight,
                          lineHeight: (size * 1.55).rounded(), margin: (line * 0.5).rounded())
    }

    /// The measure (the text container's width) and how wide a table may grow into the margins.
    private var widths: (measure: CGFloat, max: CGFloat)? {
        guard let tv, let tc = tv.textContainer, tv.bounds.width > 0 else { return nil }
        let measure = tc.size.width - tc.lineFragmentPadding * 2
        guard measure > 40 else { return nil }
        // As in the reader: up to 8rem of bleed on each side, with a gutter to the pane's edge.
        return (measure, max(measure, min(measure + 256, tv.bounds.width - 40)))
    }

    // MARK: Updating

    /// The storage changed (the string is already new): find the tables again and return the
    /// ones to draw. A table being edited stays source, and so does one an edit creates or
    /// touches (typing its delimiter row, Replace All), until the selection decides.
    private func storageEdited(_ edit: NSRange, _ delta: Int) -> [TableBlock]? {
        guard enabled, let tv else { tables = []; source = []; return nil }
        let oldEnd = edit.location + max(0, edit.length - delta)
        let wasSource = tables.filter { source.contains($0.range.location) }.map { t -> NSRange in
            var r = t.range
            if NSMaxRange(r) <= edit.location { return r }
            if r.location >= oldEnd { r.location += delta; return r }
            let s = min(r.location, edit.location), e = max(NSMaxRange(r) + delta, NSMaxRange(edit))
            r = NSRange(location: s, length: max(0, e - s)); return r
        }
        tables = MarkdownTables.tables(in: tv.string)
        if loading { source = [] } else {
            source = Set(tables.filter { t in
                wasSource.contains { NSIntersectionRange($0, t.range).length > 0 } ||
                (edit.location <= t.contentEnd && NSMaxRange(edit) >= t.range.location)
            }.map(\.range.location))
        }
        return blocks()
    }

    /// The drawings for every table not shown as source (from the cache when unchanged).
    private func blocks() -> [TableBlock] {
        guard enabled, let tv, let w = widths else { drawn = [:]; return [] }
        builtFor = (w.measure, tv.bounds.width)
        let ns = tv.string as NSString
        let st = style
        var next: [Key: RenderedTable] = [:], out: [TableBlock] = []
        drawn = [:]
        for t in tables where !source.contains(t.range.location) && t.rows.count <= 300 {
            let key = Key(text: ns.substring(with: t.range), measure: w.measure, maxWidth: w.max, size: Theme.editorBodySize, dyslexic: Typeset.openDyslexicEnabled)
            let r = cache[key] ?? RenderedTable(t, in: ns, style: st, measure: w.measure, maxWidth: w.max)
            next[key] = r
            drawn[t.range.location] = r
            out.append(TableBlock(range: t.range, height: r.height(style: st)))
        }
        cache = next
        return out
    }

    private func push() {
        guard let tv, let lm else { return }
        lm.setTableBlocks(blocks())
        tv.sizeToFitContent()
        tv.needsDisplay = true
    }

    /// Text loaded or replaced wholesale: find the tables and draw them all but the caret's.
    func reload() {
        enabled = EditorPrefs.renderTablesOn
        guard let tv else { return }
        tables = enabled ? MarkdownTables.tables(in: tv.string) : []
        source = sourceForSelection()
        push()
    }

    /// Fonts, theme, or the setting changed: draw everything again.
    func rebuild() { cache = [:]; reload() }

    /// The view's width changed: the measure and the room to bleed did.
    func layoutChanged() {
        guard let tv, !tables.isEmpty, let w = widths else { return }
        if abs(w.measure - builtFor.measure) > 0.5 || abs(tv.bounds.width - builtFor.view) > 0.5 { push() }
    }

    private func sourceForSelection() -> Set<Int> {
        guard let tv, tv.isEditable else { return [] }
        let sel = tv.selectedRanges.map(\.rangeValue)
        return Set(tables.filter { t in sel.contains { TableSelection.touches($0, t) } }.map(\.range.location))
    }

    /// The editor became editable or read-only (a split pane gained or lost focus).
    func editableChanged() { let s = sourceForSelection(); if s != source { source = s; push() } }

    // MARK: Selection

    func adjust(_ ranges: [NSValue], stillSelecting: Bool) -> [NSValue] {
        guard enabled, let tv, !tables.isEmpty else { return ranges }
        guard tv.isEditable else {
            if !source.isEmpty { source = []; push() }
            return ranges
        }
        let rendered = Set(drawn.keys)
        let r = TableSelection.adjust(ranges.map(\.rangeValue), previous: tv.selectedRanges.first?.rangeValue, tables: tables, rendered: rendered,
                                      move: testMove ?? Self.move(for: tv), stillSelecting: stillSelecting, text: tv.string as NSString)
        if r.source != source { source = r.source; push() }
        return r.ranges.map { NSValue(range: $0) }
    }

    private static func move(for tv: NSTextView) -> TableSelection.Move {
        guard let e = NSApp.currentEvent, e.type == .keyDown, e.window === tv.window,
              e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return .other }
        switch e.keyCode {
        case 125: return .down
        case 126: return .up
        case 124: return .right
        case 123: return .left
        default: return .other
        }
    }

    // MARK: Drawing and hit testing

    /// Each drawn table with where it sits in the view.
    private func placed(in rect: NSRect? = nil) -> [(table: MarkdownTable, drawing: RenderedTable, origin: NSPoint)] {
        guard let tv, let lm, let tc = tv.textContainer, !drawn.isEmpty else { return [] }
        let margin = style.margin
        // Only the anchors laid out in `rect` (asking for one further down would lay the note out to it).
        var chars = NSRange(location: 0, length: (tv.string as NSString).length)
        if let rect {
            let r = NSRect(x: 0, y: rect.minY - tv.textContainerOrigin.y, width: tc.size.width, height: rect.height)
            chars = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: r, in: tc), actualGlyphRange: nil)
        }
        var out: [(MarkdownTable, RenderedTable, NSPoint)] = []
        for b in lm.tableBlocks where b.anchor >= chars.location && b.anchor <= NSMaxRange(chars) {
            guard let t = tables.first(where: { $0.range == b.range }), let d = drawn[b.range.location], var frag = lm.anchorRect(for: b) else { continue }
            frag.origin.y += tv.textContainerOrigin.y
            if let rect, !frag.intersects(rect) { continue }
            // A table as wide as the measure starts at the text's left edge; a wider one is
            // centred on the measure, out into the margins.
            let left = tv.textContainerOrigin.x + tc.lineFragmentPadding
            let x = max(8, left + ((tc.size.width - tc.lineFragmentPadding * 2) - d.size.width) / 2)
            out.append((t, d, NSPoint(x: x.rounded(), y: (frag.minY + margin).rounded())))
        }
        return out
    }

    func draw(_ dirty: NSRect) {
        guard enabled else { return }
        for p in placed(in: dirty) { p.drawing.draw(at: p.origin) }
    }

    /// The drawn table under a point, and the point in its drawing's coordinates.
    private func hit(_ point: NSPoint) -> (table: MarkdownTable, drawing: RenderedTable, local: NSPoint)? {
        for p in placed(in: NSRect(x: point.x, y: point.y - 1, width: 1, height: 2)) {
            let frame = NSRect(origin: p.origin, size: p.drawing.size).insetBy(dx: -4, dy: -4)
            if frame.contains(point) { return (p.table, p.drawing, NSPoint(x: point.x - p.origin.x, y: point.y - p.origin.y)) }
        }
        return nil
    }

    /// Where a click on a drawn table puts the caret (nil if the point isn't on one).
    func caretLocation(at point: NSPoint) -> Int? {
        guard let h = hit(point), let loc = h.drawing.sourceLocation(at: h.local) else { return nil }
        // The drawing was made from the same text, maybe when the table sat elsewhere in the note.
        return loc - h.drawing.table.range.location + h.table.range.location
    }

    /// The link under a point on a drawn table, and its rect in view coordinates.
    func link(at point: NSPoint) -> (target: String, rect: NSRect)? {
        guard let h = hit(point), let l = h.drawing.link(at: h.local) else { return nil }
        let origin = NSPoint(x: point.x - h.local.x, y: point.y - h.local.y)
        return (l.target, l.rect.offsetBy(dx: origin.x, dy: origin.y))
    }

    func isOnTable(_ point: NSPoint) -> Bool { hit(point) != nil }

    /// The drawn tables' frames in view coordinates (for the self-test).
    var drawnFrames: [NSRect] { placed().map { NSRect(origin: $0.origin, size: $0.drawing.size) } }

    /// For the self-test: each table's range and whether it's drawn.
    var debugDescription: String {
        let blocks = lm?.tableBlocks ?? []
        return tables.map { t in
            let b = blocks.first { $0.range == t.range }
            return "\(t.range.location)+\(t.range.length) \(b.map { "drawn h=\(Int($0.height))" } ?? "source")"
        }.joined(separator: "; ")
    }
}
