import XCTest

final class EtchUITests: XCTestCase {
    @MainActor
    func testLibraryCommandCenterAndEditor() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = "EtchUITests-\(UUID().uuidString)"
        app.launchArguments += ["-hasCompletedInkGuide", "NO"]
        app.launch()

        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Write something"].waitForExistence(timeout: 2))
        keepScreenshot(of: app, named: "Etch First Writing Surface")

        app.buttons["Return to library"].tap()
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notebook-card"].firstMatch.exists)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
        keepScreenshot(of: app, named: "Etch Library Portrait")

        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(app.otherElements["CommandCenter"].waitForExistence(timeout: 2))
        let search = app.textFields["CommandCenterSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 2))
        if app.keyboards.buttons["Hide keyboard"].exists {
            app.keyboards.buttons["Hide keyboard"].tap()
        }
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
        search.tap()
        search.typeText("import")
        XCTAssertTrue(app.buttons.containing(.staticText, identifier: "Import PDF").firstMatch.exists)
        if app.keyboards.buttons["Hide keyboard"].exists {
            app.keyboards.buttons["Hide keyboard"].tap()
        }
        keepScreenshot(of: app, named: "Etch Command Center")
        app.typeKey(.escape, modifierFlags: [])
        if app.otherElements["CommandCenter"].exists {
            app.buttons["CommandCenterClose"].tap()
        }
        XCTAssertFalse(app.otherElements["CommandCenter"].waitForExistence(timeout: 1))

        app.buttons["notebook-card"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Browse pages"].exists)
        keepScreenshot(of: app, named: "Etch Focus Canvas Portrait")
        app.buttons["Show controls"].tap()
        XCTAssertTrue(app.buttons["Browse pages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["Drawing tool"].exists)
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

        XCTAssertTrue(app.buttons["Return to library"].waitForExistence(timeout: 5))
        app.buttons["Return to library"].tap()
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notebook-card"].firstMatch.exists)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
        keepScreenshot(of: app, named: "Etch Library Landscape")

        app.buttons["notebook-card"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "Etch Focus Canvas Landscape")
        app.buttons["Show controls"].tap()
        XCTAssertTrue(app.buttons["Browse pages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["Drawing tool"].exists)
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
