import XCTest

@MainActor
final class V2RecurringRulesUITests: XCTestCase {
    private var app: XCUIApplication!
    private var directory: String!
    private let ruleID = "daily-ui-rule"

    override func tearDownWithError() throws {
        app?.terminate()
        if let directory { try? FileManager.default.removeItem(atPath: directory) }
    }

    private func launch(_ mode: String = "seed") {
        continueAfterFailure = false
        directory = NSTemporaryDirectory() + "daily-rules-ui-" + UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_DAILY_RULES"] = mode
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
    }

    private func click(_ element: XCUIElement) {
        if !element.exists { XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription) }
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func press(_ id: String) {
        let button = app.buttons[id]
        if !button.exists { XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription) }
        #if os(iOS)
        if id.hasPrefix("today."), app.scrollViews["today.scroll"].exists {
            let today = app.scrollViews["today.scroll"]
            let tab = app.buttons["root.tab.today"]
            for _ in 0..<3 {
                if button.frame.minY < today.frame.minY + 8 { today.swipeDown() }
                else if (tab.exists && button.frame.maxY > tab.frame.minY - 12) || !button.isHittable { today.swipeUp() }
                else { break }
            }
        }
        #endif
        let content = app.scrollViews["recurring.content"]
        for _ in 0..<3 where !button.isHittable && content.exists {
            let above = button.frame.midY < content.frame.minY + 60
            #if os(macOS)
            content.scroll(byDeltaX: 0, deltaY: above ? 350 : -350)
            #else
            if above { content.swipeDown() } else { content.swipeUp() }
            #endif
        }
        click(button)
    }

    private func openRules() {
        #if os(macOS)
        press("mac.nav.tasks.任务")
        press("mac.tasks.lens.时间")
        #else
        click(app.buttons.matching(NSPredicate(format: "label == %@", "任务")).firstMatch)
        press("tasks.lens.time")
        #endif
        press("tasks.time.recurringRules")
        XCTAssertTrue(app.buttons["recurring.new"].waitForExistence(timeout: 10))
    }

    private func openToday() {
        #if os(macOS)
        press("mac.nav.tasks.今天")
        #else
        press("root.tab.today")
        #endif
    }

    private func assertState(_ text: String) {
        let state = app.staticTexts["recurring.test.state"]
        if !state.exists { XCTAssertTrue(state.waitForExistence(timeout: 10), app.debugDescription) }
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        XCTAssertTrue(predicate.evaluate(with: state) || XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: state)], timeout: 8) == .completed,
                      "Expected \(text), got \(state.label) \(state.value ?? "")")
    }

    private func replaceDocument(_ text: String) {
        let editor = app.textViews["recurring.editor.document"]
        click(editor)
        #if os(macOS)
        editor.typeKey("a", modifierFlags: .command)
        #else
        if let value = editor.value as? String, !value.isEmpty {
            editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        #endif
        editor.typeText(text)
    }

    func testCreateEmptyCancelAndReopenDoesNotDuplicate() {
        launch("empty"); openRules()
        XCTAssertTrue(app.staticTexts["recurring.empty"].exists)
        press("recurring.new")
        XCTAssertFalse(app.buttons["recurring.editor.save"].isEnabled)
        press("recurring.editor.cancel")
        assertState("rules=0; occurrences=0")
        press("recurring.new")
        replaceDocument("合成每日小事\n合成正文")
        press("recurring.editor.save")
        assertState("rules=1; occurrences=1; today=1; planned=1")
        assertState("2026-11-05:合成每日小事:合成正文:planned")
        press("recurring.close"); press("tasks.time.recurringRules")
        assertState("rules=1; occurrences=1")
        press("recurring.new"); replaceDocument("不会保存的草稿")
        #if os(macOS)
        // Scope to the window because the Touch Bar can mirror both alert actions.
        let alertButtons = app.windows.buttons
        #else
        let alertButtons = app.buttons
        #endif
        press("recurring.editor.cancel"); click(alertButtons["继续编辑"])
        XCTAssertTrue(app.textViews["recurring.editor.document"].exists)
        press("recurring.editor.cancel"); click(alertButtons["放弃修改"])
        XCTAssertTrue(app.textViews["recurring.editor.document"].waitForNonExistence(timeout: 5))
        assertState("rules=1; occurrences=1")
    }

    func testTodayEmptyPlanningOpensManagerAndCreatesRule() {
        launch("empty"); openToday()

        press("today.plan.manageDailyRules")
        XCTAssertTrue(app.buttons["recurring.new"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["recurring.empty"].exists)

        press("recurring.new")
        XCTAssertFalse(app.buttons["recurring.editor.save"].isEnabled)
        press("recurring.editor.cancel")
        assertState("rules=0; occurrences=0")

        press("recurring.new")
        replaceDocument("Daily walk\nFive minutes")
        press("recurring.editor.save")
        assertState("rules=1; occurrences=1; today=1; planned=1")
        assertState("2026-11-05:Daily walk:Five minutes:planned")
        press("recurring.close")

        XCTAssertTrue(app.buttons["today.plan.manageDailyRules"].exists)
        XCTAssertTrue(app.buttons["today.plan.Daily walk"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testTodayWithPlannedTaskOpensManagerForRuleActions() {
        launch(); openToday()

        press("today.plan.manageDailyRules")
        XCTAssertTrue(app.buttons["recurring.edit.\(ruleID)"].exists)
        XCTAssertTrue(app.buttons["recurring.pause.\(ruleID)"].exists)
        XCTAssertTrue(app.buttons["recurring.end.\(ruleID)"].exists)

        press("recurring.edit.\(ruleID)")
        replaceDocument("新的每日练习\n修改从明天生效")
        press("recurring.editor.save")
        XCTAssertTrue(app.staticTexts["新的每日练习"].waitForExistence(timeout: 5))
        assertState("2026-11-05:每日练习:练习正文:planned")

        press("recurring.pause.\(ruleID)")
        XCTAssertTrue(app.buttons["recurring.pause.\(ruleID)"].label.contains("恢复"))
        press("recurring.pause.\(ruleID)")
        XCTAssertTrue(app.buttons["recurring.pause.\(ruleID)"].label.contains("暂停"))
        press("recurring.end.\(ruleID)")
        XCTAssertFalse(app.buttons["recurring.edit.\(ruleID)"].exists)
        assertState("rules=1; occurrences=1; today=1; planned=1")
        press("recurring.close")

        XCTAssertTrue(app.buttons["today.plan.manageDailyRules"].exists)
        XCTAssertTrue(app.buttons["today.plan.每日练习"].exists)
    }

    func testEditPauseResumeAndNextDayKeepsOriginalSnapshot() {
        launch(); openRules()
        press("recurring.edit.\(ruleID)")
        replaceDocument("明天的新练习\n明天的新正文")
        press("recurring.editor.save")
        assertState("2026-11-05:每日练习:练习正文:planned")
        XCTAssertTrue(app.staticTexts["recurring.effective.\(ruleID)"].exists)
        press("recurring.pause.\(ruleID)")
        XCTAssertTrue(app.buttons["recurring.pause.\(ruleID)"].label.contains("恢复"))
        assertState("today=1; planned=1")
        press("recurring.pause.\(ruleID)")
        XCTAssertTrue(app.buttons["recurring.pause.\(ruleID)"].label.contains("暂停"))
        press("recurring.test.nextDay")
        assertState("occurrences=2; today=1; planned=1")
        assertState("2026-11-06:明天的新练习:明天的新正文:planned")
        assertState("2026-11-05:每日练习:练习正文:planned")
    }

    func testCompleteSkipRestoreAndEveryChangeCanUndo() {
        launch(); openRules()
        press("recurring.today.complete.\(ruleID)")
        assertState("completed=1; skipped=0; rawDone=0")
        press("tasks.completion.undo"); assertState("planned=1; completed=0")
        press("recurring.today.skip.\(ruleID)")
        assertState("completed=0; skipped=1; rawDone=0")
        press("tasks.completion.undo"); assertState("planned=1; completed=0; skipped=0")
        press("recurring.today.skip.\(ruleID)")
        press("recurring.today.restore.\(ruleID)"); assertState("planned=1; completed=0; skipped=0")
        press("tasks.completion.undo"); assertState("skipped=1; rawDone=0")
        press("recurring.test.nextDay")
        assertState("occurrences=2; today=1; planned=1; completed=0; skipped=0")
        assertState("2026-11-05:每日练习:练习正文:notCompleted")
    }

    func testPauseAndEndStopFutureGenerationAndHideTemplate() {
        launch(); openRules()
        press("recurring.pause.\(ruleID)")
        press("recurring.test.nextDay"); assertState("occurrences=1; today=0")
        press("recurring.pause.\(ruleID)")
        press("recurring.test.nextDay"); assertState("occurrences=2; today=1")
        press("recurring.end.\(ruleID)")
        press("recurring.test.nextDay"); assertState("occurrences=2; today=0")
        XCTAssertFalse(app.buttons["recurring.edit.\(ruleID)"].exists)
    }

    func testTodayTimelineCompleteSkipRestoreAndUndo() {
        launch()
        #if os(macOS)
        press("mac.nav.tasks.今天")
        #else
        press("root.tab.today")
        #endif
        press("today.plan.每日练习"); press("today.complete.每日练习")
        press("tasks.completion.undo")
        press("today.plan.每日练习"); press("today.skip.每日练习")
        XCTAssertEqual(app.buttons["today.plan.每日练习"].value as? String, "今天没做")
        press("today.restore.每日练习")
        XCTAssertEqual(app.buttons["today.plan.每日练习"].value as? String, "未完成")
        press("tasks.completion.undo")
        XCTAssertEqual(app.buttons["today.plan.每日练习"].value as? String, "今天没做")
        openRules(); assertState("skipped=1; rawDone=0")
    }

    func testNextDayCanStartZenAndFinishWithoutCompletingTemplate() {
        launch(); openRules()
        press("recurring.today.complete.\(ruleID)")
        press("recurring.test.nextDay")
        assertState("today=1; planned=1; completed=0")
        press("recurring.close")
        #if os(macOS)
        press("mac.nav.tasks.今天")
        #else
        press("root.tab.today")
        #endif
        press("today.plan.每日练习"); press("today.zen.每日练习")
        XCTAssertTrue(app.staticTexts["zen.title"].waitForExistence(timeout: 10))
        #if os(macOS)
        XCTAssertEqual(app.staticTexts["zen.title"].value as? String, "每日练习")
        #else
        XCTAssertEqual(app.staticTexts["zen.title"].label, "每日练习")
        #endif
        press("zen.toggle"); press("zen.toggle"); press("zen.finish")
        press("today.plan.每日练习"); press("today.start.每日练习")
        press("today.focus.pause")
        press("today.plan.每日练习"); press("today.start.每日练习")
        press("today.focus.complete")
        openRules()
        assertState("today=1; planned=0; completed=1; skipped=0; rawDone=0")
        assertState("otherDayExecutions=0")
        assertState("2026-11-05:每日练习:练习正文:completed")
        assertState("2026-11-06:每日练习:练习正文:completed")
    }

    #if os(iOS)
    func testGenerationSaveFailureIsVisibleAndRetryCreatesTodayOnce() {
        launch("generationFailure"); openRules()
        XCTAssertTrue(app.staticTexts["recurring.error"].exists)
        assertState("occurrences=1; today=0")
        press("recurring.test.repairStore")
        press("recurring.retry")
        XCTAssertFalse(app.staticTexts["recurring.error"].exists)
        assertState("occurrences=2; today=1; planned=1")
        press("recurring.close"); press("tasks.time.recurringRules")
        assertState("occurrences=2; today=1; planned=1")
    }
    #endif
}
