import XCTest

@MainActor
final class V2AlarmUITests: XCTestCase {
    func launch(strict: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_ALARMS"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_STRICT_SCHEDULE"] = strict ? "1" : "0"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let assistant = app.buttons["root.tab.assistant"]
        XCTAssertTrue(assistant.waitForExistence(timeout: 15)); assistant.tap()
        return app
    }
    func send(_ text: String, app: XCUIApplication) {
        let composer = app.textViews["assistant.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 8)); composer.tap(); composer.typeText(text)
        app.buttons["assistant.send"].tap()
    }
    func button(_ prefix: String, app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier CONTAINS 'core.assistant.alarm'", prefix)).firstMatch
    }
    func authorize() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 3) {
            let allow = alert.buttons.matching(NSPredicate(format: "label == '允许' OR label == 'Allow'")).firstMatch
            if allow.exists { allow.tap() }
        }
    }
    func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
    }
    func testStrictConfirmAndUndoReplacePendingText() {
        let app = launch(strict: true)
        send("帮我设个闹钟", app: app)
        let confirm = button("assistant.tool.confirm.", app: app)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10)); capture("alarm-pending-confirmation")
        confirm.tap(); authorize()
        let undo = button("assistant.tool.undo.", app: app)
        XCTAssertTrue(undo.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["已整理好，确认后执行。"].exists)
        capture("alarm-confirmed-system-readback")
        undo.tap()
        XCTAssertTrue(app.staticTexts["已撤销"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(undo.exists); XCTAssertFalse(confirm.exists)
        send("查看闹钟", app: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '在本机暂无闹钟'")).firstMatch.waitForExistence(timeout: 10))
        capture("alarm-undone-and-query-empty"); app.terminate()
    }
    func testAlarmAlertsAfterLeavingAppAndCanStop() {
        let app = launch()
        send("帮我设个闹钟", app: app); authorize()
        let undo = button("assistant.tool.undo.", app: app)
        XCTAssertTrue(undo.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(button("assistant.tool.confirm.", app: app).exists)
        capture("alarm-set-without-confirmation")
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alarm = springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Alarm delivery fixture'")).firstMatch
        XCTAssertTrue(alarm.waitForExistence(timeout: 115), springboard.debugDescription)
        capture("alarm-system-alert-in-background")
        let stop = springboard.buttons.matching(NSPredicate(format: "label == '停止' OR label == 'Stop' OR label CONTAINS '停止闹钟'")).firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5), springboard.debugDescription); stop.tap()
        XCTAssertTrue(alarm.waitForNonExistence(timeout: 5))
        app.activate(); send("查看闹钟", app: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已结束或已取消'")).firstMatch.waitForExistence(timeout: 10))
        capture("alarm-stopped-system-readback"); app.terminate()
    }
}
