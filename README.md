# Etch

Etch is a native iPad note-taking app built with SwiftUI, PencilKit, PDFKit, and file-backed local storage. It targets iPadOS 17 and newer.

## Run the app

1. Open `Etch.xcodeproj` in Xcode 27.1 or newer.
2. Select the `Etch` scheme and an iPad simulator or device.
3. Run with Command-R.

The generated Xcode project is checked in. If `project.yml` changes, regenerate it with:

```sh
xcodegen generate
```

Run the unit tests with Command-U or:

```sh
xcodebuild -project Etch.xcodeproj -scheme Etch \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' test
```

## What works

- Notebook and folder creation, rename, move, search, recents, and confirmed deletion from the library
- Persistent page-based PencilKit drawings with debounced autosave and an immediate save during page or notebook transitions
- Pen, highlighter, vector eraser, lasso, favorite colors, three widths, undo, redo, pencil-only input, finger drawing, zoom, and pan
- Apple Pencil double-tap follows the system preference for switching tools or revealing ink controls
- Closed circles around existing ink become temporary action palettes for duplicating, copying, removing, or continuing on a new page; mistaken recognition can be kept as ordinary ink
- Blank, ruled, grid, and dotted paper
- An ink-first canvas that hides navigation and tools until the reveal glyph, Apple Pencil action, circle gesture, or keyboard command requests them
- Local, deterministic next-action suggestions based on page position, notebook type, recent actions, and action frequency; note contents never leave the device or enter the scorer
- Searchable Command Center with Command-K plus direct shortcuts for pages, tools, focus mode, import, export, quick notes, and the library
- One contextual suggestion in the library or editor; suggestions never run without a tap or keypress
- Persistent quick notes, and a page editor (circle the word "pages", or Edit Pages in the settings sheet) to reorder, add, delete, re-paper, put a picture behind, or insert a PDF's pages
- A first launch opens a "Start here" notebook that teaches each gesture on its own pages (drawn in code by `StartHereGuide`)
- A launch reopens the notebook open last, at the page, scroll and zoom it was left at (kept per iPad, not synced)
- PDF import as page-aligned notebook pages, as a new notebook or added to the end of an existing one; each page keeps its own shape and rotation
- Circling the word "image" places a chosen photo where the word was
- Image import as page backgrounds
- Current-page PNG export and native share sheets
- Adaptive split-view library for iPad orientation and multitasking widths

## Architecture

`AppStore` owns user-visible state and coordinates mutations. `PredictionEngine` ranks a fixed action set from local metadata and stores only action identifiers, counts, and timestamps. `NoteRepository` is an actor that writes versioned metadata with a last-known-good backup, then keeps each PencilKit drawing and imported asset in its notebook directory. Metadata and large drawing data are separate, so a missing page asset doesn't prevent the library from loading.

`PencilCanvasView` wraps `PKCanvasView`. Its paper or imported source sits in the same fixed page coordinate space as PencilKit ink. `ExportService` uses that coordinate space to draw paper, image, or original PDF page content before adding the saved ink. PDF source pages remain vector content when PDFKit draws them into the export context; PencilKit ink is composited as a transparent image.

## iCloud sync

Off by default; `SyncController` (Etch/Sync) is the switch, stored under the `etch.sync.icloud` defaults key. Each round mirrors the local library to the app's iCloud Drive container (`iCloud.com.cadenwarren.etch`, folder `EtchSync/v1`, one file per folder, notebook, page drawing and asset) and three-way merges against the base saved by the last round. Local files stay the source of truth: an edit beats a delete, ink changed on two iPads keeps both (the other side goes on a "conflicted copy" page), and deletions travel only as explicit records, never as a missing file.

Device builds sign without iCloud until the App ID has the container. To turn it on: in Xcode, Settings > Accounts, sign in to team ZRUFVD5GDT; on developer.apple.com, Certificates, Identifiers & Profiles > Identifiers > + > iCloud Containers, register `iCloud.com.cadenwarren.etch`; open the `com.cadenwarren.etch` identifier, check iCloud, Edit, select that container, Save. Then set `ETCH_ICLOUD_SIGNING: YES` in project.yml, run `xcodegen generate`, and build with `-allowProvisioningUpdates` so Xcode fetches the new profile. Simulator builds always carry the entitlement.

## Current limits

- Apple Pencil latency, hover, squeeze, and palm rejection need physical-device testing.
- Predictions cover actions, not handwriting or note meaning. OCR and generative suggestions are excluded to keep behavior private and predictable.
- PDF export preserves source page rendering but flattens PencilKit ink into each exported page instead of creating editable PDF ink annotations.
- Image backgrounds are page-aligned and can't yet be moved or resized.
- Notebook deletion removes its metadata from the app but keeps its asset directory on disk for recovery. A future recovery browser can expose those files.
- Circle recognition uses local stroke geometry and needs physical Apple Pencil tuning across writing styles. It only triggers for large closed marks that contain existing ink, and every circle action is also available through controls or Command-K.
- General shape recognition, scribble-to-erase, continuous scrolling, and text OCR are deferred.
