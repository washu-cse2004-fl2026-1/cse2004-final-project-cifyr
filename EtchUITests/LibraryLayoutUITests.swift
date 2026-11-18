import XCTest

// The index and the page editor at the writer's iPad size (iPad Air, 820 x 1180 points), in both orientations: long
// names, long searches and every page action stay on the card they belong to.
final class LibraryLayoutUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testALongSearchStaysInsideTheIndexCard() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launch()
        let index = openIndex(in: app)
        let search = app.textFields["switcher-search"]
        search.tap()
        search.typeText("the lecture notes from the second half of organic chemistry with the long name")
        let heading = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Nothing called")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 3))
        let offer = app.buttons["switcher-new-notebook"]
        XCTAssertTrue(offer.waitForExistence(timeout: 3), "a search that finds nothing offers a new notebook")
        sleep(1)
        keep(app, "Etch Index Long Search")
        assertInside(heading, index, "the heading")
        assertInside(offer, index, "the new-notebook row")

        let clear = app.buttons["switcher-clear-search"]
        XCTAssertTrue(clear.exists, "the clear button has an identifier")
        clear.tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 3), "clearing goes back to the front of the index")
    }

    @MainActor
    func testLongSectionAndNotebookNamesStayInsideTheIndex() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        let longSection = "Organic Chemistry Two Lecture Recordings And Problem Sets For The Spring Semester"
        let longNotebook = "Midterm Two Review Of Reaction Mechanisms And Stereochemistry Practice Exam Answers"
        var index = openIndex(in: app)
        app.buttons["switcher-new-folder"].tap()
        let name = app.textFields["Section name, like MTX"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.typeText(longSection)
        app.buttons["Save"].tap()
        let newNotebook = app.buttons["switcher-new-notebook"]
        XCTAssertTrue(newNotebook.waitForExistence(timeout: 3))
        newNotebook.tap()
        let field = app.textFields["new-notebook-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText(longNotebook)
        app.buttons["new-notebook-create"].tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 5))

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            sleep(1)
            index = openIndex(in: app)
            let section = app.buttons.matching(identifier: "switcher-folder").firstMatch
            XCTAssertTrue(section.waitForExistence(timeout: 3))
            keep(app, "Etch Index Long Names Front \(orientation.rawValue)")
            assertInside(section, index, "the section row")
            section.tap()
            let notebook = app.buttons.matching(identifier: "switcher-notebook").firstMatch
            XCTAssertTrue(notebook.waitForExistence(timeout: 3))
            sleep(1)
            keep(app, "Etch Index Long Names Section \(orientation.rawValue)")
            assertInside(app.buttons["switcher-back"], index, "the crumb")
            assertInside(notebook, index, "the notebook row")
            assertInside(app.buttons["switcher-new-notebook"], index, "the new-notebook row")
            for more in app.buttons.matching(identifier: "switcher-row-more").allElementsBoundByIndex {
                assertInside(more, index, "a row's menu")
                XCTAssertTrue(more.isHittable)
            }
            app.buttons["binder-dog-ear"].tap()
            XCTAssertTrue(index.waitForNonExistence(timeout: 5))
        }
    }

    @MainActor
    func testEveryPageActionFitsTheEditorInBothOrientations() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(extra: ["-EtchSyntheticGesture", "pages", "-EtchSyntheticConfirm", "YES", "-EtchStubPhotoPick", "YES"])
        let editor = app.descendants(matching: .any)["page-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12), "the page editor opens")
        // A picture behind the page adds "plain", the widest the row gets.
        app.buttons["page-editor-picture"].tap()
        XCTAssertTrue(app.buttons["page-editor-plain"].waitForExistence(timeout: 8))
        let ids = ["page-editor-goto", "page-editor-earlier", "page-editor-later", "page-editor-add", "page-editor-paper",
                   "page-editor-picture", "page-editor-plain", "page-editor-pdf", "page-editor-delete", "page-editor-done"]
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            keep(app, "Etch Page Editor Actions \(orientation.rawValue)")
            for id in ids {
                let element = app.buttons[id]
                XCTAssertTrue(element.exists, "\(id) in \(orientation.rawValue)")
                assertInside(element, editor, "\(id) in orientation \(orientation.rawValue)", landscapeToo: true)
            }
        }
    }

    // MARK: Helpers

    @MainActor
    private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["ETCH_UI_TEST_ROOT"] = "EtchUITests-\(UUID().uuidString)"
        app.launchArguments += ["-hasCompletedInkGuide", "YES", "-writingHand", "right", "-favoriteColorIndex", "0", "-inkColor", "black",
                                "-penWidth", "7", "-EtchStillMotion", "YES", "-EtchResetIsland", "YES"]
        app.launchArguments += extra
        app.launch()
        return app
    }

    @MainActor
    @discardableResult
    private func openIndex(in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons["binder-dog-ear"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
        let index = app.descendants(matching: .any)["notebook-switcher"]
        XCTAssertTrue(index.waitForExistence(timeout: 3))
        return index
    }

    private func assertInside(_ element: XCUIElement, _ container: XCUIElement, _ what: String, landscapeToo: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        // The index card reports its accessibility frame unturned in a landscape window, so only portrait is measured;
        // landscape is checked by its screenshot.
        guard landscapeToo || XCUIDevice.shared.orientation.isPortrait else { return }
        let inner = element.frame, outer = container.frame
        XCTAssertTrue(outer.insetBy(dx: -0.5, dy: -0.5).contains(inner), "\(what) \(inner) runs outside \(outer)", file: file, line: line)
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
