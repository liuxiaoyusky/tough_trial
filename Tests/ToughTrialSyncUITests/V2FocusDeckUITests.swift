import XCTest

@MainActor
final class V2FocusDeckUITests: XCTestCase {
    private let app = XCUIApplication()

    private func press(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element)", file: file, line: line)
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func mode(_ name: String) {
        #if os(macOS)
        press(app.radioButtons[name])
        #else
        press(app.buttons[name])
        #endif
    }

    private func cardTitle() -> String {
        let title = app.descendants(matching: .any).matching(identifier: "today.focus.card.title").element(boundBy: 0)
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        let text = title.label.isEmpty ? title.value as? String ?? "" : title.label
        XCTAssertFalse(text.isEmpty)
        return text
    }

    func testShuffleRestSearchAndReturnPreservesToday() {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            app.terminate()
            #if os(macOS)
            try? FileManager.default.removeItem(at: directory)
            #endif
        }
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_DAILY_RULES"] = "seed"
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory.path
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        #if os(macOS)
        press(app.buttons["mac.nav.tasks.今天"])
        #else
        press(app.buttons["root.tab.today"])
        #endif
        let daily = app.buttons["today.plan.每日练习"]
        XCTAssertTrue(daily.waitForExistence(timeout: 8))
        XCTAssertEqual(daily.value as? String, "未完成")
        mode("攻克难关")
        XCTAssertTrue(app.staticTexts["这个范围暂时没有卡片。"].waitForExistence(timeout: 6))
        mode("休息发呆")
        let original = cardTitle()
        XCTAssertFalse(daily.exists)
        press(app.buttons["today.focus.shuffle"])
        let next = cardTitle()
        XCTAssertNotEqual(original, next)
        let action = app.buttons["today.focus.primary"]
        press(action)
        XCTAssertEqual(action.label, "结束放空")
        press(action)
        XCTAssertEqual(action.label, "开始放空")
        press(app.buttons["today.focus.search"])
        let query = app.textFields["today.focus.search.query"]
        press(query)
        query.typeText("9627")
        XCTAssertEqual(query.value as? String, "9627")
        let empty = app.staticTexts["没有匹配结果。可以更换关键词或搜索范围。"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        query.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        XCTAssertTrue(empty.waitForNonExistence(timeout: 5))
        XCTAssertTrue(["", "搜索标题或内容"].contains(query.value as? String ?? ""))
        XCTAssertTrue(app.buttons["喝一杯水"].waitForExistence(timeout: 5))
        press(app.buttons["关闭"])
        XCTAssertEqual(cardTitle(), next)
        mode("今日执行")
        XCTAssertTrue(daily.waitForExistence(timeout: 8))
        XCTAssertEqual(daily.value as? String, "未完成")

        press(daily)
        let start = app.buttons["today.start.每日练习"]
        #if os(iOS)
        let scroll = app.scrollViews["today.scroll"]
        let tab = app.buttons["root.tab.today"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        if start.frame.maxY >= tab.frame.minY || !start.isHittable { scroll.swipeUp() }
        XCTAssertLessThan(start.frame.maxY, tab.frame.minY)
        #endif
        press(start)
        #if os(iOS)
        scroll.swipeDown()
        #endif
        let pause = app.buttons["today.focus.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        mode("休息发呆")
        press(action)
        XCTAssertTrue(action.wait(for: \.label, toEqual: "结束放空", timeout: 5))
        press(action)
        XCTAssertTrue(action.wait(for: \.label, toEqual: "开始放空", timeout: 5))
        mode("今日执行")
        XCTAssertTrue(daily.waitForExistence(timeout: 5))
        XCTAssertFalse(pause.exists)
        XCTAssertEqual(daily.value as? String, "未完成")
    }

    #if os(macOS)
    func testMaterialReaderKeepsBothColumnsAndActionsInsideSheet() {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            app.terminate()
            try? FileManager.default.removeItem(at: directory)
        }
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory.path
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        press(app.buttons["mac.nav.more.更多"])
        press(app.buttons["mac.more.open.capture"])
        mode("资料")
        press(app.buttons["capture.materials.add"])
        let sheet = app.sheets.firstMatch
        let save = sheet.buttons["保存"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        let body = sheet.textFields["正文或摘要（支持 Markdown）"]
        press(body)
        body.typeText("394706")
        body.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(save.isEnabled)
        press(save)
        let article = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'capture.materials.open.'")).firstMatch
        press(article)
        let convert = sheet.buttons["转为行动"]
        let saveThought = sheet.buttons["保存想法"]
        XCTAssertTrue(convert.waitForExistence(timeout: 5))
        XCTAssertTrue(saveThought.waitForExistence(timeout: 5))
        XCTAssertTrue(sheet.staticTexts["在看"].waitForExistence(timeout: 5))
        XCTAssertTrue(sheet.frame.contains(convert.frame))
        XCTAssertTrue(sheet.frame.contains(saveThought.frame))
        XCTAssertTrue(convert.isHittable)
        XCTAssertTrue(sheet.staticTexts["和 AI 讨论"].exists)
        XCTAssertFalse(saveThought.isEnabled)
        press(convert)
        let confirm = app.buttons["确认攻关任务"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        press(app.buttons["取消"])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["撤销转化"].exists)
        press(sheet.buttons["完成"])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(article.exists)
    }
    #endif
}
