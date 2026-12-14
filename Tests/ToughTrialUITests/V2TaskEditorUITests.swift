import XCTest

@MainActor
final class V2TaskEditorUITests: XCTestCase {
    func testActivityTagCreateCancelAndAssign() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["root.tab.tasks"].waitForExistence(timeout: 5))
        app.buttons["root.tab.tasks"].tap()
        app.buttons["activityTag.manage"].tap()
        XCTAssertFalse(app.buttons["activityTag.reclassifyAll"].isEnabled)
        func reveal(_ button: XCUIElement) {
            for _ in 0..<8 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, app.debugDescription)
        }
        reveal(app.buttons["activityTag.new"])
        app.buttons["activityTag.new"].tap()
        XCTAssertFalse(app.buttons["activityTag.save"].isEnabled)
        app.buttons["取消"].tap()
        app.buttons["activityTag.new"].tap()
        let name = app.textFields["activityTag.name"]
        name.tap(); name.typeText("Fitness")
        XCTAssertFalse(app.buttons["activityTag.save"].isEnabled)
        let group = app.textFields["activityTag.group"]
        group.tap(); group.typeText("Personal")
        app.buttons["activityTag.save"].tap()
        XCTAssertTrue(app.staticTexts["Fitness"].waitForExistence(timeout: 3))
        app.buttons["完成"].tap()
        app.buttons["tasks.capture.open"].tap()
        let input = app.textViews["tasks.capture.document"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText("Workout")
        app.buttons["tasks.capture.submit"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == 'Workout'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        let picker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'activityTag.picker.'")).firstMatch
        reveal(picker); picker.tap()
        app.buttons["Personal"].tap()
        let fitness = app.buttons["Fitness"]
        XCTAssertTrue(fitness.isHittable, app.debugDescription)
        fitness.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(picker.label, "Fitness")
        picker.tap(); app.buttons["待分类"].tap()
        XCTAssertTrue(picker.label.contains("待分类"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "iPhone 活动标签"; shot.lifetime = .keepAlways; add(shot)
        app.terminate()
    }

    override func setUp() { super.setUp(); continueAfterFailure = false }

    func testCurrentListQuickActionsAndLatestCompletionUndo() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch(); app.buttons["root.tab.tasks"].tap()
        for title in ["Goal", "First", "Second"] {
            app.buttons["tasks.capture.open"].tap()
            let field = app.textViews["tasks.capture.document"]
            XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText(title)
            app.buttons["tasks.capture.submit"].tap()
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5))
        }
        func row(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == %@", title)).firstMatch
        }
        let firstID = app.buttons["完成：First"].identifier.replacingOccurrences(of: "tasks.complete.", with: "")
        let today = app.buttons["tasks.quick.today." + firstID]
        today.tap(); XCTAssertFalse(today.isEnabled); XCTAssertEqual(today.label, "已在今日")
        app.buttons["tasks.quick.undo." + firstID].tap(); XCTAssertTrue(today.isEnabled)
        today.tap()
        app.buttons["tasks.quick.tree." + firstID].tap()
        app.buttons["task.actions.cancel"].tap()
        XCTAssertEqual(app.buttons["tasks.quick.tree." + firstID].label, "加入成长树")
        app.buttons["tasks.quick.tree." + firstID].tap()
        app.buttons["tree.destination.new"].tap()
        let newRoot = app.textFields["tree.destination.title"]
        XCTAssertTrue(newRoot.waitForExistence(timeout: 5)); newRoot.tap(); newRoot.typeText("New goal")
        app.buttons["tree.destination.create"].tap()
        XCTAssertEqual(app.buttons["tasks.quick.tree." + firstID].label, "调整树位置")
        app.buttons["tasks.quick.showTree." + firstID].tap()
        XCTAssertTrue(app.buttons["growth.detail.close"].waitForExistence(timeout: 5))
        app.buttons["growth.detail.close"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "growth.roots").firstMatch.waitForExistence(timeout: 5))
        app.buttons["tasks.lens.list"].tap()
        app.buttons["完成：First"].tap()
        XCTAssertTrue(row("First").waitForNonExistence(timeout: 2), app.debugDescription)
        app.buttons["完成：Second"].tap()
        XCTAssertFalse(row("Second").exists)
        XCTAssertTrue(app.staticTexts["已完成：Second"].exists)
        app.buttons["tasks.completion.undo"].tap()
        XCTAssertTrue(row("Second").exists); XCTAssertTrue(row("First").waitForNonExistence(timeout: 2), app.debugDescription)
        let filter = app.segmentedControls["tasks.list.filter"]
        filter.buttons["已完成"].tap()
        XCTAssertTrue(row("First").exists); XCTAssertFalse(row("Second").exists)
        app.buttons["恢复未完成：First"].tap()
        XCTAssertTrue(app.staticTexts["暂无已完成的任务"].exists)
        filter.buttons["当前"].tap()
        app.buttons["完成：Second"].tap()
        let undo = app.buttons["tasks.completion.undo"]
        XCTAssertTrue(undo.exists)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 7))
        XCTAssertFalse(row("Second").exists)
        filter.buttons["已完成"].tap(); XCTAssertTrue(row("Second").exists)
        // Returning from a completed task detail preserves its Completed destination.
        row("Second").tap()
        let locate = app.buttons["task.actions.locate"]
        let footer = app.buttons["tasks.detail.complete"]
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        XCTAssertTrue(locate.waitForExistence(timeout: 5))
        // A menu below the fixed action bar can have an accessibility frame before it is visible.
        if locate.frame.maxY >= footer.frame.minY - 12 { app.swipeUp() }
        XCTAssertLessThan(locate.frame.maxY, footer.frame.minY)
        XCTAssertTrue(locate.isHittable)
        locate.tap()
        let list = app.collectionViews.buttons["列表"]
        XCTAssertTrue(list.waitForExistence(timeout: 3))
        list.tap()
        XCTAssertTrue(row("Second").waitForExistence(timeout: 5))
        XCTAssertTrue(filter.buttons["已完成"].isSelected)
        XCTAssertFalse(row("First").exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "iphone-current-completed"; shot.lifetime = .keepAlways; add(shot)
        filter.buttons["当前"].tap()
        XCTAssertTrue(row("First").waitForExistence(timeout: 5))
        XCTAssertFalse(row("Second").exists)
        let current = XCTAttachment(screenshot: app.screenshot()); current.name = "iphone-task-shortcuts"; current.lifetime = .keepAlways; add(current)
        app.terminate()
    }

    func testTaskRelationshipsSelectExistingAndCreateChild() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch(); app.buttons["root.tab.tasks"].tap()
        func tap(_ id: String) {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<5 where !button.isHittable { app.swipeUp() }
            button.tap()
        }
        for title in ["Compose root", "Compose child"] {
            tap("tasks.capture.open")
            let input = app.textViews["tasks.capture.document"]
            XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText(title)
            tap("tasks.capture.submit")
        }
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == 'Compose root'")).firstMatch.tap()
        tap("task.actions.children")
        XCTAssertFalse(app.buttons["task.actions.attach"].isEnabled)
        tap("task.actions.createRelated")
        XCTAssertFalse(app.buttons["task.actions.new.submit"].isEnabled)
        tap("task.actions.new.cancel")
        tap("task.actions.children")
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.actions.candidate.' AND label CONTAINS 'Compose child'")).firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 5)); candidate.tap(); candidate.tap()
        XCTAssertFalse(app.buttons["task.actions.attach"].isEnabled)
        candidate.tap(); tap("task.actions.attach")
        tap("task.actions.children")
        XCTAssertFalse(candidate.isEnabled)
        tap("task.actions.cancel")
        let undo = app.buttons["task.actions.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        // Accessibility coordinates can round an exact 44 pt edge to 43.999999999999986.
        XCTAssertGreaterThanOrEqual(undo.frame.width, 44 - 0.001)
        XCTAssertGreaterThanOrEqual(undo.frame.height, 44 - 0.001)
        XCTAssertLessThanOrEqual(undo.frame.maxY, app.buttons["tasks.detail.complete"].frame.minY - 10)
        tap("task.actions.undo")
        XCTAssertTrue(app.staticTexts["task.actions.feedback"].wait(for: \.label, toEqual: "已撤销", timeout: 3))
        tap("task.actions.children"); XCTAssertTrue(candidate.isEnabled)
        tap("task.actions.createRelated")
        let input = app.textViews["task.actions.new.document"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("New child")
        tap("task.actions.new.submit")
        tap("task.actions.locate"); app.buttons["树中位置"].tap()
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["growth.detail.title"].label, "Compose root")
        tap("growth.detail.close")
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "task-actions-iphone-tree"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testTaskActionsConnectTodayTreeTimeAndHistory() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch(); app.buttons["root.tab.tasks"].tap()
        func tap(_ id: String) {
            let button = app.buttons[id]
            if !button.exists { XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription) }
            let footer = app.buttons["tasks.detail.complete"]
            if ["task.actions.undo", "task.actions.locate"].contains(id), footer.exists, button.frame.maxY >= footer.frame.minY - 12 {
                app.swipeUp()
            }
            for _ in 0..<5 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, app.debugDescription); button.tap()
        }
        func locate(_ label: String) { tap("task.actions.locate"); app.buttons[label].tap() }
        for title in ["Action parent", "Action child"] {
            tap("tasks.capture.open")
            let input = app.textViews["tasks.capture.document"]
            XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText(title)
            tap("tasks.capture.submit")
        }
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == 'Action child'")).firstMatch.tap()
        tap("task.actions.schedule"); tap("task.actions.cancel")
        tap("task.actions.today")
        XCTAssertFalse(app.buttons["task.actions.today"].isEnabled)
        tap("task.actions.undo")
        XCTAssertTrue(app.buttons["task.actions.today"].isEnabled)
        tap("task.actions.today")
        let reschedule = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.actions.reschedule.'")).firstMatch
        XCTAssertTrue(reschedule.waitForExistence(timeout: 5)); reschedule.tap()
        tap("task.actions.dateTomorrow"); tap("task.actions.saveDate")
        XCTAssertTrue(app.buttons["task.actions.today"].isEnabled)
        tap("task.actions.undo")
        XCTAssertTrue(app.staticTexts["task.actions.feedback"].wait(for: \.label, toEqual: "已撤销", timeout: 3), app.debugDescription)
        XCTAssertFalse(app.buttons["task.actions.today"].isEnabled)
        tap("task.actions.parent")
        tap("tree.destination.new")
        let newRoot = app.textFields["tree.destination.title"]
        XCTAssertTrue(newRoot.waitForExistence(timeout: 5)); newRoot.tap(); newRoot.typeText("Action tree")
        tap("tree.destination.create")
        locate("树中位置")
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["growth.detail.title"].label, "Action child")
        tap("growth.detail.close")
        app.buttons["tasks.lens.list"].tap(); app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == 'Action child'")).firstMatch.tap()
        tap("task.actions.showToday")
        XCTAssertTrue(app.buttons["today.start.Action child"].waitForExistence(timeout: 5))
        tap("today.start.Action child")
        XCTAssertTrue(app.buttons["today.focus.pause"].waitForExistence(timeout: 5))
        app.buttons["root.tab.tasks"].tap(); app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == 'Action child'")).firstMatch.tap()
        tap("tasks.detail.complete")
        XCTAssertEqual(app.buttons["tasks.detail.complete"].label, "恢复为未完成")
        tap("tasks.completion.undo")
        XCTAssertEqual(app.buttons["tasks.detail.complete"].label, "标记完成")
        tap("tasks.detail.close"); app.buttons["root.tab.today"].tap()
        XCTAssertFalse(app.buttons["today.focus.pause"].exists)
        app.buttons["root.tab.tasks"].tap(); app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == 'Action child'")).firstMatch.tap()
        tap("tasks.detail.complete")
        XCTAssertEqual(app.buttons["tasks.detail.complete"].label, "恢复为未完成")
        XCTAssertTrue(app.buttons["tasks.completion.undo"].waitForNonExistence(timeout: 7))
        locate("鱼骨记录")
        let history = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.fishbone.details.'")).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5)); history.tap()
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, "Action child")
        locate("时间安排")
        tap("tasks.time.details")
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, "Action child")
        tap("tasks.detail.close")
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "task-actions-iphone"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testChronologySortFilterEditCompletionAndUndo() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["root.tab.tasks"].tap()
        XCTAssertTrue(app.staticTexts["还没有任务"].waitForExistence(timeout: 5))
        app.buttons["tasks.capture.open"].tap()
        XCTAssertFalse(app.buttons["tasks.capture.submit"].isEnabled)
        app.buttons["tasks.capture.cancel"].tap()
        XCTAssertTrue(app.staticTexts["还没有任务"].exists)
        for title in ["Older task", "Newer task"] {
            app.buttons["tasks.capture.open"].tap()
            let input = app.textViews["tasks.capture.document"]
            XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
            input.tap(); input.typeText(title)
            app.buttons["tasks.capture.submit"].tap()
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5))
        }
        let today = app.staticTexts["tasks.list.group.today"]
        XCTAssertEqual(today.label, "今天 · 2")
        XCTAssertFalse(app.staticTexts["tasks.list.group.yesterday"].exists)
        XCTAssertLessThan(app.buttons["Newer task"].frame.minY, app.buttons["Older task"].frame.minY)
        app.buttons["Older task"].tap()
        XCTAssertTrue(app.otherElements["tasks.detail.timestamps"].exists || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '添加：' ")).firstMatch.exists)
        app.buttons["tasks.detail.title"].tap()
        let editor = app.textViews["tasks.editor.document"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText(" edited")
        app.buttons["tasks.editor.submit"].tap()
        app.buttons["tasks.detail.close"].tap()
        let edited = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Older task' AND label CONTAINS 'edited' AND NOT label CONTAINS '完成' ")).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(app.buttons["Newer task"].frame.minY, edited.frame.minY)
        app.buttons["tasks.list.sort"].tap()
        app.buttons["最近更新"].tap()
        XCTAssertLessThan(edited.frame.minY, app.buttons["Newer task"].frame.minY)
        app.buttons["tasks.list.sort"].tap()
        app.buttons["最近添加"].tap()
        XCTAssertLessThan(app.buttons["Newer task"].frame.minY, edited.frame.minY)
        app.segmentedControls["tasks.list.filter"].buttons["进行中"].tap()
        XCTAssertTrue(app.staticTexts["暂无进行中的任务"].exists)
        app.segmentedControls["tasks.list.filter"].buttons["未开始"].tap()
        XCTAssertEqual(today.label, "今天 · 2")
        app.buttons["完成：Newer task"].tap()
        XCTAssertEqual(today.label, "今天 · 1")
        app.segmentedControls["tasks.list.filter"].buttons["已完成"].tap()
        XCTAssertTrue(app.buttons["恢复未完成：Newer task"].exists)
        XCTAssertEqual(today.label, "今天 · 1")
        app.buttons["tasks.completion.undo"].tap()
        XCTAssertTrue(app.staticTexts["暂无已完成的任务"].exists)
        app.segmentedControls["tasks.list.filter"].buttons["当前"].tap()
        XCTAssertEqual(today.label, "今天 · 2")
        app.buttons["完成：Newer task"].tap()
        XCTAssertFalse(app.buttons["Newer task"].exists)
        app.segmentedControls["tasks.list.filter"].buttons["已完成"].tap()
        app.buttons["恢复未完成：Newer task"].tap()
        app.segmentedControls["tasks.list.filter"].buttons["当前"].tap()
        XCTAssertEqual(app.buttons["Newer task"].value as? String, "未开始")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "iphone-task-chronology"; shot.lifetime = .keepAlways; add(shot)
        app.terminate()
    }

    func testTaskDetailsCanEditCancelSaveAndComplete() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["root.tab.tasks"].tap()
        XCTAssertTrue(app.staticTexts["还没有任务"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["tasks.capture.open"].tap()
        let rootDocument = app.textViews["tasks.capture.document"]
        XCTAssertTrue(rootDocument.waitForExistence(timeout: 5), app.debugDescription)
        rootDocument.tap()
        rootDocument.typeText("建立稳定创作系统")
        app.buttons["tasks.capture.submit"].tap()
        let root = app.buttons["建立稳定创作系统"]
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        let rootRowID = root.identifier
        root.tap()
        app.buttons["task.actions.children"].tap()
        app.buttons["task.actions.createRelated"].tap()
        let childDocument = app.textViews["task.actions.new.document"]
        XCTAssertTrue(childDocument.waitForExistence(timeout: 5))
        childDocument.tap()
        childDocument.typeText("定位")
        app.buttons["task.actions.new.submit"].tap()
        app.buttons["tasks.detail.close"].tap()
        let rootRow = app.buttons[rootRowID]
        let childRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == %@", "定位")).firstMatch
        XCTAssertTrue(rootRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(childRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(rootRow.frame.minX, childRow.frame.minX, accuracy: 1)
        childRow.tap()
        let edit = app.buttons["tasks.detail.title"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3), "Task details must offer direct editing")
        edit.tap()
        let document = app.textViews["tasks.editor.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        let save = app.buttons["tasks.editor.submit"]
        let back = app.buttons["tasks.editor.cancel"]
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(back.label, "返回")
        document.tap()
        document.typeText("取消改动")
        XCTAssertTrue(save.isEnabled)
        XCTAssertEqual(back.label, "取消")
        app.buttons["tasks.editor.cancel"].tap()
        app.buttons["继续编辑"].tap()
        XCTAssertTrue((document.value as? String)?.contains("取消改动") == true)
        app.buttons["tasks.editor.cancel"].tap()
        app.buttons["放弃修改"].tap()
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, "定位")
        edit.tap()
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        document.tap()
        document.press(forDuration: 1)
        let selectAll = app.descendants(matching: .any).matching(NSPredicate(format: "label == '全选' OR label == 'Select All'")).firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 3), app.debugDescription)
        selectAll.tap()
        document.typeText("新标题\n保留编辑备注")
        XCTAssertEqual(document.value as? String, "新标题\n保留编辑备注")
        app.buttons["tasks.editor.submit"].tap()
        XCTAssertTrue(app.buttons["tasks.detail.title"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, "新标题")
        XCTAssertEqual(app.buttons["tasks.detail.note"].label, "保留编辑备注")
        app.buttons["tasks.detail.note"].tap()
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        document.typeText("X")
        XCTAssertTrue(save.isEnabled)
        document.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(document.value as? String, "新标题\n保留编辑备注")
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(back.label, "返回")
        back.tap()
        let undo = app.buttons["tasks.detail.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        undo.tap()
        XCTAssertEqual(edit.label, "定位")
        XCTAssertTrue(app.buttons["tasks.detail.emptyBody"].exists)
        app.buttons["tasks.detail.complete"].tap()
        XCTAssertTrue(app.buttons["恢复为未完成"].waitForExistence(timeout: 3))
        app.buttons["tasks.completion.undo"].tap()
        XCTAssertTrue(app.buttons["标记完成"].waitForExistence(timeout: 3))
        app.buttons["tasks.detail.complete"].tap()
        app.buttons["tasks.detail.complete"].tap()
        XCTAssertTrue(app.buttons["标记完成"].waitForExistence(timeout: 3))
        app.buttons["tasks.detail.close"].tap()
        XCTAssertTrue(app.scrollViews["tasks.list"].waitForExistence(timeout: 3))
    }
    func testSharedNewEditorPersistsNotesAndListCompletion() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launch()
        let name = "Editor-" + UUID().uuidString.prefix(6)
        XCTAssertTrue(app.buttons["root.tab.tasks"].waitForExistence(timeout: 5))
        app.buttons["root.tab.tasks"].tap()
        app.buttons["tasks.capture.open"].tap()
        XCTAssertFalse(app.buttons["tasks.capture.submit"].isEnabled)
        let document = app.textViews["tasks.capture.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        document.tap(); document.typeText(name + "\n保存完整备注")
        XCTAssertEqual(document.value as? String, name + "\n保存完整备注")
        app.buttons["tasks.capture.submit"].tap()
        reveal(app.buttons[name], in: app)
        app.buttons[name].tap()
        XCTAssertEqual(app.buttons["tasks.detail.note"].label, "保存完整备注")
        XCTAssertFalse(app.staticTexts["tasks.detail.path"].exists)
        app.buttons["tasks.detail.close"].tap()
        app.buttons["完成：" + name].tap()
        XCTAssertTrue(app.buttons["完成：" + name].waitForNonExistence(timeout: 3))
        app.buttons["tasks.completion.undo"].tap()
        XCTAssertTrue(app.buttons["完成：" + name].waitForExistence(timeout: 3))
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["root.tab.tasks"].waitForExistence(timeout: 5))
        app.buttons["root.tab.tasks"].tap()
        reveal(app.buttons[name], in: app)
        app.buttons[name].tap()
        XCTAssertEqual(app.buttons["tasks.detail.note"].label, "保存完整备注")
        app.buttons["tasks.detail.title"].tap()
        app.buttons["tasks.editor.cancel"].tap()
        XCTAssertTrue(app.buttons["tasks.detail.title"].waitForExistence(timeout: 3))
    }

    func testTimeAndFishboneOpenSameEditableTask() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launch()
        let name = "Views-" + UUID().uuidString.prefix(6)
        app.buttons["root.tab.today"].tap()
        app.descendants(matching: .any)["today.quickAdd"].tap()
        let document = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        document.typeText(name)
        app.buttons["today.quickAdd.submit"].tap()
        app.descendants(matching: .any)["today.quickAdd"].tap()
        let secondDocument = app.textViews["today.quickAdd.document"]
        XCTAssertTrue(secondDocument.waitForExistence(timeout: 3))
        secondDocument.typeText("另一条全天任务")
        app.buttons["today.quickAdd.submit"].tap()
        app.buttons["root.tab.tasks"].tap()
        app.buttons["tasks.lens.time"].tap()
        app.buttons["time-scale-日"].tap()
        let allDay = app.buttons["查看当天全部任务"]
        XCTAssertTrue(allDay.waitForExistence(timeout: 3))
        allDay.tap()
        app.collectionViews.buttons[name].tap()
        app.buttons["tasks.time.details"].tap()
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, name)
        app.buttons["tasks.detail.complete"].tap()
        app.buttons["tasks.detail.close"].tap()
        app.buttons["tasks.lens.fishbone"].tap()
        let fishbone = app.buttons["查看详情：" + name]
        XCTAssertTrue(fishbone.waitForExistence(timeout: 3))
        fishbone.tap()
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, name)
        app.buttons["tasks.detail.title"].tap()
        let editDocument = app.textViews["tasks.editor.document"]
        XCTAssertTrue(editDocument.waitForExistence(timeout: 3))
        editDocument.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.05)).tap()
        editDocument.typeText("\n跨视图修改")
        app.buttons["tasks.editor.submit"].tap()
        XCTAssertEqual(app.buttons["tasks.detail.note"].label, "跨视图修改")
        app.buttons["tasks.detail.close"].tap()
        app.buttons["root.tab.today"].tap()
        let completed = app.buttons["today.plan." + name]
        reveal(completed, in: app)
        XCTAssertEqual(completed.value as? String, "已完成")
    }

    func testLongTaskKeepsEditingAndActionsReachable() {
        checkLongTask(largeText: false)
    }

    func testLongTaskWithAccessibilityText() {
        checkLongTask(largeText: true)
    }

    private func checkLongTask(largeText: Bool) {
        let app = XCUIApplication()
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launch()
        XCTAssertTrue(app.buttons["root.tab.tasks"].waitForExistence(timeout: 5))
        app.buttons["root.tab.tasks"].tap()
        app.buttons["tasks.capture.open"].tap()
        let longTitle = "Long-" + UUID().uuidString.prefix(5) + String(repeating: "长任务内容需保留。", count: 20)
        let document = app.textViews["tasks.capture.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        document.tap(); document.typeText(longTitle)
        XCTAssertEqual(document.value as? String, longTitle)
        app.buttons["tasks.capture.submit"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label == %@", longTitle)).firstMatch
        reveal(row, in: app)
        let listScreenshot = XCTAttachment(screenshot: app.screenshot())
        listScreenshot.name = largeText ? "task-long-list-large-text" : "task-long-list"
        listScreenshot.lifetime = .keepAlways; add(listScreenshot)
        row.tap()
        XCTAssertTrue(app.buttons["tasks.detail.title"].isHittable)
        XCTAssertTrue(app.buttons["tasks.detail.complete"].isHittable)
        app.buttons["tasks.detail.title"].tap()
        app.buttons["tasks.editor.cancel"].tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = largeText ? "task-long-detail-large-text" : "task-long-detail"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["tasks.detail.complete"].tap()
        XCTAssertTrue(app.buttons["恢复为未完成"].waitForExistence(timeout: 3))
        app.buttons["tasks.completion.undo"].tap()
        app.buttons["tasks.detail.close"].tap()
    }

    func testFlatTasksCanSwitchToTreeAndEditByTappingContent() {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launch()
        app.buttons["root.tab.tasks"].tap()
        let tabs = ["list", "structure", "time", "fishbone"].map { app.buttons["tasks.lens." + $0] }
        for tab in tabs {
            XCTAssertTrue(tab.isHittable)
            XCTAssertEqual(tab.frame.midY, tabs[0].frame.midY, accuracy: 1)
        }
        XCTAssertEqual(tabs[0].value as? String, "已选中")
        tabs[2].tap()
        XCTAssertTrue(app.buttons["time-scale-周"].exists)
        XCTAssertEqual(tabs[2].value as? String, "已选中")
        tabs[3].tap()
        XCTAssertEqual(tabs[3].value as? String, "已选中")
        let tree = app.buttons["tasks.lens.structure"]
        XCTAssertTrue(tree.waitForExistence(timeout: 3))
        tree.tap()
        let collect = app.buttons["growth.collectLoose"]
        XCTAssertTrue(app.buttons["growth.create"].waitForExistence(timeout: 3))
        XCTAssertTrue(collect.exists)
        XCTAssertFalse(collect.isEnabled)
        app.buttons["tasks.lens.list"].tap()
        for title in ["独立任务甲", "独立任务乙"] {
            app.buttons["tasks.capture.open"].tap()
            let input = app.textViews["tasks.capture.document"]
            XCTAssertTrue(input.waitForExistence(timeout: 3))
            input.typeText(title)
            app.buttons["tasks.capture.submit"].tap()
        }
        tree.tap()
        XCTAssertTrue(collect.waitForExistence(timeout: 3))
        XCTAssertTrue(collect.isEnabled)
        XCTAssertTrue(collect.label.contains("2"))
        collect.tap()
        let overview = app.buttons["growth.roots"]
        XCTAssertTrue(overview.waitForExistence(timeout: 3))
        XCTAssertTrue(overview.label.contains("未分类"))
        func node(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.node.' AND label CONTAINS %@", title)).firstMatch
        }
        XCTAssertTrue(node("独立任务乙").waitForExistence(timeout: 3))
        app.buttons["growth.zoomOut"].tap()
        app.buttons["growth.zoomIn"].tap()
        app.buttons["growth.fit"].tap()
        let first = node("独立任务甲")
        XCTAssertTrue(first.isHittable)
        first.tap()
        XCTAssertEqual(app.staticTexts["growth.detail.title"].label, "独立任务甲")
        app.buttons["growth.detail.close"].tap()
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "four-task-views-tree"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["growth.undo"].tap()
        XCTAssertTrue(collect.waitForExistence(timeout: 3))
        XCTAssertTrue(collect.label.contains("2"))
        app.buttons["growth.create"].tap()
        XCTAssertTrue(app.textViews["growth.form.document"].waitForExistence(timeout: 3))
        app.buttons["growth.form.cancel"].tap()
        app.buttons["tasks.lens.list"].tap()
        XCTAssertTrue(app.buttons["独立任务乙"].waitForExistence(timeout: 3))
        app.buttons["独立任务甲"].tap()
        XCTAssertFalse(app.buttons["编辑"].exists)
        app.buttons["tasks.detail.emptyBody"].tap()
        let edit = app.textViews["tasks.editor.document"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        edit.typeText("\n补充正文")
        app.buttons["tasks.editor.submit"].tap()
        XCTAssertEqual(app.buttons["tasks.detail.note"].label, "补充正文")
        app.buttons["tasks.detail.note"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        edit.typeText("临时内容")
        app.buttons["tasks.editor.cancel"].tap()
        app.buttons["放弃修改"].tap()
        XCTAssertEqual(app.buttons["tasks.detail.note"].label, "补充正文")
        app.buttons["tasks.detail.undo"].tap()
        XCTAssertTrue(app.buttons["tasks.detail.emptyBody"].exists)
        app.buttons["tasks.detail.close"].tap()
        XCTAssertTrue(app.buttons["独立任务甲"].exists)
        XCTAssertTrue(app.buttons["独立任务乙"].exists)
        app.buttons["独立任务甲"].tap()
        XCTAssertFalse(app.staticTexts["tasks.detail.path"].exists)
        app.buttons["tasks.detail.title"].tap()
        XCTAssertEqual(edit.value as? String, "独立任务甲")
        app.buttons["tasks.editor.cancel"].tap()
        XCTAssertEqual(app.buttons["tasks.detail.title"].label, "独立任务甲")
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<20 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "Saved task must be reachable in the task list")
    }

}

extension XCUIApplication {
    @MainActor
    func openListedTaskForPlan(_ title: String) {
        let row = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.list.open.' AND label == %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let tabs = buttons["root.tab.tasks"]
        if row.frame.maxY >= tabs.frame.minY - 12 || !row.isHittable { swipeUp() }
        XCTAssertLessThan(row.frame.midY, tabs.frame.minY)
        XCTAssertTrue(row.isHittable)
        row.tap()
        let detail = buttons["tasks.detail.title"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertEqual(detail.label, title)
    }
}
