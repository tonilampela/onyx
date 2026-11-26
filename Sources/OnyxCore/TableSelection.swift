import Foundation

/// Which tables the editor shows as source: any table the selection is on. The rest are drawn.
/// The rules are pure so they can be tested without a text view.
public enum TableSelection {
    /// The key that moved the caret, if it was an arrow key.
    public enum Move: Sendable { case up, down, left, right, other }

    public struct Result: Equatable, Sendable {
        public var ranges: [NSRange]
        /// `range.location` of each table to show as source.
        public var source: Set<Int>
    }

    /// Whether a selection is on a table's lines (a caret anywhere from its first character to
    /// the end of its last row).
    public static func touches(_ r: NSRange, _ t: MarkdownTable) -> Bool {
        r.location <= t.contentEnd && NSMaxRange(r) >= t.range.location
    }

    /// - `rendered`: `range.location` of the tables drawn right now.
    /// - `stillSelecting`: a mouse drag is under way; the source set stays as it is (so the
    ///   layout doesn't jump under the pointer) and is settled on mouse-up.
    ///
    /// A caret that arrow keys move into a drawn table lands where it would in the source:
    /// ↓ from above on the header row, ↑ from below on the last row (keeping its column), → on
    /// the first character. (TextKit alone would put it on the one glyph left, the end of the
    /// last row.)
    public static func adjust(_ ranges: [NSRange], previous: NSRange?, tables: [MarkdownTable], rendered: Set<Int>,
                              move: Move, stillSelecting: Bool, text: NSString) -> Result {
        if stillSelecting {
            let source = Set(tables.map(\.range.location)).subtracting(rendered)
            return Result(ranges: ranges, source: source)
        }
        var out = ranges
        if let p = previous, ranges.count == 1, ranges[0].length == 0, p.length == 0, move != .other,
           let t = tables.first(where: { rendered.contains($0.range.location) && touches(ranges[0], $0) }) {
            let column = p.location - text.lineRange(for: NSRange(location: min(p.location, text.length), length: 0)).location
            func at(_ row: MarkdownTable.Row) -> Int { row.line.location + min(max(0, column), row.line.length) }
            switch move {
            case .down where p.location < t.range.location: out[0].location = at(t.rows[0])
            case .up where p.location > t.contentEnd: out[0].location = at(t.rows[t.rows.count - 1])
            case .right where p.location < t.range.location: out[0].location = t.range.location
            default: break
            }
        }
        let source = Set(tables.filter { t in out.contains { touches($0, t) } }.map(\.range.location))
        return Result(ranges: out, source: source)
    }
}
