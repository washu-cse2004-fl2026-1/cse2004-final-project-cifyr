import XCTest

// The first launch's Start here notebook, reopening where the writer left off, the page editor, circled "image", and
// PDFs added to the end of a notebook.
final class PagesAndStartHereUITests: XCTestCase {
    @MainActor
    func testFirstLaunchOpensStartHereAndItsLastPageShowsHowToSwitch() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extra: ["-EtchStartHere", "YES"])
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(label: "Start here. Open the notebook index", of: app.buttons["binder-title"], timeout: 8))
        XCTAssertTrue(waitFor(valueContaining: "of 9", of: workspace, timeout: 20), "every guide page is added: \(workspace.value ?? "nil")")
        sleep(1)
        keep(app, "Etch Start Here Page 1")

        // Through the pages to the last one, about switching notebooks.
        for page in 2...9 {
            app.swipeUp(velocity: .slow)
            if page == 2 || page == 5 || page == 8 {
                sleep(1)
                keep(app, "Etch Start Here Page \(page)")
            }
        }
        for _ in 0..<16 where !(workspace.value as? String ?? "").contains("Page 9 of 9") { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(waitFor(valueContaining: "Page 9 of 9", of: workspace, timeout: 5), "value: \(workspace.value ?? "nil")")
        sleep(1)
        keep(app, "Etch Start Here Last Page")

        // What the last page teaches works: the corner opens the index with Start here and Quick Notes in it.
        app.buttons["binder-dog-ear"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["switcher-quick-notes"].exists)
        // The open notebook isn't listed as recent; it's a loose sheet.
        XCTAssertTrue(app.buttons.matching(identifier: "switcher-folder").matching(NSPredicate(format: "label == %@", "Section Loose sheets, 1 notebook")).firstMatch.exists)
    }

    @MainActor
    func testRelaunchReturnsToTheLastNotebookAndPage() throws {
        XCUIDevice.shared.orientation = .portrait
        let root = "EtchUITests-\(UUID().uuidString)"
        let app = launch(root: root)
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        createNotebook("Errands", in: app)
        for expected in 2...3 {
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            bottom.press(forDuration: 0.05, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -620)), withVelocity: 600, thenHoldForDuration: 0.3)
            XCTAssertTrue(waitFor(valueContaining: "Page \(expected) of \(expected)", of: workspace, timeout: 8))
        }
        // Back up toward the middle page and stop partway, then give the view a moment to be remembered.
        for _ in 0..<2 {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 520)), withVelocity: 300, thenHoldForDuration: 0.3)
            sleep(1)
        }
        XCTAssertTrue(waitFor(valueContaining: "Page 2 of 3", of: workspace, timeout: 5), "value: \(workspace.value ?? "nil")")
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.terminate()

        let again = launch(root: root)
        let reopened = again.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 8))
        XCTAssertTrue(waitFor(label: "Errands. Open the notebook index", of: again.buttons["binder-title"], timeout: 8), "not Quick Notes")
        XCTAssertTrue(waitFor(valueContaining: "Page 2 of 3", of: reopened, timeout: 8), "value: \(reopened.value ?? "nil")")
        keep(again, "Etch Reopened On Page 2")
    }

    @MainActor
    func testCircledImagePlacesAPhotoWhereTheWordWas() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extra: ["-EtchSyntheticGesture", "image", "-EtchSyntheticConfirm", "YES", "-EtchStubPhotoPick", "YES"])
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Image placed"].waitForExistence(timeout: 12), "the photo is placed")
        sleep(1)
        let shot = XCUIScreen.main.screenshot().image
        keep(app, "Etch Circled Image Placed")
        XCTAssertGreaterThan(skyPixels(in: shot), 2000, "the stub photo's sky shows on the page")
        XCTAssertTrue(waitFor(valueContaining: "0 strokes", of: workspace, timeout: 5), "the word and loop are gone: \(workspace.value ?? "nil")")

        // One undo takes the photo away and brings the word back.
        app.buttons["undo"].tap()
        XCTAssertTrue(predicate(timeout: 5) { self.skyPixels(in: XCUIScreen.main.screenshot().image) < 200 }, "the photo leaves")
        let written = NSPredicate(format: "NOT (value CONTAINS %@)", " 0 strokes")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: written, evaluatedWith: workspace)], timeout: 5), .completed)
    }

    @MainActor
    func testCircledPagesOpensThePageEditor() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extra: ["-EtchSyntheticGesture", "pages", "-EtchSyntheticConfirm", "YES", "-EtchStubPDFPick", "YES",
                                 "-EtchStubPhotoPick", "YES"])
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 8))
        let editor = app.descendants(matching: .any)["page-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12), "the page editor opens")
        let pages = app.descendants(matching: .any).matching(identifier: "page-editor-page")
        XCTAssertEqual(pages.count, 1)

        app.buttons["page-editor-add"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.count == 2 })
        // A PDF with a wide and a tall page goes after the chosen page, each in its own shape.
        app.buttons["page-editor-pdf"].tap()
        XCTAssertTrue(predicate(timeout: 8) { pages.count == 4 })
        app.buttons["page-editor-picture"].tap()
        XCTAssertTrue(app.staticTexts["Picture behind the page"].waitForExistence(timeout: 8))
        sleep(2)
        keep(app, "Etch Page Editor")

        // Move the chosen page to the front, then delete it and undo.
        let chosen = pages.matching(NSPredicate(format: "selected == true")).firstMatch
        XCTAssertTrue(chosen.exists)
        XCTAssertEqual(chosen.label, "Page 3", "the PDF's first page is chosen")
        for _ in 0..<2 { app.buttons["page-editor-earlier"].tap() }
        XCTAssertTrue(predicate(timeout: 5) { pages.matching(NSPredicate(format: "selected == true")).firstMatch.label == "Page 1" })
        XCTAssertEqual(pages.element(boundBy: 0).value as? String, "picture")
        app.buttons["page-editor-delete"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.count == 3 })
        app.buttons["page-editor-undo"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.count == 4 })
        XCTAssertEqual(pages.element(boundBy: 0).value as? String, "picture", "undo puts the page back where it was")

        // Asked for on the iPad: a reorder and a paper change can be taken back too. A second tap on the chosen page
        // opens it, so only a page not yet chosen is tapped.
        func choose(_ index: Int) {
            let page = pages.element(boundBy: index)
            if !page.isSelected { page.tap() }
            XCTAssertTrue(predicate(timeout: 3) { page.isSelected })
        }
        choose(0)
        app.buttons["page-editor-later"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.element(boundBy: 1).value as? String == "picture" })
        app.buttons["page-editor-undo"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.element(boundBy: 0).value as? String == "picture" }, "the move is undone")
        choose(1)
        let paperBefore = pages.element(boundBy: 1).value as? String
        app.buttons["page-editor-paper"].tap()
        let grid = app.buttons["page-editor-paper-\(paperBefore == "grid" ? "ruled" : "grid")"]
        XCTAssertTrue(grid.waitForExistence(timeout: 3))
        grid.tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.element(boundBy: 1).value as? String != paperBefore })
        app.buttons["page-editor-undo"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.element(boundBy: 1).value as? String == paperBefore }, "the paper is back to \(paperBefore ?? "?")")

        // Tapping the chosen page again goes to it: the tall PDF page, last.
        pages.element(boundBy: 3).tap()
        pages.element(boundBy: 3).tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitFor(valueContaining: "Page 4 of 4", of: workspace, timeout: 5), "value: \(workspace.value ?? "nil")")
        sleep(1)
        keep(app, "Etch Tall PDF Page")
    }

    // A slip on "plain" or "picture" over a PDF page would otherwise lose the slide from it for good.
    @MainActor
    func testAPDFSlideTakenOffOrCoveredCanBeUndone() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extra: ["-EtchSyntheticGesture", "pages", "-EtchSyntheticConfirm", "YES", "-EtchStubPDFPick", "YES",
                                 "-EtchStubPhotoPick", "YES"])
        let editor = app.descendants(matching: .any)["page-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12), "the page editor opens")
        let pages = app.descendants(matching: .any).matching(identifier: "page-editor-page")
        app.buttons["page-editor-pdf"].tap()
        XCTAssertTrue(predicate(timeout: 8) { pages.count == 3 })
        let slide = pages.matching(NSPredicate(format: "selected == true")).firstMatch
        XCTAssertEqual(slide.value as? String, "pdf", "the PDF's first page is chosen")
        let label = slide.label

        app.buttons["page-editor-plain"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String != "pdf" })
        XCTAssertTrue(app.buttons["page-editor-undo"].waitForExistence(timeout: 3), "taking the slide off can be undone")
        app.buttons["page-editor-undo"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String == "pdf" })

        app.buttons["page-editor-picture"].tap()
        XCTAssertTrue(app.staticTexts["Picture behind the page"].waitForExistence(timeout: 8))
        XCTAssertEqual(pages.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String, "picture")
        XCTAssertTrue(app.buttons["page-editor-undo"].exists, "covering the slide with a picture can be undone")
        app.buttons["page-editor-undo"].tap()
        XCTAssertTrue(predicate(timeout: 5) { pages.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String == "pdf" })
        sleep(1)
        keep(app, "Etch Page Editor Slide Back")
    }

    @MainActor
    func testSharedPDFCanBeAddedToTheEndOfTheOpenNotebook() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extra: ["-EtchSampleImport", "YES"])
        let sheet = app.descendants(matching: .any)["import-pdf-sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 8))
        app.segmentedControls["import-destination"].buttons["Add to a notebook"].tap()
        let target = app.buttons.matching(identifier: "import-target-notebook").matching(NSPredicate(format: "label == %@", "Quick Notes")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 3))
        XCTAssertTrue(target.isSelected, "the open notebook is chosen")
        keep(app, "Etch Import PDF Into Notebook")
        app.buttons["import-confirm"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8))

        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(waitFor(label: "Quick Notes. Open the notebook index", of: app.buttons["binder-title"], timeout: 5))
        sleep(2)
        keep(app, "Etch PDF Added To Quick Notes")
        XCTAssertTrue(waitFor(valueContaining: "Page 2 of 4", of: workspace, timeout: 8), "shown at the first added page: \(workspace.value ?? "nil")")
        app.buttons["binder-dog-ear"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notebook-switcher"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons.matching(identifier: "switcher-notebook").count, 0, "no new notebook was made")
    }

    // MARK: Helpers

    @MainActor
    private func launch(root: String? = nil, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = root ?? "EtchUITests-\(UUID().uuidString)"
        app.launchArguments += ["-hasCompletedInkGuide", "YES", "-writingHand", "right", "-favoriteColorIndex", "0", "-inkColor", "black",
                                "-penWidth", "7", "-gestureDiagnostics", "YES", "-EtchStillMotion", "YES", "-EtchResetIsland", "YES"]
        app.launchArguments += extra
        app.launch()
        return app
    }

    @MainActor
    private func createNotebook(_ name: String, in app: XCUIApplication) {
        app.buttons["binder-dog-ear"].tap()
        let switcher = app.descendants(matching: .any)["notebook-switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 3))
        app.buttons["switcher-new-notebook"].tap()
        let field = app.textFields["new-notebook-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText(name)
        app.buttons["new-notebook-create"].tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitFor(label: "\(name). Open the notebook index", of: app.buttons["binder-title"], timeout: 5))
    }

    private func waitFor(label: String, of element: XCUIElement, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)], timeout: timeout) == .completed
    }

    private func waitFor(valueContaining text: String, of element: XCUIElement, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)], timeout: timeout) == .completed
    }

    private func predicate(timeout: TimeInterval, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    // Pixels the color of the stub photo's sky (PickedImage.stubPhoto), counted on a quarter-size RGBA copy.
    private func skyPixels(in image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let width = cgImage.width / 4, height = cgImage.height / 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[index]), green = Int(pixels[index + 1]), blue = Int(pixels[index + 2])
            if abs(red - 140) < 16, abs(green - 184) < 16, abs(blue - 219) < 16 { count += 1 }
        }
        return count
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
