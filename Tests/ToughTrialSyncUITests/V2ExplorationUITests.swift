import XCTest

@MainActor
final class V2ExplorationUITests: XCTestCase {
    private let app = XCUIApplication()

    private func press(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 6), "Missing \(element)\n\(app.debugDescription)", file: file, line: line)
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func enterExploration() {
        #if os(macOS)
        let tab = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mac.nav.' AND label CONTAINS '探索'")).firstMatch
        #else
        let tab = app.buttons["root.tab.exploration"]
        #endif
        if tab.waitForExistence(timeout: 3) {
            press(tab)
        } else {
            #if os(iOS)
            press(app.buttons["root.tab.morePlugins"])
            #endif
            press(app.buttons.matching(NSPredicate(format: "label CONTAINS '探索'")).firstMatch)
        }
    }

    func testQuestionCanGrowIntoSixTasksAndReopenTheSameTree() throws {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("exploration-ui-" + UUID().uuidString)
        defer {
            app.terminate()
            #if os(macOS)
            try? FileManager.default.removeItem(at: directory)
            #endif
        }
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory.path
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        enterExploration()
        press(app.buttons["exploration.new"])
        XCTAssertFalse(app.buttons["exploration.editor.save"].isEnabled)
        press(app.buttons["exploration.editor.cancel"])
        press(app.buttons["exploration.new"])
        let document = app.textViews["exploration.editor.document"]
        press(document)
        let title = String(Int(Date().timeIntervalSince1970))
        document.typeText(title)
        press(app.buttons["exploration.editor.save"])
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'exploration.question.' AND label CONTAINS %@", title)).firstMatch
        if !app.buttons["exploration.grow"].isHittable { press(row) }
        press(app.buttons["exploration.edit"])
        press(app.buttons["exploration.editor.cancel"])
        press(app.buttons["exploration.addNote"])
        press(document)
        document.typeText("100")
        press(app.buttons["exploration.editor.save"])
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == '100' OR value == '100'")).firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        press(app.buttons["exploration.grow"])
        XCTAssertFalse(app.buttons["exploration.tree.create"].isEnabled)
        press(app.buttons["exploration.tree.cancel"])
        press(app.buttons["exploration.grow"])
        let root = app.textFields["exploration.tree.title"]
        XCTAssertEqual(root.value as? String, title)
        for index in 1...6 {
            let field = app.descendants(matching: .any).matching(identifier: "exploration.tree.seed.\(index)").firstMatch
            press(field)
            field.typeText(String(index))
        }
        press(app.buttons["exploration.tree.create"])
        press(app.buttons["exploration.viewTree"])
        let six = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.'")).firstMatch
        XCTAssertTrue(six.waitForExistence(timeout: 10), app.debugDescription)
        let firstRoot = six.identifier
        enterExploration()
        #if os(iOS)
        if app.buttons["exploration.back"].isHittable { press(app.buttons["exploration.back"]) }
        #endif
        press(app.buttons["exploration.filter.open"])
        XCTAssertFalse(row.exists)
        press(app.buttons["exploration.filter.tree"])
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        press(app.textFields["exploration.search"])
        app.textFields["exploration.search"].typeText("999999999999999")
        XCTAssertFalse(row.exists)
        press(app.buttons["exploration.search.clear"])
        press(app.buttons["exploration.filter.all"])
        if !app.buttons["exploration.viewTree"].isHittable { press(row) }
        press(app.buttons["exploration.viewTree"])
        XCTAssertTrue(app.buttons[firstRoot].waitForExistence(timeout: 8), app.debugDescription)
    }
}
