# Typeset

A Mac app that lays out *The Polytechnic*. Paste stories in, rank them, and get a paper; then edit the pages
directly. The house style lives in code, so the look of the paper changes by editing `HouseStyle.swift`.

It was called Galley until October 8, 2026. On its first run Typeset copies the old
`~/Library/Application Support/Galley` folder to `~/Library/Application Support/Typeset` and leaves the old one in
place (pictures imported then are referenced by their path there). The bundle identifier is unchanged, so
preferences carry over. The test switches keep their old names: `GALLEY_DATA_DIR`, `GALLEY_DEBUG`, `GALLEY_LINES`.

## Build

```bash
./build.sh            # swift build, assemble build/Typeset.app, sign ad hoc, open
./build.sh --no-open
```

Resources (fonts, the nameplate, the seed issue, the icon) are generated once by `tools/make_resources.py`
and committed under `Resources/`. `tools/make_resources.py icon` remakes just the icon: "Ts", for typeset, in the
manner of Adobe's app tiles (a black rounded square at their proportions, a capital and a lowercase letter at their
cap height and baseline, set in SF Pro at weight 900), the letters a left-to-right rainbow.

## The three steps

1. **Content** – stories by desk, with a rich-text editor; paste a whole story and the headline and byline are
   picked out. A labelled submission (`Author:`, `Title:`, `Kicker:`, `Article:` …) is read field by field;
   a poly.rpi.edu link (*Add Article from Link*, ⌘L) brings the story, byline and photos in from the website,
   and *Update Stories from Website* (⇧⌘U) refreshes them. The headline field takes ⌘I for a title inside it
   (set in the italic headline face); the kicker is the small label over the headline. *Insert* adds ads,
   images and graphics that run on their own (image or PDF files; drop them on the sidebar too). Once a paper
   exists, each row shows where it runs.
2. **Priority** – drag stories into order. The top two lead the front page, the next three are teased above the
   nameplate, the rest fill the inside pages in order.
3. **Pages** – the generated paper on a canvas. Everything is editable in place.

## Pages

- Click a story block, picture, pull quote or ad to select it; drag to move, pull anywhere along an edge or corner
  to resize (the edge under the pointer lights up). Frames snap to columns, margins and neighbours with alignment
  guides, and to the lines inside a story: the byline's top and bottom rules and where the body starts. Those
  pull from further away, so a picture dragged near a story drops in under its headline instead of into it. A
  picture snapped to a rule lands with its outline's stroke on the rule's stroke, one line, not a frame edge
  0.375 pt off it.
  ⇧ holds a drag to one axis, ⌘ turns snapping off. Pictures keep their proportions from any edge; ⌥ crops
  instead. A pull quote's height follows its text, so only its sides move.
- Drag anything onto another page; drag it off the canvas into the inspector to put the story on hold or take
  the picture off the page. That only counts once the pointer is well past the canvas and over no page.
- Drag out of the inspector onto a page: a story (its block starts where you let go and runs down to whatever is
  below), one of its photos or its pull quote (the chips under each story), or an ad or graphic. A dashed outline
  shows where it will land before you drop. A photo or quote already on a page moves rather than running twice;
  one dropped into its own story's block lets the block run down to take the displaced lines. Right-click a block
  for *Add Photo* and *Add Pull Quote*, which use the house spots (photo top right under the headline, quote a
  column in the middle).
- Image and PDF files dropped onto a page come in as pictures (PDFs as ads) and run where they land.
- A headline wraps around a picture only when the picture is really in its way: display type keeps 4 pt clear
  of a picture's edge and tests its glyph box, where body text keeps the full wrap margins (8 pt above, 10 pt
  below) and a photo a line below a headline used to force it into one column. `--headline-probe` in the harness
  reports where the wrap starts.
- Whatever you move sits on top; the story underneath wraps around it. Reading order follows position, so
  "See X, Page N" and "Continued from Page M" keep themselves right.
- *Issue › Export PDF…* (⇧⌘E) prints the paper; *Export for InDesign…* (⌥⌘E) writes an IDML package (see below).
- Double-click a block to fit it to its text. Right-click for columns, headline size, Fill Down, Fill Space,
  Move to Page, Continue on Page, Dismiss to Sidebar. Delete removes; arrow keys nudge (⇧ for 10 pt); ⌘Z undoes.
- Bylines wrap inside their column, so a shared byline is never cut off; its title sits under the last line of
  names. A selected block shows a grip on the byline's right edge: drag it across the columns (or right-click,
  *Byline Width*) to run a long byline wider. Stories that sit against each other get a hairline between them,
  across the gap or down the gutter; a block closer than the 20 pt house gap to another story says so in red.
- Pictures sit on the story's line grid: the line above ends 8 pt over the picture, and the picture's height is
  trimmed by less than a line (the crop absorbs it) so the text under its caption starts exactly 10 pt below,
  on a line. Generated layouts, the *Width* menu, an edge pull and a drag all land there; the page margins and
  the house gap to a neighbouring story pull from further away than other edges.
- A photo is cropped to fill its frame. Select it and ⌘-drag inside it to slide the picture in the frame (the
  crop goes to the PDF and to InDesign as placed); right-click, *Center the Crop* puts it back.
- Stories set side by side start their bylines on one line. The copyfit spreads its tightening or loosening over
  the whole story first and only then touches runs of words at paragraph ends, and never pushes a run past the
  comfortable range on its own.
- Front-page stories only jump inside when they really don't fit: a story that nearly fits is set tight, its
  picture shrunk, or ended on the front, rather than leaving a headline with nothing under it inside.
- *Fill Space* (⇧⌘L) is Fill Down plus the composing editor's tricks, in the generator's order: the story's lead
  photo sized to the gap, its pull quote, a bigger headline (to 48 pt), a taller photo. What the text still can't
  fill stays flagged; that is where an ad, a brief or another story goes. *Fill Holes* on a page does the same for
  each block it stretches.
- The inspector says what each block is doing ("whole story · 2 empty lines", "39 lines continue on page 2",
  "nothing left to run here: the story ended on page 1") and, for the story, how it's set, blank lines, room,
  and blocks it never reaches. Those last are drawn in red on the page too.
- Problems are drawn in red on the page: overset text, blank lines a story can't fill even set loose, and holes
  nothing covers (with their size in square inches). *Fill Holes* runs the story above each hole down into it.
- Layout menu (the dice): shuffle the paper, add a page, clear every page to build by hand. Thumbnails have a
  context menu for the same per page.

## Copyfitting

Every story is set to fill its blocks exactly, the way a composing editor tightens or loosens copy
(`Fit` in `Composer.swift`). The levers, and how far they go at the limit:

| lever | tightest | loosest | source |
|---|---|---|---|
| word spacing | 75% of a space | 133% | Bringhurst's M/5 … M/3; InDesign's 133% maximum |
| tracking | −15/1000 em | +12/1000 em | InDesign: ±10 is "barely noticeable" |
| leading | 14.0 pt | 14.9 pt | kept small; it shows across columns |
| glyph scaling | 97% | 103% | Adobe's 97–103% guidance, used only past half way |

Those are the comfortable limits, the band on the gauge; together they move a story's footprint about −10% to
+13%. Past them is an emergency range, the same levers pushed about twice as far (leading 13.6–15.4, tracking
−25…+20, word spacing 65–145%, glyph scaling 95–105%), used only when the comfortable range can't make a story
fit or fill. The gauge turns orange there, the inspector says "Very tight" or "Very loose", and the status bar
counts stories set hard.

While you pull a block's top or bottom edge, a green band shows where the edge can land for a comfortable fit
and a green line marks the house-style height: the box height at which the story, with nothing changed, ends
flush at the bottom of its last column. The edge snaps to that line. The text reflows live at whatever the
current height asks for, so the line can sit above or below where the text ends right now.

**The fit's priorities, in order.**

1. Every column ends on the same line. The story must come to exactly the lines its blocks hold, so the last
   line of the last column lands flush with the others. A story that runs on gives its last slot to the jump
   line; one that ends in the block keeps it.
2. As many words in the box as possible. The story ends in the earliest block that can hold it within the
   limits, and only runs on when none can.
3. The least noticeable change. Runs of words at the ends of paragraphs (the last one, two or three lines, or
   the whole paragraph) set tighter or looser, each pushed only as far as it takes to move a line; a uniform
   setting for the whole story, leading included, only when those can't reach the count. Cost is strength
   squared times the words touched, so a big run moved a little always beats a small run moved a lot; the end
   of the story goes first. The real layout is measured and corrected where the paragraph model is a line off.
   The inspector reports "House style · 2 places tightened to lose 2 lines".

When flush is out of reach the story is set at house style. A box too tall for the story even set as loose as
allowed shows its blank lines in red. A story that doesn't finish in print even set as tight as allowed ends
its last block with "Read the rest at poly.rpi.edu." in the jump line's slot; that is a note in orange, not an
error. To keep it in print instead, right-click the block, or use the selection panel, for *Continue on Page*,
which adds another block of the story on that page. Blocks the story never reaches don't count toward its size
or its room. The same fit runs while you drag a block's edge, so what you see mid-drag is what you get. The inspector shows each story's setting, the space it takes up, and how much it could
still give up ("room for 5.1 in²"): that is how much you can drop onto the page before anything oversets.

## InDesign (IDML)

`.indd` is Adobe's closed binary format; nothing outside InDesign writes it. IDML is Adobe's documented XML
interchange format, which InDesign opens directly and saves as `.indd`, and it is what the September issue was
read from in the first place. Typeset writes it (`IDMLExport.swift`): *Issue › Export for InDesign…* (⌥⌘E) saves
one `.idml` with the pictures inside and shows it in the Finder; InDesign opens it with File › Open. The harness
does the same:

```bash
Typeset --render --issue issue.json --as-is --idml paper.idml      # the paper as laid out in the app
Typeset --render --seed 3 --idml paper.idml [--link-images]        # a generated layout
```

What goes across, so the paper opens in InDesign as the same paper:

- Each page is a spread of the paper's size, with margin and column guides on Typeset's grid. The skeleton of
  the package (document preferences, swatches, the font list, the empty parent page, object and table styles)
  is taken from the Poly's own InDesign file (`Resources/IDML`, made by `tools/make_idml_templates.py`), so the
  parts InDesign is particular about are its own.
- Every story block is a text frame with the block's columns, threaded through the story's blocks in reading
  order, so the story is one InDesign story. "Continued from Page N." is set in italics at the point where
  Typeset's break fell. The jump line ("See ROBOTICS, Page 5." or the website line) is a frame of its own in the
  last column's last slot that the body jumps over. A story that doesn't finish in print shows as overset in
  InDesign, which is the truth of it.
- Each body frame carries its own baseline grid, starting at Typeset's first baseline and stepping at the story's
  leading, and the Body style aligns to it, so lines land where Typeset put them even after a text wrap.
- Every line breaks where Typeset broke it. Typeset's composer fills a line at its word spacing and only ever
  stretches to justify; InDesign by default squeezes spaces to 80% and takes another word, which is why the
  first export broke differently and ran 27 lines short. So the Body style's word spacing is minimum = desired
  = maximum, automatic hyphenation is off, and a discretionary hyphen sits exactly where Typeset hyphenated each
  word (InDesign honours those with hyphenation off). The rest matches TextKit's own measure: the hyphen is
  untracked and may overhang a quarter point, as TextKit lets it; spaces in scaled or locally set runs are written
  at 100% with their exact width as tracking; tracking is divided by the glyph scale; and places Typeset never
  breaks (a hyphen before a digit, "7-3"; a space before a word-initial apostrophe, "Li ’30") are No Break.
  If you edit copy in InDesign, turn hyphenation back on in the Body style for the new text.
- Wraps are written the way InDesign reads them. InDesign tests a line as the strip one leading tall ending at
  its baseline; Typeset as the same strip starting at its first-baseline offset, 3 pt lower. Every wrap therefore
  sits 3 pt higher in the export (photos 11 above and 7 below, for Typeset's 8 and 10). Where a picture leaves
  less than half a column beside it, Typeset drops the line below rather than set a sliver, so the wrap covers
  the sliver; text wraps on the larger side only.
- Where a story continues in a later block, its paragraph is split there: the part before is justified to its
  last line, and the rest starts in the next frame (Keep Options › Start in Next Frame) with "Continued from
  Page N." and the indent Typeset gives it.
- The copyfit travels as InDesign settings. A story's uniform level becomes tracking, horizontal scale and
  leading on its runs and word-spacing (minimum/desired/maximum) overrides on its paragraphs; a whole paragraph
  set on its own is done the same way; the end of a paragraph set on its own carries its tracking and scale on
  that run, with each space also carrying the word-space change as tracking, which is the engine's own model.
  Settings InDesign shows in its panels, nothing baked in.
- Point sizes are character attributes on each run (InDesign ignores them on a paragraph range).
- Headline, byline (between its two rules), caption, pull quote (its box stroked inside, 10 pt inset), folio,
  teasers, dateline and the nameplate (a placed PDF) are frames in Typeset's house styles: Body, Headline,
  Byline, Byline Title, Caption, Jump Line, Folio, Teaser, Teaser Page, Dateline, Pull Quote. Colours are the
  Poly's CMYK swatches. Every frame's first baseline is pinned where Typeset's falls.
- Pictures travel inside the package, embedded the way InDesign embeds a link (the file's bytes, base64, in the
  image element; the Links panel shows them as embedded, and *Unembed* writes them back out). `--link-images`
  writes linked files into a `Links` folder beside the package instead. Either way they are cropped to fill
  their frame (photos, with the 0.75 pt outline inside) or fitted whole (ads), with the same text wrap body
  copy keeps in Typeset (8 pt above, 10 below, a gutter either side, caption included). The byline keeps 4 pt clear below it.
  Headlines only mind wraps when a picture really is in their band, as Typeset's display type does.
- Not carried: a block lying on top of another block's text (Typeset wraps the one underneath; InDesign has no
  wrap between text frames); the red problem markers.

`--as-is` keeps the layout saved in the issue instead of generating one. With `GALLEY_LINES=lines.tsv`, every
body line Typeset sets is logged (story, width, indent, hyphenated, used width, text), which is how the export's
line breaks are checked against Typeset's: a greedy fill of the exported story under InDesign's rules, measured
with HarfBuzz on the real fonts, ends every logged line where Typeset ended it.

## Headless

The same engine runs without a window, for testing:

```bash
Typeset --render [--issue issue.json] [--out paper.pdf] [--seed N | --as-is] [--guides] [--json layout.json] [--idml paper.idml [--link-images]]
GALLEY_DATA_DIR=/tmp/x Typeset --snapshot --stage content|priority|pages [--out shot.png] [--regenerate]
    [--page N] [--select-block K] [--move-block dx,dy] [--resize-block dx,dy --from-edge nw|n|ne|e|se|s|sw|w]
    [--select-inset K] [--resize-inset dx,dy --from-edge e [--crop]] [--carry-block-to page,y]
    [--columns N] [--fit-block] [--fill-block] [--fill-space] [--remove-block] [--park] [--drop-outside]
    [--add-story K --on-page P] [--add-photo K --photo-index N --on-page P --place-at x,y] [--add-quote K --on-page P]
    [--preview-story K --on-page P --place-at x,y] [--drop-story K --on-page P --place-at x,y] [--drag-image out.png]
    [--scan-fit] [--profile-drag] [--mid-drag]      (GALLEY_DEBUG=1 reports what every compose cost on stderr)
    [--add-extra file --extra-kind Ad --extra-columns N --extra-height pt --place-on P --place-at x,y]
    [--clear-pages] [--clear-page N] [--add-page] [--fill-holes N] [--shuffle N] [--undo N] [--report]
```

`--snapshot` renders the window offscreen to a PNG against its own copy of the issue in `GALLEY_DATA_DIR`,
so it never touches the real one in `~/Library/Application Support/Typeset`.

## Files

- `HouseStyle.swift` – page, columns, type sizes, colours, the front-page template.
- `Composer.swift` – TextKit composition: columns that wrap around pictures, copyfitting, the problem markers, PDF export.
- `Generator.swift` – the layout generator: front page from the template, inside pages packed in priority order.
- `Store.swift` – the issue, autosave, undo, snapping, every layout edit.
- `PagesScreen.swift` – the canvas, handles, inspector.
- `Dragging.swift` – inspector-to-page drags (AppKit drag source over each row, AppKit drop target over each page;
  SwiftUI's own drag and drop never fired here), the drop preview, and resizing by the edges. The page's drop
  view also tracks the pointer with an `NSTrackingArea` and sets the cursor: SwiftUI's hover only reported
  enter and exit reliably, so the resize cursor wouldn't appear until the pointer left and came back.
  `--drop-story` fakes a session against the drop target; `--probe x,y` says what the pointer would do there.
- `IDMLExport.swift` – the IDML package: spreads, threaded frames, stories with the copyfit as overrides, links.
- `Headless.swift` – `--render` and `--snapshot`.
