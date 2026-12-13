import XCTest

@MainActor
final class V2RepeatedGrowthUITests: XCTestCase {
    func testRepeatBranchTwoLeavesUndoAndCancel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["root.tab.tasks"].waitForExistence(timeout: 10))
        app.buttons["root.tab.tasks"].tap()
        app.buttons["tasks.lens.structure"].tap()
        app.buttons["growth.create"].tap()
        app.buttons["growth.form.example"].tap()
        app.buttons["growth.form.save"].tap()
        XCTAssertTrue(app.buttons["growth.add"].waitForExistence(timeout: 5))
        app.buttons["growth.add"].tap()
        XCTAssertFalse(app.buttons["growth.form.save"].isEnabled)
        app.switches["growth.form.repeatable"].tap()
        app.buttons["growth.form.cancel"].tap()
        app.buttons["growth.add"].tap()
        let document = app.textViews["growth.form.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        let repeatSwitch = app.switches["growth.form.repeatable"]
        XCTAssertEqual(repeatSwitch.value as? String, "0")
        repeatSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(repeatSwitch.value as? String, "1")
        document.tap(); document.typeText("One bar\nPlay one bar slowly once")
        app.buttons["growth.form.save"].tap()
        openBranch(app)
        XCTAssertEqual(app.buttons["growth.complete"].label, "完成一次，长一片叶子")
        XCTAssertEqual(app.staticTexts["growth.leaves.count"].label, "已积累 0 片叶子")
        app.buttons["growth.complete"].tap()
        XCTAssertEqual(app.staticTexts["growth.leaves.count"].label, "已积累 1 片叶子")
        app.buttons["growth.complete"].tap()
        XCTAssertEqual(app.staticTexts["growth.leaves.count"].label, "已积累 2 片叶子")
        let beforeUndo = XCTAttachment(screenshot: app.screenshot())
        beforeUndo.name = "重复完成两次"; beforeUndo.lifetime = .keepAlways; add(beforeUndo)
        let undoButtons = app.buttons.matching(identifier: "growth.undo")
        for _ in 0..<3 {
            if undoButtons.allElementsBoundByIndex.contains(where: { $0.isHittable }) { break }
            app.swipeUp()
        }
        let visibleUndo = undoButtons.allElementsBoundByIndex.first(where: { $0.isHittable })
        XCTAssertNotNil(visibleUndo, app.debugDescription)
        visibleUndo?.tap()
        XCTAssertEqual(app.staticTexts["growth.leaves.count"].label, "已积累 1 片叶子")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "可重复的小行动与完成叶子"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["growth.detail.close"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.' AND label CONTAINS '0/6'")).firstMatch.exists)
        openBranch(app)
        XCTAssertEqual(app.staticTexts["growth.leaves.count"].label, "已积累 1 片叶子")
        app.buttons["growth.detail.close"].tap()
        app.buttons["growth.nodeNavigator"].tap()
        let leaf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.navigate.' AND label CONTAINS ':'")).firstMatch
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        leaf.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["growth.leaf.date"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["growth.complete"].exists)
        app.buttons["growth.detail.close"].tap()
    }
    override func tearDown() {
        let screenshot = XCTAttachment(screenshot: XCUIApplication().screenshot())
        screenshot.name = "重复行动检查结束画面"; screenshot.lifetime = .keepAlways; add(screenshot)
        super.tearDown()
    }
    private func openBranch(_ app: XCUIApplication) {
        app.buttons["growth.nodeNavigator"].tap()
        let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.navigate.' AND label == 'One bar'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 5))
    }
}
