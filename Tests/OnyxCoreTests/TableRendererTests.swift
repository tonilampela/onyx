#if canImport(AppKit)
import AppKit
import XCTest
@testable import OnyxCore

final class TableRendererTests: XCTestCase {
    let style = TableStyle(font: { b, i in
        let f = NSFont.monospacedSystemFont(ofSize: 14, weight: b ? .bold : .regular)
        return i ? NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) : f
    }, codeFont: .monospacedSystemFont(ofSize: 13, weight: .regular), ink: .black, muted: .darkGray, faint: .gray,
       rule: .black, codeBackground: .lightGray, highlight: .yellow, lineHeight: 22, margin: 11)

    func render(_ text: String, measure: CGFloat = 600, maxWidth: CGFloat = 900) -> RenderedTable {
        RenderedTable(MarkdownTables.tables(in: text)[0], in: text as NSString, style: style, measure: measure, maxWidth: maxWidth)
    }

    func testMarkersAreRemovedAndCellsKeepTheirText() {
        let text = "| Name | Link |\n| --- | --- |\n| **bold** and *it* | [[Note|Alias]] |\n| `a|b` | [site](https://x.y) \\| ==hi== |\n| a<br>b | ~~old~~ #tag |\n| [**site**](https://x.y) \\| ==hi== | x |\n"
        let r = render(text)
        let rows = r.plainText.components(separatedBy: "\n")
        XCTAssertEqual(rows.count, 5, r.plainText)
        guard rows.count == 5 else { return }
        XCTAssertEqual(rows[0], "Name\tLink")
        XCTAssertEqual(rows[1], "bold and it\tAlias")
        XCTAssertEqual(rows[2], "`a\tb`")   // GFM: a pipe in a code span still splits; the backticks no longer pair
        XCTAssertEqual(rows[3], "a\u{2028}b\told #tag")
        XCTAssertEqual(rows[4], "site | hi\tx")
    }

    func testFittingTableFillsTheMeasure() {
        let small = render("| a | b |\n| - | - |\n| 1 | 2 |\n")
        XCTAssertEqual(small.size.width, 600, accuracy: 1.5)
        XCTAssertGreaterThan(small.size.height, 3 * 22)
    }

    func testProseWrapsInTheMeasureInsteadOfBleeding() {
        let prose = String(repeating: "words that wrap ", count: 20)
        let r = render("| Prose | Date |\n| --- | --- |\n| \(prose) | 2026-11-26 |\n")
        XCTAssertEqual(r.size.width, 600, accuracy: 1.5)
        XCTAssertGreaterThan(r.size.height, 4 * 22)
    }

    func testCompactColumnsStayOnOneLineAndProseTakesTheRoom() {
        let prose = String(repeating: "words that wrap ", count: 20)
        let text = "| Date | Notes | Qty |\n| --- | --- | --: |\n| 2026-11-26 | \(prose) | 1,024 |\n"
        let r = render(text)
        let ns = text as NSString
        // The date and the number each sit on one line: clicks across the body's first line
        // (just under the header) reach the middle of both.
        let date = stride(from: 36, to: 56, by: 2).flatMap { y in (0..<Int(r.size.width)).compactMap { r.sourceLocation(at: NSPoint(x: CGFloat($0), y: CGFloat(y))) } }
        XCTAssertTrue(date.contains(ns.range(of: "2026-11-26").location + 5))
        XCTAssertTrue(date.contains(ns.range(of: "1,024").location + 2))
        XCTAssertEqual(r.size.width, 600, accuracy: 1.5)
    }

    func testManyColumnsBleedUpToTheLimitThenSqueeze() {
        let cols = (1...12).map { "a fairly long heading \($0)" }
        let wideText = "| " + cols.joined(separator: " | ") + " |\n|" + String(repeating: " --- |", count: 12) + "\n"
        let wide = render(wideText, measure: 600, maxWidth: 900)
        XCTAssertEqual(wide.size.width, 900, accuracy: 1.5)   // 12 × 8em floors don't fit even there
        let some = render("| " + cols.prefix(5).joined(separator: " | ") + " |\n|" + String(repeating: " --- |", count: 5) + "\n", measure: 600, maxWidth: 2000)
        XCTAssertGreaterThan(some.size.width, 600)    // 5 × (8em + padding) > 600: bleeds…
        XCTAssertLessThan(some.size.width, 900)       // …only to its minimums
        let tight = render(wideText, measure: 600, maxWidth: 600)
        XCTAssertLessThanOrEqual(tight.size.width, 601)
        XCTAssertGreaterThan(tight.size.height, wide.size.height)
    }

    func testClicksMapBackToTheSource() {
        let text = "| Name | Qty |\n| --- | --: |\n| **apple** | 12 |\n| | x |\n"
        let ns = text as NSString
        let r = render(text)
        let t = r.table
        // Every point in the drawing maps into some cell's source.
        for y in stride(from: 1, to: r.size.height, by: 7) {
            for x in stride(from: 1, to: r.size.width, by: 37) {
                let loc = r.sourceLocation(at: NSPoint(x: x, y: y))
                XCTAssertNotNil(loc)
                XCTAssertTrue(t.rows.flatMap(\.cells).contains { loc! >= $0.location && loc! <= NSMaxRange($0) }, "\(x),\(y) -> \(loc!)")
            }
        }
        // The left edge of the first body cell lands on "apple", inside the ** markers.
        let apple = ns.range(of: "apple")
        let y = r.size.height / 2 - 2
        let hit = (0..<20).compactMap { r.sourceLocation(at: NSPoint(x: CGFloat($0) + 11, y: y)) }
        XCTAssertTrue(hit.contains(apple.location), "\(hit) vs \(apple.location)")
        // An empty cell puts the caret where the cell is.
        let empty = t.rows[2].cells[0]
        XCTAssertEqual(empty.length, 0)
    }

    func testLinksAreHitTested() {
        let text = "| a |\n| - |\n| see [[Target Note|alias]] here |\n"
        let r = render(text, measure: 300)
        var found: String?
        for y in stride(from: 0, to: r.size.height, by: 3) {
            for x in stride(from: 0, to: r.size.width, by: 3) {
                if let l = r.link(at: NSPoint(x: x, y: y)) { found = l.target }
            }
        }
        XCTAssertEqual(found, "Target Note")
    }
}
#endif
