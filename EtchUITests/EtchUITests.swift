import XCTest

final class EtchUITests: XCTestCase {
    @MainActor
    func testLibraryCommandCenterAndEditor() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = "EtchUITests-\(UUID().uuidString)"
        app.launch()

        XCTAssertTrue(app.staticTexts["Make space for a thought."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notebook-card"].firstMatch.exists)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
        keepScreenshot(of: app, named: "Etch Library Portrait")

        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 2))
        let search = app.textFields["Search actions"]
        XCTAssertTrue(search.exists)
        search.typeText("import")
        XCTAssertTrue(app.buttons.containing(.staticText, identifier: "Import PDF").firstMatch.exists)
        keepScreenshot(of: app, named: "Etch Command Center")
        app.buttons["Close"].tap()

        app.buttons["notebook-card"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Browse pages"].exists)
        keepScreenshot(of: app, named: "Etch Focus Canvas Portrait")
        app.buttons["Show controls"].tap()
        XCTAssertTrue(app.buttons["Browse pages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Pen"].exists)
        XCTAssertTrue(app.buttons["Hide controls"].exists)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
        keepScreenshot(of: app, named: "Etch Editor Portrait")
    }

    @MainActor
    func testLandscapeLibraryAndEditor() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = "EtchUITests-\(UUID().uuidString)"
        app.launch()

        XCTAssertTrue(app.staticTexts["Make space for a thought."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notebook-card"].firstMatch.exists)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
        keepScreenshot(of: app, named: "Etch Library Landscape")

        app.buttons["notebook-card"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "Etch Focus Canvas Landscape")
        app.buttons["Show controls"].tap()
        XCTAssertTrue(app.buttons["Browse pages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Pen"].exists)
        keepScreenshot(of: app, named: "Etch Editor Landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
