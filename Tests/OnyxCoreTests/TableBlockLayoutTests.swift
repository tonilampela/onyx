#if canImport(AppKit)
import AppKit
import XCTest
@testable import OnyxCore

/// Rendered tables in the editor: the source turns into null glyphs but its last character,
/// whose one line fragment is made as tall as the drawing. The storage is never touched.
final class TableBlockLayoutTests: XCTestCase {
    private func setup(_ text: String) -> (NSTextStorage, FoldLayoutManager, NSTextContainer) {
        let p = NSMutableParagraphStyle(); p.minimumLineHeight = 22; p.maximumLineHeight = 22
        let ts = NSTextStorage(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), .paragraphStyle: p])
        let lm = FoldLayoutManager(); ts.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 300, height: 1e7)); lm.addTextContainer(tc)
        return (ts, lm, tc)
    }
    private func fragments(_ lm: NSLayoutManager, _ tc: NSTextContainer) -> [(rect: NSRect, chars: NSRange)] {
        lm.ensureLayout(for: tc)
        var out: [(NSRect, NSRange)] = [], g = 0
        while g < lm.numberOfGlyphs {
            var range = NSRange()
            let r = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: &range)
            out.append((r, lm.characterRange(forGlyphRange: range, actualGlyphRange: nil)))
            g = NSMaxRange(range)
        }
        return out
    }
    private func tableRange(_ text: String, _ first: String, _ last: String) -> NSRange {
        let ns = text as NSString
        let a = ns.range(of: first).location, z = NSMaxRange(ns.lineRange(for: ns.range(of: last)))
        return NSRange(location: a, length: z - a)
    }

    func testAnchorFragmentTakesTheTableHeightAndSourceIsUnchanged() {
        let text = "above\n| a | b |\n| - | - |\n| 1 | 2 |\nbelow\n"
        let (ts, lm, tc) = setup(text)
        let attrs = NSAttributedString(attributedString: ts)
        XCTAssertEqual(fragments(lm, tc).count, 5)
        let block = TableBlock(range: tableRange(text, "| a", "| 1"), height: 130)
        lm.setTableBlocks([block])
        let f = fragments(lm, tc)
        XCTAssertEqual(f.count, 3)   // above, the table, below
        XCTAssertEqual(f[0].rect.height, 22)
        XCTAssertEqual(f[1].rect.minY, 22)
        XCTAssertEqual(f[1].rect.height, 130)
        XCTAssertEqual(f[2].rect.minY, 152)
        XCTAssertEqual(lm.anchorRect(for: block)?.height, 130)
        XCTAssertEqual(ts.string, text)
        XCTAssertEqual(NSAttributedString(attributedString: ts), attrs)
        lm.setTableBlocks([])
        XCTAssertEqual(fragments(lm, tc).count, 5)
    }

    func testHeightChangeRelaysOut() {
        let text = "| a |\n| - |\n| 1 |\nbelow"
        let (ts, lm, tc) = setup(text); defer { _ = ts }
        let r = tableRange(text, "| a", "| 1")
        lm.setTableBlocks([TableBlock(range: r, height: 80)])
        let f = fragments(lm, tc)
        XCTAssertEqual(f.count, 2, "\(f)")
        guard f.count == 2 else { return }
        XCTAssertEqual(f[1].rect.minY, 80)
        lm.setTableBlocks([TableBlock(range: r, height: 120)])
        XCTAssertEqual(fragments(lm, tc)[1].rect.minY, 120)
    }

    func testTableAtEOFWithoutNewline() {
        let text = "above\n| a |\n| - |\n| 1 |"
        let (ts, lm, tc) = setup(text); defer { _ = ts }
        let r = NSRange(location: 6, length: (text as NSString).length - 6)
        lm.setTableBlocks([TableBlock(range: r, height: 90)])
        let f = fragments(lm, tc)
        XCTAssertEqual(f.count, 2)
        XCTAssertEqual(f[1].rect.height, 90)
    }

    func testCRLFTable() {
        let text = "| a |\r\n| - |\r\n| 1 |\r\nbelow"
        let (ts, lm, tc) = setup(text); defer { _ = ts }
        lm.setTableBlocks([TableBlock(range: tableRange(text, "| a", "| 1"), height: 70)])
        let f = fragments(lm, tc)
        XCTAssertEqual(f.count, 2)
        XCTAssertEqual(f[0].rect.height, 70)
        XCTAssertEqual(f[1].rect.minY, 70)
    }

    func testFoldHidingATableWins() {
        let text = "# A\n| a |\n| - |\n| 1 |\n# B\nx\n"
        let (ts, lm, tc) = setup(text); defer { _ = ts }
        let block = TableBlock(range: tableRange(text, "| a", "| 1"), height: 200)
        lm.setTableBlocks([block])
        lm.setHiddenRanges([MarkdownFolds.regions(in: text)[0].hidden])
        let f = fragments(lm, tc)
        XCTAssertEqual(f.count, 3)   // # A, # B, x
        XCTAssertTrue(f.allSatisfy { $0.rect.height == 22 })
        XCTAssertNil(lm.anchorRect(for: block))
    }

    func testBlocksFollowEditsAboveAndAreReplacedFromTheCallback() {
        let text = "above\n| a |\n| - |\n| 1 |\nbelow\n"
        let (ts, lm, tc) = setup(text)
        var seen: [NSRange] = []
        lm.onTableEdit = { edit, _ in
            seen.append(edit)
            let ns = ts.string as NSString
            let a = ns.range(of: "| a").location
            guard a != NSNotFound else { return [] }
            let z = NSMaxRange(ns.lineRange(for: ns.range(of: "| 1")))
            return [TableBlock(range: NSRange(location: a, length: z - a), height: 60)]
        }
        lm.setTableBlocks([TableBlock(range: tableRange(text, "| a", "| 1"), height: 60)])
        XCTAssertEqual(fragments(lm, tc).count, 3)
        ts.replaceCharacters(in: NSRange(location: 0, length: 0), with: "more\n")
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual((ts.string as NSString).substring(with: lm.tableBlocks[0].range), "| a |\n| - |\n| 1 |\n")
        let f = fragments(lm, tc)
        XCTAssertEqual(f.count, 4)
        XCTAssertEqual(f[2].rect.height, 60)
        // The callback can drop a table (its header was deleted): its source shows again.
        ts.replaceCharacters(in: (ts.string as NSString).range(of: "| a |\n"), with: "")
        XCTAssertTrue(lm.tableBlocks.isEmpty)
        XCTAssertEqual(fragments(lm, tc).count, 5)
    }
}
#endif
