import XCTest

// The iPhone editor: typed text written in the hand and dragged, finger ink only in draw mode. Skipped on the iPad.
final class PhoneUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone only")
    }

    @MainActor
    func testTypedTextIsWrittenSelectedAndDraggable() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(valueContaining: ", 0 strokes", of: workspace), "starts empty: \(workspace.value ?? "nil")")

        app.buttons["phone-type"].tap()
        let field = app.textViews["phone-type-field"].exists ? app.textViews["phone-type-field"] : app.textFields["phone-type-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Hello from my phone")
        keep(app, "Phone Composer")
        app.buttons["phone-type-write"].tap()

        let selection = app.descendants(matching: .any)["ink-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 5), "the written text comes up selected")
        let written = try XCTUnwrap(strokeCount(of: workspace))
        XCTAssertGreaterThan(written, 10, "written as strokes in the hand")
        keep(app, "Phone Typed Text Selected")

        let before = selection.frame
        let grab = selection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: 160)))
        XCTAssertTrue(waitFor(predicate: NSPredicate { _, _ in selection.exists && selection.frame.midY > before.midY + 100 }, timeout: 5),
                      "the selection moved down: \(before) -> \(selection.frame)")
        XCTAssertEqual(strokeCount(of: workspace), written, "moving doesn't add or lose ink")
        keep(app, "Phone Typed Text Dragged")
        let moved = selection.frame

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 3), "a tap on the page sets it down")

        workspace.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: moved.minX + 6, dy: moved.midY)).tap()
        // A tap near the text's first letter may land between strokes; the middle of the block is surer.
        if !selection.waitForExistence(timeout: 2) {
            workspace.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: moved.midX, dy: moved.midY)).tap()
        }
        XCTAssertTrue(selection.waitForExistence(timeout: 3), "a tap on the text picks it up again")
        XCTAssertEqual(selection.frame.width, moved.width, accuracy: 8, "the whole typed block, not one letter")

        workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 3))
        app.buttons["phone-undo"].tap()
        app.buttons["phone-undo"].tap()
        XCTAssertTrue(waitFor(valueContaining: ", 0 strokes", of: workspace), "undo takes back the move, then the text: \(workspace.value ?? "nil")")
    }

    @MainActor
    func testAFingerDrawsOnlyInDrawMode() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(valueContaining: ", 0 strokes", of: workspace))

        let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 20)))
        sleep(1)
        XCTAssertEqual(strokeCount(of: workspace), 0, "reading: a finger doesn't write")

        app.buttons["phone-draw"].tap()
        XCTAssertTrue(app.buttons["phone-draw-done"].waitForExistence(timeout: 3))
        let line = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        line.press(forDuration: 0.05, thenDragTo: line.withOffset(CGVector(dx: 140, dy: 30)))
        XCTAssertTrue(waitFor(valueContaining: ", 1 strokes", of: workspace), "drawing: a finger writes: \(workspace.value ?? "nil")")
        keep(app, "Phone Finger Drawing")

        app.buttons["phone-eraser"].tap()
        let across = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.32))
        across.press(forDuration: 0.05, thenDragTo: across.withOffset(CGVector(dx: 0, dy: 120)))
        XCTAssertTrue(waitFor(valueContaining: ", 0 strokes", of: workspace), "the eraser takes it off: \(workspace.value ?? "nil")")

        app.buttons["phone-draw-done"].tap()
        XCTAssertTrue(app.buttons["phone-type"].waitForExistence(timeout: 3), "back to reading")
    }

    @MainActor
    func testNotebooksAndSettingsOpenFromTheTitle() throws {
        let app = launch()
        let workspace = app.descendants(matching: .any)["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        app.buttons["phone-notebooks"].tap()
        let switcher = app.descendants(matching: .any)["notebook-switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 3))
        keep(app, "Phone Notebooks")
        // The list's rows reach 15 pt past the card on each side for the pencil loop; the card itself is centered.
        XCTAssertEqual(switcher.frame.midX, app.frame.midX, accuracy: 4, "centered: \(switcher.frame)")
        XCTAssertLessThanOrEqual(switcher.frame.width, app.frame.width + 32, "the list fits across the phone: \(switcher.frame)")
        app.buttons["switcher-settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync-sign-in"].waitForExistence(timeout: 5)
                      || app.descendants(matching: .any)["sync-unavailable"].exists
                      || app.descendants(matching: .any)["sync-account"].exists, "sync is reachable from the phone")
        keep(app, "Phone Settings")
    }

    // MARK: Helpers

    @MainActor
    private func launch() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = "EtchUITests-\(UUID().uuidString)"
        app.launchArguments += ["-hasCompletedInkGuide", "YES", "-writingHand", "right", "-favoriteColorIndex", "0", "-inkColor", "black",
                                "-penWidth", "3.5", "-gestureDiagnostics", "YES", "-EtchStillMotion", "YES"]
        app.launch()
        return app
    }

    private func strokeCount(of workspace: XCUIElement) -> Int? {
        guard let value = workspace.value as? String, let range = value.range(of: #"\d+(?= strokes)"#, options: .regularExpression) else { return nil }
        return Int(value[range])
    }

    private func waitFor(valueContaining text: String, of element: XCUIElement, timeout: TimeInterval = 6) -> Bool {
        waitFor(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element, timeout: timeout)
    }

    private func waitFor(predicate: NSPredicate, object: Any? = nil, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: object)], timeout: timeout) == .completed
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
