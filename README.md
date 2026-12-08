<p align="center">
  <img src="docs/readme/banner.png" alt="Etch: a calm, handwriting-first notebook for iPad, iPhone and the web" width="100%">
</p>

<p align="center">
  <a href="https://washu-cse2004-fl2026-1.github.io/cse2004-final-project-cifyr/"><b>Open the web app</b></a>
  &nbsp;&middot;&nbsp;
  <a href="#try-it-in-five-minutes">Try it in five minutes</a>
  &nbsp;&middot;&nbsp;
  <a href="#what-you-can-write">What you can write</a>
  &nbsp;&middot;&nbsp;
  <a href="#how-its-built">How it's built</a>
  &nbsp;&middot;&nbsp;
  <a href="#run-it-yourself">Run it yourself</a>
</p>

---

Etch is a notebook you mostly write on. There's no home screen, no toolbar across the top and no library to manage. It opens on a page. The Pencil writes; a finger taps, scrolls and drags. Everything else is something you write: loop a word like `pages` or `blue` and tap it, write `12 + 7 =` and tap the `=`, scribble over a mistake to erase it.

The same notebooks open on an iPad, an iPhone and in a browser. Edits travel stroke by stroke, so a page written on the iPad shows up in the web app a moment later, the way a shared Google Doc does.

<p align="center">
  <img src="docs/readme/gallery.png" alt="Three iPad screens: the Start here notebook, the notebook index open behind the dog-ear, and the pens and paper menu beside the floating island" width="100%">
</p>

## Try it in five minutes

The web app needs nothing installed. A mouse, trackpad, touchscreen or stylus all work.

1. Open **[washu-cse2004-fl2026-1.github.io/cse2004-final-project-cifyr](https://washu-cse2004-fl2026-1.github.io/cse2004-final-project-cifyr/)** in Chrome, Safari or Edge.
2. Tap **Try it without signing in**. No account and no email: the demo's notebooks stay in your browser. (Signing in with Google instead keeps them in sync with the iPad.)
3. You land in **Quick Notes**, on a page that lists what to try. Write something: the left mouse button (or a pen) draws.
4. Draw a loose loop around what you wrote. A dashed outline appears; drag it to move the ink, or tap it for its buttons.
5. Scribble back and forth over a word to erase it.
6. Draw a rough rectangle and keep still for a moment. It snaps into a clean shape.
7. Lift the folded corner in the top-right (the **dog-ear**) for the index: make a notebook, open a section, search.
8. Tap **Aa** and type `define photosynthesis`. The question is written on the page, and the answer from Wikipedia is written under it in the same hand.
9. Undo with `Cmd/Ctrl-Z`, or a quick two-finger tap on a touchscreen.

<p align="center">
  <img src="docs/readme/web.png" alt="The web demo: Quick Notes with the welcome page in handwriting, and define photosynthesis answered from Wikipedia under it" width="86%">
</p>

## What you can write

Nothing turns into a command until you tap it, so writing a word never does anything by surprise.

| Gesture | How | Web |
|---|---|---|
| **Loop to select** | Draw a loop around ink, then drag it with a finger or tap it for its buttons. | yes |
| **Scribble to erase** | Scribble loops or a zigzag over ink and lift. | yes |
| **Hold to snap a shape** | Draw a rough line, box, circle or arrow and keep the pen still until it snaps. | yes (pen) |
| **Draw the menu** | Draw a long, flat line in open space, then tap it. | yes |
| **Next color** | Draw two short lines, `\|\|`, in open space, then tap them. | yes |
| **Undo and redo** | Tap the page with two fingers to undo, three to redo. | yes |
| **The dog-ear** | Lift the folded top-right corner for every notebook. | yes |
| **Loop a word to use it** | Write `pages`, `image`, `help`, `blue`, `8pt`, `rename Biology` ... loop it, tap the outline. | iPad, iPhone |
| **Write `=` to solve** | Write `12+7=`, tap the `=`, then *Tap to solve*. Tap again and the answer is written in your own hand. | iPad, iPhone |
| **Slide up for Explain** | On *Tap to solve*, slide up onto *Explain* for the answer with its steps. | iPad, iPhone |
| **Ask a question** | Write `what is ATP?` or `define osmosis`, loop it, tap. On the web, type it after **Aa**; the answer comes from Wikipedia. | yes (typed) |
| **Eraser and back** | Tap the Pencil tip three times on one spot for the eraser, twice for the pen. | iPad |

Math covers arithmetic through calculus, series, matrices, systems and differential equations. A model reads the handwriting, and the app then checks every answer on the device before offering it (`MathVerifier`). If it can't confirm an answer, it shows nothing rather than a wrong one.

## What's in a notebook

- **Pages or an endless canvas.** Blank, ruled, grid or dotted paper; pages can be reordered, re-papered or given a picture behind them.
- **PDFs as pages.** Import a PDF as a new notebook or onto the end of one; each page keeps its own size and rotation. Export back to PDF or PNG.
- **`.etch` files.** A whole notebook (ink, pages, images) in one file you can AirDrop or email and open in Etch.
- **Sharing.** Share a notebook with someone's Google address; they can edit with you live or only watch.
- **Your own hand.** Etch learns your letter shapes from what you write, and writes math answers and typed text in that hand.
- **Quick Notes and the current book.** Quick Notes is always one tap away in the index, and the book you came from stays right under it.

## How it's built

```
 iPad / iPhone app                 Web app                    Sync server
 SwiftUI + PencilKit               React 19 + Vite            Cloudflare Worker
 Etch/                             cloud/web/                 cloud/worker/
        \                               |                          /
         \______ strokes, pages, live writing over HTTPS + WebSocket
                                        |
                        R2 (files)  +  Durable Objects (one room per notebook)
```

| Part | What it does | Where |
|---|---|---|
| Ink gestures | Classifies each stroke (loop, scribble, bar, flat line, held shape) by its geometry, then waits for a tap before acting. The web port uses the same thresholds. | `Etch/Services/InkGesture*.swift`, `cloud/web/src/gestures/` |
| Handwriting and math | Reads a region with Vision or a model (Gemini, Claude or a local Ollama model), then `MathVerifier` re-derives the answer on the device. | `Etch/Services/Math/` |
| Storage | One folder per notebook: metadata JSON, one PencilKit drawing per page, assets beside it. Writes are atomic with a last-known-good backup. | `Etch/Persistence/` |
| Sync | A three-way merge per stroke between devices, and a live room per notebook for writing together. | `Etch/Sync/`, `cloud/web/src/sync.js`, `cloud/worker/src/` |
| Look | "Graphite": pencil-drawn icons, lines and outlines with a little wobble, on paper with tooth. Shared tokens between Swift and CSS. | `Etch/Design/Graphite/`, `cloud/web/src/graphite/` |

About 45,000 lines of Swift, 10,000 of JavaScript and 1,400 of TypeScript, with 29,000 lines of tests.

## Run it yourself

**Web app** (Node 25):

```sh
cd cloud/web
npm install
npm run dev        # http://localhost:5173, against the deployed sync server
npm test           # 273 tests (vitest + jsdom)
```

**Sync server** (Cloudflare Wrangler):

```sh
cd cloud/worker
npm install
npm test           # 62 tests (vitest on the Workers runtime)
npx wrangler dev   # local server on :8787; point the web app at it with VITE_ETCH_API
```

**iPad and iPhone app** (Xcode 27.2, iPadOS / iOS 27):

```sh
brew install xcodegen
xcodegen generate
open Etch.xcodeproj       # run the Etch scheme on an iPad simulator
```

Tests:

```sh
# 1,432 unit tests
xcodebuild test -project Etch.xcodeproj -scheme Etch \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' -only-testing:EtchTests

# 77 iPad UI tests (about 40 minutes)
xcodebuild test -project Etch.xcodeproj -scheme EtchUI \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' -only-testing:EtchUITests
```

The web app deploys itself: every push to `main` runs its tests, builds it and publishes it to GitHub Pages (`.github/workflows/pages.yml`).

## Repository

```
Etch/              the iPad and iPhone app (SwiftUI, PencilKit, PDFKit, Vision)
EtchTests/         unit tests, with real iPad stroke recordings in Fixtures/
EtchUITests/       UI tests that drive the app with synthesized Pencil strokes
EtchLiveTests/     tests against live math readers (opt-in)
cloud/web/         the web app
cloud/worker/      the sync server
tools/logs/        reads the app's own event logs and notes left by underlining
```

## Privacy

Notebooks are kept on the device and on Etch's sync server (Cloudflare), under the Google account you sign in with; only you and the people you share a notebook with can open it. A picture of handwritten math goes to a math model only when you tap *Tap to solve* or ask a question. The iPad and iPhone app, while signed in, also uploads a diagnostic log of gestures and timings to the same server so bugs can be traced; the web app sends none. On the web, a question typed after **Aa** goes to Wikipedia for its answer. See the [privacy page](cloud/web/public/privacy.html).

## Credits

- Handwriting font: [Architects Daughter](https://fonts.google.com/specimen/Architects+Daughter) by Kimberly Geswein (SIL Open Font License).
- Math handwriting test samples from [MathWriting](https://github.com/google-research/google-research/tree/master/mathwriting) (Google LLC, CC BY-NC-SA 4.0), used only in tests.
- PDF rendering on the web: [PDF.js](https://mozilla.github.io/pdf.js/).

<p align="center"><sub>Made by Caden Warren for CSE 2004, Washington University in St. Louis, fall 2026.</sub></p>
