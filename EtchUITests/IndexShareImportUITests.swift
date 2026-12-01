import XCTest

// The index sheet as marked up on the iPad (2026-11-30): the open notebook under Quick Notes, "+ section" on the
// sections line, a share menu where "new section" was in the footer, and one import for PDFs and Etch notebooks.
final class IndexShareImportUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCurrentBookSitsUnderQuickNotesAndIsHiddenInQuickNotes() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let title = app.buttons["binder-title"]
        XCTAssertTrue(waitForLabel(binderTitle("Quick Notes"), of: title, timeout: 8))
        var index = openIndex(in: app)
        XCTAssertFalse(app.buttons["switcher-current-book"].exists, "Quick Notes is the open book: no second row for it")
        app.buttons["switcher-quick-notes"].tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 5))

        createNotebook(named: "Ortho", in: app)
        XCTAssertTrue(waitForLabel(binderTitle("Ortho"), of: title, timeout: 5))
        index = openIndex(in: app)
        let current = app.buttons["switcher-current-book"]
        XCTAssertTrue(current.waitForExistence(timeout: 3))
        XCTAssertEqual(current.label, "Current book, Ortho")
        XCTAssertTrue(app.staticTexts["current book"].exists, "the small note on the right")
        let quickNotes = app.buttons["switcher-quick-notes"]
        XCTAssertGreaterThan(current.frame.minY, quickNotes.frame.midY, "under Quick Notes")
        XCTAssertFalse(notebookRow("Ortho", in: app).exists, "not listed again as a recent notebook")
        keepScreenshot(of: app, named: "Etch Index Current Book")

        // Tapping it just closes the index on the same notebook.
        current.tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(binderTitle("Ortho"), of: title, timeout: 3))

        // Back in Quick Notes, the row goes and Ortho is a recent notebook again.
        index = openIndex(in: app)
        app.buttons["switcher-quick-notes"].tap()
        XCTAssertTrue(index.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(binderTitle("Quick Notes"), of: title, timeout: 5))
        openIndex(in: app)
        XCTAssertFalse(app.buttons["switcher-current-book"].exists)
        XCTAssertTrue(notebookRow("Ortho", in: app).waitForExistence(timeout: 3))
    }

    @MainActor
    func testPlusSectionOnTheSectionsLineMakesASection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        openIndex(in: app)
        let add = app.buttons["switcher-new-folder"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        XCTAssertEqual(add.label, "New section")
        let heading = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Sections")).firstMatch
        XCTAssertTrue(heading.exists, "the sections line")
        XCTAssertEqual(add.frame.midY, heading.frame.midY, accuracy: 6, "at the end of the sections line")
        XCTAssertGreaterThan(add.frame.minX, heading.frame.midX, "at its right end")
        XCTAssertLessThan(add.frame.maxY, app.buttons["switcher-settings"].frame.minY, "not in the footer")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "new section")).count, 0, "the footer's new section is gone")
        keepScreenshot(of: app, named: "Etch Index Plus Section")

        add.tap()
        XCTAssertTrue(app.navigationBars["New Section"].waitForExistence(timeout: 3))
        let name = app.textFields["Section name, like MTX"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.tap()
        name.typeText("Physics")
        app.buttons["Save"].tap()
        XCTAssertTrue(waitForLabel("New notebook in Physics", of: app.buttons["switcher-new-notebook"], timeout: 3), "the new section opens")
        XCTAssertFalse(app.buttons["switcher-new-folder"].exists, "inside a section the line has no + section")
        app.buttons["switcher-back"].tap()
        XCTAssertTrue(sectionRow("Physics", in: app).waitForExistence(timeout: 3))
    }

    @MainActor
    func testShareMenuOffersPDFAndEtchNotebookExports() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        createNotebook(named: "Lab Notes", in: app)
        XCTAssertTrue(waitForLabel(binderTitle("Lab Notes"), of: app.buttons["binder-title"], timeout: 5))
        XCTAssertFalse(app.buttons["editor-share"].exists, "no share icon beside the dog-ear")
        XCTAssertFalse(app.buttons["live-share"].exists)

        openIndex(in: app)
        let share = app.buttons["switcher-share"]
        XCTAssertTrue(share.exists)
        XCTAssertEqual(share.frame.midY, app.buttons["switcher-settings"].frame.midY, accuracy: 2, "in the footer, beside settings")
        share.tap()
        let menu = app.descendants(matching: .any)["switcher-share-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        for item in ["share-menu-pdf", "share-menu-export-pdf", "share-menu-etch"] {
            XCTAssertTrue(app.buttons[item].exists, "\(item) is offered")
        }
        XCTAssertFalse(app.buttons["share-menu-people"].exists, "sharing with people needs a signed-in account")
        keepScreenshot(of: app, named: "Etch Index Share Menu")
        // Its items, that is: the card's pencil outline and weight line reach a few points lower.
        XCTAssertLessThan(app.buttons["share-menu-etch"].frame.maxY, share.frame.minY, "the menu opens above the button")

        // A tap elsewhere on the index puts it away; the button brings it back.
        app.descendants(matching: .any)["switcher-search"].tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        share.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 3))

        // export pdf… is the page-range export.
        app.buttons["share-menu-export-pdf"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["export-sheet"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["export-sheet"].waitForNonExistence(timeout: 5))

        // The Etch notebook file goes to the share sheet.
        share.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        app.buttons["share-menu-etch"].tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10) || app.collectionViews.cells.count > 0, "the share sheet opens with the .etch file")
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "the menu closes once the file is ready")
        keepScreenshot(of: app, named: "Etch Share Etch Notebook")
    }

    @MainActor
    func testSharePDFOpensTheShareSheet() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        openIndex(in: app)
        app.buttons["switcher-share"].tap()
        let pdf = app.buttons["share-menu-pdf"]
        XCTAssertTrue(pdf.waitForExistence(timeout: 3))
        pdf.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10) || app.collectionViews.cells.count > 0, "the share sheet opens with the PDF")
    }

    @MainActor
    func testImportOffersPDFsAndEtchNotebooks() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        openIndex(in: app)
        let importButton = app.buttons["switcher-import"]
        XCTAssertTrue(importButton.exists)
        XCTAssertEqual(importButton.label, "import")
        XCTAssertEqual(importButton.value as? String, "PDF or Etch notebook")
        XCTAssertFalse(app.buttons["switcher-import-pdf"].exists, "one import for both")
        importButton.tap()
        // The system's document picker; its contents are another process's, so only its arrival is checked.
        let cancel = app.buttons["Cancel"]
        // The picker loads slowly on a busy machine (over 10 s once).
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), "the document picker opens")
        keepScreenshot(of: app, named: "Etch Import Picker")
        cancel.tap()
    }

    // A .etch file handed over the way Files or AirDrop hands one (Documents/Inbox) is imported whole and opened.
    @MainActor
    func testAnEtchNotebookFromFilesOpensWithItsInk() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(extraArguments: ["-EtchSampleNotebookFile", "YES"])
        XCTAssertTrue(waitForLabel(binderTitle("Field Notes"), of: app.buttons["binder-title"], timeout: 10), "the imported notebook opens")
        let workspace = app.otherElements["notebook-pages-workspace"]
        XCTAssertTrue(predicateWait(timeout: 8) { (self.strokeCount(of: workspace) ?? 0) > 0 }, "its ink came with it: \(workspace.value ?? "")")
        XCTAssertTrue(waitForValue(containing: "of 2", of: workspace), "both pages: \(workspace.value ?? "")")
        openIndex(in: app)
        XCTAssertEqual(app.buttons["switcher-current-book"].label, "Current book, Field Notes")
        // Its section, Lab, isn't in this binder, so it's a loose sheet.
        XCTAssertTrue(app.buttons.matching(identifier: "switcher-folder")
            .matching(NSPredicate(format: "label == %@", "Section Loose sheets, 1 notebook")).firstMatch.exists)
        keepScreenshot(of: app, named: "Etch Imported Etch Notebook")
    }
}
