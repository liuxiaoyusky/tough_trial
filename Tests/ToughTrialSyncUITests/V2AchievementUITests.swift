import XCTest

@MainActor
final class V2AchievementUITests: XCTestCase {
    private let app = XCUIApplication()

    private func press(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element)", file: file, line: line)
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func openRecall() {
        #if os(macOS)
        press(app.buttons["mac.nav.more.更多"])
        press(app.buttons["mac.more.open.recall"])
        #else
        if app.buttons["root.tab.recall"].waitForExistence(timeout: 3) {
            press(app.buttons["root.tab.recall"])
        } else {
            press(app.buttons["root.tab.morePlugins"])
            press(app.buttons["morePlugins.open.recall"])
        }
        #endif
    }

    private func checkCards(saved: Bool) {
        press(app.buttons["recall.achievements"])
        let count = app.staticTexts["achievements.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 6))
        let summary = saved ? "已解锁 1 / 6" : "已解锁 0 / 6"
        XCTAssertTrue(count.label == summary || count.value as? String == summary, count.debugDescription)
        let card = app.descendants(matching: .any)["achievement.firstRecall"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let progress = saved ? "已解锁，1 / 1" : "未解锁，0 / 1"
        let title = "写给自己，保存第一篇回想"
        #if os(macOS)
        XCTAssertEqual(card.label, title + "，" + progress, card.debugDescription)
        #else
        XCTAssertEqual(card.label, title, card.debugDescription)
        XCTAssertEqual(card.value as? String, progress, card.debugDescription)
        #endif
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = saved ? "已解锁首篇回想" : "未保存的草稿"
        capture.lifetime = .keepAlways
        add(capture)
        press(app.buttons["achievements.close"])
        XCTAssertTrue(count.waitForNonExistence(timeout: 5))
    }

    func testSavedRecallUnlocksCardAndViewingPreservesDraft() throws {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            app.terminate()
            #if os(macOS)
            try? FileManager.default.removeItem(at: directory)
            #endif
        }
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        #if os(macOS)
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory.path
        let editor = app.textViews["mac.recall.text"]
        let save = app.buttons["mac.recall.save"]
        #else
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        let editor = app.textViews["recall.textEditor"]
        let save = app.buttons["recall.complete"]
        #endif
        app.launch()
        openRecall()
        #if os(iOS)
        press(app.buttons["全屏回想"])
        XCTAssertTrue(app.buttons["recall.achievements"].waitForNonExistence(timeout: 4))
        press(app.buttons["退出全屏"])
        #endif
        XCTAssertFalse(save.isEnabled)
        press(editor)
        editor.typeText("123")
        checkCards(saved: false)
        XCTAssertEqual(editor.value as? String, "123")
        XCTAssertTrue(save.isEnabled)
        press(save)
        #if os(macOS)
        XCTAssertFalse(save.isEnabled)
        let file = directory.appendingPathComponent("v2-snapshot.json")
        let bytes = try Data(contentsOf: file)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let entries = try XCTUnwrap(json["recallEntries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?["text"] as? String, "123")
        #else
        XCTAssertTrue(app.staticTexts["已保存"].waitForExistence(timeout: 5))
        #endif
        checkCards(saved: true)
        XCTAssertEqual(editor.value as? String, "123")
        #if os(macOS)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        app.terminate()
        app.launch()
        openRecall()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "123")
        checkCards(saved: true)
        #endif
    }
}
