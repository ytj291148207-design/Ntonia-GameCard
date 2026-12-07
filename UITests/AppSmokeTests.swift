import XCTest

final class AppSmokeTests: XCTestCase {
    @MainActor
    func testLaunchTabsAndNewFolder() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.tables["browser.table"].waitForExistence(timeout: 10))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "01-files"
        shot.lifetime = .keepAlways
        add(shot)
        app.tabBars.buttons["位置"].tap()
        XCTAssertTrue(app.navigationBars["位置"].waitForExistence(timeout: 5))
        let locations = XCTAttachment(screenshot: app.screenshot())
        locations.name = "02-locations"
        locations.lifetime = .keepAlways
        add(locations)
        app.tabBars.buttons["回收站"].tap()
        XCTAssertTrue(app.navigationBars["回收站"].waitForExistence(timeout: 5))
        app.tabBars.buttons["文件"].tap()
        let addButton = app.buttons["browser.add"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))
        addButton.tap()
        let createFolder = app.buttons["新建文件夹"]
        XCTAssertTrue(createFolder.waitForExistence(timeout: 5))
        createFolder.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        if let existing = field.value as? String, !existing.isEmpty, existing != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        field.typeText("SmokeFolder")
        let create = app.alerts.buttons["创建"]
        XCTAssertTrue(create.exists)
        create.tap()
        let folderCell = app.tables.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "SmokeFolder")).firstMatch
        XCTAssertTrue(folderCell.waitForExistence(timeout: 5))
        let finalShot = XCTAttachment(screenshot: app.screenshot())
        finalShot.name = "03-folder-created"
        finalShot.lifetime = .keepAlways
        add(finalShot)
    }

    @MainActor
    func testCreateEditSaveAndReopenText() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let addButton = app.buttons["browser.add"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        app.buttons["新建文本"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let current = field.value as? String ?? ""
        if !current.isEmpty { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count)) }
        field.typeText("PreviewSmoke.txt")
        app.alerts.buttons["创建"].tap()
        let editor = app.textViews["文件文本"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("Hello Ntonia Files")
        app.navigationBars.buttons["保存"].tap()
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "04-text-editor"
        shot.lifetime = .keepAlways
        add(shot)
        app.navigationBars.buttons["关闭"].tap()
        let cell = app.tables.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "PreviewSmoke.txt")).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "Hello Ntonia Files"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 8), .completed)
    }
}
