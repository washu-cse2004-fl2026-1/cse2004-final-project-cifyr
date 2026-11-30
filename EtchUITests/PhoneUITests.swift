import XCTest

// The iPhone editor wears the iPad's chrome (island, binder title, dog-ear) and a finger is the pen: it writes,
// loops select, and typed text is written in the hand and dragged. Skipped on the iPad.
final class PhoneUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone only")
    }

    @MainActor
    func testThePhoneHasTheIPadsChromeAndAFingerWrites() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(containing: ", 0 strokes", of: workspace))
        XCTAssertTrue(app.descendants(matching: .any)["tool-rail"].exists, "the island")
        XCTAssertTrue(app.descendants(matching: .any)["binder-dog-ear"].exists, "the dog-ear")
        XCTAssertFalse(app.buttons["phone-draw"].exists, "no draw mode to switch on")

        let line = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        line.press(forDuration: 0.05, thenDragTo: line.withOffset(CGVector(dx: 140, dy: 30)))
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace), "a finger writes like the Pencil: \(workspace.value ?? "nil")")
        keepScreenshot(of: app, named: "Phone Finger Writes")
        app.buttons["undo"].tap()
        XCTAssertTrue(waitForValue(containing: ", 0 strokes", of: workspace), "the island's undo takes it back")
    }

    // The tap that confirms an offer lands as a dot too on the phone; it must confirm, not cancel.
    @MainActor
    func testATapOnADrawnLineOpensTheMenu() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6))
        let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 900, thenHoldForDuration: 0)
        let label = app.buttons["ink-proposal"]
        XCTAssertTrue(label.waitForExistence(timeout: 4), "the line is offered as the menu")
        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.6)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["ink-menu"].waitForExistence(timeout: 3), "a tap on the line opens it")
        XCTAssertTrue(waitForValue(containing: ", 0 strokes", of: workspace), "no dot left behind: \(workspace.value ?? "nil")")
        keepScreenshot(of: app, named: "Phone Menu From Tap")
    }

    @MainActor
    func testAFingerHeldStillSnapsALineWithHandles() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6))
        let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 500, thenHoldForDuration: 0.8)
        XCTAssertTrue(waitForValue(containing: ", 1 strokes", of: workspace))
        XCTAssertTrue(app.descendants(matching: .any)["shape-handle-0"].waitForExistence(timeout: 3), "the snapped line offers its handles")
        keepScreenshot(of: app, named: "Phone Held Line")
    }

    @MainActor
    func testWritingFromTheLeftEdgeWritesInsteadOfOpeningTheNotebooks() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.7)).withOffset(CGVector(dx: 3, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 160, dy: 10)))
        XCTAssertFalse(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 1.5))
    }

    @MainActor
    func testCircledInkIsSelectedOnThePhone() throws {
        let app = launch(syntheticGesture: "hello")
        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 8), "the loop is read as a selection")
        XCTAssertTrue(app.buttons["Delete"].exists)
        keepScreenshot(of: app, named: "Phone Circled Ink")
    }

    @MainActor
    func testTypedTextIsWrittenSelectedAndDraggable() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(containing: ", 0 strokes", of: workspace), "starts empty: \(workspace.value ?? "nil")")

        app.buttons["phone-type"].tap()
        let field = app.textViews["phone-type-field"].exists ? app.textViews["phone-type-field"] : app.textFields["phone-type-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Hello from my phone")
        keepScreenshot(of: app, named: "Phone Composer")
        app.buttons["phone-type-write"].tap()

        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 5), "the written text comes up selected")
        let written = try XCTUnwrap(strokeCount(of: workspace))
        XCTAssertGreaterThan(written, 10, "written as strokes in the hand")
        XCTAssertTrue(app.buttons["selection-edit-text"].exists, "typed text can be edited")
        keepScreenshot(of: app, named: "Phone Typed Text Selected")

        let before = selection.frame
        let grab = selection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: 160)))
        XCTAssertTrue(predicateWait { selection.exists && selection.frame.midY > before.midY + 100 },
                      "the selection moved down: \(before) -> \(selection.frame)")
        XCTAssertEqual(strokeCount(of: workspace), written, "moving doesn't add or lose ink")
        keepScreenshot(of: app, named: "Phone Typed Text Dragged")

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 3), "a tap on the page sets it down")
        XCTAssertEqual(strokeCount(of: workspace), written, "and leaves no dot behind")
    }

    @MainActor
    func testNotebooksAndSettingsOpenFromTheDogEar() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        app.descendants(matching: .any)["binder-dog-ear"].tap()
        let switcher = app.descendants(matching: .any)["notebook-switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 3))
        keepScreenshot(of: app, named: "Phone Notebooks")
        // The list's rows reach 15 pt past the card on each side for the pencil loop; the card itself is centered.
        XCTAssertEqual(switcher.frame.midX, app.frame.midX, accuracy: 4, "centered: \(switcher.frame)")
        XCTAssertLessThanOrEqual(switcher.frame.width, app.frame.width + 32, "the list fits across the phone: \(switcher.frame)")
        app.buttons["switcher-settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync-sign-in"].waitForExistence(timeout: 5)
                      || app.descendants(matching: .any)["sync-unavailable"].exists
                      || app.descendants(matching: .any)["sync-account"].exists, "sync is reachable from the phone")
        keepScreenshot(of: app, named: "Phone Settings")
    }

    // The pen menu, its width and paper dropdowns, and the held +'s recent inks all fit across the phone.
    @MainActor
    func testThePenMenuAndItsDropdownsFitThePhone() throws {
        let app = launch(extraArguments: ["-EtchSeedRecentInks", "teal,plum,gold"])
        let controls = app.buttons["Writing controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        controls.tap()
        let menu = app.descendants(matching: .any)["ink-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        func onScreen(_ element: XCUIElement) -> Bool {
            let frame = element.frame
            return frame.minX >= 0 && frame.maxX <= app.frame.maxX && frame.minY >= 0 && frame.maxY <= app.frame.maxY
        }
        XCTAssertTrue(onScreen(menu), "the menu fits: \(menu.frame) in \(app.frame)")

        menu.buttons["width-menu"].tap()
        let widths = menu.descendants(matching: .any)["ink-menu-width"]
        XCTAssertTrue(widths.waitForExistence(timeout: 3))
        XCTAssertTrue(onScreen(widths), "the widths fit: \(widths.frame)")
        keepScreenshot(of: app, named: "Phone Width Dropdown")
        menu.buttons["2 point"].tap()
        XCTAssertTrue(waitForValue(containing: "2 point", of: controls))

        pickFromDropdown("paper-menu", "Grid paper", in: menu)
        XCTAssertTrue(waitForValue("Grid paper", of: menu.buttons["paper-menu"]))

        let more = menu.buttons["color-picker"]
        XCTAssertTrue(predicateWait(timeout: 3) { more.isHittable })
        more.press(forDuration: 1.0)
        let recents = menu.descendants(matching: .any)["ink-menu-recents"]
        XCTAssertTrue(recents.waitForExistence(timeout: 3), "holding the + shows the recent inks")
        XCTAssertTrue(onScreen(recents), "the recent inks fit: \(recents.frame)")
        keepScreenshot(of: app, named: "Phone Recent Inks")
        menu.buttons["recent-color-gold"].tap()
        XCTAssertTrue(waitForValue(containing: "Gold", of: controls))
    }

    // MARK: Helpers

    @MainActor
    private func launch(syntheticGesture: String? = nil, extraArguments: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        return launchApp(syntheticGesture: syntheticGesture, penWidth: "3.5", extraArguments: extraArguments)
    }
}
