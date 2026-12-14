import XCTest

@MainActor
final class V2PlanReminderUITests: XCTestCase {
    override func tearDown() {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "reminder-test-end"; shot.lifetime = .keepAlways; add(shot)
        super.tearDown()
    }

    func testTaskDetailReminderSetModifyCancelClearUndoAndComplete() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_DEVICE_KEEP_AWAKE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["root.tab.today"].tap()
        app.buttons["today.quickAdd"].tap()
        let input = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("Reminder fixture")
        app.buttons["today.quickAdd.submit"].tap()
        app.buttons["root.tab.tasks"].tap()
        let task = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == 'Reminder fixture'")).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5)); task.tap()
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.reminder.edit.'")).firstMatch
        func reveal(_ element: XCUIElement) {
            // SwiftUI reports controls behind the bottom action bar as hittable.
            // Scroll them into the unobscured document before exercising the tap.
            for _ in 0..<8 {
                if element.isHittable && element.frame.midY > 150 && element.frame.maxY < app.frame.height * 0.70 { return }
                let down = element.exists && element.frame.midY < 150
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.35 : 0.65))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.65 : 0.35))
                from.press(forDuration: 0.05, thenDragTo: to)
            }
            XCTAssertTrue(element.isHittable && element.frame.maxY < app.frame.height * 0.70, app.debugDescription)
        }
        reveal(edit)
        let status = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'task.reminder.status.'")).firstMatch
        XCTAssertEqual(status.label, "未设提醒时间")
        edit.tap(); XCTAssertTrue(app.buttons["today.reminders.cancel"].waitForExistence(timeout: 5)); app.buttons["today.reminders.cancel"].tap()
        XCTAssertEqual(status.label, "未设提醒时间")
        reveal(edit); edit.tap()
        app.buttons["today.reminders.save"].tap()
        allowNotificationsIfAsked(app)
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertTrue(NSPredicate(format: "label == '提醒已设置'").evaluate(with: status) ||
            XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label == '提醒已设置'"), evaluatedWith: status)], timeout: 8) == .completed, app.debugDescription)
        reveal(edit)
        capture(app, "task-detail-reminder-confirmed")
        let plan = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.actions.plan.'")).firstMatch
        let originalTime = plan.label
        XCTAssertNotNil(originalTime.range(of: #"\d{2}:\d{2}"#, options: .regularExpression))
        edit.tap(); try advanceMinute(app); app.buttons["today.reminders.save"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertNotEqual(plan.label, originalTime)
        reveal(edit); edit.tap(); app.buttons["today.reminders.clear"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "未设提醒时间")
        reveal(app.buttons["task.actions.undo"]); app.buttons["task.actions.undo"].tap()
        XCTAssertTrue(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label == '提醒已设置'"), evaluatedWith: status)], timeout: 8) == .completed)
        let cancelPlan = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.actions.cancelPlan.'")).firstMatch
        reveal(cancelPlan); cancelPlan.tap()
        XCTAssertTrue(edit.waitForNonExistence(timeout: 5))
        reveal(app.buttons["task.actions.undo"]); app.buttons["task.actions.undo"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        app.buttons["tasks.detail.close"].tap()
        task.tap(); reveal(edit)
        XCTAssertEqual(edit.label, "修改提醒")
        capture(app, "task-detail-reminder-restored")
        app.buttons["tasks.detail.close"].tap()
        app.buttons["完成：Reminder fixture"].tap()
        XCTAssertTrue(task.waitForNonExistence(timeout: 5))
        app.terminate()
    }

    func testReminderArrivesWhileAppIsInBackground() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["root.tab.today"].tap(); app.buttons["today.quickAdd"].tap()
        let input = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("Reminder delivery fixture")
        app.buttons["today.quickAdd.submit"].tap()
        openReminders(app)
        app.buttons["today.reminders.plan.Reminder delivery fixture"].tap()
        let target = Date().addingTimeInterval(100)
        guard Calendar.current.isDate(target, inSameDayAs: Date().addingTimeInterval(3600)) else {
            throw XCTSkip("Run delivery check outside the midnight date boundary")
        }
        let wheels = app.pickerWheels
        XCTAssertEqual(wheels.count, 3)
        wheels.element(boundBy: 1).adjust(toPickerWheelValue: String(format: "%02d", Calendar.current.component(.hour, from: target)))
        wheels.element(boundBy: 2).adjust(toPickerWheelValue: String(format: "%02d", Calendar.current.component(.minute, from: target)))
        app.buttons["today.reminders.save"].tap()
        allowNotificationsIfAsked(app)
        XCTAssertTrue(app.buttons["today.reminders.close"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let delivered = springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Reminder delivery fixture'")).firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: 110), springboard.debugDescription)
        let shot = XCTAttachment(screenshot: springboard.screenshot()); shot.name = "reminder-delivered-in-background"; shot.lifetime = .keepAlways; add(shot)
        app.activate(); app.terminate()
    }

    func testReminderEmptySetCancelUndoAndClear() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["root.tab.today"].tap()
        openReminders(app)
        XCTAssertTrue(app.staticTexts["today.reminders.empty"].waitForExistence(timeout: 5))
        capture(app, "plan-reminders-empty")
        app.buttons["today.reminders.close"].tap()

        app.buttons["today.quickAdd"].tap()
        let document = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        document.tap(); document.typeText("吃早饭")
        XCTAssertEqual(document.value as? String, "吃早饭")
        app.buttons["today.quickAdd.submit"].tap()
        XCTAssertTrue(document.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["today.plan.吃早饭"].waitForExistence(timeout: 5), app.debugDescription)
        openReminders(app)
        let row = app.buttons["today.reminders.plan.吃早饭"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("未设提醒时间"))
        row.tap()
        XCTAssertTrue(app.buttons["today.reminders.save"].waitForExistence(timeout: 5))
        try advanceMinute(app)
        capture(app, "plan-reminder-time-editor")
        app.buttons["today.reminders.cancel"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("未设提醒时间"))

        row.tap()
        try advanceMinute(app)
        app.buttons["today.reminders.save"].tap()
        allowNotificationsIfAsked(app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(row.label.contains("未设提醒时间"))
        XCTAssertTrue(app.staticTexts["today.reminders.feedback"].waitForExistence(timeout: 5))
        capture(app, "plan-reminder-saved")
        app.buttons["today.reminders.undo"].tap()
        XCTAssertTrue(row.label.contains("未设提醒时间"))
        XCTAssertEqual(app.staticTexts["today.reminders.feedback"].label, "已撤销时间修改。")

        row.tap()
        app.buttons["today.reminders.save"].tap()
        allowNotificationsIfAsked(app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let plannedLabel = row.label
        let dayRange = try XCTUnwrap(plannedLabel.range(of: #"\d+月\d+日"#, options: .regularExpression))
        let plannedDay = String(plannedLabel[dayRange])
        row.tap()
        app.buttons["today.reminders.clear"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("未设提醒时间"))
        XCTAssertTrue(row.label.contains(plannedDay), "清除时间必须保留计划日期，深夜设置的提醒可能属于明天")
        app.buttons["today.reminders.close"].tap()
        XCTAssertTrue(app.buttons["today.options"].waitForExistence(timeout: 5))
        openReminders(app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains(plannedDay))
        XCTAssertTrue(row.label.contains("未设提醒时间"))
        app.buttons["today.reminders.close"].tap()
        app.terminate()
    }

    private func openReminders(_ app: XCUIApplication) {
        app.buttons["today.options"].tap()
        let entry = app.buttons["today.reminders.open"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.buttons["today.reminders.close"].waitForExistence(timeout: 5))
    }

    private func advanceMinute(_ app: XCUIApplication) throws {
        let wheels = app.pickerWheels
        XCTAssertEqual(wheels.count, 3, app.debugDescription)
        let minute = wheels.element(boundBy: 2)
        let current = try XCTUnwrap(minute.value as? String)
        let range = try XCTUnwrap(current.range(of: #"\d+"#, options: .regularExpression))
        let number = try XCTUnwrap(Int(current[range]))
        let replacement = current[range].count == 2 ? String(format: "%02d", (number + 1) % 60) : String((number + 1) % 60)
        minute.adjust(toPickerWheelValue: replacement)
        let changed = try XCTUnwrap(minute.value as? String)
        let changedRange = try XCTUnwrap(changed.range(of: #"\d+"#, options: .regularExpression))
        XCTAssertEqual(Int(changed[changedRange]), (number + 1) % 60)
    }

    private func allowNotificationsIfAsked(_ app: XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 2) {
            let allow = alert.buttons.matching(NSPredicate(format: "label == '允许' OR label == 'Allow'")).firstMatch
            if allow.exists { allow.tap() }
        }
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name; image.lifetime = .keepAlways
        add(image)
    }
}
