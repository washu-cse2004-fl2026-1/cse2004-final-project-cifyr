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

        app.buttons["Gestures"].tap()
        XCTAssertTrue(app.navigationBars["Gestures"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Write with Pencil"].exists)
        XCTAssertTrue(app.staticTexts["Turn words into controls"].exists)
        XCTAssertTrue(app.staticTexts["Act on existing ink"].exists)

        let menuCard = app.staticTexts["Draw the menu"]
        for _ in 0..<3 where !menuCard.exists { app.swipeUp() }
        XCTAssertTrue(menuCard.exists)
        let shapeCard = app.staticTexts["Clean up a shape"]
        for _ in 0..<4 where !shapeCard.exists { app.swipeUp() }
        XCTAssertTrue(shapeCard.exists)

        let confirmGesture = app.staticTexts["Confirm with a finger"]
        for _ in 0..<8 where !confirmGesture.exists {
            app.swipeUp()
        }
        XCTAssertTrue(confirmGesture.exists)
        XCTAssertTrue(app.staticTexts["Add the next page"].exists)
        keepScreenshot(of: app, named: "Etch Gesture Walkthrough")
    }

    @MainActor
    func testLibraryPreviewAndNotebookFormatSelection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)

        openLibrary(in: app)
        XCTAssertTrue(app.buttons["notebook-card"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["notebook-preview"].firstMatch.waitForExistence(timeout: 2))
        XCTAssertFalse(app.otherElements["CommandCenter"].exists)
        keepScreenshot(of: app, named: "Etch Library With Previews")

        app.buttons["New Notebook"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Notebook"].waitForExistence(timeout: 2))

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
        keepScreenshot(of: app, named: "Etch Canvas Notebook")
    }

    @MainActor
    func testPagesNotebookAndLandscapeEditor() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp(hasCompletedInkGuide: true)

        openLibrary(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["notebook-preview"].firstMatch.waitForExistence(timeout: 2))
        keepScreenshot(of: app, named: "Etch Library Landscape")

        app.buttons["New Notebook"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Notebook"].waitForExistence(timeout: 2))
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
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "red")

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

    @MainActor
    func testCircledWidthSetsPenWidth() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "12 point")

        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue("Tap for 12 point", of: label), "proposal read: \(label.value ?? "nil")")
        label.tap()

        XCTAssertTrue(waitForValue(containing: "12 point", of: app.buttons["Writing controls"]))
    }

    @MainActor
    func testCircledInkBecomesMovableSelection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "hello")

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
        Thread.sleep(forTimeInterval: 1.5)
        keepScreenshot(of: app, named: "Etch Moved Selection")
        selection.tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 2), "tapping the selection lets it go")
    }

    @MainActor
    func testDrawnLineOpensMenuThatSwitchesQuickly() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@line")

        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue("Tap for menu", of: label))
        tapCenter(of: app.descendants(matching: .any)["ink-proposal-glow"], in: app)

        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        keepScreenshot(of: app, named: "Etch Drawn Menu")
        menu.buttons["Red"].tap()
        menu.buttons["12 point"].tap()
        menu.buttons["Grid paper"].tap()
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(waitForValue(containing: "Red", of: controls))
        XCTAssertTrue(waitForValue(containing: "12 point", of: controls))
        keepScreenshot(of: app, named: "Etch Menu Picks Applied")

        menu.buttons["More settings"].tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(menu.exists)
    }

    // Draws through the real PKCanvasView, so the stroke reaches the session the same way Pencil ink does on a device.
    @MainActor
    func testLineDrawnOnTheCanvasOffersTheMenu() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, fingerDrawing: true)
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

    @MainActor
    func testUndoAndRedoButtonsTakeBackAndRestoreInk() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, fingerDrawing: true)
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
    func testSidebarSwitchesNotebooksWithoutTheLibrary() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))

        app.buttons["open-switcher"].tap()
        let switcher = app.descendants(matching: .any)["notebook-switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 3))
        let rows = app.buttons.matching(identifier: "switcher-notebook")
        let before = rows.count
        app.buttons["switcher-new-notebook"].tap()
        // The sidebar asks the same questions as the library: Pages and no folder are already chosen.
        XCTAssertTrue(app.navigationBars["New Notebook"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["notebook-layout-pages"].value as? String, "Selected")
        app.buttons["new-notebook-create"].tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 3))
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))

        app.buttons["open-switcher"].tap()
        XCTAssertTrue(switcher.waitForExistence(timeout: 3))
        XCTAssertEqual(rows.count, before + 1)
        keepScreenshot(of: app, named: "Etch Notebook Sidebar")
        rows.element(boundBy: 1).tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 3))
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Library"].exists)
    }

    @MainActor
    func testSidebarGroupsNotebooksByFolder() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, sampleImport: true)
        XCTAssertTrue(app.navigationBars["Import PDF"].waitForExistence(timeout: 8))
        let newFolder = app.textFields["import-new-folder"]
        newFolder.tap()
        newFolder.typeText("Biology")
        let importButton = app.buttons["import-confirm"]
        XCTAssertTrue(importButton.waitForEnabled(timeout: 3))
        importButton.tap()
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))

        app.buttons["open-switcher"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 3))
        let folders = app.buttons.matching(identifier: "switcher-folder")
        let biology = folders["Folder Biology, 1 notebook"]
        XCTAssertTrue(biology.exists, "headers: \(folders.allElementsBoundByIndex.map(\.label))")
        XCTAssertEqual(biology.value as? String, "expanded", "the current notebook's folder starts open")
        let unfiled = folders["Not in a folder, 1 notebook"]
        XCTAssertTrue(unfiled.exists)
        // Recent only lists what no open folder shows; the unfiled group's state is remembered per device.
        XCTAssertEqual(app.staticTexts["Recent"].exists, unfiled.value as? String == "collapsed")
        sleep(1)
        keepScreenshot(of: app, named: "Etch Notebook Sidebar Folders")

        // The unfiled group's state is remembered per device, so only check that a tap flips it.
        let rows = app.buttons.matching(identifier: "switcher-notebook")
        let wasExpanded = unfiled.value as? String == "expanded"
        let before = rows.count
        unfiled.tap()
        XCTAssertEqual(unfiled.value as? String, wasExpanded ? "collapsed" : "expanded")
        // The notebook moves between its folder and Recent rather than showing twice or vanishing.
        XCTAssertEqual(rows.count, before)
        XCTAssertEqual(app.staticTexts["Recent"].exists, wasExpanded)
        if wasExpanded { unfiled.tap() }
        sleep(1)
        keepScreenshot(of: app, named: "Etch Notebook Sidebar Folders Expanded")

        rows["My First Notebook"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
    }

    @MainActor
    func testWrittenSumOffersTheAnswerAndWritesIt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@write:12+7=")
        let workspace = app.otherElements["notebook-pages-workspace"]
        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 10), "an = after a sum should offer the answer")
        XCTAssertTrue(waitForValue("Tap for 19", of: label), "offered \(label.value ?? "nil")")
        XCTAssertTrue(waitForValue(containing: "7 strokes", of: workspace), "the sum and the = stay on the page")
        keepScreenshot(of: app, named: "Etch Math Answer Offered")

        label.tap()
        XCTAssertTrue(waitForValue(containing: "9 strokes", of: workspace), "1 and 9 are written after the =")
        keepScreenshot(of: app, named: "Etch Math Answer Written")
        app.buttons["undo"].tap()
        XCTAssertTrue(waitForValue(containing: "7 strokes", of: workspace))
    }

    @MainActor
    func testTappedShapePinchesLargerAndCanBeCaptured() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@square")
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
        app.buttons["Capture"].tap()
        XCTAssertTrue(app.staticTexts["Captured"].waitForExistence(timeout: 5))
        // The capture lands beside the square, already selected, so a drag places it.
        let placed = predicateWait { selection.exists && abs(selection.frame.minX - resized.minX) > 40 }
        XCTAssertTrue(placed, "the captured picture is selected next to the original: \(selection.frame) vs \(resized)")
        sleep(1)
        keepScreenshot(of: app, named: "Etch Captured Square")

        // The overlay pads the picture's frame by 14 pt; the square's left side sits just inside the picture.
        let picture = selection.frame.insetBy(dx: 14, dy: 14)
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
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@square")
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
        sleep(1)
        let pixel = color(at: middle, in: app.screenshot().image)
        XCTAssertGreaterThan(Int(pixel.blue) - Int(pixel.red), 25, "the square is tinted blue inside: \(pixel)")
        keepScreenshot(of: app, named: "Etch Filled Square")

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Clear fill"].waitForExistence(timeout: 3), "the blue dot now clears the fill")
        app.buttons["Clear fill"].tap()
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
    }

    @MainActor
    func testFirstLaunchAsksForTheWritingHandAndMovesTheRail() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, writingHand: nil)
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
        let app = launchApp(hasCompletedInkGuide: true)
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
        let app = launchApp(hasCompletedInkGuide: true)
        let island = app.descendants(matching: .any)["tool-rail"]
        XCTAssertTrue(island.waitForExistence(timeout: 5))
        let before = island.frame
        XCTAssertGreaterThan(before.height, before.width, "upright on the side edge")
        // Dragging the pen button leaves the island where it is.
        let pen = app.buttons["Writing controls"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        pen.press(forDuration: 0.05, thenDragTo: pen.withOffset(CGVector(dx: 260, dy: -520)), withVelocity: 1600, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertEqual(island.frame, before, "only the notebooks button carries the island")

        // Grabbed by the notebooks button, it's thrown.
        let grab = app.buttons["open-switcher"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(forDuration: 0.05, thenDragTo: grab.withOffset(CGVector(dx: 260, dy: -520)), withVelocity: 1600, thenHoldForDuration: 0)
        XCTAssertTrue(predicateWait { island.frame.minY < 120 && island.frame.width > island.frame.height }, "frame: \(island.frame)")
        XCTAssertFalse(app.descendants(matching: .any)["ink-menu"].exists, "throwing the island presses nothing")
        XCTAssertFalse(app.descendants(matching: .any)["notebook-switcher"].exists, "nor opens the notebooks")
        keepScreenshot(of: app, named: "Etch Island Top")

        let undo = app.buttons["undo"]
        app.buttons["Writing controls"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["ink-menu"].waitForExistence(timeout: 3), "buttons still work after a throw")
        XCTAssertGreaterThan(app.descendants(matching: .any)["ink-menu"].frame.minY, island.frame.maxY, "the menu opens below a top island")
        XCTAssertTrue(undo.exists)
    }

    @MainActor
    func testTwoFingerTwistTurnsTheSelection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@square")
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
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@square")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace, timeout: 8))
        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let share = app.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 3))
        share.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 6) || app.collectionViews.cells.count > 0, "the share sheet opens")
        keepScreenshot(of: app, named: "Etch Share Capture")
    }

    @MainActor
    func testSwipeFromTheLeftEdgeOpensTheNotebookList() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 260, dy: 0)), withVelocity: 800, thenHoldForDuration: 0)
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 3))
    }

    // Reported on the iPad: undo a comma, write again, and the comma came back.
    @MainActor
    func testUndoneInkStaysGoneWhenWritingResumes() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, fingerDrawing: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        sleep(1)
        func draw(_ from: CGVector, _ to: CGVector) {
            let start = workspace.coordinate(withNormalizedOffset: from)
            start.press(forDuration: 0.05, thenDragTo: workspace.coordinate(withNormalizedOffset: to), withVelocity: 400, thenHoldForDuration: 0)
        }
        draw(CGVector(dx: 0.3, dy: 0.40), CGVector(dx: 0.6, dy: 0.46))
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace))
        draw(CGVector(dx: 0.62, dy: 0.47), CGVector(dx: 0.64, dy: 0.50))
        XCTAssertTrue(waitForValue(containing: ", 2 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        sleep(1)

        app.buttons["Undo"].tap()
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace), "undo takes the comma back: \(workspace.value ?? "nil")")
        sleep(1)
        draw(CGVector(dx: 0.3, dy: 0.60), CGVector(dx: 0.6, dy: 0.68))
        XCTAssertTrue(waitForValue(containing: ", 2 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        sleep(1)
        XCTAssertTrue(workspace.value.map { "\($0)".contains(", 2 strokes") } ?? false, "the comma must not come back: \(workspace.value ?? "nil")")

        app.buttons["Undo"].tap()
        app.buttons["Undo"].tap()
        XCTAssertTrue(waitForValue(containing: ", 0 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        draw(CGVector(dx: 0.3, dy: 0.75), CGVector(dx: 0.6, dy: 0.82))
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace), "value: \(workspace.value ?? "nil")")
        sleep(1)
        XCTAssertTrue(workspace.value.map { "\($0)".contains(", 1 strokes") } ?? false, "nothing undone comes back: \(workspace.value ?? "nil")")
    }

    // Reported on the iPad: zoomed into a canvas notebook, ink landed well away from the tip. The canvas asked PencilKit
    // for a texture past the GPU limit (the simulator aborted on the first stroke).
    @MainActor
    func testInkLandsUnderTheFingerInAZoomedCanvas() throws {
        XCUIDevice.shared.orientation = .portrait
        let root = "EtchUITests-\(UUID().uuidString)"
        let first = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true)
        XCTAssertTrue(first.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        openLibrary(in: first)
        first.buttons["New Notebook"].firstMatch.tap()
        first.buttons["notebook-layout-canvas"].tap()
        let name = first.textFields["new-notebook-name"]
        name.tap()
        name.typeText("Zoomed Canvas")
        first.buttons["Create"].tap()
        XCTAssertTrue(first.otherElements["notebook-canvas-workspace"].waitForExistence(timeout: 5))
        sleep(1)
        first.terminate()

        let app = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true, zoom: 3)
        let workspace = app.otherElements["notebook-canvas-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        sleep(2)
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
            sleep(1)
            let shot = XCUIScreen.main.screenshot().image
            for along in [0.25, 0.5, 0.75] {
                let point = CGPoint(
                    x: frame.minX + frame.width * (stroke.0.dx + (stroke.1.dx - stroke.0.dx) * along),
                    y: frame.minY + frame.height * (stroke.0.dy + (stroke.1.dy - stroke.0.dy) * along)
                )
                XCTAssertTrue(hasInk(near: point, in: shot, radius: 10), "stroke \(index + 1): no ink under the finger at \(along)")
            }
        }
        keepScreenshot(of: app, named: "Etch Zoomed Canvas Strokes")
    }

    // The canvas used to begin at its top-left corner; now it reaches every way, and ink drawn left of and above where
    // it began must land under the finger, stay there, and be found again by Recenter.
    @MainActor
    func testInkLandsUnderTheFingerLeftOfAndAboveTheCanvasStart() throws {
        XCUIDevice.shared.orientation = .portrait
        let root = "EtchUITests-\(UUID().uuidString)"
        let first = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true)
        createCanvasNotebook(named: "Endless Canvas", in: first)
        first.terminate()

        let app = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true, canvasCenter: "-2500,-3000")
        let workspace = app.otherElements["notebook-canvas-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        sleep(2)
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
            sleep(1)
            let shot = XCUIScreen.main.screenshot().image
            for along in [0.25, 0.5, 0.75] {
                let point = CGPoint(
                    x: frame.minX + frame.width * (stroke.0.dx + (stroke.1.dx - stroke.0.dx) * along),
                    y: frame.minY + frame.height * (stroke.0.dy + (stroke.1.dy - stroke.0.dy) * along)
                )
                XCTAssertTrue(hasInk(near: point, in: shot, radius: 10), "stroke \(index + 1): no ink under the finger at \(along)")
            }
        }
        keepScreenshot(of: app, named: "Etch Canvas Ink Above And Left")
        sleep(1)
        app.terminate()

        // Opened again at the sheet, the ink is out of sight; Recenter brings it back.
        let reopened = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true)
        let again = reopened.otherElements["notebook-canvas-workspace"]
        XCTAssertTrue(again.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue(containing: "2 strokes", of: again), "value: \(again.value ?? "nil")")
        sleep(2)
        let middle = again.frame.insetBy(dx: again.frame.width * 0.2, dy: again.frame.height * 0.2)
        XCTAssertEqual(darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle), 0, "the ink isn't on the opening sheet")
        reopened.buttons["recenter"].tap()
        XCTAssertTrue(predicateWait(timeout: 5) { self.darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle) > 50 }, "recentering shows the ink")
    }

    @MainActor
    func testRecenterBringsInkBackAfterScrollingAway() throws {
        XCUIDevice.shared.orientation = .portrait
        let root = "EtchUITests-\(UUID().uuidString)"
        let first = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true)
        let workspace = createCanvasNotebook(named: "Recenter Canvas", paper: "Grid", in: first)
        sleep(1)
        let strokes: [(CGVector, CGVector)] = [
            (CGVector(dx: 0.30, dy: 0.40), CGVector(dx: 0.70, dy: 0.50)),
            (CGVector(dx: 0.35, dy: 0.62), CGVector(dx: 0.60, dy: 0.72))
        ]
        for (index, stroke) in strokes.enumerated() {
            workspace.coordinate(withNormalizedOffset: stroke.0)
                .press(forDuration: 0.05, thenDragTo: workspace.coordinate(withNormalizedOffset: stroke.1), withVelocity: 400, thenHoldForDuration: 0)
            XCTAssertTrue(waitForValue(containing: "\(index + 1) strokes", of: workspace), "value: \(workspace.value ?? "nil")")
            sleep(1)
        }
        first.terminate()

        // Far off to the right and above, nothing is in view until Recenter.
        let app = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true, canvasCenter: "30000,-20000")
        let away = app.otherElements["notebook-canvas-workspace"]
        XCTAssertTrue(away.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForValue(containing: "2 strokes", of: away), "value: \(away.value ?? "nil")")
        sleep(2)
        let middle = away.frame.insetBy(dx: away.frame.width * 0.2, dy: away.frame.height * 0.2)
        XCTAssertEqual(darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle), 0, "no ink this far away")
        app.buttons["recenter"].tap()
        XCTAssertTrue(predicateWait(timeout: 5) { self.darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: middle) > 50 }, "recentering shows the ink")
        keepScreenshot(of: app, named: "Etch Canvas Recentered")
        app.terminate()

        // Zoomed all the way out the paper still fills the screen, and Recenter comes back in to the ink.
        let far = launchApp(hasCompletedInkGuide: true, root: root, fingerDrawing: true, zoom: 0.05)
        let farWorkspace = far.otherElements["notebook-canvas-workspace"]
        XCTAssertTrue(farWorkspace.waitForExistence(timeout: 8))
        sleep(2)
        let farShot = XCUIScreen.main.screenshot().image
        keepScreenshot(of: far, named: "Etch Canvas Zoomed Far Out")
        let gutters = paperGutters(in: farShot)
        XCTAssertNotNil(gutters, "paper under a far zoomed-out canvas")
        if let gutters { XCTAssertLessThanOrEqual(max(gutters.left, gutters.right), 2, "paper covers the screen, gutters \(gutters)") }
        far.buttons["recenter"].tap()
        let farMiddle = farWorkspace.frame.insetBy(dx: farWorkspace.frame.width * 0.2, dy: farWorkspace.frame.height * 0.2)
        XCTAssertTrue(predicateWait(timeout: 5) { self.darkPixelCount(in: XCUIScreen.main.screenshot().image, rect: farMiddle) > 50 }, "recentering zooms back in to the ink")
        sleep(1)
        keepScreenshot(of: far, named: "Etch Canvas Recentered From Far Out")
    }

    // Ink is rendered at the page's zoom, so after zooming a new stroke must still land exactly under the finger.
    @MainActor
    func testInkLandsUnderTheFingerAfterZoomingIn() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, fingerDrawing: true, zoom: 2)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        sleep(1)

        // Slanted rather than level, so it stays ink instead of being offered as the menu line.
        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 500, thenHoldForDuration: 0)
        XCTAssertTrue(waitForValue(containing: "1 strokes", of: workspace))
        sleep(1)
        let shot = app.screenshot()
        keepScreenshot(of: app, named: "Etch Zoomed Stroke")
        let frame = workspace.frame
        for fraction in [0.4, 0.5, 0.6] {
            let along = (fraction - 0.3) / 0.4
            let point = CGPoint(x: frame.minX + frame.width * fraction, y: frame.minY + frame.height * (0.5 + 0.1 * along))
            XCTAssertTrue(hasInk(near: point, in: shot.image), "no ink under the finger at \(fraction) of the way along")
        }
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

        openLibrary(in: app)
        let tourCard = app.buttons.matching(identifier: "notebook-card").matching(NSPredicate(format: "label BEGINSWITH 'Tour'")).firstMatch
        XCTAssertTrue(tourCard.waitForExistence(timeout: 5), "the tour ran in its own notebook")
    }

    @MainActor
    func testGuideStartsTheTourAndTheLastStepIsTheNotebookList() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)
        openGestureGuide(in: app)
        let start = app.buttons["start-tour-from-guide"]
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        start.tap()

        let title = app.staticTexts["tour-step-title"]
        XCTAssertTrue(waitForLabel("Loop a word to use it", of: title, timeout: 5))
        for _ in 0..<10 { app.buttons["tour-skip"].tap() }
        XCTAssertTrue(waitForLabel("Switch notebooks", of: title, timeout: 2))
        keepScreenshot(of: app, named: "Etch Tour Last Step")

        app.buttons["Notebooks"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForLabel("You're set", of: title, timeout: 4), "title: \(title.label)")
        let done = app.buttons["tour-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        keepScreenshot(of: app, named: "Etch Tour Finished")
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any)["gesture-tour"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForNonExistence(timeout: 3), "Done tidies up and goes back to writing")
    }

    @MainActor
    func testSharedPDFAsksForAFolderBeforeImporting() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, sampleImport: true)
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
        sleep(1)
        keepScreenshot(of: app, named: "Etch Imported PDF")

        openLibrary(in: app)
        XCTAssertTrue(app.staticTexts["Cell Biology Slides"].waitForExistence(timeout: 5))
        XCTAssertTrue(folderRow("Biology", in: app).exists, "the folder was created")
    }

    @MainActor
    func testGuideOpensThePracticePage() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)
        openGestureGuide(in: app)
        let practice = app.buttons["open-practice"]
        XCTAssertTrue(practice.waitForExistence(timeout: 3))
        practice.tap()
        XCTAssertTrue(practice.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        sleep(1)
        keepScreenshot(of: app, named: "Etch Practice Page")

        openLibrary(in: app)
        XCTAssertTrue(app.staticTexts["Practice"].waitForExistence(timeout: 5), "the practice notebook is in the library")
    }

    @MainActor
    func testLoopOnAPDFPageCapturesThatArea() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@area", sampleImport: true)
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
        XCTAssertTrue(app.buttons["Capture"].exists)
        XCTAssertTrue(app.buttons["Copy"].exists)
        XCTAssertTrue(app.buttons["Share"].exists)
        XCTAssertFalse(app.buttons["Delete"].exists, "an area has nothing to delete")
        keepScreenshot(of: app, named: "Etch PDF Area Selected")

        let area = selection.frame
        app.buttons["Capture"].tap()
        XCTAssertTrue(app.staticTexts["Captured"].waitForExistence(timeout: 5))
        let placed = predicateWait { selection.exists && abs(selection.frame.minX - area.minX) + abs(selection.frame.minY - area.minY) > 40 }
        XCTAssertTrue(placed, "the captured picture is placed and selected beside the area: \(selection.frame) vs \(area)")
        XCTAssertTrue(app.buttons["Delete"].exists, "the placed picture can be deleted")
        keepScreenshot(of: app, named: "Etch PDF Area Captured")
    }

    @MainActor
    func testHoldingThePenButtonFansInksToSlideTo() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValue(containing: "Black", of: controls))

        // The fan opens toward the middle of the screen; red sits just past the middle of its four inks.
        let button = CGPoint(x: controls.frame.midX, y: controls.frame.midY)
        let facing = atan2(app.frame.midY - button.y, app.frame.midX - button.x)
        let red = facing + .pi / 5.5 * 0.5
        let start = controls.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let target = start.withOffset(CGVector(dx: 120 * cos(red), dy: 120 * sin(red)))
        start.press(forDuration: 0.7, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitForValue(containing: "Red", of: controls), "sliding to red and letting go picks it: \(controls.value ?? "nil")")
        XCTAssertFalse(app.descendants(matching: .any)["ink-menu"].exists, "a hold doesn't open the menu")
        XCTAssertFalse(app.descendants(matching: .any)["ink-fan-red"].exists, "the fan closes")

        // A slide that lets go still close to the button opens the fan but picks nothing, nor opens the menu.
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 20, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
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

    @MainActor
    func testToolGlyphOpensTheSameMenu() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp(hasCompletedInkGuide: true)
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

    @MainActor
    func testInkSurvivesForceQuitAndRelaunch() throws {
        XCUIDevice.shared.orientation = .portrait
        let root = "EtchUITests-\(UUID().uuidString)"
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "@write:keep this", root: root)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValue(containing: "strokes", of: workspace))
        let written = NSPredicate(format: "NOT (value CONTAINS %@)", " 0 strokes")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: written, evaluatedWith: workspace)], timeout: 8), .completed)
        Thread.sleep(forTimeInterval: 1.5)
        let before = workspace.value as? String
        app.terminate()

        let relaunched = launchApp(hasCompletedInkGuide: true, root: root)
        let reopened = relaunched.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        let restored = NSPredicate(format: "value == %@", before ?? "")
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation(for: restored, evaluatedWith: reopened)], timeout: 8),
            .completed,
            "before quit: \(before ?? "nil"), after relaunch: \(reopened.value ?? "nil")"
        )
    }

    // Each completed pull-and-hold adds exactly one page; a short pull adds none.
    @MainActor
    func testPullAndHoldAddsExactlyOnePageEachTime() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValue(containing: "Page 1 of 1", of: workspace))

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: 300, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(waitForValue(containing: "of 1", of: workspace), "a short pull must not add a page: \(workspace.value ?? "nil")")

        for expected in 2...3 {
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            bottom.press(forDuration: 0.05, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -620)), withVelocity: 600, thenHoldForDuration: 1.0)
            XCTAssertTrue(
                waitForValue(containing: "Page \(expected) of \(expected)", of: workspace),
                "after pull \(expected - 1): \(workspace.value ?? "nil")"
            )
        }
        Thread.sleep(forTimeInterval: 0.6)
        keepScreenshot(of: app, named: "Etch Third Page")
    }

    @MainActor
    func testRotationKeepsTheCurrentPage() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: true)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        for expected in 2...3 {
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            bottom.press(forDuration: 0.05, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -620)), withVelocity: 600, thenHoldForDuration: 1.0)
            XCTAssertTrue(waitForValue(containing: "Page \(expected) of \(expected)", of: workspace))
        }

        // A middle page is the real test: the last page survives a resize just by clamping.
        app.buttons["Writing controls"].tap()
        app.descendants(matching: .any)["ink-menu"].buttons["More settings"].tap()
        let pageTwo = app.staticTexts["Page 2"]
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 3))
        let form = app.collectionViews.firstMatch
        for _ in 0..<8 where !pageTwo.isHittable {
            (form.exists ? form : app.navigationBars.firstMatch).swipeUp()
        }
        pageTwo.tap()
        XCTAssertTrue(waitForValue(containing: "Page 2 of 3", of: workspace))

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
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
        let app = launchApp(hasCompletedInkGuide: true, syntheticGesture: "blue")
        // The first notebook also receives the synthetic ink; leaving it keeps that loop as plain ink.
        openLibrary(in: app)
        app.buttons["New Notebook"].firstMatch.tap()
        app.buttons["notebook-layout-canvas"].tap()
        let name = app.textFields["new-notebook-name"]
        name.tap()
        name.typeText("Canvas Gestures")
        app.buttons["Create"].tap()
        XCTAssertTrue(app.otherElements["notebook-canvas-workspace"].waitForExistence(timeout: 5))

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
        let app = launchApp(hasCompletedInkGuide: true)
        openLibrary(in: app)

        app.buttons["New Folder"].tap()
        let folderName = app.textFields["Folder name"]
        XCTAssertTrue(folderName.waitForExistence(timeout: 3))
        folderName.typeText("Physics")
        app.buttons["Save"].tap()
        let physics = folderRow("Physics", in: app)
        XCTAssertTrue(physics.waitForExistence(timeout: 3))
        XCTAssertEqual(physics.value as? String, "0 notebooks")

        let card = app.buttons["notebook-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        card.press(forDuration: 1.0)
        app.buttons["Rename"].tap()
        let notebookName = app.textFields["Notebook name"]
        XCTAssertTrue(notebookName.waitForExistence(timeout: 3))
        notebookName.clearAndType("Lab Notes")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Lab Notes"].waitForExistence(timeout: 3))

        card.press(forDuration: 1.0)
        app.buttons["Move to Folder"].tap()
        app.buttons["Physics"].firstMatch.tap()
        physics.tap()
        XCTAssertTrue(app.staticTexts["Lab Notes"].waitForExistence(timeout: 3), "moved notebook shows inside its folder")
        XCTAssertEqual(physics.value as? String, "1 notebook")

        app.buttons["folder-options"].tap()
        app.buttons["Rename Folder"].tap()
        let renamed = app.textFields["Folder name"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 3))
        renamed.clearAndType("Mechanics")
        app.buttons["Save"].tap()
        let mechanics = folderRow("Mechanics", in: app)
        XCTAssertTrue(mechanics.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Mechanics"].exists, "the folder's title follows the rename")

        // Deleting a folder keeps what was in it.
        let library = app.buttons["library-all"]
        let before = library.value as? String
        mechanics.press(forDuration: 1.0)
        app.buttons["Delete Folder"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Its notebook stays in your library. Nothing inside is deleted."].waitForExistence(timeout: 3), "deleting a folder asks first")
        app.buttons["Delete Folder"].firstMatch.tap()
        XCTAssertTrue(mechanics.waitForNonExistence(timeout: 3))
        XCTAssertEqual(library.value as? String, before, "no notebook went with the folder")
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 3), "the view leaves the deleted folder")

        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("zzz")
        XCTAssertFalse(app.buttons["notebook-card"].firstMatch.waitForExistence(timeout: 1))
        search.buttons.firstMatch.tap()
        search.tap()
        search.typeText("lab")
        XCTAssertTrue(app.buttons["notebook-card"].firstMatch.waitForExistence(timeout: 2))
        keepScreenshot(of: app, named: "Etch Library Search")

        app.buttons["notebook-card"].firstMatch.press(forDuration: 1.0)
        app.buttons["Delete"].tap()
        let confirm = app.buttons["Delete Notebook"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "delete must ask first")
        confirm.tap()
        XCTAssertTrue(app.buttons["notebook-card"].firstMatch.waitForNonExistence(timeout: 3))
    }

    @MainActor
    private func launchApp(
        hasCompletedInkGuide: Bool,
        syntheticGesture: String? = nil,
        root: String? = nil,
        fingerDrawing: Bool = false,
        zoom: Double? = nil,
        canvasCenter: String? = nil,
        sampleImport: Bool = false,
        writingHand: String? = "right"
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = root ?? "EtchUITests-\(UUID().uuidString)"
        app.launchArguments += ["-hasCompletedInkGuide", hasCompletedInkGuide ? "YES" : "NO"]
        app.launchArguments += ["-favoriteColorIndex", "0", "-inkColor", "black", "-penWidth", "7", "-gestureDiagnostics", "YES", "-EtchStillMotion", "YES", "-EtchResetIsland", "YES"]
        if let syntheticGesture { app.launchArguments += ["-EtchSyntheticGesture", syntheticGesture] }
        if fingerDrawing { app.launchArguments += ["-EtchUITestFingerDrawing", "YES"] }
        if let zoom { app.launchArguments += ["-EtchUITestZoom", "\(zoom)"] }
        // Quoted so a leading minus isn't read as another argument's name.
        if let canvasCenter { app.launchArguments += ["-EtchUITestCanvasCenter", "\"\(canvasCenter)\""] }
        if sampleImport { app.launchArguments += ["-EtchSampleImport", "YES"] }
        if let writingHand {
            app.launchArguments += ["-writingHand", writingHand]
        } else {
            app.launchArguments += ["-EtchResetWritingHand", "YES"]
        }
        app.launch()
        return app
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

    @MainActor
    @discardableResult
    private func createCanvasNotebook(named title: String, paper: String? = nil, in app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        openLibrary(in: app)
        app.buttons["New Notebook"].firstMatch.tap()
        app.buttons["notebook-layout-canvas"].tap()
        if let paper {
            let style = app.buttons[paper].firstMatch
            XCTAssertTrue(style.waitForExistence(timeout: 3), "\(paper) paper choice")
            style.tap()
        }
        let name = app.textFields["new-notebook-name"]
        name.tap()
        name.typeText(title)
        app.buttons["Create"].tap()
        let workspace = app.otherElements["notebook-canvas-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        sleep(1)
        return workspace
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
        let paper = (0..<width).filter { x in
            row[x * 4] > 245 && row[x * 4 + 1] > 240 && row[x * 4 + 2] > 228
        }
        guard let first = paper.first, let last = paper.last else { return nil }
        return (first, width - 1 - last)
    }

    @MainActor
    private func tapCenter(of element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 2))
        let frame = element.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            .tap()
    }

    @MainActor
    private func predicateWait(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func waitForLabel(_ expected: String, of element: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "label == %@", expected)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    private func waitForValue(_ expected: String, of element: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout) == .completed
    }

    @MainActor
    private func waitForValue(containing expected: String, of element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@", expected)
        return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout) == .completed
    }

    @MainActor
    private func openGestureGuide(in app: XCUIApplication) {
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        controls.tap()
        let item = app.descendants(matching: .any)["ink-menu"].buttons["Gestures"]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.tap()
    }

    private func folderRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "library-folder").matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    private func openLibrary(in app: XCUIApplication) {
        let notebooks = app.buttons["open-switcher"]
        XCTAssertTrue(notebooks.waitForExistence(timeout: 5))
        notebooks.tap()
        let library = app.buttons["switcher-library"]
        XCTAssertTrue(library.waitForExistence(timeout: 3))
        library.tap()
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func keepScreenshot(of app: XCUIApplication, named name: String) {
        // The whole screen: an app screenshot on a rotated iPad simulator comes back cropped with a black band.
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElement {
    func clearAndType(_ text: String) {
        tap()
        if let current = value as? String, !current.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "isEnabled == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: self)], timeout: timeout) == .completed
    }
}
