#if canImport(AppKit)
import AppKit

/// TextKit 1 display-only folding. No attributes, attachments, or source replacements.
/// Null glyphs include internal newlines, leaving the final newline of each run alive;
/// the hidden paragraphs consequently occupy no line fragments of their own.
///
/// Rendered tables use the same trick: every character of a `TableBlock` but the last is a null
/// glyph, and the line fragment of that last one (the anchor) is made as tall as the drawing.
public final class FoldLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    public private(set) var hiddenRanges: [NSRange] = []
    /// Tables drawn in place of their source, sorted and disjoint. Never treated as folds.
    public private(set) var tableBlocks: [TableBlock] = []

    public override init() { super.init(); delegate = self }
    public required init?(coder: NSCoder) { super.init(coder: coder); delegate = self }

    public func setHiddenRanges(_ ranges: [NSRange]) {
        let n = textStorage?.length ?? 0
        let valid = FoldSelection.merge(ranges.compactMap {
            let start = max(0, $0.location), end = min(n, NSMaxRange($0))
            return end > start ? NSRange(location: start, length: end - start) : nil
        })
        guard valid != hiddenRanges else { return }
        let old = hiddenRanges; hiddenRanges = valid
        // Invalidating only the affected spans matters in long notes. The glyph delegate
        // gets called lazily as TextKit lays out the visible portion of the page.
        for r in FoldSelection.merge(old + valid) {
            let end = min(n, NSMaxRange(r))
            if end > r.location {
                invalidateGlyphs(forCharacterRange: NSRange(location: r.location, length: end - r.location), changeInLength: 0, actualCharacterRange: nil)
            }
        }
    }

    /// Replace the rendered tables. Spans whose hiding changed are re-glyphed; spans whose
    /// height alone changed are only laid out again.
    public func setTableBlocks(_ blocks: [TableBlock]) {
        let valid = Self.clean(blocks, length: textStorage?.length ?? 0)
        guard valid != tableBlocks else { return }
        let old = tableBlocks; tableBlocks = valid
        invalidate(changedBlocks(old, valid))
    }

    /// Called while the storage processes a character edit (the string is already new):
    /// return the hidden ranges for the new text, or nil when nothing is folded.
    public var onEdit: ((_ edited: NSRange, _ delta: Int) -> [NSRange]?)?
    /// The same, for rendered tables: return the blocks for the new text, or nil to drop them all.
    public var onTableEdit: ((_ edited: NSRange, _ delta: Int) -> [TableBlock]?)?

    public override func processEditing(for textStorage: NSTextStorage, edited mask: NSTextStorageEditActions, range newCharRange: NSRange, changeInLength delta: Int, invalidatedRange invalidatedCharRange: NSRange) {
        var stale: [NSRange] = []
        if mask.contains(.editedCharacters), let next = onEdit?(newCharRange, delta) {
            // Shift the old runs into new coordinates; whatever changed state must be re-glyphed.
            let oldEnd = newCharRange.location + max(0, newCharRange.length - delta)
            let shifted = hiddenRanges.map { r -> NSRange in
                if NSMaxRange(r) <= newCharRange.location { return r }
                if r.location >= oldEnd { return NSRange(location: r.location + delta, length: r.length) }
                let s = min(r.location, newCharRange.location), e = max(NSMaxRange(r) + delta, NSMaxRange(newCharRange))
                return NSRange(location: s, length: max(0, e - s))
            }
            let n = textStorage.length
            hiddenRanges = FoldSelection.merge(next.compactMap {
                let start = max(0, $0.location), end = min(n, NSMaxRange($0))
                return end > start ? NSRange(location: start, length: end - start) : nil
            })
            if shifted != hiddenRanges { stale = FoldSelection.merge(shifted + hiddenRanges) }
        }
        if mask.contains(.editedCharacters), !tableBlocks.isEmpty || onTableEdit != nil {
            let oldEnd = newCharRange.location + max(0, newCharRange.length - delta)
            let shifted = tableBlocks.map { b -> TableBlock in
                var b = b, r = b.range
                if NSMaxRange(r) <= newCharRange.location { return b }
                if r.location >= oldEnd { r.location += delta; b.range = r; return b }
                let s = min(r.location, newCharRange.location), e = max(NSMaxRange(r) + delta, NSMaxRange(newCharRange))
                b.range = NSRange(location: s, length: max(0, e - s)); return b
            }
            let next = Self.clean(onTableEdit?(newCharRange, delta) ?? [], length: textStorage.length)
            tableBlocks = next
            stale = FoldSelection.merge(stale + changedBlocks(shifted, next))
        }
        super.processEditing(for: textStorage, edited: mask, range: newCharRange, changeInLength: delta, invalidatedRange: invalidatedCharRange)
        let n = textStorage.length
        for r in stale {
            let end = min(n, NSMaxRange(r))
            if end > r.location { invalidateGlyphs(forCharacterRange: NSRange(location: r.location, length: end - r.location), changeInLength: 0, actualCharacterRange: nil) }
        }
    }

    private func invalidate(_ ranges: [NSRange]) {
        let n = textStorage?.length ?? 0
        for r in FoldSelection.merge(ranges) {
            let end = min(n, NSMaxRange(r))
            if end > r.location { invalidateGlyphs(forCharacterRange: NSRange(location: r.location, length: end - r.location), changeInLength: 0, actualCharacterRange: nil) }
        }
    }

    /// The spans that differ between two block lists (a moved, resized, added, or removed table).
    private func changedBlocks(_ a: [TableBlock], _ b: [TableBlock]) -> [NSRange] {
        let sa = Set(a), sb = Set(b)
        return a.filter { !sb.contains($0) }.map(\.range) + b.filter { !sa.contains($0) }.map(\.range)
    }

    private static func clean(_ blocks: [TableBlock], length n: Int) -> [TableBlock] {
        var out: [TableBlock] = []
        for b in blocks.sorted(by: { $0.range.location < $1.range.location }) {
            let start = max(0, b.range.location), end = min(n, NSMaxRange(b.range))
            guard end > start, start >= (out.last.map { NSMaxRange($0.range) } ?? 0) else { continue }
            out.append(TableBlock(range: NSRange(location: start, length: end - start), height: b.height))
        }
        return out
    }

    /// The block whose span holds this character.
    private func block(at i: Int) -> TableBlock? {
        var lo = 0, hi = tableBlocks.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2, r = tableBlocks[m].range
            if i < r.location { hi = m - 1 } else if i >= NSMaxRange(r) { lo = m + 1 } else { return tableBlocks[m] }
        }
        return nil
    }

    /// Hidden by a fold, or part of a rendered table other than its anchor (last) character.
    /// A CRLF table also hides the `\r` before its anchor `\n`.
    private func null(_ i: Int) -> Bool {
        if hidden(i) { return true }
        guard let b = block(at: i) else { return false }
        return i < b.anchor
    }

    /// A table inside a fold isn't drawn. A fold keeps its own last newline, which can be the
    /// table's anchor, so the test is whether the fold reaches the table's first character.
    private func folded(_ b: TableBlock) -> Bool { hidden(b.range.location) || hidden(b.anchor) }

    /// The anchor's line fragment rect, in container coordinates, or nil when a fold hides the
    /// table (or it isn't laid out yet).
    public func anchorRect(for b: TableBlock) -> NSRect? {
        guard !folded(b) else { return nil }
        let g = glyphIndexForCharacter(at: b.anchor)
        guard g < numberOfGlyphs else { return nil }
        return lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
    }

    /// Never draw the anchor glyph itself: at EOF (no trailing newline) it is a visible character.
    public override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard !tableBlocks.isEmpty else { return super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin) }
        var start = glyphsToShow.location
        let end = NSMaxRange(glyphsToShow)
        for b in tableBlocks {
            let g = glyphIndexForCharacter(at: b.anchor)
            guard g >= start, g < end else { continue }
            if g > start { super.drawGlyphs(forGlyphRange: NSRange(location: start, length: g - start), at: origin) }
            start = g + 1
        }
        if end > start { super.drawGlyphs(forGlyphRange: NSRange(location: start, length: end - start), at: origin) }
    }

    private func hidden(_ i: Int) -> Bool {
        var lo = 0, hi = hiddenRanges.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2, r = hiddenRanges[m]
            if i < r.location { hi = m - 1 } else if i >= NSMaxRange(r) { lo = m + 1 } else { return true }
        }
        return false
    }

    public func layoutManager(_ lm: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard !hiddenRanges.isEmpty || !tableBlocks.isEmpty else { return 0 }
        var props: [NSLayoutManager.GlyphProperty]?
        for i in 0..<range.length where null(characterIndexes[i]) {
            if props == nil { props = Array(UnsafeBufferPointer(start: properties, count: range.length)) }
            props![i].insert(.null)
        }
        guard let p = props else { return 0 }
        p.withUnsafeBufferPointer { lm.setGlyphs(glyphs, properties: $0.baseAddress!, characterIndexes: characterIndexes, font: font, forGlyphRange: range) }
        return range.length
    }

    public func layoutManager(_ lm: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        null(index) ? .zeroAdvancement : action
    }

    /// A rendered table's anchor line is as tall as the table drawn over it.
    public func layoutManager(_ lm: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>, in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard !tableBlocks.isEmpty, glyphRange.length > 0 else { return false }
        let last = characterIndexForGlyph(at: NSMaxRange(glyphRange) - 1)
        guard let b = block(at: last), b.anchor == last, !folded(b) else { return false }
        lineFragmentRect.pointee.size.height = b.height
        lineFragmentUsedRect.pointee.size.height = b.height
        baselineOffset.pointee = b.height
        return true
    }
}

/// One table drawn in place of its source: `range` is every character of its lines, its final
/// newline included; `height` is the space the drawing needs.
public struct TableBlock: Hashable, Sendable {
    public var range: NSRange
    public var height: CGFloat
    public init(range: NSRange, height: CGFloat) { self.range = range; self.height = height }
    /// The last character: the one glyph that stays, so the table keeps exactly one line fragment.
    public var anchor: Int { NSMaxRange(range) - 1 }
}
#endif
