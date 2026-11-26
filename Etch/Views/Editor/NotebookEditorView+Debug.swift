#if DEBUG
import PencilKit
import SwiftUI

// Launch arguments for screenshots, UI tests and timing runs. Debug builds only.
extension NotebookEditorView {
    // Screenshot runs pass -EtchShowSwitcher YES (or a section name) to open the index on launch.
    func showSwitcherIfRequested() async {
        if let name = UserDefaults.standard.string(forKey: "EtchSwitchTo"), notebook?.name.localizedStandardContains(name) != true,
           let target = store.library.notebooks.first(where: { $0.name.localizedStandardContains(name) }) {
            try? await Task.sleep(for: .milliseconds(2500))
            switchNotebook(to: target.id)
            return
        }
        if UserDefaults.standard.object(forKey: "EtchOpenInkMenu") != nil {
            try? await Task.sleep(for: .milliseconds(600))
            toggleToolMenu()
            return
        }
        guard UserDefaults.standard.object(forKey: "EtchShowSwitcher") != nil else { return }
        try? await Task.sleep(for: .milliseconds(600))
        setSwitcher(visible: true)
    }

    // -EtchAutoScroll YES scrolls the notebook down and back once every page has loaded, printing frame times (ETCH-PERF).
    func runAutoScrollIfRequested() async {
        guard UserDefaults.standard.bool(forKey: "EtchAutoScroll") else { return }
        let opened = ContinuousClock.now
        while drawings.loaded.count < orderedPages.count { try? await Task.sleep(for: .milliseconds(20)) }
        print("ETCH-PERF opened \(orderedPages.count) pages in \(ContinuousClock.now - opened)")
        try? await Task.sleep(for: .seconds(3))
        canvasController.runAutoScroll()
    }

    // UI tests pass -EtchSyntheticGesture "<words>" to write and circle synthesized handwriting through the real session and canvas.
    func runSyntheticGestureScriptIfRequested() async {
        guard let words = UserDefaults.standard.string(forKey: "EtchSyntheticGesture"), !words.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(900))
        guard let pageID = activePageID ?? orderedPages.first?.id else { return }
        if words.hasPrefix("@write:") {
            for stroke in InkGestureSynthesizer.handwriting(String(words.dropFirst(7)), origin: CGPoint(x: 220, y: 320)) {
                injectSyntheticStroke(stroke, pageID: pageID)
                try? await Task.sleep(for: .milliseconds(40))
            }
            session.flushDeferred()
            return
        }
        if words == "@square" || words == "@heldsquare" {
            // Centered on screen so a UI test can tap it without knowing the page layout. Held, it snaps clean.
            let visible = canvasController.visibleRect(on: pageID) ?? CGRect(x: 0, y: 0, width: 800, height: 800)
            let box = CGRect(x: visible.midX - 120, y: visible.midY - 120, width: 240, height: 240)
            injectSyntheticStroke(InkGestureSynthesizer.polyline([
                CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.minY + 2)
            ], hold: words == "@heldsquare" ? 0.4 : 0), pageID: pageID)
            session.flushDeferred()
            session.dismissProposal(reason: "test shape")
            if UserDefaults.standard.bool(forKey: "EtchDumpCanvas") {
                try? await Task.sleep(for: .seconds(2))
                canvasController.containerView?.dumpCanvasLayers(pageID: pageID)
            }
            return
        }
        if words == "@area" {
            // An empty loop on a PDF page; editors on plain paper skip it, so a test can import a PDF first.
            guard page(pageID)?.backgroundAsset != nil else { return }
            let visible = canvasController.visibleRect(on: pageID) ?? CGRect(x: 0, y: 0, width: 800, height: 800)
            let box = CGRect(x: visible.midX - 140, y: visible.midY - 100, width: 280, height: 200)
            injectSyntheticStroke(InkGestureSynthesizer.loop(around: box), pageID: pageID)
            return
        }
        if words == "@line" {
            injectSyntheticStroke(InkGestureSynthesizer.line(from: CGPoint(x: 240, y: 430), to: CGPoint(x: 560, y: 433)), pageID: pageID)
            return
        }
        var written = words
        if words == "@deletepage" {
            // A page to keep and writing on this one, so a test can see undo bring back the deleted page with its ink.
            if orderedPages.count < 2 { _ = await store.addPage(to: notebookID) }
            for stroke in InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 220, y: 560)) {
                injectSyntheticStroke(stroke, pageID: pageID)
                try? await Task.sleep(for: .milliseconds(40))
            }
            session.flushDeferred()
            written = "delete"
        }
        let text = InkGestureSynthesizer.handwriting(written, origin: CGPoint(x: 220, y: 320))
        for stroke in text {
            injectSyntheticStroke(stroke, pageID: pageID)
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(900))
        injectSyntheticStroke(InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: text)), pageID: pageID)
        // -EtchSyntheticConfirm YES taps the proposal once it's read, for recording the confirm animation.
        guard UserDefaults.standard.bool(forKey: "EtchSyntheticConfirm") else { return }
        for _ in 0..<100 where session.proposal?.isReading != false { try? await Task.sleep(for: .milliseconds(30)) }
        try? await Task.sleep(for: .milliseconds(1200))
        await session.confirmProposal()
    }

    private func injectSyntheticStroke(_ stroke: PKStroke, pageID: UUID) {
        let before = drawings[pageID] ?? PKDrawing()
        let after = PKDrawing(strokes: before.strokes + [stroke])
        applyDrawing(after, to: pageID)
        session.strokeCommitted(pageID: pageID, before: before, after: after)
    }
}
#endif
