import XCTest

// Shared by every UI test file: one launch with the options that differ between them, and the waits and index steps
// they all take.
extension XCTestCase {
    // An empty library under its own root (or `root`, to relaunch onto one), a right-handed writer with a black pen,
    // diagnostics on, motion still, and the island and recent inks reset.
    @MainActor
    func launchApp(
        hasCompletedInkGuide: Bool = true,
        syntheticGesture: String? = nil,
        root: String? = nil,
        fingerDrawing: Bool = false,
        zoom: Double? = nil,
        canvasCenter: String? = nil,
        sampleImport: Bool = false,
        seedCanvas: String? = nil,
        seedCanvasPaper: String? = nil,
        writingHand: String? = "right",
        penWidth: String = "7",
        extraArguments: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = root ?? "EtchUITests-\(UUID().uuidString)"
        app.launchArguments += ["-hasCompletedInkGuide", hasCompletedInkGuide ? "YES" : "NO"]
        app.launchArguments += ["-favoriteColorIndex", "0", "-inkColor", "black", "-penWidth", penWidth, "-gestureDiagnostics", "YES",
                                "-EtchStillMotion", "YES", "-EtchResetIsland", "YES", "-EtchResetRecentInks", "YES"]
        if let syntheticGesture { app.launchArguments += ["-EtchSyntheticGesture", syntheticGesture] }
        if fingerDrawing { app.launchArguments += ["-EtchUITestFingerDrawing", "YES"] }
        if let zoom { app.launchArguments += ["-EtchUITestZoom", "\(zoom)"] }
        // Quoted so a leading minus isn't read as another argument's name.
        if let canvasCenter { app.launchArguments += ["-EtchUITestCanvasCenter", "\"\(canvasCenter)\""] }
        if sampleImport { app.launchArguments += ["-EtchSampleImport", "YES"] }
        if let seedCanvas { app.launchArguments += ["-EtchSeedCanvas", seedCanvas] }
        if let seedCanvasPaper { app.launchArguments += ["-EtchSeedCanvasPaper", seedCanvasPaper] }
        if let writingHand {
            app.launchArguments += ["-writingHand", writingHand]
        } else {
            app.launchArguments += ["-EtchResetWritingHand", "YES"]
        }
        app.launchArguments += extraArguments
        // For A/B runs from the command line: TEST_RUNNER_ETCH_UI_EXTRA="-EtchCanvasZoomOne YES".
        if let extra = ProcessInfo.processInfo.environment["ETCH_UI_EXTRA"] { app.launchArguments += extra.split(separator: " ").map(String.init) }
        app.launch()
        return app
    }

    // MARK: Screenshots

    static var keepsScreenshots: Bool { ProcessInfo.processInfo.environment["ETCH_UI_KEEP_SHOTS"] != nil }

    // Attached with the default lifetime, so a passing run drops them; TEST_RUNNER_ETCH_UI_KEEP_SHOTS=1 keeps them all,
    // after `settle` seconds for animations to finish (skipped otherwise, since nothing reads them).
    @MainActor
    func keepScreenshot(of app: XCUIApplication, named name: String, settle: TimeInterval = 0) {
        let keeps = Self.keepsScreenshots
        if keeps, settle > 0 { Thread.sleep(forTimeInterval: settle) }
        // The whole screen: an app screenshot on a rotated iPad simulator comes back cropped with a black band.
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        if keeps { attachment.lifetime = .keepAlways }
        add(attachment)
    }

    // MARK: Waits

    @MainActor
    func predicateWait(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    func waitForLabel(_ expected: String, of element: XCUIElement, timeout: TimeInterval) -> Bool {
        wait(NSPredicate(format: "label == %@", expected), element, timeout)
    }

    func waitForValue(_ expected: String, of element: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        wait(NSPredicate(format: "value == %@", expected), element, timeout)
    }

    func waitForValue(containing expected: String, of element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        wait(NSPredicate(format: "value CONTAINS %@", expected), element, timeout)
    }

    func waitForValue(notContaining text: String, of element: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        wait(NSPredicate(format: "NOT (value CONTAINS %@)", text), element, timeout)
    }

    private func wait(_ predicate: NSPredicate, _ element: XCUIElement, _ timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    // The notebook's stroke count from the workspace's value ("Page 1 of 2, 7 strokes"), which UI test runs report.
    func strokeCount(of workspace: XCUIElement) -> Int? {
        guard let value = workspace.value as? String, let range = value.range(of: #"\d+(?= strokes)"#, options: .regularExpression) else { return nil }
        return Int(value[range])
    }

    // MARK: The ink menu

    // Opens one of the menu's dropdowns ("width-menu", "paper-menu") and taps a choice in it, which closes it.
    @MainActor
    func pickFromDropdown(_ control: String, _ choice: String, in menu: XCUIElement) {
        let button = menu.buttons[control]
        XCTAssertTrue(button.waitForExistence(timeout: 3), "\(control) is in the menu")
        button.tap()
        let option = menu.buttons[choice]
        XCTAssertTrue(option.waitForExistence(timeout: 3) && predicateWait(timeout: 3) { option.isHittable },
                      "\(control) drops out \(choice)")
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 3), "picking \(choice) closes the dropdown")
    }

    // MARK: The index

    func binderTitle(_ notebook: String) -> String {
        "\(notebook). Open the notebook index"
    }

    func notebookRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "switcher-notebook").matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    func sectionRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "switcher-folder").matching(NSPredicate(format: "label BEGINSWITH %@", "Section \(name),")).firstMatch
    }

    @MainActor
    @discardableResult
    func openIndex(in app: XCUIApplication, using opener: String = "binder-dog-ear") -> XCUIElement {
        let button = app.buttons[opener]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
        let index = app.descendants(matching: .any)["notebook-switcher"]
        XCTAssertTrue(index.waitForExistence(timeout: 3), "\(opener) opens the index")
        return index
    }

    // Makes a notebook through the index's New notebook row; a nil name keeps the sheet's suggestion.
    @MainActor
    func createNotebook(named title: String?, canvas: Bool = false, paper: String? = nil, in app: XCUIApplication) {
        let workspace = app.otherElements.matching(NSPredicate(format: "identifier IN %@", ["notebook-pages-workspace", "notebook-canvas-workspace"]))
        XCTAssertTrue(workspace.firstMatch.waitForExistence(timeout: 5))
        let index = openIndex(in: app)
        app.buttons.matching(identifier: "switcher-new-notebook").firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Notebook"].waitForExistence(timeout: 3))
        if canvas { app.buttons["notebook-layout-canvas"].tap() }
        if let paper {
            let style = app.buttons[paper].firstMatch
            XCTAssertTrue(style.waitForExistence(timeout: 3), "\(paper) paper choice")
            style.tap()
        }
        if let title {
            let name = app.textFields["new-notebook-name"]
            name.tap()
            name.typeText(title)
        }
        app.buttons["new-notebook-create"].tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 5), "making a notebook opens it")
    }

    @MainActor
    func tapCenter(of element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 2))
        let frame = element.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            .tap()
    }
}

extension XCUIElement {
    func clearAndType(_ text: String) {
        tap()
        if let current = value as? String, !current.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }

    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "isEnabled == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: self)], timeout: timeout) == .completed
    }
}
