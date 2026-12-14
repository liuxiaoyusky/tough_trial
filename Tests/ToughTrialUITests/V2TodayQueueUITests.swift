import XCTest

@MainActor
final class V2TodayQueueUITests: XCTestCase {
    func testSetPlanTimeDirectlyFromTodaySaveCancelAndClear() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["root.tab.today"].tap()
        app.buttons["today.quickAdd"].tap()
        let field = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("直接安排时间")
        app.buttons["today.quickAdd.submit"].tap()
        let edit = app.buttons["today.time.直接安排时间"]
        reveal(edit, app)
        XCTAssertTrue(edit.isHittable, "Entry is visible without selecting or opening task details")
        XCTAssertGreaterThanOrEqual(edit.frame.height, 44)
        edit.tap()
        XCTAssertTrue(app.datePickers["today.reminders.time"].waitForExistence(timeout: 5))
        app.buttons["today.reminders.cancel"].tap()
        let time = app.staticTexts["today.timeline.time.直接安排时间"]
        XCTAssertEqual(time.label, "今天")
        edit.tap()
        let picker = app.datePickers["today.reminders.time"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let wheels = picker.pickerWheels
        XCTAssertEqual(wheels.count, 2)
        let hour = wheels.element(boundBy: 0)
        let target = String(describing: hour.value!).contains("时") ? "10时" : "10"
        hour.adjust(toPickerWheelValue: target)
        let save = app.buttons["today.reminders.save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertNotEqual(time.label, "今天")
        let saved = time.label
        edit.tap()
        app.buttons["today.reminders.cancel"].tap()
        XCTAssertEqual(time.label, saved)
        edit.tap()
        app.buttons["today.reminders.clear"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(time.label, "今天")
        capture(app, "today-direct-plan-time")
        app.terminate()
    }

    func testTodayChronologicalOrderSurvivesCompletionAndRestore() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["root.tab.today"].tap()
        for name in ["排序无时间", "18:00 排序晚间", "09:00 排序早间"] {
            app.buttons["today.quickAdd"].tap()
            let field = app.textViews["today.quickAdd.document"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap(); field.typeText(name)
            app.buttons["today.quickAdd.submit"].tap()
        }
        let early = app.buttons["today.plan.09:00 排序早间"]
        let late = app.buttons["today.plan.18:00 排序晚间"]
        let untimed = app.buttons["today.plan.排序无时间"]
        // Measure the three rows in the same viewport, including the last lazy row.
        reveal(untimed, app)
        reveal(early, app)
        XCTAssertLessThan(early.frame.minY, late.frame.minY)
        XCTAssertLessThan(late.frame.minY, untimed.frame.minY)
        early.tap()
        let complete = app.buttons["today.complete.09:00 排序早间"]
        reveal(complete, app); complete.tap()
        XCTAssertEqual(early.value as? String, "已完成")
        XCTAssertLessThan(early.frame.minY, late.frame.minY)
        reveal(early, app); early.tap()
        let restore = app.buttons["today.restore.09:00 排序早间"]
        reveal(restore, app); restore.tap()
        XCTAssertEqual(early.value as? String, "未完成")
        reveal(untimed, app)
        XCTAssertLessThan(early.frame.minY, late.frame.minY)
        XCTAssertLessThan(late.frame.minY, untimed.frame.minY)
        capture(app, "today-chronological-order")
        app.terminate()
    }

    func testTodayHeaderSyncOptionsAndCancel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.terminate(); app.launch()
        app.buttons["root.tab.today"].tap()
        let sync = app.buttons["sync.status.open"]
        XCTAssertTrue(sync.isHittable); sync.tap()
        XCTAssertTrue(app.scrollViews["sync.status.content"].waitForExistence(timeout: 5))
        app.buttons["sync.status.close"].tap()
        app.buttons["today.options"].tap()
        app.buttons["today.reminders.open"].tap()
        XCTAssertTrue(app.staticTexts["today.reminders.empty"].waitForExistence(timeout: 5))
        app.buttons["today.reminders.close"].tap()
        app.buttons["today.quickAdd"].tap()
        XCTAssertTrue(app.textViews["today.quickAdd.document"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["today.quickAdd.submit"].isEnabled)
        app.buttons["today.quickAdd.cancel"].tap()
        XCTAssertTrue(app.buttons["today.emptyZen.chooseTask"].waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(app.staticTexts["today.heading"].frame.minY, sync.frame.maxY)
        capture(app, "today-header-empty-native")
        app.terminate()
    }

    func testNarrowTodayActionsStayReadableAndDoNotJump() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.terminate(); app.launch()
        app.buttons["root.tab.today"].tap()
        for name in ["布局跑步", "布局阅读"] {
            app.buttons["today.quickAdd"].tap()
            let field = app.textViews["today.quickAdd.document"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap(); field.typeText(name)
            app.buttons["today.quickAdd.submit"].tap()
        }
        start("布局跑步", app)
        let scroll = app.scrollViews["today.scroll"]
        scroll.swipeDown(); scroll.swipeDown()
        let heading = app.staticTexts["today.heading"]
        XCTAssertTrue(heading.isHittable)
        let initialY = heading.frame.minY
        app.buttons["today.plan.布局阅读"].tap()
        capture(app, "today-narrow-selected-actions")
        XCTAssertEqual(heading.frame.minY, initialY, accuracy: 2, "普通选中不能强制居中滚动")
        XCTAssertGreaterThanOrEqual(heading.frame.minY, app.buttons["sync.status.open"].frame.maxY)
        for id in ["today.details.布局阅读", "today.start.布局阅读", "today.zen.布局阅读", "today.complete.布局阅读"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertLessThanOrEqual(button.frame.height, 56, "文字应横排，不得被压成竖排")
            XCTAssertGreaterThanOrEqual(button.frame.width, 100)
        }
        app.buttons["today.details.布局阅读"].tap()
        XCTAssertTrue(app.buttons["tasks.detail.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, "布局阅读")
        app.buttons["tasks.detail.close"].tap()
        app.buttons["root.tab.today"].tap()
        start("布局阅读", app)
        XCTAssertFalse(app.buttons["today.plan.布局阅读"].exists)
        XCTAssertTrue(app.buttons["today.plan.布局跑步"].exists)
        let pause = app.buttons["today.focus.pause"]
        reveal(pause, app); pause.tap()
        let reading = app.buttons["today.plan.布局阅读"]
        reveal(reading, app); reading.tap()
        let zen = app.buttons["today.zen.布局阅读"]
        reveal(zen, app); zen.tap()
        XCTAssertTrue(app.staticTexts["zen.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["zen.title"].label, "布局阅读")
        app.buttons["zen.finish"].tap()
        XCTAssertTrue(app.buttons["today.quickAdd"].waitForExistence(timeout: 5))
        reveal(reading, app); reading.tap()
        let complete = app.buttons["today.complete.布局阅读"]
        reveal(complete, app); complete.tap()
        XCTAssertEqual(reading.value as? String, "已完成")
        reading.tap()
        let restore = app.buttons["today.restore.布局阅读"]
        reveal(restore, app); restore.tap()
        XCTAssertEqual(reading.value as? String, "未完成")
        XCTAssertFalse(app.buttons["today.focus.pause"].exists)
        app.terminate()
    }

    func testTodayScrollsHeroAndKeepsQuietCompletedTimeline() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.terminate(); app.launch()
        app.buttons["root.tab.today"].tap()
        let names = ["阅读一页", "整理资料", "写作练习", "买早餐", "回访计划", "预备邮件", "整理笔记", "晚上散步", "记录想法", "备份资料", "核对清单", "准备明天"]
        for name in names {
            app.buttons["today.quickAdd"].tap()
            let document = app.textViews["today.quickAdd.document"]
            XCTAssertTrue(document.waitForExistence(timeout: 5))
            document.tap(); document.typeText(name)
            app.buttons["today.quickAdd.submit"].tap()
        }
        start(names[0], app)
        let pause = app.buttons["today.focus.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 { scroll.swipeUp() }
        capture(app, "today-scrolls-to-details-native")
        XCTAssertLessThanOrEqual(pause.frame.maxY, app.frame.minY,
                                 "主卡片必须随页面滚出视口，给下方内容让出空间")
        XCTAssertTrue(app.buttons["today.quickAdd"].isHittable)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '执行中'")).firstMatch.exists)
        app.buttons["today.quickAdd"].tap()
        XCTAssertFalse(app.buttons["today.quickAdd.submit"].isEnabled)
        let draft = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        draft.tap(); draft.typeText("未保存草稿")
        app.buttons["today.quickAdd.cancel"].tap()
        let discard = app.alerts["放弃未保存的修改？"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.buttons["继续编辑"].tap()
        XCTAssertEqual(draft.value as? String, "未保存草稿")
        app.buttons["today.quickAdd.cancel"].tap()
        discard.buttons["放弃修改"].tap()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["today.plan.未保存草稿"].exists)

        let lastRow = app.buttons["today.plan.\(names.last!)"]
        reveal(lastRow, app)
        let time = app.staticTexts["today.timeline.time.\(names.last!)"]
        XCTAssertTrue(time.exists)
        XCTAssertEqual(time.label, "今天")
        XCTAssertLessThan(time.frame.maxX, lastRow.frame.minX)

        let complete = app.buttons["today.focus.complete"]
        reveal(complete, app); complete.tap()
        let done = app.buttons["today.plan.\(names[0])"]
        reveal(done, app)
        XCTAssertEqual(done.value as? String, "已完成")
        XCTAssertTrue(done.label.contains("已完成"))
        XCTAssertFalse(app.buttons["today.restore.\(names[0])"].exists,
                       "完成条目的恢复操作应默认收起")
        let completedHeight = done.frame.height
        let pending = app.buttons["today.plan.\(names[1])"]
        reveal(pending, app)
        XCTAssertEqual(pending.value as? String, "未完成")
        XCTAssertLessThan(completedHeight, pending.frame.height)
        XCTAssertGreaterThanOrEqual(completedHeight, 44)
        reveal(done, app)
        capture(app, "today-quiet-completed-timeline-native")
        done.tap()
        let restore = app.buttons["today.restore.\(names[0])"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5)); restore.tap()
        XCTAssertEqual(done.value as? String, "未完成")
        XCTAssertFalse(app.buttons["today.focus.pause"].exists)
        app.terminate()
    }

    func testQueuePauseCompleteRestoreAndCaptureReview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.terminate(); app.launch()
        app.buttons["root.tab.today"].tap()
        XCTAssertTrue(app.buttons["today.emptyZen.startUnlinked"].waitForExistence(timeout: 5))
        capture(app, "today-empty-native")
        for name in ["页面评审", "整理素材", "同步方案"] {
            app.buttons["today.quickAdd"].tap()
            let field = app.textViews["today.quickAdd.document"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap(); field.typeText(name)
            app.buttons["today.quickAdd.submit"].tap()
        }
        start("整理素材", app)
        start("页面评审", app)
        XCTAssertTrue(app.buttons["today.plan.整理素材"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["today.queue.整理素材"].exists)
        XCTAssertFalse(app.buttons["today.plan.页面评审"].exists)
        reveal(app.buttons["today.focus.pause"], app)
        capture(app, "today-native")
        app.buttons["today.focus.pause"].tap()
        XCTAssertTrue(app.buttons["today.plan.页面评审"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["today.queue.整理素材"].exists)
        XCTAssertFalse(app.buttons["today.focus.complete"].exists, "暂停不能自动启动旧任务")
        capture(app, "today-paused-native")
        start("整理素材", app)
        reveal(app.buttons["today.focus.complete"], app)
        app.buttons["today.focus.complete"].tap()
        let done = app.buttons["today.plan.整理素材"]
        reveal(done, app)
        XCTAssertEqual(done.value as? String, "已完成")
        XCTAssertTrue(done.label.contains("已完成"))
        let restored = app.buttons["today.restore.整理素材"]
        XCTAssertFalse(restored.exists)
        let pending = app.buttons["today.plan.同步方案"]
        XCTAssertLessThan(done.frame.height, pending.frame.height)
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        capture(app, "today-completed-native")
        done.tap()
        reveal(restored, app)
        restored.tap()
        XCTAssertFalse(app.buttons["today.restore.整理素材"].exists)
        XCTAssertFalse(app.buttons["today.focus.complete"].exists)
        start("页面评审", app)
        XCTAssertTrue(app.buttons["today.focus.pause"].waitForExistence(timeout: 5))
        app.terminate()
    }

    // Keep the existing test entry points while exercising the current, upward-growing canvas.
    func testInvertedTreeModesFocusAndControls() {
        let app = openStructure()
        let rootName = "建立稳定创作系统"
        let root = treeButton("node", rootName, app)
        XCTAssertEqual(app.buttons["growth.roots"].label, rootName)
        XCTAssertEqual(app.buttons.matching(identifier: "growth.roots").count, 1)
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        let branch = treeButton("fold", "定位", app)
        let other = treeButton("fold", "选题库", app)
        XCTAssertTrue(branch.isHittable)
        XCTAssertTrue(other.isHittable)
        XCTAssertLessThan(branch.frame.maxY, root.frame.minY)
        XCTAssertLessThan(branch.frame.maxX, other.frame.minX)
        XCTAssertGreaterThanOrEqual(branch.frame.width, 43.99)
        XCTAssertGreaterThanOrEqual(branch.frame.height, 43.99)
        XCTAssertFalse(treeButton("fold", rootName, app).frame.intersects(root.frame))
        capture(app, "growth-native-overview")
        let leaf = treeButton("node", "内容边界", app)
        XCTAssertTrue(leaf.exists)
        branch.tap()
        XCTAssertTrue(leaf.waitForNonExistence(timeout: 5))
        XCTAssertTrue(branch.label.hasPrefix("展开"))
        XCTAssertTrue(other.isHittable)
        branch.tap()
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        openTreeDetail("定位", app)
        capture(app, "growth-native-selection")
        focusTreeDetail(app)
        XCTAssertTrue(app.buttons["growth.up"].isHittable)
        capture(app, "growth-native-focus")
        app.buttons["growth.up"].tap()
        XCTAssertTrue(app.buttons["growth.whole"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(other.isHittable)

        let fit = app.buttons["growth.fit"]
        fit.tap()
        let before = root.frame
        app.buttons["growth.zoomIn"].tap()
        XCTAssertNotEqual(root.frame, before)
        app.buttons["growth.zoomOut"].tap()
        fit.tap()
        XCTAssertEqual(root.frame.midY, before.midY, accuracy: 1)
        let canvas = app.descendants(matching: .any)["growth.canvas"]
        // Pinching can move the root outside the viewport and remove its hit target.
        let nodes = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.node.'"))
        let visibleBefore = nodes.allElementsBoundByIndex.map(\.frame)
        canvas.pinch(withScale: 1.2, velocity: 1)
        let visibleAfter = nodes.allElementsBoundByIndex.map(\.frame)
        XCTAssertFalse(visibleAfter.isEmpty)
        XCTAssertNotEqual(visibleAfter, visibleBefore)
        fit.tap()
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        XCTAssertEqual(root.frame.midY, before.midY, accuracy: 1)
        app.buttons["growth.add"].tap()
        XCTAssertTrue(app.staticTexts[rootName].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["growth.form.save"].isEnabled)
        app.buttons["growth.form.cancel"].tap()
        XCTAssertTrue(root.isHittable)
        app.buttons["tasks.lens.list"].tap()
        app.buttons["tasks.capture.open"].tap()
        XCTAssertFalse(app.buttons["tasks.capture.submit"].isEnabled)
        app.buttons["tasks.capture.cancel"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", rootName)).firstMatch.waitForExistence(timeout: 4))
        app.buttons["tasks.lens.structure"].tap()
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["growth.roots"].label, rootName)
    }

    func testInvertedSixLevelsAndEmptyModes() {
        let app = openStructure(sixLevels: true)
        let leafTitle = "整理三个真实案例并写出各自的开头与结尾"
        let leaf = treeButton("node", leafTitle, app)
        let sibling = treeButton("node", "同级分支：选题库", app)
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        XCTAssertTrue(sibling.isHittable)
        XCTAssertLessThan(leaf.frame.midY, sibling.frame.midY)
        capture(app, "growth-six-levels")
        let branch = treeButton("fold", "知识分享系列", app)
        branch.tap()
        XCTAssertTrue(leaf.waitForNonExistence(timeout: 5))
        XCTAssertTrue(sibling.isHittable)
        branch.tap()
        app.buttons["growth.fit"].tap()
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        XCTAssertTrue(leaf.isHittable)
        openTreeDetail(leafTitle, app)
        focusTreeDetail(app)
        let up = app.buttons["growth.up"]
        for title in ["文章结构训练", "写作方法专题", "知识分享系列", "定位与内容策略"] {
            up.tap()
            let path = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " / " + title)).firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 4), app.debugDescription)
        }
        up.tap()
        XCTAssertTrue(up.waitForNonExistence(timeout: 3))
        XCTAssertTrue(sibling.isHittable)
        app.buttons["tasks.lens.list"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == '另一棵树：健康计划'")).firstMatch.exists)
        app.terminate()

        app.launchEnvironment = ["TOUGH_TRIAL_UI_TEST_EMPTY": "1"]
        app.launch()
        app.buttons["root.tab.tasks"].tap()
        app.buttons["tasks.lens.structure"].tap()
        XCTAssertTrue(app.staticTexts["你想慢慢学会什么？"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["growth.create"].isHittable)
        XCTAssertFalse(app.buttons["growth.roots"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["growth.canvas"].exists)
        XCTAssertFalse(app.buttons["growth.collectLoose"].isEnabled)
        XCTAssertFalse(app.buttons["tasks.structure.mode.directory"].exists)
        capture(app, "structure-empty-native")
    }

    func testStructureCompletedNodesRestoreAndUndo() {
        let app = openStructure()
        let leaf = treeButton("node", "内容边界", app)
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        XCTAssertTrue(leaf.label.contains("已完成"))
        capture(app, "structure-completed-leaf-native")
        openTreeDetail("内容边界", app)
        let complete = app.buttons["growth.complete"]
        XCTAssertEqual(complete.label, "恢复未完成")
        complete.tap()
        XCTAssertEqual(complete.label, "标记完成")
        complete.tap()
        XCTAssertEqual(complete.label, "恢复未完成")
        app.buttons["growth.detail.close"].tap()
        XCTAssertTrue(leaf.label.contains("已完成"))
        let root = treeButton("node", "建立稳定创作系统", app)
        openTreeDetail("建立稳定创作系统", app)
        XCTAssertEqual(complete.label, "标记完成")
        complete.tap()
        XCTAssertEqual(complete.label, "恢复未完成")
        app.buttons["growth.detail.close"].tap()
        XCTAssertTrue(root.label.contains("已完成"))
        XCTAssertTrue(leaf.label.contains("已完成"))
        capture(app, "structure-completed-parent-native")
        app.buttons["growth.undo"].tap()
        XCTAssertTrue(app.staticTexts["growth.receipt"].wait(for: \.label, toEqual: "已撤销", timeout: 5))
        XCTAssertFalse(root.label.contains("已完成"))
        XCTAssertTrue(leaf.label.contains("已完成"))
        openTreeDetail("建立稳定创作系统", app)
        XCTAssertEqual(complete.label, "标记完成")
        app.buttons["growth.detail.close"].tap()
    }

    func testMorePluginsUsesPaperThemeAndEditsNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["root.tab.exploration"].exists)
        app.buttons["root.tab.morePlugins"].tap()
        XCTAssertTrue(app.navigationBars["更多"].exists)
        app.buttons["morePlugins.editNavigation"].tap()
        XCTAssertTrue(app.navigationBars["编辑底部导航"].exists)
        revealList(app.buttons["navigation.remove.exploration"], app)
        app.buttons["navigation.remove.exploration"].tap()
        revealList(app.buttons["navigation.add.recall"], app)
        XCTAssertTrue(app.buttons["navigation.add.recall"].isEnabled)
        app.buttons["navigation.add.recall"].tap()
        XCTAssertTrue(app.buttons["root.tab.recall"].waitForExistence(timeout: 5))
        revealList(app.buttons["navigation.remove.assistant"], app)
        app.buttons["navigation.remove.assistant"].tap()
        revealList(app.buttons["navigation.add.transcription"], app)
        app.buttons["navigation.add.transcription"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'root.tab.'")).count, 5)
        XCTAssertTrue(app.buttons["root.tab.transcription"].exists)
        XCTAssertFalse(app.buttons["root.tab.capture"].exists)
        capture(app, "navigation-editor-five-tabs-native")
        app.navigationBars["编辑底部导航"].buttons.firstMatch.tap()
        let taskTab = app.buttons["root.tab.tasks"]
        let moreTab = app.buttons["root.tab.morePlugins"]
        taskTab.press(forDuration: 1, thenDragTo: moreTab)
        moreTab.press(forDuration: 1, thenDragTo: taskTab)
        XCTAssertLessThan(app.buttons["root.tab.transcription"].frame.midX, moreTab.frame.midX)
        XCTAssertLessThan(moreTab.frame.midX, taskTab.frame.midX)
        capture(app, "more-plugins-paper-five-tabs-native")
        app.buttons["morePlugins.open.ownProfile"].tap()
        XCTAssertTrue(app.buttons["profile.showQR"].waitForExistence(timeout: 5))
        app.navigationBars["我的资料"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        XCTAssertTrue(app.buttons["profile.showQR"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["morePlugins.editNavigation"].isHittable)
        revealList(app.buttons["morePlugins.settings"], app)
        app.buttons["morePlugins.settings"].tap()
        XCTAssertTrue(app.switches["plugin.toggle.tasks"].waitForExistence(timeout: 5))
        let back = app.navigationBars["功能与插件"].buttons.firstMatch
        let syncStatus = app.buttons["sync.status.open"]
        XCTAssertTrue(syncStatus.exists)
        XCTAssertGreaterThanOrEqual(back.frame.minY, syncStatus.frame.maxY)
        back.tap()
        XCTAssertTrue(app.navigationBars["更多"].waitForExistence(timeout: 5))
        // The list can return to the bottom with its first row unloaded.
        app.swipeDown(velocity: .fast)
        revealList(app.buttons["morePlugins.editNavigation"], app)
        app.buttons["morePlugins.editNavigation"].tap()
        app.buttons["navigation.remove.tasks"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'root.tab.'")).count, 4)
        app.buttons["navigation.remove.transcription"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'root.tab.'")).count, 3)
        app.buttons["navigation.remove.recall"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'root.tab.'")).count, 2)
        XCTAssertFalse(app.buttons["navigation.remove.today"].isEnabled)
        XCTAssertFalse(app.buttons["navigation.remove.morePlugins"].exists)
        capture(app, "navigation-editor-two-tabs-native")
        for id in ["tasks", "transcription", "capture"] {
            let add = app.buttons["navigation.add.\(id)"]
            revealList(add, app); add.tap()
        }
        revealList(app.buttons["navigation.add.recall"], app)
        XCTAssertFalse(app.buttons["navigation.add.recall"].isEnabled)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'root.tab.'")).count, 5)
        revealList(app.staticTexts["navigation.constraints"], app)
        XCTAssertTrue(app.staticTexts["navigation.constraints"].label.contains("2–5"))
        app.navigationBars["编辑底部导航"].buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["root.tab.capture"].exists)
        app.buttons["root.tab.today"].tap()
        XCTAssertTrue(app.buttons["root.tab.today"].isSelected)
        app.terminate()
    }

    func testCaptureActualTaskViews() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launch()
        app.buttons["root.tab.tasks"].tap()
        for (id, name) in [("list", "tasks-list-native"), ("structure", "tasks-structure-native"), ("time", "tasks-time-native"), ("fishbone", "tasks-fishbone-native")] {
            let button = app.buttons["tasks.lens.\(id)"]
            XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
            button.tap()
            capture(app, name)
        }
    }

    func testCaptureOtherActualModulesAndZen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launch()
        app.buttons["root.tab.assistant"].tap()
        capture(app, "assistant-native")
        openCaptureFromMore(app)
        capture(app, "capture-native")
        app.navigationBars["随手记"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        XCTAssertTrue(app.segmentedControls["capture.sections"].waitForNonExistence(timeout: 5))
        capture(app, "more-plugins-native")
        app.buttons["morePlugins.open.recall"].tap()
        XCTAssertTrue(app.buttons["recall.mode.text"].waitForExistence(timeout: 5))
        capture(app, "recall-native")
        app.terminate(); app.launch()
        app.buttons["root.tab.morePlugins"].tap()
        app.buttons["morePlugins.open.ownProfile"].tap()
        XCTAssertTrue(app.buttons["profile.showQR"].waitForExistence(timeout: 5))
        capture(app, "my-home-native")
        app.buttons["profile.showQR"].tap()
        capture(app, "qr-share-native")
        app.terminate(); app.launch()
        app.buttons["root.tab.today"].tap()
        let direct = app.buttons["today.emptyZen.startUnlinked"]
        if direct.exists {
            direct.tap()
            XCTAssertTrue(app.buttons["zen.close"].waitForExistence(timeout: 5))
            app.buttons["zen.close"].tap()
            app.buttons["today.focus.zen"].tap()
            XCTAssertTrue(app.buttons["zen.finish"].waitForExistence(timeout: 5))
            app.buttons["zen.finish"].tap()
            XCTAssertTrue(direct.waitForExistence(timeout: 5))
        }
    }

    func testQueueFocusSwitchAndFinanceCapture() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.terminate(); app.launch()
        app.buttons["root.tab.today"].tap()
        for name in ["甲任务", "乙任务"] {
            app.buttons["today.quickAdd"].tap()
            let field = app.textViews["today.quickAdd.document"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["today.quickAdd.submit"].isEnabled)
            field.tap(); field.typeText(name)
            app.buttons["today.quickAdd.submit"].tap()
            start(name, app)
        }
        let pausedA = app.buttons["today.plan.甲任务"]
        reveal(pausedA, app)
        XCTAssertEqual(pausedA.value as? String, "未完成")
        XCTAssertFalse(app.buttons["today.queue.甲任务"].exists)
        start("甲任务", app)
        let pausedB = app.buttons["today.plan.乙任务"]
        reveal(pausedB, app)
        XCTAssertEqual(pausedB.value as? String, "未完成")
        XCTAssertFalse(pausedA.exists)
        XCTAssertFalse(app.buttons["today.queue.乙任务"].exists)
        reveal(app.buttons["today.focus.zen"], app)
        app.buttons["today.focus.zen"].tap()
        XCTAssertTrue(app.buttons["zen.close"].waitForExistence(timeout: 5))
        app.buttons["zen.close"].tap()
        reveal(app.buttons["today.focus.complete"], app)
        app.buttons["today.focus.complete"].tap()
        XCTAssertFalse(app.buttons["today.queue.乙任务"].exists)
        let done = app.buttons["today.plan.甲任务"]
        reveal(done, app)
        XCTAssertEqual(done.value as? String, "已完成")
        XCTAssertFalse(app.buttons["today.restore.甲任务"].exists)
        XCTAssertFalse(app.buttons["today.focus.complete"].exists)
        reveal(pausedB, app)
        XCTAssertEqual(pausedB.value as? String, "未完成")
        openCaptureFromMore(app)
        app.segmentedControls["capture.sections"].buttons["记账"].tap()
        let finance = app.buttons["finance.open"]
        XCTAssertTrue(finance.waitForExistence(timeout: 5)); finance.tap()
        XCTAssertTrue(app.buttons["finance.add"].waitForExistence(timeout: 5))
        capture(app, "finance-native")
    }

    private func openCaptureFromMore(_ app: XCUIApplication) {
        app.buttons["root.tab.morePlugins"].tap()
        let capture = app.buttons["morePlugins.open.capture"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        capture.tap()
        XCTAssertTrue(app.segmentedControls["capture.sections"].waitForExistence(timeout: 5))
    }

    private func revealList(_ element: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<8 {
            let top = app.navigationBars.firstMatch.frame.maxY
            if element.exists && element.isHittable && element.frame.minY >= top &&
                element.frame.maxY < app.buttons["root.tab.morePlugins"].frame.minY { return }
            if element.exists && element.frame.minY < top { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    private func openStructure(sixLevels: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        if sixLevels { app.launchEnvironment["TOUGH_TRIAL_UI_TEST_SIX_LEVELS"] = "1" }
        app.launch()
        app.buttons["root.tab.tasks"].tap()
        let structure = app.buttons["tasks.lens.structure"]
        XCTAssertGreaterThanOrEqual(structure.frame.height, 43.99)
        structure.tap()
        XCTAssertTrue(app.buttons["growth.fit"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["tasks.structure.mode.directory"].exists)
        XCTAssertFalse(app.buttons["tasks.structure.mode.inverted"].exists)
        return app
    }

    private func treeButton(_ kind: String, _ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                         "growth.\(kind).", title)).firstMatch
    }

    private func openTreeDetail(_ title: String, _ app: XCUIApplication) {
        let node = treeButton("node", title, app)
        if node.exists && node.isHittable {
            node.tap()
        } else {
            app.buttons["growth.nodeNavigator"].tap()
            let entry = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.navigate.' AND label == %@", title)).firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.tap()
        }
        let heading = app.staticTexts["growth.detail.title"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, title)
    }

    private func focusTreeDetail(_ app: XCUIApplication) {
        let focus = app.buttons["growth.focus"]
        for _ in 0..<5 where !focus.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(focus.isHittable)
        focus.tap()
        XCTAssertTrue(app.buttons["growth.up"].waitForExistence(timeout: 5))
    }

    private func start(_ name: String, _ app: XCUIApplication) {
        let row = app.buttons["today.plan.\(name)"]
        reveal(row, app); row.tap()
        let button = app.buttons["today.start.\(name)"]
        reveal(button, app); button.tap()
    }

    private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
        let scroll = app.scrollViews["today.scroll"]
        // A lazy row above the viewport may have been released since the last gesture.
        if !element.exists { scroll.swipeDown(velocity: .fast) }
        for _ in 0..<12 {
            let frame = element.exists ? element.frame : .zero
            let viewport = scroll.frame
            if element.exists && element.isHittable && frame.minY >= viewport.minY + 4 && frame.maxY <= viewport.maxY - 100 { return }
            let down = element.exists && frame.minY < viewport.minY + 4
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: down ? 0.3 : 0.7))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: down ? 0.7 : 0.3))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        // SwiftUI lens transitions can outlive XCTest's idle heuristic.
        let settled = expectation(description: "Review transition settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { settled.fulfill() }
        wait(for: [settled], timeout: 3)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
    }
}
