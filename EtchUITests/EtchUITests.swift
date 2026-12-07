import XCTest

final class EtchUITests: XCTestCase {
    @MainActor
    func testFirstRunEditorUsesInkFirstSurface() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: false)

        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["ink-gesture-guide"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Notebooks"].exists)
        XCTAssertTrue(app.buttons["Writing controls"].exists)
        XCTAssertFalse(app.buttons["Gesture guide"].exists, "help lives in the tool menu, not a corner button")
        XCTAssertFalse(app.otherElements["CommandCenter"].exists)
        XCTAssertFalse(app.buttons["command-center-button"].exists)
        XCTAssertFalse(app.buttons["show-controls"].exists)
        XCTAssertFalse(app.buttons["Browse pages"].exists)
        keepScreenshot(of: app, named: "Etch Ink First Editor")

        // The gesture help sheet and practice page are gone; the banner only offers the tour.
        XCTAssertTrue(app.buttons["start-tour"].exists)
        XCTAssertFalse(app.buttons["Gestures"].exists, "no gesture help on the banner")
        XCTAssertFalse(app.buttons["open-practice"].exists)
    }

    @MainActor
    func testIndexMakesANotebookAndChoosesItsFormat() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))

        openIndex(in: app)
        XCTAssertFalse(app.otherElements["CommandCenter"].exists)
        keepScreenshot(of: app, named: "Etch Notebook Index")

        let new = app.buttons["switcher-new-notebook"]
        XCTAssertEqual(new.label, "New notebook")
        new.tap()
        XCTAssertTrue(app.navigationBars["New Notebook"].waitForExistence(timeout: 3))

        let pages = app.buttons["notebook-layout-pages"]
        let canvas = app.buttons["notebook-layout-canvas"]
        XCTAssertTrue(pages.exists)
        XCTAssertTrue(canvas.exists)
        XCTAssertEqual(pages.value as? String, "Selected")
        XCTAssertEqual(canvas.value as? String, "")

        canvas.tap()
        XCTAssertEqual(canvas.value as? String, "Selected")
        XCTAssertEqual(pages.value as? String, "")

        let name = app.textFields["new-notebook-name"]
        XCTAssertTrue(name.exists)
        name.tap()
        name.typeText("Canvas Notes")
        app.buttons["Create"].tap()

        XCTAssertTrue(app.otherElements["notebook-canvas-workspace"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["notebook-pages-workspace"].exists)
        XCTAssertFalse(app.otherElements["CommandCenter"].exists)
        XCTAssertTrue(waitForLabel(binderTitle("Canvas Notes"), of: app.buttons["binder-title"], timeout: 5))
        keepScreenshot(of: app, named: "Etch Canvas Notebook")

        // The new canvas is in the loose sheets.
        openIndex(in: app)
        sectionRow("Loose sheets", in: app).tap()
        XCTAssertTrue(notebookRow("Canvas Notes", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["switcher-back"].exists)
    }

    @MainActor
    func testPagesNotebookAndLandscapeEditor() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp()
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))

        openIndex(in: app)
        keepScreenshot(of: app, named: "Etch Notebook Index Landscape")

        app.buttons["switcher-new-notebook"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Notebook"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["notebook-layout-pages"].value as? String, "Selected")

        let name = app.textFields["new-notebook-name"]
        name.tap()
        name.typeText("Paged Notes")
        app.buttons["Create"].tap()

        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["notebook-canvas-workspace"].exists)
        XCTAssertTrue(app.buttons["Notebooks"].exists)
        XCTAssertFalse(app.buttons["show-controls"].exists)
        XCTAssertFalse(app.buttons["Browse pages"].exists)
        keepScreenshot(of: app, named: "Etch Pages Editor Landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    // The app writes synthesized handwriting and a loop through the real gesture session; the test confirms with a real finger tap.
    @MainActor
    func testCircledRedBecomesAButtonThatSetsRed() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "red")

        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue("Tap for red", of: label), "proposal read: \(label.value ?? "nil")")
        keepScreenshot(of: app, named: "Etch Red Proposal")

        tapCenter(of: app.descendants(matching: .any)["ink-proposal-glow"], in: app)

        XCTAssertTrue(label.waitForNonExistence(timeout: 3))
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(waitForValue(containing: "Red", of: controls), "controls value: \(controls.value ?? "nil")")
        keepScreenshot(of: app, named: "Etch Red Applied")
    }

    // "delete" circled alone deletes the page it's on; undo brings that page back with its writing.
    @MainActor
    func testCircledDeleteRemovesThePageAndUndoBringsItBack() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@deletepage")
        let workspace = app.otherElements["notebook-pages-workspace"]
        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue("Tap to delete this page", of: label), "proposal read: \(label.value ?? "nil")")
        XCTAssertTrue(waitForValue(containing: "of 2", of: workspace), "a second page to land on: \(workspace.value ?? "nil")")
        let written = try XCTUnwrap(strokeCount(of: workspace), "\(workspace.value ?? "nil")")
        keepScreenshot(of: app, named: "Etch Delete Page Offered")

        tapCenter(of: app.descendants(matching: .any)["ink-proposal-glow"], in: app)
        XCTAssertTrue(waitForValue(containing: "Page 1 of 1, 0 strokes", of: workspace), "the page and its ink are gone: \(workspace.value ?? "nil")")
        // The editor records the delete once the store has removed the page, which nothing on screen shows.
        sleep(1)

        app.buttons["undo"].tap()
        XCTAssertTrue(waitForValue(containing: "of 2", of: workspace), "undo brings the page back: \(workspace.value ?? "nil")")
        let restored = try XCTUnwrap(strokeCount(of: workspace))
        XCTAssertGreaterThan(restored, 0, "with its writing")
        XCTAssertLessThan(restored, written, "the circled word isn't back yet")
        app.buttons["undo"].tap()
        XCTAssertTrue(waitForValue(containing: ", \(written) strokes", of: workspace), "the next undo brings back the circled word: \(workspace.value ?? "nil")")
    }

    @MainActor
    func testCircledDictateStartsAndATapStopsListening() throws {
        XCUIDevice.shared.orientation = .portrait
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = launchApp(syntheticGesture: "dictate")

        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue("Tap to dictate", of: label), "proposal read: \(label.value ?? "nil")")
        tapCenter(of: app.descendants(matching: .any)["ink-proposal-glow"], in: app)
        let listening = app.descendants(matching: .any)["dictation-listening"]
        // The simulator has no working speech recognizer ("Failed to initialize recognizer"); there the app must say
        // so and keep running. On hardware the dot shows and a tap stops it.
        let stoppedWorking = app.staticTexts["Speech recognition stopped working"]
        // Whichever comes first: the explanation (it shows for under two seconds), or the dot lasting two seconds.
        var listenedFor = 0, explained = false
        for _ in 0..<80 where !explained && listenedFor < 10 {
            // Speech and microphone permission prompts belong to the system, not the app; granted once, they're gone.
            for title in ["OK", "Allow"] where springboard.buttons[title].exists { springboard.buttons[title].tap() }
            explained = stoppedWorking.exists
            listenedFor = listening.exists ? listenedFor + 1 : 0
            if !explained { Thread.sleep(forTimeInterval: 0.2) }
        }
        if !explained, listenedFor >= 10 {
            keepScreenshot(of: app, named: "Etch Dictation Listening")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
            XCTAssertTrue(listening.waitForNonExistence(timeout: 3), "a tap stops listening")
        } else {
            XCTAssertTrue(explained, "speech that can't start is explained")
            XCTAssertEqual(app.state, .runningForeground, "and the app keeps running")
            XCTAssertFalse(listening.exists)
        }
    }

    @MainActor
    func testCircledInkBecomesMovableSelection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "hello")

        let outline = app.descendants(matching: .any)["ink-proposal-glow"]
        XCTAssertTrue(outline.waitForExistence(timeout: 8))
        // Looped plain ink is ready to drag at once: its buttons show without a tap.
        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Duplicate"].exists)
        XCTAssertTrue(app.buttons["Delete"].exists)
        XCTAssertFalse(app.buttons["ink-proposal"].exists, "the buttons replace the tap label")
        keepScreenshot(of: app, named: "Etch Circled Ink Outline")
        let before = selection.frame
        let start = selection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: 140, dy: 90)))
        XCTAssertGreaterThan(selection.frame.minX, before.minX + 60, "selection should follow the finger")
        keepScreenshot(of: app, named: "Etch Moved Selection", settle: 1.5)
        selection.tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 2), "tapping the selection lets it go")
    }

    // In simulated first use (2026-11-23) everyone looking for help opened the notebook list.
    @MainActor
    func testHelpListsEveryWordFromTheNotebookList() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        openIndex(in: app)
        let help = app.buttons["switcher-help"]
        XCTAssertTrue(help.waitForExistence(timeout: 3), "the index's footer offers help")
        help.tap()
        XCTAssertTrue(app.descendants(matching: .any)["command-list-sheet"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "clear")).firstMatch.exists, "the words you can circle are listed")
        keepScreenshot(of: app, named: "Etch Help From The Index")
        app.buttons["command-list-done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["command-list-sheet"].waitForNonExistence(timeout: 3))
    }

    @MainActor
    func testHandwritingLessonOpensFromSettings() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        openIndex(in: app)
        app.buttons["switcher-settings"].tap()
        let page = app.descendants(matching: .any)["settings-page"]
        XCTAssertTrue(page.waitForExistence(timeout: 3), "the index's footer opens the settings page")
        let teach = app.buttons["handwriting-teach"]
        for _ in 0..<8 where !(teach.exists && teach.isHittable) { app.swipeUp() }
        XCTAssertTrue(teach.waitForExistence(timeout: 3), "the Handwriting section offers the lesson")
        keepScreenshot(of: app, named: "Etch Handwriting Section")
        teach.tap()

        let prompt = app.staticTexts["handwriting-lesson-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        XCTAssertEqual(prompt.label, "0 1 2 3 4 5 6 7 8 9")
        XCTAssertFalse(app.buttons["handwriting-lesson-next"].isEnabled, "nothing to learn until something is written")
        keepScreenshot(of: app, named: "Etch Handwriting Lesson")
        app.buttons["Skip"].tap()
        XCTAssertTrue(waitForLabel("a b c d e f g h i j k l m", of: prompt, timeout: 3), "Skip moves to the next prompt")
    }

    @MainActor
    func testDrawnLineOpensMenuThatSwitchesQuickly() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@line")

        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue("Tap for menu", of: label))
        tapCenter(of: app.descendants(matching: .any)["ink-proposal-glow"], in: app)

        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        keepScreenshot(of: app, named: "Etch Drawn Menu")
        menu.buttons["Red"].tap()
        pickFromDropdown("width-menu", "12 point", in: menu)
        pickFromDropdown("paper-menu", "Grid paper", in: menu)
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(waitForValue(containing: "Red", of: controls))
        XCTAssertTrue(waitForValue(containing: "12 point", of: controls))
        XCTAssertTrue(waitForValue("12 point", of: menu.buttons["width-menu"]), "the width control shows the width chosen")
        XCTAssertTrue(waitForValue("Grid paper", of: menu.buttons["paper-menu"]), "the paper control shows the paper chosen")
        keepScreenshot(of: app, named: "Etch Menu Picks Applied")

        // Settings live in the index's footer and the gesture help is gone, so the menu has no "…" or "?".
        XCTAssertFalse(menu.buttons["More settings"].exists)
        XCTAssertFalse(menu.buttons["Gestures"].exists)
        XCTAssertTrue(menu.buttons["More colors"].exists, "any other ink is a tap away")

        // Asked for on the iPad: the page editor is in the menu too.
        menu.buttons["Pages"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["page-editor"].waitForExistence(timeout: 8), "Pages opens the page editor")
    }

    // Draws through the real PKCanvasView, so the stroke reaches the session the same way Pencil ink does on a device.
    @MainActor
    func testLineDrawnOnTheCanvasOffersTheMenu() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(fingerDrawing: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))

        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.62))
        let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.62))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 900, thenHoldForDuration: 0)

        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 4), "the committed line should be offered as the menu")
        XCTAssertTrue(waitForValue("Tap for menu", of: label))
        XCTAssertTrue(waitForValue(containing: "0 strokes", of: workspace), "a proposed line is drawn by the overlay, not the page")
        // With finger drawing on, a tap on the page would also leave a dot, so confirm through the label.
        label.tap()
        XCTAssertTrue(app.descendants(matching: .any)["ink-menu"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForValue(containing: "0 strokes", of: workspace), "the command line is removed")
        keepScreenshot(of: app, named: "Etch Canvas Line Menu")
    }

    // Drawn, held until it snaps to a live line, then lifted: the line stays on the page and in the saved ink. On the
    // iPad it vanished at the lift, since the editor never heard of it and its next update put the old page back.
    @MainActor
    func testAHeldLineStaysOnThePageAfterLifting() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(fingerDrawing: true, extraArguments: ["-EtchUITestFingerIsPencil", "YES"])
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))

        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6))
        let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 500, thenHoldForDuration: 0.8)
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace), "the snapped line is the page's one stroke")
        XCTAssertTrue(app.descendants(matching: .any)["shape-handle-0"].waitForExistence(timeout: 3), "the placed line offers its handles")

        // The line once vanished at the editor's next update after the lift; a second gives that update time to come.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace), "a second after the lift the line is still there")
        let middle = CGPoint(x: (start.screenPoint.x + end.screenPoint.x) / 2, y: (start.screenPoint.y + end.screenPoint.y) / 2)
        XCTAssertTrue(hasInk(near: middle, in: app.screenshot().image, radius: 12), "and drawn at \(middle)")
        keepScreenshot(of: app, named: "Etch Held Line After Lift")
    }

    @MainActor
    func testUndoAndRedoButtonsTakeBackAndRestoreInk() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(fingerDrawing: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        let undo = app.buttons["undo"]
        XCTAssertFalse(undo.isEnabled, "nothing to undo on a fresh page")

        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: 0.47))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 600, thenHoldForDuration: 0)
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
        XCTAssertTrue(undo.waitForEnabled(timeout: 3))
        // Synthetic taps read palm-sized, and a palm-sized touch within 3 s of writing is the resting hand.
        Thread.sleep(forTimeInterval: 3.2)

        undo.tap()
        XCTAssertTrue(waitForValue(containing: "0 strokes", of: workspace))
        app.buttons["redo"].tap()
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
    }

    @MainActor
    func testFreshLaunchLandsInQuickNotes() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(binderTitle("Quick Notes"), of: app.buttons["binder-title"], timeout: 5))
        XCTAssertFalse(app.staticTexts["Library"].exists, "there is no library screen")
        XCTAssertTrue(app.buttons["binder-dog-ear"].exists, "the dog-ear is on every page, Quick Notes too")
        keepScreenshot(of: app, named: "Etch Quick Notes Launch")

        // A fresh binder holds only Quick Notes: no starter notebook, no sections.
        let index = openIndex(in: app, using: "binder-dog-ear")
        XCTAssertTrue(app.buttons["switcher-quick-notes"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "switcher-notebook").count, 0)
        XCTAssertEqual(app.buttons.matching(identifier: "switcher-folder").count, 0)
        XCTAssertFalse(app.staticTexts["Recent"].exists)
        XCTAssertEqual(app.buttons["switcher-new-notebook"].label, "New notebook")
        XCTAssertFalse(app.buttons["switcher-back"].exists, "the front of the index has no crumb")
        XCTAssertTrue(app.buttons["switcher-import"].exists)
        XCTAssertTrue(app.buttons["switcher-share"].exists)
        XCTAssertTrue(app.buttons["switcher-new-folder"].exists, "+ section, on the sections line")

        // The corner stays above the index, so the same corner closes it.
        let dogEar = app.buttons["binder-dog-ear"]
        XCTAssertEqual(dogEar.label, "Close the notebook index")
        XCTAssertLessThanOrEqual(dogEar.frame.height, 61, "just the folded corner, no close label under it: \(dogEar.frame)")
        keepScreenshot(of: app, named: "Etch Dog-Ear Index")
        dogEar.tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 3))

        // Choosing the open notebook just closes the index.
        openIndex(in: app, using: "binder-title")
        app.buttons["switcher-quick-notes"].tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].exists)
    }

    @MainActor
    func testSidebarSwitchesNotebooksWithoutTheLibrary() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))

        let switcher = openIndex(in: app)
        app.buttons["switcher-new-notebook"].tap()
        // Pages and no folder are already chosen, so Create works straight away.
        XCTAssertTrue(app.navigationBars["New Notebook"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["notebook-layout-pages"].value as? String, "Selected")
        XCTAssertEqual(app.buttons["new-notebook-folder"].value as? String, "Loose sheets")
        app.buttons["new-notebook-create"].tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 3))
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(binderTitle("Notebook 1"), of: app.buttons["binder-title"], timeout: 5))

        // The index opens on its front; the new notebook is in the loose sheets, which hold only their own notebooks.
        openIndex(in: app)
        sectionRow("Loose sheets", in: app).tap()
        XCTAssertTrue(notebookRow("Notebook 1", in: app).waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["switcher-quick-notes"].exists, "a section shows only its own notebooks")
        keepScreenshot(of: app, named: "Etch Notebook Index Loose Sheets")
        app.buttons["switcher-back"].tap()
        let quickNotes = app.buttons["switcher-quick-notes"]
        XCTAssertTrue(quickNotes.waitForExistence(timeout: 3))
        XCTAssertTrue(sectionRow("Loose sheets", in: app).exists)
        quickNotes.tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 3))
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(binderTitle("Quick Notes"), of: app.buttons["binder-title"], timeout: 5))
        XCTAssertFalse(app.staticTexts["Library"].exists)
    }

    @MainActor
    func testSidebarGroupsNotebooksByFolder() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(sampleImport: true)
        XCTAssertTrue(app.navigationBars["Import PDF"].waitForExistence(timeout: 8))
        let newFolder = app.textFields["import-new-folder"]
        newFolder.tap()
        newFolder.typeText("Biology")
        let importButton = app.buttons["import-confirm"]
        XCTAssertTrue(importButton.waitForEnabled(timeout: 3))
        importButton.tap()
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForLabel(binderTitle("Cell Biology Slides"), of: app.buttons["binder-title"], timeout: 8))

        // A section holds only what's filed there.
        let switcher = openIndex(in: app)
        let rows = app.buttons.matching(identifier: "switcher-notebook")
        sectionRow("Biology", in: app).tap()
        XCTAssertTrue(app.buttons["switcher-back"].waitForExistence(timeout: 3))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), ["Cell Biology Slides"])
        XCTAssertEqual(app.buttons["switcher-new-notebook"].label, "New notebook in Biology")
        XCTAssertFalse(app.buttons["switcher-quick-notes"].exists, "a section shows only its own notebooks")
        keepScreenshot(of: app, named: "Etch Notebook Index Section", settle: 1)

        // The front: Quick Notes, then sections. The open notebook isn't repeated under Recent, and with
        // nothing loose there's no loose-sheets section.
        app.buttons["switcher-back"].tap()
        XCTAssertTrue(app.buttons["switcher-quick-notes"].waitForExistence(timeout: 3))
        XCTAssertEqual(rows.count, 0, "rows: \(rows.allElementsBoundByIndex.map(\.label))")
        XCTAssertFalse(app.staticTexts["Recent"].exists)
        let folders = app.buttons.matching(identifier: "switcher-folder")
        XCTAssertEqual(folders.allElementsBoundByIndex.map(\.label), ["Section Biology, 1 notebook"])
        XCTAssertEqual(app.buttons["switcher-new-notebook"].label, "New notebook")
        keepScreenshot(of: app, named: "Etch Notebook Index Front", settle: 1)

        app.buttons["switcher-quick-notes"].tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForLabel(binderTitle("Quick Notes"), of: app.buttons["binder-title"], timeout: 5))

        // From Quick Notes the slides are the current book, and also inside their section, which steps in on a tap.
        openIndex(in: app)
        XCTAssertEqual(app.buttons["switcher-current-book"].label, "Current book, Cell Biology Slides")
        XCTAssertFalse(app.staticTexts["Recent"].exists, "the current book isn't repeated under Recent")
        sectionRow("Biology", in: app).tap()
        XCTAssertTrue(app.buttons["switcher-back"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Recent"].exists)
        XCTAssertFalse(app.buttons["switcher-quick-notes"].exists)
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), ["Cell Biology Slides"])
        XCTAssertEqual(app.buttons["switcher-new-notebook"].label, "New notebook in Biology")

        notebookRow("Cell Biology Slides", in: app).tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForLabel(binderTitle("Cell Biology Slides"), of: app.buttons["binder-title"], timeout: 5))
    }

    @MainActor
    func testIndexSearchListsAtMostSixRows() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        // Seven notebooks, all named "Notebook N" by the sheet's suggestion.
        for number in 1...7 {
            createNotebook(named: nil, in: app)
            XCTAssertTrue(waitForLabel(binderTitle("Notebook \(number)"), of: app.buttons["binder-title"], timeout: 5))
        }

        openIndex(in: app)
        let search = app.textFields["switcher-search"]
        search.tap()
        search.typeText("Notebook")
        let rows = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["switcher-notebook", "switcher-quick-notes", "switcher-folder"]))
        XCTAssertTrue(predicateWait { rows.count == 6 }, "rows: \(rows.allElementsBoundByIndex.map(\.label))")
        XCTAssertTrue(app.staticTexts["Found"].exists)
        XCTAssertFalse(app.buttons["switcher-new-notebook"].exists, "a search lists matches only")
        keepScreenshot(of: app, named: "Etch Index Search")

        search.typeText(" 3")
        XCTAssertTrue(predicateWait { rows.count == 1 }, "rows: \(rows.allElementsBoundByIndex.map(\.label))")
        XCTAssertTrue(notebookRow("Notebook 3", in: app).exists)
        notebookRow("Notebook 3", in: app).tap()
        XCTAssertTrue(waitForLabel(binderTitle("Notebook 3"), of: app.buttons["binder-title"], timeout: 5))
    }

    // Escape (clear, then close) isn't tested: XCUITest's typeKey(.escape) has no effect in the simulator, not even on
    // a sheet's Cancel, while Cmd-K and Cmd-. arrive.
    @MainActor
    func testCommandKOpensAndClosesTheIndex() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        let index = app.descendants(matching: .any)["notebook-switcher"]
        // Key commands reach the editor only once it's first responder, a moment after it appears.
        for _ in 0..<5 where !index.exists {
            app.typeKey("k", modifierFlags: .command)
            _ = index.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(index.waitForExistence(timeout: 3), "Cmd-K opens the index")

        let search = app.textFields["switcher-search"]
        search.tap()
        search.typeText("zzz")
        XCTAssertTrue(app.staticTexts["Nothing called “zzz” yet"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["switcher-new-notebook"].label, "New notebook “zzz”", "a search that finds nothing offers to start it")
        XCTAssertFalse(app.buttons["switcher-quick-notes"].exists)
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(index.waitForNonExistence(timeout: 3), "Cmd-K closes it, even while typing in the search")

        // Opened again, the old search is gone.
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(index.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["switcher-quick-notes"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testWrittenSumOffersTheAnswerAndWritesIt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@write:12+7=")
        let workspace = app.otherElements["notebook-pages-workspace"]
        let label = app.buttons["ink-proposal"]
        // Asked on the iPad (2026-11-30): the written = only marks itself; its chips wait for a tap on it.
        let equals = app.descendants(matching: .any)["ink-proposal-glow"]
        XCTAssertTrue(equals.waitForExistence(timeout: 10), "an = after a sum should be marked for solving")
        XCTAssertTrue(waitForValue(containing: "7 strokes", of: workspace), "the sum and the = stay on the page")
        XCTAssertFalse(label.waitForExistence(timeout: 2), "nothing pops up by itself")
        keepScreenshot(of: app, named: "Etch Math Marked")

        tapCenter(of: equals, in: app)
        XCTAssertTrue(label.waitForExistence(timeout: 2), "tapping the = shows Tap to solve")
        XCTAssertTrue(waitForValue("Tap to solve", of: label), "offered \(label.value ?? "nil")")
        XCTAssertTrue(app.buttons["ink-proposal-steps"].exists, "and steps beside it")
        keepScreenshot(of: app, named: "Etch Math Offered")

        label.tap()
        XCTAssertTrue(waitForValue("Tap to write", of: label), "asked, the answer previews: \(label.value ?? "nil")")
        XCTAssertTrue(waitForValue(containing: "7 strokes", of: workspace), "the preview isn't ink yet")
        keepScreenshot(of: app, named: "Etch Math Answer Previewed")

        label.tap()
        XCTAssertTrue(waitForValue(containing: "9 strokes", of: workspace), "1 and 9 are written after the =")
        keepScreenshot(of: app, named: "Etch Math Answer Written")
        app.buttons["undo"].tap()
        XCTAssertTrue(waitForValue(containing: "7 strokes", of: workspace))
    }

    // Asked on the iPad (2026-11-23): circling math never runs it, so it can be dragged. "Tap to solve" waits on it,
    // and pressing it and sliding up onto Explain asks for the answer with its steps.
    @MainActor
    func testCircledSumWaitsAndSlidingUpExplains() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "12+7")
        let ask = app.buttons["selection-ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "circled math offers to solve")
        XCTAssertTrue(waitForValue("Tap to solve", of: ask), "offered \(ask.value ?? "nil")")
        XCTAssertTrue(app.descendants(matching: .any)["ink-selection"].exists, "the circle is a selection a finger can drag")
        XCTAssertTrue(app.buttons["selection-ask-steps"].exists, "the steps are offered on their own scrap too, not only by sliding up")
        XCTAssertFalse(app.buttons["ink-proposal"].exists, "nothing was worked out by the circle alone")
        keepScreenshot(of: app, named: "Etch Circled Math Waits")

        let start = ask.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -60)))
        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 10), "letting go on Explain asks for the answer")
        XCTAssertTrue(waitForValue("Tap to write", of: label), "a sum has no steps to show: \(label.value ?? "nil")")
        XCTAssertFalse(ask.exists, "the selection gave way to the answer")
        keepScreenshot(of: app, named: "Etch Circled Math Explained")
    }

    @MainActor
    func testTappedShapePinchesLargerAndCanBeCaptured() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@square")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 3), "a finger tap inside a drawn square selects it")
        let before = selection.frame

        // No handles or box: two fingers spreading on the selection make it bigger.
        selection.pinch(withScale: 1.8, velocity: 1)
        XCTAssertTrue(predicateWait { selection.frame.width > before.width * 1.3 }, "pinching out grows the shape: \(selection.frame) vs \(before)")
        XCTAssertGreaterThan(selection.frame.height, before.height * 1.3)
        let workspaceValue = workspace.value as? String ?? ""
        XCTAssertTrue(workspaceValue.contains("1 strokes"), "the page still holds one stroke: \(workspaceValue)")
        keepScreenshot(of: app, named: "Etch Resized Square")

        let resized = selection.frame
        pickFromSelectionFan(1, in: app)
        XCTAssertTrue(app.staticTexts["Captured"].waitForExistence(timeout: 5))
        // The capture lands beside the square, already selected, so a drag places it.
        let placed = predicateWait { selection.exists && abs(selection.frame.minX - resized.minX) > 40 }
        XCTAssertTrue(placed, "the captured picture is selected next to the original: \(selection.frame) vs \(resized)")
        keepScreenshot(of: app, named: "Etch Captured Square")

        // The overlay pads the picture's frame by 14 pt; the square's left side sits just inside the picture.
        let picture = settledFrame(of: selection).insetBy(dx: 14, dy: 14)
        // Tapping what's selected lets it go.
        selection.tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 3))
        let shot = app.screenshot()
        XCTAssertTrue(hasInk(near: CGPoint(x: picture.minX + 8, y: picture.midY), in: shot.image, radius: 10),
                      "the picture shows the square's left side at \(picture)")
    }

    @MainActor
    func testATappedSquareFillsWithAnInkAndClears() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@square")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))
        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 3))
        let blue = app.buttons["fill-blue"]
        XCTAssertTrue(blue.waitForExistence(timeout: 3), "one selected square offers fill inks")

        blue.tap()
        XCTAssertTrue(waitForValue(containing: "2 strokes", of: workspace), "the fill is a stroke of its own")
        let middle = CGPoint(x: selection.frame.midX, y: selection.frame.midY)
        selection.tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 3))
        var pixel = color(at: middle, in: app.screenshot().image)
        let tinted = predicateWait {
            pixel = self.color(at: middle, in: app.screenshot().image)
            return Int(pixel.blue) - Int(pixel.red) > 25
        }
        XCTAssertTrue(tinted, "the square is tinted blue inside: \(pixel)")
        keepScreenshot(of: app, named: "Etch Filled Square")

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Clear fill"].waitForExistence(timeout: 3), "the blue dot now clears the fill")
        app.buttons["Clear fill"].tap()
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
    }

    @MainActor
    func testSelectionBarRecolorsAndReweightsASnappedShape() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@heldsquare")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))
        // Held, the square snapped clean, and its corners can be dragged with the Pencil for a moment.
        XCTAssertTrue(app.descendants(matching: .any)["shape-handle-0"].waitForExistence(timeout: 3), "the snapped square shows its handles")
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'shape-handle-'")).count, 4)
        keepScreenshot(of: app, named: "Etch Snapped Square Handles")

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["shape-handle-0"].waitForExistence(timeout: 3), "a selected shape keeps its handles")
        let red = app.buttons["recolor-red"]
        XCTAssertTrue(red.waitForExistence(timeout: 3), "selected ink offers the inks to recolor it")
        XCTAssertTrue(app.buttons["weight-thicker"].exists && app.buttons["weight-thinner"].exists)
        XCTAssertTrue(app.buttons["selection-fan-button"].exists)
        XCTAssertFalse(app.buttons["Capture"].exists, "picture and share sit under the one fan button")
        // Solve is offered only for ink that reads as math (b8bdfc0); a square isn't.
        XCTAssertFalse(app.buttons["selection-ask"].exists, "a shape isn't math, so nothing offers to solve it")
        keepScreenshot(of: app, named: "Etch Selection Bar")

        red.tap()
        XCTAssertTrue(app.staticTexts["Red"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
        let frame = selection.frame
        // The square's left side runs 14 pt inside the selection's frame.
        let turnedRed = predicateWait { self.hasRedInk(along: frame.minX + 6...frame.minX + 34, y: frame.midY, in: app.screenshot().image) }
        if !turnedRed {
            let image = app.screenshot().image
            let samples = stride(from: frame.minX, through: frame.minX + 40, by: 2).map { x -> String in
                let pixel = color(at: CGPoint(x: x, y: frame.midY), in: image)
                return "\(Int(x)):\(pixel.red)/\(pixel.green)/\(pixel.blue)"
            }
            print("ETCH-UI red check failed; selection then \(frame), now \(selection.frame); along y \(Int(frame.midY)): \(samples.joined(separator: " "))")
            keepScreenshot(of: app, named: "Etch Recolor Not Red")
        }
        XCTAssertTrue(turnedRed, "the square is red now: \(frame)")
        keepScreenshot(of: app, named: "Etch Recolored Square")

        app.buttons["weight-thicker"].tap()
        XCTAssertTrue(app.staticTexts["3.5 point"].waitForExistence(timeout: 3), "one step thicker than the 3 pt it was drawn at")
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
    }

    @MainActor
    func testSelectionFanTapDuplicatesAndHoldSlidesToAPicture() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@square")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))
        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let fan = app.buttons["selection-fan-button"]
        XCTAssertTrue(fan.waitForExistence(timeout: 3))
        XCTAssertEqual(fan.label, "Duplicate")
        XCTAssertGreaterThan(fan.frame.minY, 150, "room above the bar for the fan")

        fan.tap()
        XCTAssertTrue(app.staticTexts["Duplicated"].waitForExistence(timeout: 3), "a tap duplicates")
        XCTAssertTrue(waitForValue(containing: "2 strokes", of: workspace))

        // A press held still and let go near the button picks nothing.
        fan.press(forDuration: 0.8)
        // Nothing to wait on when nothing is picked: a grace in which a late pick would still show.
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue((workspace.value as? String ?? "").contains("2 strokes"), "letting go on the button picks nothing")
        XCTAssertFalse(app.descendants(matching: .any)["selection-fan-picture"].exists, "the fan closes")

        // Held, the three options fan upward; sliding to the middle one and letting go captures a picture.
        pickFromSelectionFan(1, in: app)
        XCTAssertTrue(app.staticTexts["Captured"].waitForExistence(timeout: 5), "sliding to picture captures the selection")
        XCTAssertFalse(app.descendants(matching: .any)["selection-fan-picture"].exists, "the fan closes")
        keepScreenshot(of: app, named: "Etch Fan Captured")
    }

    @MainActor
    func testCopyTapsAsInkAndHoldSlidesToImage() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@square")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))
        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let copy = app.buttons["selection-copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 3))
        XCTAssertEqual(copy.label, "Copy as ink")
        copy.tap()
        XCTAssertTrue(app.staticTexts["Copied"].waitForExistence(timeout: 3), "a tap copies the ink")

        pickFromSelectionFan(1, of: 2, button: "selection-copy", in: app)
        XCTAssertTrue(app.staticTexts["Copied"].waitForExistence(timeout: 5), "sliding to image copies a picture")
        XCTAssertFalse(app.descendants(matching: .any)["selection-fan-copyImage"].exists, "the fan closes")
    }

    @MainActor
    func testFirstLaunchAsksForTheWritingHandAndMovesTheRail() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(writingHand: nil)
        let question = app.descendants(matching: .any)["hand-question"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "Etch Hand Question")
        app.buttons["hand-left"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 3))

        let undo = app.buttons["undo"]
        let tool = app.buttons["Writing controls"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        let width = app.windows.firstMatch.frame.width
        XCTAssertGreaterThan(undo.frame.midX, width * 0.8, "a left-handed writer gets the rail on the right")
        XCTAssertGreaterThan(undo.frame.minY, tool.frame.maxY - 2, "the rail is a vertical stack, not a row")
        XCTAssertEqual(tool.frame.midX, undo.frame.midX, accuracy: 2)
        XCTAssertFalse(app.buttons["redo"].exists, "redo shows up only once there's something to redo")
        keepScreenshot(of: app, named: "Etch Lefty Rail")
    }

    @MainActor
    func testRightHandedRailSitsOnTheLeftAndOpensTheMenuBesideIt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        let width = app.windows.firstMatch.frame.width
        XCTAssertLessThan(controls.frame.midX, width * 0.2)
        controls.tap()
        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(menu.frame.minX, controls.frame.maxX, "the menu opens beside the rail, not over it")
        keepScreenshot(of: app, named: "Etch Rail Menu")
    }

    // The island goes wherever it's flicked and stays docked to that edge, laid out along it.
    @MainActor
    func testIslandCanBeThrownToTheTopEdge() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let island = app.descendants(matching: .any)["tool-rail"]
        XCTAssertTrue(island.waitForExistence(timeout: 5))
        let before = island.frame
        XCTAssertGreaterThan(before.height, before.width, "upright on the side edge")
        // Dragging the pen button leaves the island where it is.
        let pen = app.buttons["Writing controls"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        pen.press(forDuration: 0.05, thenDragTo: pen.withOffset(CGVector(dx: 260, dy: -520)), withVelocity: 1600, thenHoldForDuration: 0)
        // A grace in which a wrongly thrown island would still be flying.
        sleep(1)
        XCTAssertEqual(island.frame, before, "only the divider carries the island")
        XCTAssertFalse(app.buttons["open-switcher"].exists, "the notebooks are behind the dog-ear, not on the island")

        // Grabbed by the divider between the pen and undo, it's thrown.
        let penFrame = app.buttons["Writing controls"].frame
        let undoFrame = app.buttons["undo"].frame
        let grab = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: penFrame.midX, dy: (penFrame.maxY + undoFrame.minY) / 2))
        grab.press(forDuration: 0.05, thenDragTo: grab.withOffset(CGVector(dx: 260, dy: -520)), withVelocity: 1600, thenHoldForDuration: 0)
        XCTAssertTrue(predicateWait { island.frame.minY < 120 && island.frame.width > island.frame.height }, "frame: \(island.frame)")
        XCTAssertFalse(app.descendants(matching: .any)["ink-menu"].exists, "throwing the island presses nothing")
        XCTAssertFalse(app.descendants(matching: .any)["notebook-switcher"].exists, "nor opens the notebooks")
        keepScreenshot(of: app, named: "Etch Island Top")

        let undo = app.buttons["undo"]
        app.buttons["Writing controls"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["ink-menu"].waitForExistence(timeout: 3), "buttons still work after a throw")
        // Measured against the buttons: the island's pencil outline is drawn a few points past its edge.
        let buttonsBottom = max(app.buttons["Writing controls"].frame.maxY, undo.frame.maxY)
        XCTAssertGreaterThan(app.descendants(matching: .any)["ink-menu"].frame.minY, buttonsBottom + 5, "the menu opens below a top island")
        XCTAssertTrue(undo.exists)
    }

    @MainActor
    func testTwoFingerTwistTurnsTheSelection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@square")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))
        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 3))
        let before = selection.frame
        // An eighth of a turn makes a square's box wider.
        selection.rotate(.pi / 4, withVelocity: 1)
        XCTAssertTrue(predicateWait { selection.frame.width > before.width * 1.2 }, "a turned square is wider: \(selection.frame) vs \(before)")
        keepScreenshot(of: app, named: "Etch Rotated Square")
    }

    @MainActor
    func testShareSendsTheSelectedAreaToOtherApps() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@square")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))
        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pickFromSelectionFan(2, in: app)
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 6) || app.collectionViews.cells.count > 0, "the share sheet opens")
        keepScreenshot(of: app, named: "Etch Share Capture")
    }

    @MainActor
    func testSwipeFromTheLeftEdgeOpensTheNotebookList() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 260, dy: 0)), withVelocity: 800, thenHoldForDuration: 0)
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 3))
    }

    // Reported on the iPad: undo a comma, write again, and the comma came back.
    @MainActor
    func testUndoneInkStaysGoneWhenWritingResumes() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(fingerDrawing: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        func draw(_ from: CGVector, _ to: CGVector) {
            let start = workspace.coordinate(withNormalizedOffset: from)
            start.press(forDuration: 0.05, thenDragTo: workspace.coordinate(withNormalizedOffset: to), withVelocity: 400, thenHoldForDuration: 0)
        }
        draw(CGVector(dx: 0.3, dy: 0.40), CGVector(dx: 0.6, dy: 0.46))
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace))
        draw(CGVector(dx: 0.62, dy: 0.47), CGVector(dx: 0.64, dy: 0.50))
        XCTAssertTrue(waitForValue(containing: ", 2 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        // Past the 450 ms ink save each time, as when the comma came back on the iPad.
        sleep(1)

        app.buttons["Undo"].tap()
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace), "undo takes the comma back: \(workspace.value ?? "nil")")
        sleep(1)
        draw(CGVector(dx: 0.3, dy: 0.60), CGVector(dx: 0.6, dy: 0.68))
        XCTAssertTrue(waitForValue(containing: ", 2 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        // A grace past the ink save in which the comma would come back.
        sleep(1)
        XCTAssertTrue(workspace.value.map { "\($0)".contains(", 2 strokes") } ?? false, "the comma must not come back: \(workspace.value ?? "nil")")

        app.buttons["Undo"].tap()
        app.buttons["Undo"].tap()
        XCTAssertTrue(waitForValue(containing: ", 0 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        draw(CGVector(dx: 0.3, dy: 0.75), CGVector(dx: 0.6, dy: 0.82))
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        // A grace past the ink save in which undone ink would come back.
        sleep(1)
        XCTAssertTrue(workspace.value.map { "\($0)".contains(", 1 strokes") } ?? false, "nothing undone comes back: \(workspace.value ?? "nil")")
    }

    // The island used to fade to a third while the pen wrote; it stays fully drawn now, right after a stroke too.
    @MainActor
    func testIslandStaysFullyVisibleWhileWriting() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(fingerDrawing: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 3))
        var rest = 0
        let drawn = predicateWait {
            rest = self.darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: controls.frame)
            return rest > 20
        }
        XCTAssertTrue(drawn, "the pen glyph and its ink dot are drawn dark: \(rest)")

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.45)),
                   withVelocity: 600, thenHoldForDuration: 0)
        // Within the old fade's 0.9 s settle after the lift.
        let writing = darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: controls.frame)
        XCTAssertGreaterThan(Double(writing), Double(rest) * 0.8, "no fade while writing: \(writing) dark pixels vs \(rest) at rest")
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
    }

    // Reported on the iPad: zoomed into a canvas notebook, ink landed well away from the tip. The canvas asked PencilKit
    // for a texture past the GPU limit (the simulator aborted on the first stroke).
    @MainActor
    func testInkLandsUnderTheFingerInAZoomedCanvas() throws {
        XCUIDevice.shared.orientation = .portrait
        // The seeded canvas opens at launch and takes the test zoom as it opens.
        let app = launchApp(fingerDrawing: true, zoom: 3, seedCanvas: "Zoomed Canvas")
        let workspace = openSeededCanvas("Zoomed Canvas", in: app, atTestView: true)
        let frame = workspace.frame
        let strokes: [(CGVector, CGVector)] = [
            (CGVector(dx: 0.30, dy: 0.50), CGVector(dx: 0.70, dy: 0.60)),
            (CGVector(dx: 0.25, dy: 0.25), CGVector(dx: 0.55, dy: 0.33)),
            (CGVector(dx: 0.35, dy: 0.72), CGVector(dx: 0.65, dy: 0.80))
        ]
        for (index, stroke) in strokes.enumerated() {
            workspace.coordinate(withNormalizedOffset: stroke.0)
                .press(forDuration: 0.05, thenDragTo: workspace.coordinate(withNormalizedOffset: stroke.1), withVelocity: 400, thenHoldForDuration: 0)
            XCTAssertTrue(waitForValue(containing: "\(index + 1) strokes", of: workspace), "value: \(workspace.value ?? "nil")")
            assertInkUnder(stroke, in: frame, stroke: index + 1)
        }
        keepScreenshot(of: app, named: "Etch Zoomed Canvas Strokes")
    }

    // The canvas used to begin at its top-left corner; now it reaches every way, and ink drawn left of and above where
    // it began must land under the finger, stay there, and be found again by Recenter.
    @MainActor
    func testInkLandsUnderTheFingerLeftOfAndAboveTheCanvasStart() throws {
        XCUIDevice.shared.orientation = .portrait
        let root = "EtchUITests-\(UUID().uuidString)"
        let app = launchApp(root: root, fingerDrawing: true, canvasCenter: "-2500,-3000", seedCanvas: "Endless Canvas")
        let workspace = openSeededCanvas("Endless Canvas", in: app, atTestView: true)
        let frame = workspace.frame
        let opening = XCUIScreen.main.screenshot().image
        let gutters = paperGutters(in: opening)
        XCTAssertNotNil(gutters, "paper is under the screen out here")
        if let gutters { XCTAssertLessThanOrEqual(max(gutters.left, gutters.right), 2, "paper covers the screen, gutters \(gutters)") }

        let strokes: [(CGVector, CGVector)] = [
            (CGVector(dx: 0.30, dy: 0.50), CGVector(dx: 0.70, dy: 0.60)),
            (CGVector(dx: 0.35, dy: 0.72), CGVector(dx: 0.65, dy: 0.80))
        ]
        for (index, stroke) in strokes.enumerated() {
            workspace.coordinate(withNormalizedOffset: stroke.0)
                .press(forDuration: 0.05, thenDragTo: workspace.coordinate(withNormalizedOffset: stroke.1), withVelocity: 400, thenHoldForDuration: 0)
            XCTAssertTrue(waitForValue(containing: "\(index + 1) strokes", of: workspace), "value: \(workspace.value ?? "nil")")
            assertInkUnder(stroke, in: frame, stroke: index + 1)
        }
        keepScreenshot(of: app, named: "Etch Canvas Ink Above And Left")
        // Past the 450 ms ink save: terminate is a force quit.
        sleep(1)
        app.terminate()

        // Sent back to the opening sheet (a plain launch would reopen where the ink is), the ink is out of sight;
        // Recenter brings it back.
        let reopened = launchApp(root: root, fingerDrawing: true, canvasCenter: "768,1024", seedCanvas: "Endless Canvas")
        let again = openSeededCanvas("Endless Canvas", in: reopened, atTestView: true)
        XCTAssertTrue(waitForValue(containing: "2 strokes", of: again), "value: \(again.value ?? "nil")")
        let middle = again.frame.insetBy(dx: again.frame.width * 0.2, dy: again.frame.height * 0.2)
        XCTAssertEqual(darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle), 0, "the ink isn't on the opening sheet")
        reopened.buttons["recenter"].tap()
        XCTAssertTrue(predicateWait(timeout: 5) { self.darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle) > 50 }, "recentering shows the ink")
    }

    @MainActor
    func testRecenterBringsInkBackAfterScrollingAway() throws {
        XCUIDevice.shared.orientation = .portrait
        let root = "EtchUITests-\(UUID().uuidString)"
        let first = launchApp(root: root, fingerDrawing: true, seedCanvas: "Recenter Canvas", seedCanvasPaper: "grid")
        let workspace = openSeededCanvas("Recenter Canvas", in: first)
        let strokes: [(CGVector, CGVector)] = [
            (CGVector(dx: 0.30, dy: 0.40), CGVector(dx: 0.70, dy: 0.50)),
            (CGVector(dx: 0.35, dy: 0.62), CGVector(dx: 0.60, dy: 0.72))
        ]
        for (index, stroke) in strokes.enumerated() {
            workspace.coordinate(withNormalizedOffset: stroke.0)
                .press(forDuration: 0.05, thenDragTo: workspace.coordinate(withNormalizedOffset: stroke.1), withVelocity: 400, thenHoldForDuration: 0)
            XCTAssertTrue(waitForValue(containing: "\(index + 1) strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        }
        // Past the 450 ms ink save: terminate is a force quit.
        sleep(1)
        first.terminate()

        // Far off to the right and above, nothing is in view until Recenter.
        let app = launchApp(root: root, fingerDrawing: true, canvasCenter: "30000,-20000", seedCanvas: "Recenter Canvas")
        let away = openSeededCanvas("Recenter Canvas", in: app, atTestView: true)
        XCTAssertTrue(waitForValue(containing: "2 strokes", of: away), "value: \(away.value ?? "nil")")
        let middle = away.frame.insetBy(dx: away.frame.width * 0.2, dy: away.frame.height * 0.2)
        XCTAssertEqual(darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle), 0, "no ink this far away")
        app.buttons["recenter"].tap()
        XCTAssertTrue(predicateWait(timeout: 5) { self.darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle) > 50 }, "recentering shows the ink")
        keepScreenshot(of: app, named: "Etch Canvas Recentered")
        app.terminate()

        // Zoomed all the way out the paper still fills the screen, and Recenter comes back in to the ink.
        let far = launchApp(root: root, fingerDrawing: true, zoom: 0.05, seedCanvas: "Recenter Canvas")
        let farWorkspace = openSeededCanvas("Recenter Canvas", in: far, atTestView: true)
        let farShot = XCUIScreen.main.screenshot().image
        keepScreenshot(of: far, named: "Etch Canvas Zoomed Far Out")
        let gutters = paperGutters(in: farShot)
        XCTAssertNotNil(gutters, "paper under a far zoomed-out canvas")
        if let gutters { XCTAssertLessThanOrEqual(max(gutters.left, gutters.right), 2, "paper covers the screen, gutters \(gutters)") }
        far.buttons["recenter"].tap()
        let farMiddle = farWorkspace.frame.insetBy(dx: farWorkspace.frame.width * 0.2, dy: farWorkspace.frame.height * 0.2)
        XCTAssertTrue(predicateWait(timeout: 5) { self.darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: farMiddle) > 50 }, "recentering zooms back in to the ink")
        keepScreenshot(of: far, named: "Etch Canvas Recentered From Far Out", settle: 1)
    }

    // Ink is rendered at the page's zoom, so after zooming a new stroke must still land exactly under the finger.
    @MainActor
    func testInkLandsUnderTheFingerAfterZoomingIn() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(fingerDrawing: true, zoom: 2)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        // The test zoom lands after the page's first real layout, which nothing on screen reports.
        sleep(1)

        // Slanted rather than level, so it stays ink instead of being offered as the menu line.
        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 500, thenHoldForDuration: 0)
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
        let frame = workspace.frame
        let points = [0.4, 0.5, 0.6].map { fraction in
            CGPoint(x: frame.minX + frame.width * fraction, y: frame.minY + frame.height * (0.5 + 0.1 * (fraction - 0.3) / 0.4))
        }
        var missing: [CGPoint] = []
        let drawn = predicateWait(timeout: 3) {
            let shot = app.screenshot().image
            missing = points.filter { !self.hasInk(near: $0, in: shot) }
            return missing.isEmpty
        }
        keepScreenshot(of: app, named: "Etch Zoomed Stroke")
        XCTAssertTrue(drawn, "no ink under the finger at \(missing)")
    }

    @MainActor
    func testGuidedTourCompletesStepsFromRealGestures() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: false, syntheticGesture: "red")
        // The first notebook gets the scripted word too; let it settle before leaving.
        XCTAssertTrue(app.buttons["ink-proposal"].waitForExistence(timeout: 10))
        let start = app.buttons["start-tour"]
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        start.tap()

        let title = app.staticTexts["tour-step-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "Etch Tour First Step")
        // The script writes "red" in the tour notebook and loops it.
        XCTAssertTrue(waitForLabel("Loop a word to use it", of: title, timeout: 10), "title: \(title.label)")
        let proposal = app.buttons["ink-proposal"]
        XCTAssertTrue(proposal.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue("Tap for red", of: proposal), "proposal read: \(proposal.value ?? "nil")")
        keepScreenshot(of: app, named: "Etch Tour Loop Step")
        tapCenter(of: app.descendants(matching: .any)["ink-proposal-glow"], in: app)

        XCTAssertTrue(waitForLabel("Nice, that's it.", of: title, timeout: 3))
        XCTAssertTrue(waitForLabel("Switch to the eraser", of: title, timeout: 4))
        XCTAssertTrue(app.staticTexts["Step 2 of 11"].exists)

        app.buttons["tour-skip"].tap()
        XCTAssertTrue(waitForLabel("And back to the pen", of: title, timeout: 2))
        app.buttons["tour-back"].tap()
        XCTAssertTrue(waitForLabel("Switch to the eraser", of: title, timeout: 2))

        app.buttons["tour-end"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["gesture-tour"].waitForNonExistence(timeout: 3))

        // Ending the tour goes back to Quick Notes; the tour's notebook is still there to find.
        XCTAssertTrue(waitForLabel(binderTitle("Quick Notes"), of: app.buttons["binder-title"], timeout: 5))
        openIndex(in: app)
        let search = app.textFields["switcher-search"]
        search.tap()
        search.typeText("Tour")
        let tourRow = app.buttons.matching(identifier: "switcher-notebook").matching(NSPredicate(format: "label BEGINSWITH 'Tour'")).firstMatch
        XCTAssertTrue(tourRow.waitForExistence(timeout: 5), "the tour ran in its own notebook")
    }

    @MainActor
    func testBannerStartsTheTourAndTheLastStepIsTheNotebookList() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: false)
        let start = app.buttons["start-tour"]
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        start.tap()

        let title = app.staticTexts["tour-step-title"]
        XCTAssertTrue(waitForLabel("Loop a word to use it", of: title, timeout: 5))
        for _ in 0..<10 { app.buttons["tour-skip"].tap() }
        XCTAssertTrue(waitForLabel("Switch notebooks", of: title, timeout: 2))
        keepScreenshot(of: app, named: "Etch Tour Last Step")

        app.buttons["binder-dog-ear"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForLabel("You're set", of: title, timeout: 4), "title: \(title.label)")
        let done = app.buttons["tour-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["gesture-tour"].buttons["Gestures"].exists, "no help sheet to point to")
        keepScreenshot(of: app, named: "Etch Tour Finished")
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any)["gesture-tour"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForNonExistence(timeout: 3), "Done tidies up and goes back to writing")
    }

    @MainActor
    func testSharedPDFAsksForAFolderBeforeImporting() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(sampleImport: true)
        XCTAssertTrue(app.navigationBars["Import PDF"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["3 pages"].exists)
        let importButton = app.buttons["import-confirm"]
        XCTAssertFalse(importButton.isEnabled, "nothing imports until a folder is chosen")
        keepScreenshot(of: app, named: "Etch Import Asks For Folder")

        let newFolder = app.textFields["import-new-folder"]
        newFolder.tap()
        newFolder.typeText("Biology")
        XCTAssertTrue(importButton.waitForEnabled(timeout: 3))
        importButton.tap()

        XCTAssertTrue(app.navigationBars["Import PDF"].waitForNonExistence(timeout: 8))
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue(containing: "of 3", of: workspace), "value: \(workspace.value ?? "nil")")
        keepScreenshot(of: app, named: "Etch Imported PDF", settle: 1)

        // The import was filed in the new section.
        openIndex(in: app)
        let biology = sectionRow("Biology", in: app)
        XCTAssertTrue(biology.waitForExistence(timeout: 3), "the folder was created")
        XCTAssertEqual(biology.label, "Section Biology, 1 notebook")
        biology.tap()
        XCTAssertTrue(notebookRow("Cell Biology Slides", in: app).waitForExistence(timeout: 5))
    }

    // Adding a picture as a page lived behind the ink menu's "…"; it's on the settings page opened over a notebook.
    @MainActor
    func testSettingsOverANotebookAddsAnImagePage() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let index = openIndex(in: app)
        app.buttons["switcher-settings"].tap()
        let page = app.descendants(matching: .any)["settings-page"]
        XCTAssertTrue(page.waitForExistence(timeout: 3))
        let addImage = app.buttons["settings-add-image-page"]
        XCTAssertTrue(addImage.exists, "settings opened over a notebook offers its picture page")
        keepScreenshot(of: app, named: "Etch Settings This Notebook")
        addImage.tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 3))
        XCTAssertTrue(index.waitForNonExistence(timeout: 3), "the index steps aside for the file picker")
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), "the image picker opens")
        keepScreenshot(of: app, named: "Etch Add Image Picker")
        cancel.tap()
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testLoopOnAPDFPageCapturesThatArea() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "@area", sampleImport: true)
        XCTAssertTrue(app.navigationBars["Import PDF"].waitForExistence(timeout: 8))
        let newFolder = app.textFields["import-new-folder"]
        newFolder.tap()
        newFolder.typeText("Slides")
        let importButton = app.buttons["import-confirm"]
        XCTAssertTrue(importButton.waitForEnabled(timeout: 3))
        importButton.tap()

        let offer = app.buttons["ink-proposal"]
        XCTAssertTrue(offer.waitForExistence(timeout: 10), "an empty loop on the PDF offers to select the area")
        offer.tap()
        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 3))
        // An area can't be duplicated: its one button captures it, and holding it offers share too.
        let fan = app.buttons["selection-fan-button"]
        XCTAssertTrue(fan.exists)
        XCTAssertEqual(fan.label, "Capture as picture")
        XCTAssertTrue(app.buttons["Copy"].exists)
        XCTAssertFalse(app.buttons["Delete"].exists, "an area has nothing to delete")
        XCTAssertFalse(app.buttons["recolor-red"].exists, "an area has no ink to recolor")
        keepScreenshot(of: app, named: "Etch PDF Area Selected")

        let area = selection.frame
        fan.tap()
        XCTAssertTrue(app.staticTexts["Captured"].waitForExistence(timeout: 5))
        let placed = predicateWait { selection.exists && abs(selection.frame.minX - area.minX) + abs(selection.frame.minY - area.minY) > 40 }
        XCTAssertTrue(placed, "the captured picture is placed and selected beside the area: \(selection.frame) vs \(area)")
        XCTAssertTrue(app.buttons["Delete"].exists, "the placed picture can be deleted")
        keepScreenshot(of: app, named: "Etch PDF Area Captured")
    }

    @MainActor
    func testHoldingThePenButtonFansInksToSlideTo() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValue(containing: "Black", of: controls))

        // The fan opens toward the middle of the screen: four inks, a gap, then the two tools not in hand. Slot i sits
        // at facing + (i - 2.5 -+ 0.3) * spacing (IslandInkFan.spacing and groupGap), so red is just before the middle.
        let button = CGPoint(x: controls.frame.midX, y: controls.frame.midY)
        let facing = atan2(app.frame.midY - button.y, app.frame.midX - button.x)
        let spacing = Double.pi / 8.5
        func slot(_ index: Int) -> Double { facing + (Double(index) - 2.5 + (index < 4 ? -0.3 : 0.3)) * spacing }
        let start = controls.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        func slide(to index: Int) {
            let target = start.withOffset(CGVector(dx: 150 * cos(slot(index)), dy: 150 * sin(slot(index))))
            start.press(forDuration: 0.7, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        slide(to: 2)
        XCTAssertTrue(waitForValue(containing: "Red", of: controls), "sliding to red and letting go picks it: \(controls.value ?? "nil")")
        XCTAssertFalse(app.descendants(matching: .any)["ink-menu"].exists, "a hold doesn't open the menu")
        XCTAssertFalse(app.descendants(matching: .any)["ink-fan-red"].exists, "the fan closes")

        // Past the gap, with the pen in hand: the highlighter, then the eraser.
        slide(to: 4)
        XCTAssertTrue(waitForValue(containing: "Highlighter", of: controls), "the first tool is the highlighter: \(controls.value ?? "nil")")
        XCTAssertTrue((controls.value as? String ?? "").contains("Red"), "a tool pick keeps the ink")
        // A tool switch is never an undo step: undo takes back the red pick and leaves the highlighter in hand.
        app.buttons["undo"].tap()
        XCTAssertTrue(waitForValue(containing: "Black", of: controls), "undo skips the tool switch: \(controls.value ?? "nil")")
        XCTAssertTrue((controls.value as? String ?? "").contains("Highlighter"))
        // With the highlighter in hand the fan offers the pen and the eraser; the eraser sits last.
        slide(to: 5)
        XCTAssertTrue(waitForValue(containing: "Eraser", of: controls), "the last tool is the eraser: \(controls.value ?? "nil")")
        slide(to: 4)
        XCTAssertTrue(waitForValue(containing: "Pen", of: controls), "with the eraser in hand the pen comes first: \(controls.value ?? "nil")")
        slide(to: 2)
        XCTAssertTrue(waitForValue(containing: "Red", of: controls))

        // A slide that lets go still close to the button opens the fan but picks nothing, nor opens the menu.
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 20, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        // A grace in which a late pick or the menu would still show.
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(app.descendants(matching: .any)["ink-menu"].exists, "a slide doesn't open the menu")
        XCTAssertTrue((controls.value as? String ?? "").contains("Red"), "letting go near the button picks nothing")

        // A press held still and let go opens the menu, upright beside the side-docked island.
        start.press(forDuration: 0.8)
        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3), "pressing and letting go opens the menu")
        XCTAssertGreaterThan(menu.frame.height, menu.frame.width, "the menu stands upright beside a side island: \(menu.frame)")
        XCTAssertTrue((controls.value as? String ?? "").contains("Red"))
        keepScreenshot(of: app, named: "Etch Upright Menu")
    }

    // A color the menu doesn't show comes from the picker, becomes the ink, and the + wears it from then on.
    @MainActor
    func testMenuPicksAnyColorFromThePicker() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        controls.tap()
        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        let more = menu.buttons["More colors"]
        XCTAssertTrue(more.waitForExistence(timeout: 3) && predicateWait(timeout: 3) { more.isHittable }, "the menu has settled")
        XCTAssertEqual(more.value as? String ?? "", "", "a plain + until an ink is picked")
        more.tap()

        let picker = app.descendants(matching: .any)["ink-color-picker"]
        // The system picker can take several seconds to present on a loaded Mac; a tap taken as the menu animated in is
        // tried once more, and said so.
        if !picker.waitForExistence(timeout: 10), more.exists, more.isHittable {
            print("ETCH-UI More colors tapped again: the picker hadn't opened after 10 s")
            more.tap()
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "the color picker opens")
        // Measured once its popover has finished growing in.
        let frame = settledFrame(of: picker)
        keepScreenshot(of: app, named: "Etch Ink Color Picker")
        // A cell of the picker's grid (its first tab) well away from black, red and blue: orange, in the middle rows.
        let cell = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.minX + frame.width * 0.55, dy: frame.minY + frame.height * 0.48))
        cell.tap()
        keepScreenshot(of: app, named: "Etch Ink Color Picked", settle: 0.8)
        // Closing the popover by tapping the page applies the pick.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.15)).tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 3))
        keepScreenshot(of: app, named: "Etch Ink Picker Closed")
        // The tap that closes the picker may close the menu too; the ink is kept for the next time it opens.
        if !menu.waitForExistence(timeout: 1) { controls.tap() }
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        XCTAssertFalse(["Black", "Red", "Blue"].contains { (controls.value as? String ?? "").contains($0) },
                       "the pen took the picked ink: \(controls.value ?? "nil")")
        XCTAssertTrue(predicateWait(timeout: 3) { !(more.value as? String ?? "").isEmpty }, "the + wears the picked ink")
        XCTAssertTrue((controls.value as? String ?? "").contains(more.value as? String ?? "-"), "the ink the pen took")
        XCTAssertTrue(more.isSelected, "and it's circled as the current ink")
        XCTAssertEqual(menu.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'color-#'")).count, 0,
                       "the picked ink has no slot of its own beside the +")
        keepScreenshot(of: app, named: "Etch Menu Recent Ink")
    }

    // Held, the + offers the three newest picked inks and its own +; a tap or a slide onto one picks it, and a plain
    // tap on the + always opens the picker.
    @MainActor
    func testHoldingThePlusOffersRecentInks() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(extraArguments: ["-EtchSeedRecentInks", "teal,plum,gold"])
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        controls.tap()
        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        let more = menu.buttons["color-picker"]
        XCTAssertTrue(more.waitForExistence(timeout: 3) && predicateWait(timeout: 3) { more.isHittable }, "the menu has settled")
        XCTAssertEqual(more.value as? String, "Teal", "the + wears the newest picked ink")
        XCTAssertFalse(more.isSelected, "the pen is still black")

        // Held still and let go: the row stays up to tap.
        more.press(forDuration: 1.0)
        let teal = menu.buttons["recent-color-teal"], plum = menu.buttons["recent-color-plum"]
        let gold = menu.buttons["recent-color-gold"], newColor = menu.buttons["recent-color-picker"]
        XCTAssertTrue(plum.waitForExistence(timeout: 3), "holding the + shows the recent inks")
        XCTAssertTrue(teal.exists && gold.exists && newColor.exists, "three inks and a +")
        XCTAssertLessThan(teal.frame.midX, plum.frame.midX, "newest first")
        XCTAssertLessThan(gold.frame.midX, newColor.frame.midX, "the + last")
        let goldPoint = CGVector(dx: gold.frame.midX - more.frame.midX, dy: gold.frame.midY - more.frame.midY)
        keepScreenshot(of: app, named: "Etch Recent Inks")
        XCTAssertTrue(predicateWait(timeout: 3) { plum.isHittable })
        plum.tap()
        XCTAssertTrue(waitForValue(containing: "Plum", of: controls), "tapping a recent ink picks it: \(controls.value ?? "nil")")
        XCTAssertTrue(plum.waitForNonExistence(timeout: 3), "and closes the row")
        XCTAssertTrue(waitForValue("Plum", of: more), "the + wears the ink just picked")

        // Held and slid onto an ink, letting go there.
        let start = more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.8, thenDragTo: start.withOffset(goldPoint), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitForValue(containing: "Gold", of: controls), "sliding onto gold and letting go picks it: \(controls.value ?? "nil")")
        XCTAssertTrue(gold.waitForNonExistence(timeout: 3), "the row closes after a slide")

        // The row's + opens the picker.
        more.press(forDuration: 1.0)
        XCTAssertTrue(newColor.waitForExistence(timeout: 3) && predicateWait(timeout: 3) { newColor.isHittable })
        newColor.tap()
        let picker = app.descendants(matching: .any)["ink-color-picker"]
        // As in the picker test: on a loaded Mac a tap can land as a hold and be lost; the row still up says so.
        if !picker.waitForExistence(timeout: 10), newColor.exists, newColor.isHittable {
            print("ETCH-UI recent-color-picker tapped again: the row was still up after 10 s")
            newColor.tap()
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 15),
                      "the row's + opens the picker (row still up: \(newColor.exists))")
    }

    // On a short screen the menu keeps to the room it has and scrolls to what's below.
    @MainActor
    func testMenuScrollsWhenTheScreenIsShort() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(extraArguments: ["-EtchInkMenuMaxHeight", "230"])
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        controls.tap()
        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        // Its frame takes in the card's pencil outline and weight line, a little past the 230 pt of room; unheld, the
        // upright menu's items alone run near 500 pt.
        XCTAssertLessThanOrEqual(menu.frame.height, 262, "held to the room it has: \(menu.frame)")
        let blue = menu.buttons["Blue"]
        XCTAssertTrue(blue.exists)
        XCTAssertFalse(blue.isHittable, "below the fold to begin with")
        keepScreenshot(of: app, named: "Etch Short Menu")
        // A drag that starts on an item scrolls instead of picking it.
        let pen = menu.buttons["Pen"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        pen.press(forDuration: 0.05, thenDragTo: pen.withOffset(CGVector(dx: 0, dy: -160)))
        XCTAssertTrue(predicateWait(timeout: 3) { blue.isHittable }, "scrolled into view")
        XCTAssertTrue((controls.value as? String ?? "").contains("Black"), "the drag picked nothing")
        keepScreenshot(of: app, named: "Etch Short Menu Scrolled")
        blue.tap()
        XCTAssertTrue(waitForValue(containing: "Blue", of: controls))
    }

    @MainActor
    func testToolGlyphOpensTheSameMenu() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp()
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        controls.tap()

        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        XCTAssertTrue(menu.frame.maxX <= app.frame.maxX && menu.frame.minX >= 0, "menu must stay on screen")
        keepScreenshot(of: app, named: "Etch Glyph Menu Landscape")
        menu.buttons["Eraser"].tap()
        XCTAssertTrue(waitForValue(containing: "Eraser", of: controls))

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2))
        XCUIDevice.shared.orientation = .portrait
    }

    // Each completed pull-and-hold adds exactly one page; a short pull adds none.
    @MainActor
    func testPullAndHoldAddsExactlyOnePageEachTime() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValue(containing: "Page 1 of 1", of: workspace))

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: 300, thenHoldForDuration: 0.1)
        // A grace in which a page wrongly added would show.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(waitForValue(containing: "of 1", of: workspace), "a short pull must not add a page: \(workspace.value ?? "nil")")

        // Arming needs no hold at the end of the pull; a brief stop just keeps the release from reading as a flick.
        for expected in 2...3 {
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            bottom.press(forDuration: 0.05, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -620)), withVelocity: 600, thenHoldForDuration: 0.15)
            XCTAssertTrue(
                waitForValue(containing: "Page \(expected) of \(expected)", of: workspace),
                "after pull \(expected - 1): \(workspace.value ?? "nil")"
            )
        }
        keepScreenshot(of: app, named: "Etch Third Page", settle: 0.6)
    }

    @MainActor
    func testRotationKeepsTheCurrentPage() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        for expected in 2...3 {
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            bottom.press(forDuration: 0.05, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -620)), withVelocity: 600, thenHoldForDuration: 1.0)
            XCTAssertTrue(waitForValue(containing: "Page \(expected) of \(expected)", of: workspace))
        }

        // A middle page is the real test: the last page survives a resize just by clamping. With no page list to jump
        // from, a finger scrolls back in short held drags: up into page 2, on until page 1 takes over, then one step
        // back, which leaves page 2 filling the screen.
        func drag(_ dy: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: 300, thenHoldForDuration: 0.8)
        }
        func page() -> String { workspace.value as? String ?? "" }
        for _ in 0..<16 where !page().contains("Page 1 of") {
            drag(300)
            _ = waitForValue(containing: "Page 1 of", of: workspace, timeout: 0.6)
        }
        XCTAssertTrue(page().contains("Page 1 of"), "scrolled back to the top: \(page())")
        drag(-300)
        XCTAssertTrue(waitForValue(containing: "Page 2 of 3", of: workspace), "value: \(page())")
        // Lets the scroll and the 600 ms page memory settle before the turn.
        sleep(1)

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            // The page reads "Page 2 of 3" before the rotation too, so the rotation is waited out, not polled.
            Thread.sleep(forTimeInterval: 1.2)
            XCTAssertTrue(
                waitForValue(containing: "Page 2 of 3", of: workspace),
                "after rotating to \(orientation.rawValue): \(workspace.value ?? "nil")"
            )
        }
        keepScreenshot(of: app, named: "Etch Page Two After Rotation")
        let gutters = try XCTUnwrap(paperGutters(in: app.screenshot().image))
        XCTAssertLessThanOrEqual(abs(gutters.left - gutters.right), 4, "page should be centered, gutters \(gutters)")
    }

    @MainActor
    func testCircledCommandWorksInCanvasNotebook() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(syntheticGesture: "blue", seedCanvas: "Canvas Gestures")
        openSeededCanvas("Canvas Gestures", in: app)

        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue("Tap for blue", of: label), "proposal read: \(label.value ?? "nil")")
        tapCenter(of: app.descendants(matching: .any)["ink-proposal-glow"], in: app)
        XCTAssertTrue(waitForValue(containing: "Blue", of: app.buttons["Writing controls"]))
        keepScreenshot(of: app, named: "Etch Canvas Command")
    }

    @MainActor
    func testFolderRenameMoveSearchAndConfirmedDelete() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp()
        let title = app.buttons["binder-title"]
        createNotebook(named: "Draft", in: app)
        XCTAssertTrue(waitForLabel(binderTitle("Draft"), of: title, timeout: 5))

        let index = openIndex(in: app)
        app.buttons["switcher-new-folder"].tap()
        XCTAssertTrue(app.navigationBars["New Section"].waitForExistence(timeout: 3))
        let folderName = app.textFields["Section name, like MTX"]
        XCTAssertTrue(folderName.waitForExistence(timeout: 3))
        folderName.tap()
        folderName.typeText("Physics")
        app.buttons["Save"].tap()
        // A new section opens at once, empty but ready for a notebook.
        XCTAssertTrue(waitForLabel("New notebook in Physics", of: app.buttons["switcher-new-notebook"], timeout: 3))
        app.buttons["switcher-back"].tap()
        let physics = sectionRow("Physics", in: app)
        XCTAssertTrue(physics.waitForExistence(timeout: 3))
        XCTAssertEqual(physics.label, "Section Physics, 0 notebooks")

        let loose = sectionRow("Loose sheets", in: app)
        XCTAssertEqual(loose.label, "Section Loose sheets, 1 notebook")
        loose.tap()
        let draft = notebookRow("Draft", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 3))
        draft.press(forDuration: 1.0)
        app.buttons["Rename"].tap()
        let notebookName = app.textFields["Notebook name"]
        XCTAssertTrue(notebookName.waitForExistence(timeout: 3))
        notebookName.clearAndType("Lab Notes")
        app.buttons["Save"].tap()
        let lab = notebookRow("Lab Notes", in: app)
        XCTAssertTrue(lab.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForLabel(binderTitle("Lab Notes"), of: title, timeout: 3), "the page's title follows the rename")

        lab.press(forDuration: 1.0)
        app.buttons["Move to Section"].tap()
        let destination = app.buttons["Physics"].firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 3))
        destination.tap()
        XCTAssertTrue(lab.waitForNonExistence(timeout: 3), "a moved notebook leaves the loose sheets")
        app.buttons["switcher-back"].tap()
        XCTAssertTrue(waitForLabel("Section Physics, 1 notebook", of: physics, timeout: 3))
        XCTAssertFalse(loose.exists, "with nothing loose, there's no loose-sheets section")
        physics.tap()
        XCTAssertTrue(lab.waitForExistence(timeout: 3), "moved notebook shows inside its section")
        app.buttons["switcher-back"].tap()

        physics.press(forDuration: 1.0)
        app.buttons["Rename"].tap()
        let renamed = app.textFields["Section name"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 3))
        renamed.clearAndType("Mechanics")
        app.buttons["Save"].tap()
        let mechanics = sectionRow("Mechanics", in: app)
        XCTAssertTrue(mechanics.waitForExistence(timeout: 3))
        XCTAssertFalse(physics.exists)
        keepScreenshot(of: app, named: "Etch Index Sections")

        // Deleting a section keeps what was in it, as loose sheets.
        mechanics.press(forDuration: 1.0)
        app.buttons["Delete Section"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Its notebooks stay, as loose sheets. Nothing inside is deleted."].waitForExistence(timeout: 3), "deleting a section asks first")
        app.buttons["Delete Section"].firstMatch.tap()
        XCTAssertTrue(mechanics.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForLabel("Section Loose sheets, 1 notebook", of: loose, timeout: 3), "no notebook went with the section")

        let search = app.textFields["switcher-search"]
        search.tap()
        search.typeText("zzz")
        XCTAssertTrue(app.staticTexts["Nothing called “zzz” yet"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons.matching(identifier: "switcher-notebook").count, 0)
        app.buttons["Clear search"].tap()
        search.tap()
        search.typeText("lab")
        XCTAssertTrue(lab.waitForExistence(timeout: 2))
        keepScreenshot(of: app, named: "Etch Index Search Landscape")

        // Deleting the open notebook asks first, then lands back in Quick Notes.
        lab.press(forDuration: 1.0)
        app.buttons["Delete"].tap()
        let confirm = app.buttons["Delete Notebook"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "delete must ask first")
        confirm.tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(binderTitle("Quick Notes"), of: title, timeout: 5))
        openIndex(in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "switcher-notebook").count, 0)
        XCTAssertEqual(app.buttons.matching(identifier: "switcher-folder").count, 0)

        // It waits in Recently Deleted, and a tap brings it back and opens it.
        let deleted = app.buttons["switcher-recently-deleted"]
        XCTAssertTrue(deleted.waitForExistence(timeout: 3), "the index offers what was deleted")
        deleted.tap()
        let gone = app.buttons["switcher-deleted-notebook"]
        XCTAssertTrue(gone.waitForExistence(timeout: 3))
        XCTAssertEqual(gone.label, "Restore Lab Notes, 30 days left")
        gone.tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(binderTitle("Lab Notes"), of: title, timeout: 5), "restoring opens it")
    }

    // The index's footer opens every setting on one paper page, in the binder's own pencil controls.
    // Seen on the iPad in landscape: with many sections the index ran past its paper, rows over the footer and off
    // the card. The list scrolls inside the card and the footer stays clear.
    @MainActor
    func testALongIndexInLandscapeScrollsInsideItsCard() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp()
        openIndex(in: app)
        for index in 1...22 {
            app.buttons["switcher-new-folder"].tap()
            let name = app.textFields["Section name, like MTX"]
            XCTAssertTrue(name.waitForExistence(timeout: 3))
            name.tap()
            name.typeText("Section \(index)")
            app.buttons["Save"].tap()
            let back = app.buttons["switcher-back"]
            XCTAssertTrue(back.waitForExistence(timeout: 3))
            back.tap()
        }
        let settings = app.buttons["switcher-settings"]
        let footerTop = settledFrame(of: settings).minY
        keepScreenshot(of: app, named: "Etch Long Index Landscape")
        let rows = app.buttons.matching(identifier: "switcher-folder")
        XCTAssertTrue(rows.allElementsBoundByIndex.contains { !$0.isHittable }, "the list is long enough here to scroll")
        // Rows past the list's edge are clipped; the one cut by the edge may reach below it (its middle can fall in the
        // gap above the footer, where nothing covers it, so it still counts as hittable), but no row starts in the footer.
        let overlapping = rows.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY >= footerTop }
        XCTAssertTrue(overlapping.isEmpty, "rows over the footer: \(overlapping.map(\.label))")
        XCTAssertLessThan(settings.frame.maxY, app.windows.firstMatch.frame.maxY, "the footer is on screen")
        settings.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings-page"].waitForExistence(timeout: 3), "the footer still answers taps")
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testIndexFooterOpensTheSettingsPage() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        openIndex(in: app)
        let settingsButton = app.buttons["switcher-settings"]
        XCTAssertTrue(settingsButton.exists, "settings sits beside import and share")
        XCTAssertEqual(settingsButton.frame.midY, app.buttons["switcher-share"].frame.midY, accuracy: 2, "on the same footer line")
        keepScreenshot(of: app, named: "Etch Index Footer Settings")
        settingsButton.tap()

        let page = app.descendants(matching: .any)["settings-page"]
        XCTAssertTrue(page.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["writing-hand-picker"].exists)
        // Test runs never sync, so no notebook goes to Etch's server from here; the section says so.
        XCTAssertTrue(app.descendants(matching: .any)["sync-unavailable"].exists, "sync is on the settings page, off in test runs")
        XCTAssertFalse(app.descendants(matching: .any)["sync-status"].exists)
        let engine = app.buttons["math-engine-picker"]
        XCTAssertTrue(engine.exists)
        // The simulator keeps settings between runs; an earlier run that stopped midway may have left Ollama chosen.
        if engine.value as? String != "Claude" {
            engine.tap()
            app.buttons["Claude"].firstMatch.tap()
        }
        XCTAssertTrue(waitForValue("Claude", of: engine, timeout: 3))
        XCTAssertTrue(app.secureTextFields["math-key-field"].exists, "the Anthropic key is typed into a secure field")
        XCTAssertFalse(app.textFields["math-ollama-url"].exists, "the Mac's address is only asked for with Ollama")
        keepScreenshot(of: app, named: "Etch Settings Page")

        engine.tap()
        app.buttons["Ollama"].firstMatch.tap()
        XCTAssertTrue(waitForValue("Ollama", of: engine, timeout: 3))
        let address = app.textFields["math-ollama-url"]
        XCTAssertTrue(address.waitForExistence(timeout: 3))
        address.tap()
        address.typeText("http://192.168.1.4")
        XCTAssertTrue(app.staticTexts["Use the Mac's Tailscale name (….ts.net) or an https address."].waitForExistence(timeout: 2),
                      "an address that can't be used says so")
        address.clearAndType("mac.tail1234.ts.net")
        XCTAssertTrue(app.textFields["math-ollama-model"].exists)
        XCTAssertTrue(app.secureTextFields["math-key-field"].exists, "the tunnel token is a secure field too")
        keepScreenshot(of: app, named: "Etch Settings Ollama")

        // A toggle trait, so it may surface as a switch rather than a button.
        let diagnostics = app.descendants(matching: .any)["gesture-diagnostics-toggle"]
        for _ in 0..<6 where !(diagnostics.exists && diagnostics.isHittable) { app.swipeUp() }
        let wasOn = diagnostics.value as? String
        diagnostics.tap()
        XCTAssertTrue(predicateWait(timeout: 2) { diagnostics.value as? String != wasOn }, "the pencilled box toggles")
        keepScreenshot(of: app, named: "Etch Settings Diagnostics")
        diagnostics.tap()

        app.buttons["settings-done"].tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 3))
        // Saved where the math readers look: reopening shows Ollama and the address.
        app.buttons["switcher-settings"].tap()
        XCTAssertTrue(page.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForValue("Ollama", of: engine, timeout: 3))
        XCTAssertEqual(app.textFields["math-ollama-url"].value as? String, "mac.tail1234.ts.net")

        // Back to how the other tests expect the simulator.
        app.textFields["math-ollama-url"].clearAndType("")
        engine.tap()
        app.buttons["Gemini"].firstMatch.tap()
        XCTAssertTrue(waitForValue("Gemini", of: engine, timeout: 3))
        XCTAssertTrue(app.textFields["math-gemini-model"].waitForExistence(timeout: 3), "Gemini's model can be changed")
        XCTAssertTrue(app.secureTextFields["math-key-field"].exists, "the Gemini key is a secure field")
        XCTAssertFalse(app.textFields["math-ollama-url"].exists)
        keepScreenshot(of: app, named: "Etch Settings Gemini")
        engine.tap()
        app.buttons["Claude"].firstMatch.tap()
        XCTAssertTrue(waitForValue("Claude", of: engine, timeout: 3))
        app.buttons["settings-done"].tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 3))
    }

    // A colored section letters its notebooks' names in its ink in the index.
    @MainActor
    func testColoredSectionLettersItsNotebooksInItsInk() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        createNotebook(named: "Lab", in: app)
        XCTAssertTrue(waitForLabel(binderTitle("Lab"), of: app.buttons["binder-title"], timeout: 5))

        openIndex(in: app)
        app.buttons["switcher-new-folder"].tap()
        let folderName = app.textFields["Section name, like MTX"]
        XCTAssertTrue(folderName.waitForExistence(timeout: 3))
        folderName.tap()
        folderName.typeText("Physics")
        app.buttons["Save"].tap()
        XCTAssertTrue(waitForLabel("New notebook in Physics", of: app.buttons["switcher-new-notebook"], timeout: 3))
        app.buttons["switcher-back"].tap()

        sectionRow("Loose sheets", in: app).tap()
        let lab = notebookRow("Lab", in: app)
        XCTAssertTrue(lab.waitForExistence(timeout: 3))
        lab.press(forDuration: 1.0)
        app.buttons["Move to Section"].tap()
        app.buttons["Physics"].firstMatch.tap()
        XCTAssertTrue(lab.waitForNonExistence(timeout: 3))
        app.buttons["switcher-back"].tap()

        let physics = sectionRow("Physics", in: app)
        XCTAssertTrue(physics.waitForExistence(timeout: 3))
        physics.tap()
        XCTAssertTrue(lab.waitForExistence(timeout: 3))
        XCTAssertEqual(redPixelCount(in: lab.frame), 0, "an uncolored section keeps graphite names")
        app.buttons["switcher-back"].tap()

        physics.press(forDuration: 1.0)
        app.buttons["Color"].tap()
        let red = app.buttons["Red"].firstMatch
        XCTAssertTrue(red.waitForExistence(timeout: 3), "the section's color menu offers the island's inks")
        XCTAssertTrue(app.buttons["Teal"].firstMatch.exists && app.buttons["Burgundy"].firstMatch.exists, "and more calm inks after them")
        keepScreenshot(of: app, named: "Etch Section Color Menu")
        red.tap()
        XCTAssertTrue(predicateWait(timeout: 3) { self.redPixelCount(in: physics.frame) > 20 }, "the section's own name takes its ink")

        physics.tap()
        XCTAssertTrue(lab.waitForExistence(timeout: 3))
        XCTAssertTrue(predicateWait(timeout: 3) { self.redPixelCount(in: lab.frame) > 20 }, "its notebook's name is lettered in red")
        keepScreenshot(of: app, named: "Etch Colored Section")

        // Search finds it lettered the same way.
        app.buttons["switcher-back"].tap()
        let search = app.textFields["switcher-search"]
        search.tap()
        search.typeText("lab")
        XCTAssertTrue(lab.waitForExistence(timeout: 3))
        XCTAssertTrue(predicateWait(timeout: 3) { self.redPixelCount(in: lab.frame) > 20 }, "search results keep the color")
        app.buttons["Clear search"].tap()

        physics.press(forDuration: 1.0)
        app.buttons["Color"].tap()
        app.buttons["No Color"].firstMatch.tap()
        XCTAssertTrue(predicateWait(timeout: 3) { self.redPixelCount(in: physics.frame) == 0 }, "no color goes back to graphite")
    }

    // Red-ink pixels (not graphite or the blue pencil) in `rect`, in screen points.
    private func redPixelCount(in rect: CGRect) -> Int {
        let image = XCUIScreen.main.screenshot().image
        guard let cgImage = image.cgImage, !rect.isEmpty else { return 0 }
        let scale = CGFloat(cgImage.width) / image.size.width
        let pixelRect = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        guard let cropped = cgImage.cropping(to: pixelRect) else { return 0 }
        let width = cropped.width, height = cropped.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[index]), green = Int(pixels[index + 1]), blue = Int(pixels[index + 2])
            if red > 140, red - green > 70, red - blue > 70 { count += 1 }
        }
        return count
    }

    // Presses the selection bar's fan button, slides to option `index` of the `count` fanned upward, and lets go.
    @MainActor
    private func pickFromSelectionFan(_ index: Int, of count: Int = 3, button identifier: String = "selection-fan-button", in app: XCUIApplication) {
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 3), "the selection bar's fan button")
        // As IslandInkFan lays them out: spaced pi / 5.5 apart, centred on straight up.
        let spacing = Double.pi / 5.5
        let angle = -Double.pi / 2 - spacing * Double(count - 1) / 2 + spacing * Double(index)
        let start = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.6, thenDragTo: start.withOffset(CGVector(dx: 100 * cos(angle), dy: 100 * sin(angle))),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    // The element's frame once two reads 0.2 s apart agree, so a measurement doesn't catch it mid-animation.
    @MainActor
    private func settledFrame(of element: XCUIElement) -> CGRect {
        var last: CGRect?
        _ = predicateWait(timeout: 3) {
            let now = element.frame
            defer { last = now }
            return now == last && !now.isEmpty
        }
        return element.frame
    }

    // A red ink pixel somewhere along a short horizontal run (in screen points) of a screenshot.
    private func hasRedInk(along xs: ClosedRange<CGFloat>, y: CGFloat, in image: UIImage) -> Bool {
        stride(from: xs.lowerBound, through: xs.upperBound, by: 1).contains { x in
            let pixel = color(at: CGPoint(x: x, y: y), in: image)
            return pixel.red > 140 && pixel.green < 110 && pixel.blue < 110
        }
    }

    // Looks for a dark pixel within a few points of `point` (in screen points) in a screenshot.
    private func hasInk(near point: CGPoint, in image: UIImage, radius: Int = 8) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let scale = CGFloat(cgImage.width) / image.size.width
        let size = radius * 2 + 1
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            let x = point.x * scale - CGFloat(radius), y = CGFloat(cgImage.height) - point.y * scale - CGFloat(radius) - 1
            context.draw(cgImage, in: CGRect(x: -x, y: -y, width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
            return true
        }
        guard drawn else { return false }
        return stride(from: 0, to: pixels.count, by: 4).contains { pixels[$0] < 90 && pixels[$0 + 1] < 90 && pixels[$0 + 2] < 90 }
    }

    private func color(at point: CGPoint, in image: UIImage) -> (red: UInt8, green: UInt8, blue: UInt8) {
        guard let cgImage = image.cgImage else { return (0, 0, 0) }
        let scale = CGFloat(cgImage.width) / image.size.width
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(cgImage, in: CGRect(x: -point.x * scale, y: -(CGFloat(cgImage.height) - point.y * scale - 1), width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        return (pixel[0], pixel[1], pixel[2])
    }

    // Dark pixels inside `rect` (in screen points) of a screenshot.
    private func darkPixelCount(in image: UIImage, rect: CGRect) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let scale = CGFloat(cgImage.width) / image.size.width
        let width = Int(rect.width * scale), height = Int(rect.height * scale)
        guard width > 0, height > 0 else { return 0 }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            let x = rect.minX * scale, y = CGFloat(cgImage.height) - rect.maxY * scale
            context.draw(cgImage, in: CGRect(x: -x, y: -y, width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
            return true
        }
        guard drawn else { return 0 }
        return stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] < 90 && pixels[$0 + 1] < 90 && pixels[$0 + 2] < 90 }.count
    }

    // Finds the cream paper along the middle row of a screenshot and returns the empty margin on each side in pixels.
    private func paperGutters(in image: UIImage) -> (left: Int, right: Int)? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        var row = [UInt8](repeating: 0, count: width * 4)
        let drawn = row.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            // A quarter of the way down, above the tool rail, whose light background would read as paper.
            context.draw(cgImage, in: CGRect(x: 0, y: -CGFloat(cgImage.height * 3 / 4), width: CGFloat(width), height: CGFloat(cgImage.height)))
            return true
        }
        guard drawn else { return nil }
        // Paper averages about 242 and the desk about 229; both carry grain, so each column is judged by the median of
        // its neighbours rather than by one speck.
        let luminance = (0..<width).map { x in (Int(row[x * 4]) + Int(row[x * 4 + 1]) + Int(row[x * 4 + 2])) / 3 }
        let paper = (0..<width).filter { x in
            let window = luminance[max(0, x - 2)...min(width - 1, x + 2)].sorted()
            return window[window.count / 2] > 236
        }
        guard let first = paper.first, let last = paper.last else { return nil }
        return (first, width - 1 - last)
    }

    // The canvas -EtchSeedCanvas opened at launch.
    @MainActor
    @discardableResult
    private func openSeededCanvas(_ name: String, in app: XCUIApplication, atTestView: Bool = false) -> XCUIElement {
        let workspace = app.otherElements["notebook-canvas-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForLabel(binderTitle(name), of: app.buttons["binder-title"], timeout: 8))
        // The test zoom or center lands after the canvas's first real layout, which nothing on screen reports.
        if atTestView { sleep(2) }
        return workspace
    }

    // Ink under the finger a quarter, half and three quarters along a stroke drawn in the workspace's `frame`.
    @MainActor
    private func assertInkUnder(_ stroke: (CGVector, CGVector), in frame: CGRect, stroke number: Int) {
        let points = [0.25, 0.5, 0.75].map { along in
            CGPoint(x: frame.minX + frame.width * (stroke.0.dx + (stroke.1.dx - stroke.0.dx) * along),
                    y: frame.minY + frame.height * (stroke.0.dy + (stroke.1.dy - stroke.0.dy) * along))
        }
        var missing: [CGPoint] = []
        let drawn = predicateWait(timeout: 3) {
            let shot = XCUIScreen.main.screenshot().image
            missing = points.filter { !self.hasInk(near: $0, in: shot, radius: 10) }
            return missing.isEmpty
        }
        XCTAssertTrue(drawn, "stroke \(number): no ink under the finger at \(missing)")
    }
}
