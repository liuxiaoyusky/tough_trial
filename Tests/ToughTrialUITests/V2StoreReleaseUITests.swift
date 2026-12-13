import XCTest

final class V2StoreReleaseUITests: XCTestCase {
    @MainActor
    func testStoreScreenshotsWithSyntheticTasks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["root.tab.today"].waitForExistence(timeout: 15))
        for title in ["阅读一章，记下一个想法", "练习钢琴 20 分钟", "整理明天的计划"] {
            app.buttons["today.quickAdd"].tap()
            let input = app.textViews["today.quickAdd.document"]
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.tap(); input.typeText(title)
            app.buttons["today.quickAdd.submit"].tap()
        }
        app.scrollViews["today.scroll"].swipeUp()
        let reading = app.buttons["today.plan.阅读一章，记下一个想法"]
        XCTAssertTrue(reading.waitForExistence(timeout: 5)); reading.tap()
        app.buttons["today.start.阅读一章，记下一个想法"].tap()
        app.scrollViews["today.scroll"].swipeDown()
        capture(app, "store-today")
        app.buttons["root.tab.tasks"].tap()
        app.buttons["tasks.lens.list"].tap()
        capture(app, "store-task-list")
        app.buttons["tasks.lens.structure"].tap()
        app.buttons["growth.create"].tap()
        app.buttons["growth.form.example"].tap()
        app.buttons["growth.form.save"].tap()
        XCTAssertTrue(app.buttons["growth.fit"].waitForExistence(timeout: 5))
        app.buttons["growth.fit"].tap()
        capture(app, "store-growth-tree")
        app.terminate()
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    @MainActor
    func testStoreNavigationAndSyncSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["root.tab.today"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["root.tab.today"].isSelected)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'root.tab.'")).count, 3)
        XCTAssertFalse(app.buttons["root.tab.assistant"].exists)
        XCTAssertFalse(app.buttons["root.tab.transcription"].exists)
        XCTAssertFalse(app.buttons["root.tab.exploration"].exists)
        app.buttons["root.tab.morePlugins"].tap()
        XCTAssertTrue(app.navigationBars["更多"].exists)
        XCTAssertFalse(app.buttons["morePlugins.editNavigation"].exists)
        XCTAssertFalse(app.buttons["morePlugins.settings"].exists)
        app.buttons["store.more.files"].tap()
        XCTAssertTrue(app.buttons["schedule.file.import"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["store.more.github"].waitForExistence(timeout: 5))
        app.buttons["store.more.github"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'GitHub'")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["store.more.privacy"].exists)
        app.buttons["root.tab.tasks"].tap()
        XCTAssertTrue(app.buttons["root.tab.tasks"].isSelected)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "store-tasks-empty"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["root.tab.today"].tap()
        let today = XCTAttachment(screenshot: app.screenshot())
        today.name = "store-today-empty"; today.lifetime = .keepAlways; add(today)
        app.terminate()
    }
}
