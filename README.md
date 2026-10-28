# Onda

Onda is a native iPad note-taking app built with SwiftUI, PencilKit, PDFKit, and file-backed local storage. It targets iPadOS 17 and newer.

## Run the app

1. Open `Onda.xcodeproj` in Xcode 27.1 or newer.
2. Select the `Onda` scheme and an iPad simulator or device.
3. Run with Command-R.

The generated Xcode project is checked in. If `project.yml` changes, regenerate it with:

```sh
xcodegen generate
```

Run the unit tests with Command-U or:

```sh
xcodebuild -project Onda.xcodeproj -scheme Onda \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' test
```

## What works

- Notebook and folder creation, rename, move, search, recents, and confirmed deletion from the library
- Persistent page-based PencilKit drawings with debounced autosave and an immediate save during page or notebook transitions
- Pen, highlighter, vector eraser, lasso, favorite colors, three widths, undo, redo, pencil-only input, finger drawing, zoom, and pan
- Blank, ruled, grid, and dotted paper
- Movable, collapsible drawing toolbar and distraction-free canvas mode
- Persistent quick notes and reorderable pages
- Reopens the active notebook after app relaunch; returning to the library clears that state
- PDF import as page-aligned notebook pages, annotation overlays, reopen, and annotated PDF export
- Image import as page backgrounds
- Current-page PNG export and native share sheets
- Adaptive split-view library for iPad orientation and multitasking widths

## Architecture

`AppStore` owns user-visible state and coordinates mutations. `NoteRepository` is an actor that writes a versioned `library.json` file and keeps each PencilKit drawing and imported asset in its notebook directory. Metadata and large drawing data are separate, so a missing page asset doesn't prevent the library from loading.

`PencilCanvasView` wraps `PKCanvasView`. Its paper or imported source sits in the same fixed page coordinate space as PencilKit ink. `ExportService` uses that coordinate space to draw paper, image, or original PDF page content before adding the saved ink. PDF source pages remain vector content when PDFKit draws them into the export context; PencilKit ink is composited as a transparent image.

## Current limits

- Apple Pencil latency, hover, squeeze, and palm rejection need physical-device testing.
- PDF export preserves source page rendering but flattens PencilKit ink into each exported page instead of creating editable PDF ink annotations.
- Image backgrounds are page-aligned and can't yet be moved or resized.
- Notebook deletion removes its metadata from the app but keeps its asset directory on disk for recovery. A future recovery browser can expose those files.
- Shape recognition, scribble-to-erase, continuous scrolling, text OCR, and iCloud sync are deferred. The explicit lasso tool is included because it does not compete with ordinary handwriting.
