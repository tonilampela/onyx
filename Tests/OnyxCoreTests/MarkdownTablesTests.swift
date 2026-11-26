import XCTest
@testable import OnyxCore

final class MarkdownTablesTests: XCTestCase {
    private func cells(_ text: String, _ t: MarkdownTable) -> [[String]] {
        let ns = text as NSString
        return t.rows.map { $0.cells.map { ns.substring(with: $0) } }
    }
    private func source(_ text: String, _ t: MarkdownTable) -> String { (text as NSString).substring(with: t.range) }

    func testBasicTableWithAlignments() {
        let text = "intro\n\n| Name | Qty | Note |\n| :--- | --: | :-: |\n| a | 1 | x |\n| b | 22 | y |\n\nafter\n"
        let t = MarkdownTables.tables(in: text)
        XCTAssertEqual(t.count, 1)
        XCTAssertEqual(source(text, t[0]), "| Name | Qty | Note |\n| :--- | --: | :-: |\n| a | 1 | x |\n| b | 22 | y |\n")
        XCTAssertEqual(cells(text, t[0]), [["Name", "Qty", "Note"], ["a", "1", "x"], ["b", "22", "y"]])
        XCTAssertEqual(t[0].alignments, [.left, .right, .center])
        XCTAssertEqual(t[0].contentEnd, (text as NSString).range(of: "| b | 22 | y |").upperBound)
    }

    func testPipesAreOptionalAtTheEdges() {
        let text = "a | b\n--- | ---\n1 | 2\n"
        let t = MarkdownTables.tables(in: text)
        XCTAssertEqual(cells(text, t[0]), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(t[0].alignments, [.none, .none])
    }

    func testRaggedRowsArePaddedOrCut() {
        let text = "| a | b |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |\n"
        let t = MarkdownTables.tables(in: text)[0]
        XCTAssertEqual(cells(text, t), [["a", "b"], ["1", ""], ["1", "2"]])
    }

    func testEscapedPipesAndWikilinkAliasesDontSplit() {
        let text = "| a | b |\n|---|---|\n| x \\| y | [[Note|Alias]] |\n"
        let t = MarkdownTables.tables(in: text)[0]
        XCTAssertEqual(cells(text, t)[1], ["x \\| y", "[[Note|Alias]]"])
    }

    func testHeaderAndDelimiterMustAgree() {
        XCTAssertTrue(MarkdownTables.tables(in: "| a | b |\n| --- |\n| 1 | 2 |\n").isEmpty)
        XCTAssertTrue(MarkdownTables.tables(in: "| a |\n| -x- |\n").isEmpty)
        XCTAssertTrue(MarkdownTables.tables(in: "a\n---\n").isEmpty)   // a setext heading
        XCTAssertTrue(MarkdownTables.tables(in: "just | a pipe\n").isEmpty)
        XCTAssertTrue(MarkdownTables.tables(in: "|\n").isEmpty)
    }

    func testBodyEndsAtABlankLineOrAnotherBlock() {
        let text = "| a |\n| - |\n| 1 |\nno pipe row\n# Heading\n| b |\n| - |\n\n| c |\n| - |\n- list\n"
        let t = MarkdownTables.tables(in: text)
        XCTAssertEqual(t.count, 3)
        XCTAssertEqual(cells(text, t[0]), [["a"], ["1"], ["no pipe row"]])   // marked keeps a pipeless line as a row
        XCTAssertEqual(cells(text, t[1]), [["b"]])
        XCTAssertEqual(cells(text, t[2]), [["c"]])
    }

    func testTableInterruptsAParagraph() {
        let text = "Some text\n| a |\n| - |\n| 1 |\n"
        let t = MarkdownTables.tables(in: text)
        XCTAssertEqual(t.count, 1)
        XCTAssertEqual(t[0].range.location, 10)
    }

    func testTwoTablesSeparatedByOneBlankLine() {
        let text = "| a |\n| - |\n| 1 |\n\n| b |\n| - |\n| 2 |\n"
        let t = MarkdownTables.tables(in: text)
        XCTAssertEqual(t.count, 2)
        XCTAssertEqual(source(text, t[1]), "| b |\n| - |\n| 2 |\n")
    }

    func testSkipsCodeFrontmatterCommentsQuotesAndIndentedCode() {
        let fenced = "```\n| a |\n| - |\n```\n"
        XCTAssertTrue(MarkdownTables.tables(in: fenced).isEmpty)
        let fm = "---\ntitle: x | y\nk: | - |\n---\nbody\n"
        XCTAssertTrue(MarkdownTables.tables(in: fm).isEmpty)
        XCTAssertTrue(MarkdownTables.tables(in: "%%\n| a |\n| - |\n%%\n").isEmpty)
        XCTAssertTrue(MarkdownTables.tables(in: "> | a |\n> | - |\n").isEmpty)
        XCTAssertTrue(MarkdownTables.tables(in: "- | a |\n  | - |\n").isEmpty)
        XCTAssertTrue(MarkdownTables.tables(in: "    | a |\n    | - |\n").isEmpty)
        // A fence ends the body.
        let t = MarkdownTables.tables(in: "| a |\n| - |\n| 1 |\n```\n| x |\n```\n")
        XCTAssertEqual(t.count, 1)
        XCTAssertEqual(t[0].rows.count, 2)
    }

    func testCRLFAndEOFWithoutNewline() {
        let crlf = "| a |\r\n| - |\r\n| 1 |\r\n\r\nend"
        let t = MarkdownTables.tables(in: crlf)[0]
        XCTAssertEqual(source(crlf, t), "| a |\r\n| - |\r\n| 1 |\r\n")
        XCTAssertEqual(cells(crlf, t), [["a"], ["1"]])
        let eof = "x\n| a |\n| - |\n| 1 |"
        let e = MarkdownTables.tables(in: eof)[0]
        XCTAssertEqual(NSMaxRange(e.range), (eof as NSString).length)
        XCTAssertEqual(e.contentEnd, (eof as NSString).length)
    }

    func testHeaderOnlyTable() {
        let text = "| a | b |\n| - | - |\n"
        let t = MarkdownTables.tables(in: text)
        XCTAssertEqual(t.count, 1)
        XCTAssertEqual(t[0].rows.count, 1)
        XCTAssertEqual(t[0].contentEnd, 9)
    }

    func testNoPipesIsFast() {
        XCTAssertTrue(MarkdownTables.tables(in: String(repeating: "word ", count: 10_000)).isEmpty)
    }
}
