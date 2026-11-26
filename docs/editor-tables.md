# Tables in the editor

The editor draws a Markdown table as a grid, as the reader does. When the caret goes into a table,
that table shows its Markdown again so you can edit it, and it goes back to a grid when the caret
leaves. Drawing a table changes only what you see. The note's text stays the same, so saving, sync,
git, search, find and replace, undo, and copy all work on the Markdown.

- **Clicking a cell** puts the caret in that cell's text and shows the table's Markdown.
  <kbd>⌘</kbd>-click a link in a cell to follow it. <kbd>⌘</kbd>-hover over a `[[link]]` shows its
  preview card, as it does in the text.
- **Arrow keys** move into a table as they would through its Markdown. <kbd>↓</kbd> from the line
  above lands on the header row, <kbd>↑</kbd> from below lands on the last row, and the caret keeps
  its column. Find, the outline, and undo show a table's Markdown when they land in it.
- **Selecting across a table** shows its Markdown when you let go of the mouse, so the page doesn't
  move while you drag. Select All shows every table's Markdown.
- **Cells** show bold, italic, strikethrough, highlights, inline code, `[[links|aliases]]`,
  `[links](…)`, tags, and `<br>` line breaks, without the Markdown syntax. The header row is bold,
  and `:---`, `:-:`, and `---:` align columns left, center, and right.
- **Width** follows the reader. A column of dates, numbers, or short words stays on one line. Other
  columns wrap, and are never narrower than 8em or their longest word. A table that fits fills the
  line width. A wider one spills into the margins, up to 8rem on each side, and wraps after that.
- Tables follow GitHub's rules, the ones the reader uses. A table is a header row followed by a
  `---` row with the same number of cells. It ends at a blank line. `\|` and the `|` in
  `[[Note|alias]]` don't split cells.
- These tables stay as Markdown: tables in quotes, callouts, and list items; tables in code blocks
  and `%%` comments; and tables longer than 300 rows. A table inside a folded section stays folded.

**Settings ▸ Editor ▸ Show tables as a grid** is on by default. Turn it off to always see the
Markdown.

## How it works

The editor uses TextKit 1 and does the same thing as [folding](folding.md):
- `FoldLayoutManager` turns every character of a drawn table into a null glyph, except the table's
  last line break (its *anchor*).
- A layout delegate makes the anchor's line as tall as the drawing.
- The grid is an `NSTextTable` laid out off screen (`RenderedTable`, OnyxCore), with one paragraph
  per cell. It's drawn over that line and used to hit-test clicks. Each drawn character remembers
  which character of the Markdown it came from.

The rest of the code:
- `MarkdownTables` finds the tables.
- `TableSelection` decides which ones show their Markdown.
- `EditorTables` (Onyx) connects them to the text view, and keeps one drawing per table, cached by
  the table's text and the width.

Tests: `MarkdownTablesTests`, `TableSelectionTests`, `TableRendererTests`, and
`TableBlockLayoutTests`.
