import XCTest
@testable import OnyxCore

final class TableSelectionTests: XCTestCase {
    let text = "above line\n| aa | bb |\n| -- | -- |\n| 11 | 22 |\n| 33 | 44 |\n\nbelow line\n"
    var ns: NSString { text as NSString }
    var tables: [MarkdownTable] { MarkdownTables.tables(in: text) }
    var t: MarkdownTable { tables[0] }
    var all: Set<Int> { Set(tables.map(\.range.location)) }
    func caret(_ i: Int) -> NSRange { NSRange(location: i, length: 0) }

    func adjust(_ to: NSRange, from: NSRange?, move: TableSelection.Move, rendered: Set<Int>? = nil, still: Bool = false) -> TableSelection.Result {
        TableSelection.adjust([to], previous: from, tables: tables, rendered: rendered ?? all, move: move, stillSelecting: still, text: ns)
    }

    func testCaretOnATableShowsItAsSource() {
        XCTAssertEqual(adjust(caret(0), from: nil, move: .other).source, [])
        XCTAssertEqual(adjust(caret(t.range.location), from: nil, move: .other).source, [t.range.location])
        XCTAssertEqual(adjust(caret(t.contentEnd), from: nil, move: .other).source, [t.range.location])
        XCTAssertEqual(adjust(caret(NSMaxRange(t.range)), from: nil, move: .other).source, [])   // the line below
        XCTAssertEqual(adjust(caret(t.range.location - 1), from: nil, move: .other).source, [])  // end of the line above
    }

    func testDownFromAboveLandsOnTheHeaderRowKeepingTheColumn() {
        // TextKit puts the caret on the anchor (end of the last row).
        let r = adjust(caret(t.contentEnd), from: caret(3), move: .down)
        XCTAssertEqual(r.ranges, [caret(t.range.location + 3)])
        XCTAssertEqual(r.source, [t.range.location])
    }

    func testAColumnPastTheRowsEndClampsToIt() {
        let text = "a much longer line above\n| a |\n| - |\n"
        let ts = MarkdownTables.tables(in: text)
        let r = TableSelection.adjust([caret(ts[0].contentEnd)], previous: caret(20), tables: ts, rendered: [ts[0].range.location],
                                      move: .down, stillSelecting: false, text: text as NSString)
        XCTAssertEqual(r.ranges, [caret(NSMaxRange(ts[0].rows[0].line))])
    }

    func testUpFromBelowLandsOnTheLastRow() {
        let below = NSMaxRange(t.range) + 1   // past the blank line
        let r = adjust(caret(t.contentEnd), from: caret(below + 4), move: .up)
        XCTAssertEqual(r.ranges, [caret(t.rows[2].line.location + 4)])
    }

    func testRightFromTheLineAboveLandsOnTheFirstCharacter() {
        let r = adjust(caret(t.contentEnd), from: caret(t.range.location - 1), move: .right)
        XCTAssertEqual(r.ranges, [caret(t.range.location)])
    }

    func testAlreadySourceTablesAreNotAdjusted() {
        let r = adjust(caret(t.rows[1].line.location + 2), from: caret(t.rows[0].line.location + 2), move: .down, rendered: [])
        XCTAssertEqual(r.ranges, [caret(t.rows[1].line.location + 2)])
    }

    func testDragKeepsTheSourceSetUntilMouseUp() {
        let drag = adjust(NSRange(location: 0, length: t.contentEnd), from: caret(0), move: .other, still: true)
        XCTAssertEqual(drag.source, [])
        let up = adjust(NSRange(location: 0, length: t.contentEnd), from: caret(0), move: .other)
        XCTAssertEqual(up.source, [t.range.location])
    }

    func testSelectAllOpensEveryTable() {
        let two = text + "\n| x |\n| - |\n"
        let ts = MarkdownTables.tables(in: two)
        let r = TableSelection.adjust([NSRange(location: 0, length: (two as NSString).length)], previous: nil, tables: ts,
                                      rendered: Set(ts.map(\.range.location)), move: .other, stillSelecting: false, text: two as NSString)
        XCTAssertEqual(r.source.count, 2)
    }
}
