# Typeset: notes for coding agents

This file is the single source of instructions for AI coding agents working in this repository. `AGENTS.md` points
here; edit this file, not that one. Keep it current: when a change makes something below wrong (a command, a path,
a rule), fix this file in the same commit.

## What it is

A macOS app (SwiftUI + AppKit, Swift Package, no Xcode project) that lays out a tabloid student newspaper in
The Polytechnic's house style. `README.md` is the full user and design documentation. Read the section for whatever
you're changing before you change it, and update it in the same commit when behaviour changes.

## Build, run, test

```bash
./build.sh                      # release build → build/Typeset.app, signed ad hoc, opened
./build.sh --no-open            # build only
./build.sh --no-open --public   # without Resources/Private: the app as a fresh clone gets it
tools/make_dmg.sh [out.dmg]     # package build/Typeset.app as a disk image, where it is named Typeset Delta.app
GALLEY_DATA_DIR=<scratch dir> build/Typeset.app/Contents/MacOS/Typeset --selftest
```

- Always point `GALLEY_DATA_DIR` at a scratch folder for test runs and headless runs. Without it the app reads and
  writes the real `~/Library/Application Support/Typeset`.
- `--selftest --web` runs only the checks of reading and finding stories (a few seconds).
- `--selftest` needs a seed issue (`Resources/Private/seed-issue.json` and `SeedMedia/`), which isn't in the
  repository. Without one it exits 2 with a message. On the maintainer's seed, 7 checks under "make" / "make
  fixes" / the front-page Header fail on `main` already, and the "Make Component on each page" check varies from
  run to run. Compare against a run of the code before your change, not against zero failures.
- Headless modes (`--render`, `--make-components`, `--fetch`, `--snapshot`) are documented in `README.md` › Headless.
  `--fetch <poly.rpi.edu link or headline> [--json] [--photos <folder>]` prints what Add from Link reads for one
  story (`PolyWebHeadless.swift`): with `--json` every field and the whole body, with `--photos` the pictures are
  downloaded the way the app downloads them and each is reported. It needs the paper's website setting
  (`Resources/Private/paper.json`) and the network.
- CI (`.github/workflows/build.yml`) builds the public app on every push to `main` and on pull requests, checks that
  it launches headless, and uploads a DMG. It can't run the self-tests (no seed).

## Layout

- `Sources/Typeset/`: the app. Some starting points:
  - `HouseStyle.swift`: every measurement, colour and face of the paper. The look changes here.
  - `Setup.swift`: onboarding. Font check (`FontCheck`), the paper's settings (`Paper`, `PaperSettings`), the
    *Typeset Settings* window.
  - `Composer*.swift`: setting type and drawing pages. `Generator.swift` makes a paper from ranked stories.
  - `Store*.swift`: the issue being edited (`IssueStore`). `Components.swift` / `BuiltInComponents.swift`: the
    component system and the shipped Header and Folio.
  - `IDMLExport.swift`: InDesign export. `PolyWeb.swift`: reading stories from poly.rpi.edu, offered when setup's
    website is that site or no website has been set yet (`SelfTest+web.swift` checks it offline against a
    made-up article and page).
  - `AdSizes.swift`: the sizes ads are sold in (parts of the page) and reading an ad file's own size.
  - Locked pages (`PageLayout.locked`): `LayoutGenerator.run(keeping:)` keeps them, every block of their stories
    (`IssueLayout.pinnedStories`) and placed ads, and plans the rest around them; `IssueStore.edit` refuses any
    change that reaches a locked page. `SelfTest+lock.swift` checks both.
  - The three steps (`Stage`, Layout.swift): Setup (`.priority`, PriorityScreen.swift: the issue manager down the
    side, Sync & Priority beside it), Edit (`.stories`), Compose (`.pages`). The raw values are what issue files
    hold; `Stage.allCases` is the order shown. `StepSlide.swift` moves between them with
    pictures, starting at the click together with the switcher's tile: to and from Compose one slides off as the
    next slides on; Setup and Edit, whose sidebar is the same, fade over with the masthead left still. The step
    gone to is a grey picture of how it last looked until it is drawn, then in colour. Change the step with
    `IssueStore.turn(to:)`, never `issue.stage =`: the window must be photographed before the issue changes. The
    step is no part of the work: changing it saves nothing and leaves the issue unedited (`currentDigest`).
  - Undo: every change to the issue is a step (`recordHistory`, Store.swift, taken when the working copy is
    saved); changes that register their own step set `historyBase` so they aren't counted twice. Each text field
    has its own typing history (`Coordinator.typing`).
  - `Splash.swift`: the opening on every launch after the first, in the app's own window (the logo, the date,
    then the app); `TYPESET_NO_SPLASH=1` skips it for a test run.
  - `IssueManager.swift`: the `.typeset` files in Downloads and Documents, versions of one issue (same volume and
    edition) together, the latest first; choosing one opens it. An issue with a file is autosaved to that file
    (`autosaveFile`, IssueStore+Files.swift). `TYPESET_ISSUE_DIRS` points a test run at other folders.
  - Cloud Sync (`CloudSync.swift`, `CloudPages.swift`, `CloudViews.swift`): on only when the paper's settings name
    a server (`syncServer` in `paper.json`; the public build has none) and someone has signed in with a CMS
    account in Typeset Settings. Every `.typeset` file the app knows of (Downloads, Documents, and everywhere it
    has saved or opened one, `KnownFiles`) goes both ways with the server. A file's identity is kept in
    `cloud-files.json` beside the working copy, not in the file, so a copy is a version of its own; a file
    belongs to whoever sent it first. What's sent is the file's parts by checksum, in pieces, with big pictures
    cut down (`CloudEngine.rendition`). The open issue's pages go up as PDFs and pictures a while after the
    editing stops. A version on the server whose pages are out of date (nobody had it open) is drawn by a Mac
    with Typeset open and time to spare (`CloudSpare.swift`): the Mac it came from first, in a process of its
    own (`Typeset --draw-pages <file> --out <folder>`) held at background priority while someone's at the Mac,
    never on battery; `TYPESET_SPARE=always` skips the idle check and `--cloud --spare` runs a round with no
    window. The box at the right end of every bottom bar (`BottomBar`, `SyncBadge`) shows the state: green,
    blue, or red with the reason. The server is the separate `typeset-cloud` repository. For a test run:
    `TYPESET_SYNC_SERVER`, `TYPESET_CLOUD_DIR` (where versions come down), `TYPESET_PAGES_DELAY`, and
    `Typeset --cloud --email <e> --password <p> [--pages <file>] [--save-session]` runs one pass with no window
    (`CloudHeadless.swift`).
  - A subhead is a body paragraph that is bold from end to end (`Markup.isSubhead`): the editor, the composer and
    the InDesign export set it flush left.
  - Sync (`Store+Sync.swift`): the table of stories by parts, what's ticked (`syncParts`), the live check and the
    sync. A story is looked up in Newsroom first (`Newsroom.swift`: its own fields, with Cloud Sync's sign-in), by the
    one it came from, its link, then its headline; the website is read only for one Newsroom doesn't have. Which
    article is which story is kept on the server (`/secure/place`), so the browser's Typeset follows the same ones.
    `WebIndex.swift`: Newsroom's stories and the last year of the website's as one list, and its fuzzy search.
  - The look (`Brand.swift`, `Theme.ink` / `onInk` / `ground` / `raised`): white on black, always dark. Backgrounds
    are black; `raised` is for the bar along the bottom, which runs the whole width of the window. Colour in
    the chrome only where it means something (red a problem, orange pending or differing, green done).
  - `SidebarSplit` (ContentView.swift): the window's sidebar. It is the app's own, not `NavigationSplitView`,
    whose one remembered width for every step is how the sidebar used to get lost. Don't put it back.
  - `SelfTest*.swift`: the `--selftest` checks.
- `Resources/`: what ships. `Components/` (Header and Folio, written by `--make-components` with no nameplate or
  website, which `BuiltInComponents.withPaper` fills in from setup), `IDML/` (InDesign package parts), the icon.
- `Resources/Private/` (gitignored): a paper's own fonts, `paper.json`, nameplate, and seed issue. `build.sh`
  bundles it as the app's defaults.
- `tools/`: resource generators (`make_resources.py`, `make_idml_templates.py` need The Polytechnic's source files
  and aren't runnable from a clone, except `make_resources.py icon`), `make_components.sh`, `make_dmg.sh`.
- `repro/`: image-diff and comparison scripts. `repro/notes/` (gitignored) holds local bug notes that comments
  sometimes cite.

## Rules

- **Never commit fonts or a paper's real content.** Minion Pro, Myriad Pro and Utopia Std are Adobe's and can't be
  redistributed. Raleway is OFL, but the modified Bold instance can't carry its Reserved Font Name. Real stories,
  photos, staff names and nameplates belong in `Resources/Private/`. Test fixtures and placeholders use made-up
  names. Before committing, check that `git status` shows nothing under `Resources/Private`, `repro/notes`, or any
  `.otf`/`.ttf`.
- The app has to work with none of `Resources/Private`: no fonts (system fallbacks), no seed (an empty issue), no
  nameplate, no staff. Check `./build.sh --public` after touching resources, setup or startup.
- New faces the house style uses go in `FontCheck.faces` (and `README.md`'s font table), so setup reports them.
- If you change `HouseStyle.Front` or `HouseStyle.Folio`, run `tools/make_components.sh` (after `./build.sh
  --no-open`) and commit the regenerated `Resources/Components`.
- The app is called Typeset, everywhere, and nothing else. The one exception is the name the Dock and the app
  switcher show, Typeset Delta (`CFBundleDisplayName` and the bundle's name inside the disk image).
- No explanatory captions, hints or footnotes in the interface: titles and labels only. A tooltip names the
  control; it doesn't teach.
- Commit messages are one plain sentence saying what changed, as the user sees it (see `git log`).
- License: GPL-3.0-only (`LICENSE`). Don't add dependencies under incompatible licenses.
