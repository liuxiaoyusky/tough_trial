import XCTest

final class FirstLaunchUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor
    func testFirstLaunchFromEmptySnapshot() {
        let app = launchEmptyApp()
        let today = app.buttons["root.tab.today"]
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(today.isSelected)

        app.buttons["root.tab.tasks"].tap()
        XCTAssertTrue(app.staticTexts["任务"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["还没有任务"].waitForExistence(timeout: 3))

        app.buttons["root.tab.assistant"].tap()
        XCTAssertTrue(app.textViews["assistant.composer"].waitForExistence(timeout: 3))

        today.tap()
        let taskTitle = "第一次空数据任务"
        app.buttons["today.quickAdd"].tap()

        let document = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        document.tap()
        document.typeText(taskTitle)
        app.buttons["today.quickAdd.submit"].tap()
        XCTAssertTrue(app.buttons["today.plan.\(taskTitle)"].waitForExistence(timeout: 5))

        app.buttons["root.tab.tasks"].tap()
        XCTAssertTrue(app.staticTexts[taskTitle].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["还没有任务"].exists)

        app.buttons["root.tab.morePlugins"].tap()
        let recall = app.buttons["morePlugins.open.recall"]
        XCTAssertTrue(recall.waitForExistence(timeout: 3))
        recall.tap()
        XCTAssertTrue(app.staticTexts["回想"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["recall.analysis.open"].waitForExistence(timeout: 3))

        app.terminate()

        let relaunchedApp = launchEmptyApp()
        let tasks = relaunchedApp.buttons["root.tab.tasks"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 5))
        XCTAssertFalse(relaunchedApp.buttons["today.plan.\(taskTitle)"].exists)
        tasks.tap()
        XCTAssertTrue(relaunchedApp.staticTexts["还没有任务"].waitForExistence(timeout: 3))
        XCTAssertFalse(relaunchedApp.descendants(matching: .any)[taskTitle].exists)
    }

    @MainActor
    private func launchEmptyApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_AI_API_KEY"] = ""
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launch()
        return app
    }
}
