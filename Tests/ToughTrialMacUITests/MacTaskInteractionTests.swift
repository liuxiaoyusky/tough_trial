import XCTest
import Carbon

final class MacTaskInteractionTests: XCTestCase {
    private var app: XCUIApplication!
    private var dataPath: String!
    private var previousInputSource: TISInputSource?
    private var selectedInputSourceID: String?

    override func setUpWithError() throws {
        continueAfterFailure = false
        previousInputSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        dataPath = NSTemporaryDirectory() + "mac-task-ui-" + UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = dataPath
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        openTaskWorkspace()
        let available = ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].compactMap { id -> (String, TISInputSource)? in
            guard let sources = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
                  let source = sources.first else { return nil }
            return (id, source)
        }
        let keyboard = try XCTUnwrap(available.first, "English automation requires an enabled English keyboard")
        selectedInputSourceID = keyboard.0
        XCTAssertEqual(TISSelectInputSource(keyboard.1), noErr)
        XCTAssertTrue(app.buttons["mac.tasks.new"].waitForExistence(timeout: 15), app.debugDescription)
    }
    private func openTaskWorkspace() {
        app.launch()
        let tasks = app.buttons["mac.nav.tasks.任务"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 10), app.debugDescription)
        tasks.click()
    }

    @MainActor
    func testPlanningDraftSurvivesAssistantStarterAndReturnToTasks() {
        let assistant = app.buttons["mac.nav.assistant.助手"]
        assistant.click()
        let composer = app.textViews["assistant.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        let draft = "Review the remaining tasks before Friday."
        composer.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).click()
        app.typeText(draft)
        XCTAssertEqual(composer.value as? String, draft)
        app.buttons["assistant.starter.chat"].click()
        XCTAssertTrue(app.staticTexts["测试回复：随便聊聊"].waitForExistence(timeout: 8))
        XCTAssertEqual(composer.value as? String, draft)

        app.buttons["mac.nav.tasks.任务"].click()
        app.terminate()
        app.launch()
        assistant.click()
        XCTAssertEqual(composer.value as? String, draft)
        app.buttons["assistant.send"].click()
        XCTAssertTrue(app.staticTexts["测试回复：" + draft].waitForExistence(timeout: 8))
        XCTAssertEqual(composer.value as? String, "")
    }

    override func tearDownWithError() throws {
        app?.terminate()
        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        if let previousInputSource,
           let id = TISGetInputSourceProperty(current, kTISPropertyInputSourceID),
           Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String == selectedInputSourceID {
            XCTAssertEqual(TISSelectInputSource(previousInputSource), noErr)
        }
        if let dataPath { try? FileManager.default.removeItem(atPath: dataPath) }
    }
    private var editor: XCUIElement { app.textViews["mac.tasks.document"] }
    private func taskButton(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mac.tasks.open.' AND label CONTAINS %@", title)).firstMatch
    }
    private func create(_ title: String) {
        app.buttons["mac.tasks.new"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        editor.click(); editor.typeText(title)
        app.buttons["mac.tasks.save"].click()
        let row = taskButton(title.components(separatedBy: "\n")[0])
        XCTAssertTrue(row.waitForExistence(timeout: 3), app.debugDescription)
    }

    func testCurrentListQuickActionsAndLatestCompletionUndo() throws {
        for title in ["Goal", "First", "Second"] { create(title) }
        let firstID = app.buttons["完成任务：First"].identifier.replacingOccurrences(of: "mac.tasks.complete.", with: "")
        let today = app.buttons["tasks.quick.today." + firstID]
        today.click(); XCTAssertFalse(today.isEnabled)
        app.buttons["tasks.quick.undo." + firstID].click(); XCTAssertTrue(today.isEnabled)
        today.click()
        app.buttons["tasks.quick.tree." + firstID].click(); app.buttons["task.actions.cancel"].click()
        app.buttons["tasks.quick.tree." + firstID].click()
        app.buttons["tree.destination.new"].click()
        app.textFields["tree.destination.title"].click(); app.textFields["tree.destination.title"].typeText("New goal")
        app.buttons["tree.destination.create"].click()
        XCTAssertEqual(app.buttons["tasks.quick.tree." + firstID].label, "调整树位置")
        app.buttons["tasks.quick.showTree." + firstID].click()
        XCTAssertTrue(app.buttons["growth.detail.close"].waitForExistence(timeout: 5))
        app.buttons["growth.detail.close"].click()
        XCTAssertTrue(app.menuButtons["growth.roots"].waitForExistence(timeout: 5))
        app.buttons["mac.tasks.lens.列表"].click()
        app.buttons["完成任务：First"].click(); XCTAssertFalse(taskButton("First").exists)
        app.buttons["完成任务：Second"].click(); XCTAssertFalse(taskButton("Second").exists)
        app.buttons["tasks.completion.undo"].click()
        XCTAssertTrue(taskButton("Second").exists); XCTAssertFalse(taskButton("First").exists)
        filter("已完成"); XCTAssertTrue(taskButton("First").exists); XCTAssertFalse(taskButton("Second").exists)
        app.buttons["恢复待办：First"].click(); XCTAssertTrue(app.staticTexts["暂无已完成的任务"].exists)
        filter("当前")
        app.buttons["完成任务：Second"].click()
        XCTAssertTrue(app.buttons["tasks.completion.undo"].waitForNonExistence(timeout: 7))
        XCTAssertFalse(taskButton("Second").exists)
        filter("已完成"); XCTAssertTrue(taskButton("Second").exists)
        let url = URL(fileURLWithPath: dataPath).appendingPathComponent("v2-snapshot.json")
        let snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let tasks = snapshot["tasks"] as! [[String: Any]]
        let first = try XCTUnwrap(tasks.first { $0["id"] as? String == firstID })
        let original = try XCTUnwrap(tasks.first { $0["title"] as? String == "Goal" })
        let newGoal = try XCTUnwrap(tasks.first { $0["title"] as? String == "New goal" })
        let newGoalID = try XCTUnwrap(newGoal["id"] as? String)
        XCTAssertNotEqual(try XCTUnwrap(original["id"] as? String), newGoalID)
        XCTAssertNil(original["parentID"])
        XCTAssertNil(newGoal["parentID"])
        XCTAssertEqual(first["parentID"] as? String, newGoalID)
        XCTAssertEqual(first["status"] as? String, "notStarted")
        XCTAssertEqual(tasks.first { $0["title"] as? String == "Second" }?["status"] as? String, "done")
        XCTAssertEqual((snapshot["planItems"] as! [[String: Any]]).filter { $0["taskID"] as? String == firstID && $0["status"] as? String != "canceled" }.count, 1)
        filter("当前")
        app.buttons["mac.tasks.new"].click(); editor.click(); editor.typeText("Unsubmitted draft")
        app.buttons["完成任务：First"].click()
        XCTAssertTrue(taskButton("First").exists); XCTAssertFalse(taskButton("Unsubmitted draft").exists)
        XCTAssertTrue(app.staticTexts["mac.tasks.issue"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "mac-current-quick-actions"; shot.lifetime = .keepAlways; add(shot)
    }

    func testTaskRelationshipsCreateAttachDetachAndCancelPlan() throws {
        for title in ["Compose root", "Compose one", "Compose two"] { create(title) }
        func click(_ id: String) {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
            if !button.isHittable { app.scrollViews.containing(NSPredicate(format: "identifier == %@", id)).firstMatch.scroll(byDeltaX: 0, deltaY: -180) }
            button.click()
        }
        func snapshot() throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dataPath).appendingPathComponent("v2-snapshot.json"))) as! [String: Any]
        }
        taskButton("Compose root").click(); click("task.actions.children")
        XCTAssertFalse(app.buttons["task.actions.attach"].isEnabled)
        click("task.actions.createRelated")
        XCTAssertFalse(app.buttons["task.actions.new.submit"].isEnabled)
        click("task.actions.new.cancel")
        click("task.actions.children")
        for title in ["Compose one", "Compose two"] {
            let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.actions.candidate.' AND label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(candidate.waitForExistence(timeout: 5)); candidate.click()
        }
        click("task.actions.attach")
        let tasks = try snapshot()["tasks"] as! [[String: Any]]
        let rootID = tasks.first { $0["title"] as? String == "Compose root" }!["id"] as! String
        XCTAssertEqual(tasks.filter { $0["parentID"] as? String == rootID }.count, 2)
        click("task.actions.undo")
        XCTAssertEqual((try snapshot()["tasks"] as! [[String: Any]]).filter { $0["parentID"] != nil }.count, 0)
        taskButton("Compose one").click(); click("task.actions.parent")
        XCTAssertFalse(app.buttons["tree.destination.detach"].exists)
        click("tree.destination.new")
        let field = app.textFields["tree.destination.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.click(); field.typeText("New direction")
        click("tree.destination.create")
        XCTAssertEqual((try snapshot()["tasks"] as! [[String: Any]]).count, 4)
        click("task.actions.parent"); click("tree.destination.detach")
        let detached = (try snapshot()["tasks"] as! [[String: Any]]).first { $0["title"] as? String == "Compose one" }!
        XCTAssertNil(detached["parentID"])
        click("task.actions.today")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.actions.cancelPlan.'")).firstMatch.click()
        XCTAssertTrue(app.buttons["task.actions.today"].isEnabled)
        XCTAssertEqual((try snapshot()["planItems"] as! [[String: Any]]).first?["status"] as? String, "canceled")
        click("task.actions.undo")
        XCTAssertFalse(app.buttons["task.actions.today"].isEnabled)
    }

    func testTaskActionsConnectTodayTreeTimeAndHistory() throws {
        create("Action parent"); create("Action child")
        func click(_ id: String) {
            let button = id == "task.actions.locate" ? app.menuButtons[id] : app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
            if !button.isHittable { app.scrollViews.containing(NSPredicate(format: "identifier == %@", id)).firstMatch.scroll(byDeltaX: 0, deltaY: -180) }
            button.click()
        }
        func snapshot() throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dataPath).appendingPathComponent("v2-snapshot.json"))) as! [String: Any]
        }
        click("task.actions.schedule"); click("task.actions.cancel")
        click("task.actions.today")
        XCTAssertFalse(app.buttons["task.actions.today"].isEnabled)
        XCTAssertEqual((try snapshot()["planItems"] as! [[String: Any]]).count, 1)
        click("task.actions.undo")
        XCTAssertEqual((try snapshot()["planItems"] as! [[String: Any]]).count, 0)
        click("task.actions.today")
        let originalPlan = (try snapshot()["planItems"] as! [[String: Any]])[0]
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task.actions.reschedule.'")).firstMatch.click()
        click("task.actions.dateTomorrow"); click("task.actions.saveDate")
        let changedPlan = (try snapshot()["planItems"] as! [[String: Any]])[0]
        XCTAssertEqual(changedPlan["id"] as? String, originalPlan["id"] as? String)
        XCTAssertNotEqual(changedPlan["date"] as? Double, originalPlan["date"] as? Double)
        click("task.actions.undo")
        click("task.actions.parent")
        click("tree.destination.new")
        app.textFields["tree.destination.title"].click(); app.textFields["tree.destination.title"].typeText("Action tree")
        click("tree.destination.create")
        let tasks = try snapshot()["tasks"] as! [[String: Any]]
        let child = tasks.first { $0["title"] as? String == "Action child" }!
        let parent = tasks.first { $0["title"] as? String == "Action tree" }!
        XCTAssertEqual(child["parentID"] as? String, parent["id"] as? String)
        click("task.actions.locate"); app.menuItems["树中位置"].click()
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["growth.detail.title"].value as? String, "Action child")
        click("growth.detail.close"); click("mac.tasks.lens.列表"); taskButton("Action child").click()
        click("task.actions.showToday")
        click("today.start.Action child")
        XCTAssertTrue(app.buttons["today.focus.pause"].waitForExistence(timeout: 5))
        click("mac.nav.tasks.任务"); taskButton("Action child").click()
        click("task.actions.complete")
        let segments = try snapshot()["executionSegments"] as! [[String: Any]]
        XCTAssertFalse(segments.isEmpty); XCTAssertTrue(segments.allSatisfy { $0["endAt"] != nil })
        click("tasks.completion.undo")
        XCTAssertEqual((try snapshot()["executionSegments"] as! [[String: Any]]).count, segments.count)
        XCTAssertFalse(app.buttons["today.focus.pause"].exists)
        click("task.actions.complete")
        XCTAssertTrue(app.buttons["tasks.completion.undo"].waitForNonExistence(timeout: 7))
        click("task.actions.locate"); app.menuItems["鱼骨记录"].click()
        let history = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.fishbone.details.'")).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5)); history.click()
        XCTAssertEqual(editor.value as? String, "Action child")
        click("task.actions.locate"); app.menuItems["时间安排"].click()
        click("tasks.time.details")
        XCTAssertEqual(editor.value as? String, "Action child")
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "task-actions-mac"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testCreateEditAutosaveRestartCompleteRestoreAndUndo() throws {
        create("Mac task\nA continuous document")
        editor.click(); editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Edited task\nBody after return")
        XCTAssertTrue(taskButton("Edited task").waitForExistence(timeout: 5))
        app.terminate(); openTaskWorkspace()
        XCTAssertTrue(taskButton("Edited task").waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, "Edited task\nBody after return")
        app.buttons.matching(NSPredicate(format: "label == %@", "完成任务：Edited task")).firstMatch.click()
        XCTAssertFalse(taskButton("Edited task").exists)
        app.buttons["tasks.completion.undo"].click()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "完成任务：Edited task")).firstMatch.exists)
    }

    func testShiftReturnCreatesAndSavesWithoutAddingNewline() {
        app.buttons["mac.tasks.new"].click()
        editor.click()
        editor.typeKey(.return, modifierFlags: .shift)
        XCTAssertFalse(app.buttons["mac.tasks.save"].isEnabled)
        XCTAssertEqual(editor.value as? String, "")
        editor.typeText("Shortcut task\nBody")
        XCTAssertFalse(taskButton("Shortcut task").exists)
        editor.typeKey(.return, modifierFlags: .shift)
        XCTAssertTrue(taskButton("Shortcut task").waitForExistence(timeout: 3))
        XCTAssertEqual(editor.value as? String, "Shortcut task\nBody")
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Shortcut edited\nSaved body")
        editor.typeKey(.return, modifierFlags: .shift)
        XCTAssertTrue(taskButton("Shortcut edited").waitForExistence(timeout: 3))
        XCTAssertEqual(editor.value as? String, "Shortcut edited\nSaved body")
        editor.typeKey(.return, modifierFlags: .shift)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mac.tasks.open.'")).count, 1)
        app.terminate(); openTaskWorkspace()
        XCTAssertTrue(taskButton("Shortcut edited").waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, "Shortcut edited\nSaved body")
        app.buttons["mac.tasks.undoSave"].click()
        XCTAssertTrue(taskButton("Shortcut task").waitForExistence(timeout: 3))
    }

    func testDraftRestartCancelAndEmptySave() {
        app.buttons["mac.tasks.new"].click()
        XCTAssertFalse(app.buttons["mac.tasks.save"].isEnabled)
        editor.click(); editor.typeText("Uncreated draft")
        app.terminate(); openTaskWorkspace()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, "Uncreated draft")
        app.buttons["mac.tasks.cancel"].click()
        app.windows.buttons["放弃草稿"].click()
        XCTAssertFalse(editor.exists)
        XCTAssertTrue(app.staticTexts["给想做的事一个位置"].exists)
    }

    func testAllViewsSearchAndCompletionFeedback() {
        create("Visible task")
        for lens in ["结构", "时间", "鱼骨", "列表"] {
            app.buttons["mac.tasks.lens." + lens].click()
            if lens == "鱼骨" {
                XCTAssertTrue(app.staticTexts["还没有可见完成节点"].exists)
            } else if lens == "时间" { XCTAssertTrue(app.buttons["time-scale-月"].exists) }
            else { XCTAssertTrue(taskButton("Visible task").exists) }
        }
        let search = app.textFields["mac.tasks.search"]
        search.click(); search.typeText("no match")
        XCTAssertTrue(app.staticTexts["没有匹配的任务"].exists)
        search.typeKey("a", modifierFlags: .command); search.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(taskButton("Visible task").exists)
    }

    private func filter(_ title: String) {
        let control = app.descendants(matching: .any).matching(identifier: "mac.tasks.filter").firstMatch
        let option = control.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(option.exists, app.debugDescription); option.click()
    }

    private func sort(_ title: String) {
        app.popUpButtons["mac.tasks.sort"].click()
        app.menuItems[title].click()
    }

    func testChronologySortFiltersAutosaveCompletionUndoAndSearch() throws {
        create("Older task")
        create("Newer task")
        let today = app.staticTexts["mac.tasks.group.today"]
        XCTAssertEqual(today.label, "今天 · 2")
        XCTAssertLessThan(taskButton("Newer task").frame.minY, taskButton("Older task").frame.minY)
        taskButton("Older task").click()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "mac.tasks.timestamps").firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        sort("最近更新")
        editor.click(); editor.typeKey("a", modifierFlags: .command); editor.typeText("Older task edited")
        XCTAssertTrue(taskButton("Older task edited").waitForExistence(timeout: 5))
        // Autosave updates content, but the current editor keeps its place until leaving.
        XCTAssertLessThan(taskButton("Newer task").frame.minY, taskButton("Older task edited").frame.minY)
        taskButton("Newer task").click()
        XCTAssertLessThan(taskButton("Older task edited").frame.minY, taskButton("Newer task").frame.minY)
        sort("最近添加")
        XCTAssertLessThan(taskButton("Newer task").frame.minY, taskButton("Older task edited").frame.minY)
        filter("进行中")
        XCTAssertTrue(app.staticTexts["暂无进行中的任务"].exists)
        filter("未开始")
        app.buttons["完成任务：Newer task"].click()
        XCTAssertEqual(today.label, "今天 · 1")
        filter("已完成")
        XCTAssertTrue(app.buttons["恢复待办：Newer task"].exists)
        app.buttons["tasks.completion.undo"].click()
        XCTAssertTrue(app.staticTexts["暂无已完成的任务"].exists)
        filter("当前")
        app.buttons["完成任务：Newer task"].click()
        XCTAssertFalse(taskButton("Newer task").exists)
        filter("已完成"); app.buttons["恢复待办：Newer task"].click(); filter("当前")
        XCTAssertEqual(taskButton("Newer task").value as? String, "未开始")
        let search = app.textFields["mac.tasks.search"]
        search.click(); search.typeText("no match")
        XCTAssertTrue(app.staticTexts["没有匹配的任务"].exists)
        search.typeKey("a", modifierFlags: .command); search.typeKey(.delete, modifierFlags: [])
        XCTAssertEqual(today.label, "今天 · 2")
        let snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dataPath).appendingPathComponent("v2-snapshot.json"))) as! [String: Any]
        let tasks = snapshot["tasks"] as! [[String: Any]]
        XCTAssertEqual(tasks.count, 2)
        XCTAssertTrue(tasks.allSatisfy { $0["status"] as? String == "notStarted" })
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "mac-task-chronology"; shot.lifetime = .keepAlways; add(shot)
    }

    func testUpdatedSortReleasesAfterChangingViewsAndExplicitSave() {
        create("First")
        create("Second")
        sort("最近更新")
        taskButton("First").click()
        editor.click(); editor.typeKey("a", modifierFlags: .command); editor.typeText("First edited")
        XCTAssertTrue(taskButton("First edited").waitForExistence(timeout: 5))
        XCTAssertLessThan(taskButton("Second").frame.minY, taskButton("First edited").frame.minY)
        app.buttons["mac.tasks.lens.结构"].click()
        app.buttons["mac.tasks.lens.列表"].click()
        XCTAssertLessThan(taskButton("First edited").frame.minY, taskButton("Second").frame.minY)
        taskButton("Second").click()
        app.buttons["完成任务：Second"].click()
        XCTAssertFalse(taskButton("Second").exists)
        app.buttons["tasks.completion.undo"].click()
        XCTAssertLessThan(taskButton("Second").frame.minY, taskButton("First edited").frame.minY)
        taskButton("First edited").click()
        editor.click(); editor.typeKey("a", modifierFlags: .command); editor.typeText("First saved")
        XCTAssertTrue(taskButton("First saved").waitForExistence(timeout: 5))
        XCTAssertLessThan(taskButton("Second").frame.minY, taskButton("First saved").frame.minY)
        editor.typeKey(.return, modifierFlags: .shift)
        XCTAssertLessThan(taskButton("First saved").frame.minY, taskButton("Second").frame.minY)
    }

    func testFiveTimeBucketsFromStoredTimestamps() throws {
        create("Seed")
        app.terminate()
        let url = URL(fileURLWithPath: dataPath).appendingPathComponent("v2-snapshot.json")
        var snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let original = (snapshot["tasks"] as! [[String: Any]])[0]
        let days = [0, 1, 6, 29, 30]
        snapshot["tasks"] = days.enumerated().map { index, age in
            var task = original
            task["id"] = "chronology-\(index)"; task["title"] = "Bucket \(index)"
            let date = Calendar.current.date(byAdding: .day, value: -age, to: Date())!
            task["createdAt"] = date.timeIntervalSince1970; task["updatedAt"] = date.timeIntervalSince1970
            return task
        }
        try JSONSerialization.data(withJSONObject: snapshot).write(to: url)
        try FileManager.default.removeItem(at: URL(fileURLWithPath: dataPath).appendingPathComponent("task-editor-draft.json"))
        openTaskWorkspace()
        XCTAssertTrue(taskButton("Bucket 0").waitForExistence(timeout: 10))
        for (id, title) in [("today", "今天"), ("yesterday", "昨天"), ("lastWeek", "近7天"), ("lastMonth", "近30天"), ("older", "30天以前")] {
            let header = app.staticTexts["mac.tasks.group." + id]
            XCTAssertEqual(header.label, title + " · 1")
        }
        sort("最近更新")
        XCTAssertEqual(app.staticTexts["mac.tasks.group.older"].label, "30天以前 · 1")
    }
}
