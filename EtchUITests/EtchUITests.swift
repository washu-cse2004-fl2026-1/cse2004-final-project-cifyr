import XCTest

final class EtchUITests: XCTestCase {
    @MainActor
    func testFirstRunEditorUsesInkFirstSurface() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(hasCompletedInkGuide: false)

        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["ink-gesture-guide"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Return to library"].exists)
        XCTAssertTrue(app.buttons["Gesture guide"].exists)
        XCTAssertFalse(app.otherElements["CommandCenter"].exists)
        XCTAssertFalse(app.buttons["command-center-button"].exists)
        XCTAssertFalse(app.buttons["show-controls"].exists)
        XCTAssertFalse(app.buttons["Browse pages"].exists)
        keepScreenshot(of: app, named: "Etch Ink First Editor")

        app.buttons["Open gesture walkthrough"].tap()
        XCTAssertTrue(app.navigationBars["Etch gestures"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Write with Pencil"].exists)
        XCTAssertTrue(app.staticTexts["Turn words into controls"].exists)
        XCTAssertTrue(app.staticTexts["Act on existing ink"].exists)

        let addPageGesture = app.staticTexts["Add the next page"]
        for _ in 0..<6 where !addPageGesture.exists {
            app.swipeUp()
        }
        XCTAssertTrue(addPageGesture.exists)
        XCTAssertTrue(app.staticTexts["Confirm with a finger"].exists)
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

        let name = app.textFields["Untitled Notebook"]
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

        let name = app.textFields["Untitled Notebook"]
        name.tap()
        name.typeText("Paged Notes")
        app.buttons["Create"].tap()

        XCTAssertTrue(app.otherElements["notebook-pages-workspace"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["notebook-canvas-workspace"].exists)
        XCTAssertTrue(app.buttons["Return to library"].exists)
        XCTAssertFalse(app.buttons["show-controls"].exists)
        XCTAssertFalse(app.buttons["Browse pages"].exists)
        keepScreenshot(of: app, named: "Etch Pages Editor Landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func launchApp(hasCompletedInkGuide: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = "EtchUITests-\(UUID().uuidString)"
        app.launchArguments += ["-hasCompletedInkGuide", hasCompletedInkGuide ? "YES" : "NO"]
        app.launch()
        return app
    }

    @MainActor
    private func openLibrary(in app: XCUIApplication) {
        let returnButton = app.buttons["Return to library"]
        XCTAssertTrue(returnButton.waitForExistence(timeout: 5))
        returnButton.tap()
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
