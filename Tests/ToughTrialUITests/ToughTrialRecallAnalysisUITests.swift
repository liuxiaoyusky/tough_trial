import XCTest

final class ToughTrialRecallAnalysisUITests: XCTestCase {
    @MainActor
    func testActivityTimeEmptyDayAndClose() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchEnvironment["RECALL_SNAPSHOT"] = "writing"
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.buttons["recall.activityTime"].tap()
        let picker = app.datePickers["activityTime.date"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["按当前标签汇总 · 45 分钟"].exists)
        picker.buttons.firstMatch.tap()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US"); formatter.dateFormat = "MMMM d"
        let emptyDay = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        let day = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", formatter.string(from: emptyDay))).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 3)); day.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.85)).tap()
        XCTAssertTrue(app.staticTexts["这一天还没有计时记录"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(app.staticTexts["activityTime.overlap"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "iPhone 时间投入空态"; attachment.lifetime = .keepAlways; add(attachment)
        app.navigationBars["时间投入"].buttons["完成"].tap()
        XCTAssertTrue(app.buttons["recall.activityTime"].waitForExistence(timeout: 3))
        app.terminate()
    }

    @MainActor
    func testEmptyDayDateSelectionLatestAndConfigurationError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Synthetic UI coverage is simulator-only")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchEnvironment["RECALL_SNAPSHOT"] = "writing"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.buttons["recall.analysis.open"].tap()
        let picker = app.datePickers["recall.analysis.date"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.buttons.firstMatch.tap()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "MMMM d"
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let day = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", formatter.string(from: yesterday))).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        app.navigationBars["AI 总结"].tap()
        let generate = app.buttons["recall.analysis.generate"]
        XCTAssertTrue(app.staticTexts["recall.analysis.empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(generate.isEnabled)
        app.buttons["recall.analysis.latest"].tap()
        XCTAssertTrue(generate.isEnabled)
        XCTAssertFalse(app.staticTexts["recall.analysis.empty"].exists)
        generate.tap()
        XCTAssertTrue(app.staticTexts["recall.analysis.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(generate.isEnabled)
        app.buttons["recall.analysis.close"].tap()
        XCTAssertTrue(app.buttons["recall.analysis.open"].waitForExistence(timeout: 5))
        #endif
    }
}
