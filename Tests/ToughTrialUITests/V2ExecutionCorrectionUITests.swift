import XCTest

@MainActor
final class V2ExecutionCorrectionUITests: XCTestCase {
    func testTodayDefaultAndExecutionEditorCancelSaveUndo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_TIME_CORRECTION"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.scrollViews["today.scroll"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["root.tab.tasks"].tap()
        let row = app.buttons["跨夜跑步"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription); row.tap()
        let history = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'execution.history.'")).firstMatch
        for _ in 0..<5 where !history.isHittable { app.swipeUp() }
        XCTAssertTrue(history.isHittable, app.debugDescription); history.tap()
        let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'execution.record.'")).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 5), app.debugDescription)
        let before = record.label
        record.tap()
        XCTAssertTrue(app.datePickers["execution.start"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.datePickers["execution.end"].exists)
        app.buttons["execution.cancel"].tap()
        XCTAssertEqual(record.label, before)
        record.tap()
        XCTAssertTrue(app.buttons["execution.save"].waitForExistence(timeout: 3))
        let time = app.datePickers["execution.end"].buttons.matching(NSPredicate(format: "label MATCHES '[0-9]{1,2}:[0-9]{2}'")).firstMatch
        let hour = Int(time.label.split(separator: ":")[0])!
        time.tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 3), app.debugDescription)
        wheel.adjust(toPickerWheelValue: String(max(0, hour - 1)))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.8)).tap()
        XCTAssertTrue(app.buttons["execution.save"].isEnabled)
        app.buttons["execution.save"].tap()
        XCTAssertTrue(app.buttons["execution.undo"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertNotEqual(record.label, before)
        app.buttons["execution.undo"].tap()
        XCTAssertTrue(app.staticTexts["已撤销时间修正"].waitForExistence(timeout: 3))
        XCTAssertEqual(record.label, before)
        app.buttons["execution.close"].tap()
        XCTAssertTrue(app.buttons["tasks.detail.close"].waitForExistence(timeout: 3))
        app.terminate()
    }
}
