import XCTest

/// Opt-in only: exercises the user's installed configuration without replacing personal data.
final class ToughTrialAzureDeviceTests: XCTestCase {
    @MainActor
    func testPersonalAzureThinkingAndRealReply() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the authorized physical iPhone")
        #else
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_AZURE_DEVICE_UI"] == "1" else {
            throw XCTSkip("Explicit personal Azure acceptance opt-in required")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_DEVICE_KEEP_AWAKE"] = "1"
        app.launch()
        openAssistant(app)
        XCTAssertTrue(app.buttons["assistant.newSession"].waitForExistence(timeout: 10))
        app.buttons["assistant.newSession"].tap()
        app.buttons["assistant.model.selection"].tap()
        let model = app.textFields["模型 ID"]
        XCTAssertEqual(model.value as? String, "gpt-latest")
        let thinking = app.buttons["assistant.model.thinking"]
        XCTAssertTrue((thinking.label + String(describing: thinking.value)).contains("中"))
        thinking.tap()
        app.buttons["高"].tap()
        XCTAssertTrue((thinking.label + String(describing: thinking.value)).contains("高"))
        app.buttons["取消"].tap()
        app.buttons["assistant.model.selection"].tap()
        XCTAssertTrue((thinking.label + String(describing: thinking.value)).contains("中"))

        model.tap()
        model.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "gpt-latest".count))
        XCTAssertFalse(app.buttons["应用"].isEnabled)
        model.typeText("gpt-latest")
        // Re-entering an unrecognized model temporarily normalizes thinking to automatic.
        thinking.tap()
        app.buttons["中"].tap()
        XCTAssertTrue(app.buttons["应用"].isEnabled)
        app.buttons["应用"].tap()
        XCTAssertTrue(app.navigationBars["模型设置"].waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        openAssistant(app)
        app.buttons["assistant.model.selection"].tap()
        XCTAssertEqual(model.value as? String, "gpt-latest")
        XCTAssertTrue((thinking.label + String(describing: thinking.value)).contains("中"))
        app.buttons["取消"].tap()

        let composer = app.textViews["assistant.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("这是连接测试，不要调用工具，不要读取或修改任务。请只回复：Azure手机已连接")
        app.buttons["assistant.send"].tap()
        let reply = app.staticTexts.matching(NSPredicate(format: "label == %@ OR label == %@", "Azure手机已连接", "Azure手机已连接。")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 90), "A real Azure reply must appear")
        XCTAssertFalse(app.buttons["schedule.undo"].exists)
        print("AZURE_DEVICE_UI_OK medium=true cancel=true emptyDisabled=true persistence=true realReply=true")
        #endif
    }

    @MainActor
    private func openAssistant(_ app: XCUIApplication) {
        let tab = app.buttons["root.tab.assistant"]
        if tab.exists {
            tab.tap()
        } else {
            app.buttons["root.tab.morePlugins"].tap()
            let entry = app.buttons["morePlugins.open.assistant"]
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.tap()
        }
    }
}
