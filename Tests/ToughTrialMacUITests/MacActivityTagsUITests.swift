import XCTest
import Carbon

final class MacActivityTagsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var dataPath: String!
    private var previousInputSource: TISInputSource?
    private var selectedInputSourceID: String?

    override func setUpWithError() throws {
        continueAfterFailure = false
        previousInputSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        dataPath = NSTemporaryDirectory() + "mac-activity-tags-ui-" + UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = dataPath
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let tasks = app.buttons["mac.nav.tasks.任务"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 10), app.debugDescription)
        tasks.click()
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

    func testActivityTagCreateCancelRenameAndDisable() throws {
        openTagManager()
        app.buttons["activityTag.new"].click()
        XCTAssertFalse(app.buttons["activityTag.save"].isEnabled)
        fillField("activityTag.name", with: "Incomplete")
        XCTAssertFalse(app.buttons["activityTag.save"].isEnabled)
        app.buttons["取消"].click()
        XCTAssertTrue(app.buttons["activityTag.new"].waitForExistence(timeout: 5))

        app.buttons["activityTag.new"].click()
        fillField("activityTag.name", with: "Focus")
        fillField("activityTag.group", with: "Personal")
        XCTAssertTrue(app.buttons["activityTag.save"].isEnabled)
        app.buttons["activityTag.save"].click()
        let createdTags = try snapshot()["activityTags"] as! [[String: Any]]
        XCTAssertEqual(createdTags.count, 16)
        XCTAssertEqual(Set(createdTags.compactMap { $0["id"] as? String }).count, createdTags.count)
        XCTAssertEqual(Set(createdTags.compactMap { $0["name"] as? String }), [
            "工作-日常", "工作-系统设计", "工作-HITL", "个人-系统设计", "个人-日常", "个人-代码开发", "个人-HITL",
            "自媒体-素材", "自媒体-学习", "自媒体-剪辑", "自媒体-发布", "自媒体-复盘", "游戏", "基金-学习", "健康", "Focus"
        ])
        let created = try XCTUnwrap(createdTags.first { $0["name"] as? String == "Focus" })
        let tagID = try XCTUnwrap(created["id"] as? String)
        XCTAssertEqual(created["archived"] as? Bool, false)

        activityTagRow("Focus").click()
        fillField("activityTag.name", with: "Focus renamed")
        let disabledToggle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "停用（保留历史统计）")).firstMatch
        XCTAssertTrue(disabledToggle.waitForExistence(timeout: 5), app.debugDescription)
        disabledToggle.click()
        app.buttons["activityTag.save"].click()

        let renamed = try XCTUnwrap((try snapshot()["activityTags"] as? [[String: Any]])?.first { $0["id"] as? String == tagID })
        XCTAssertEqual(renamed["name"] as? String, "Focus renamed")
        XCTAssertEqual(renamed["archived"] as? Bool, true)
    }

    func testTaskTagAssignmentFiltersListAndPersistsSnapshot() throws {
        openTagManager()
        app.buttons["activityTag.new"].click()
        fillField("activityTag.name", with: "Focus")
        fillField("activityTag.group", with: "Personal")
        app.buttons["activityTag.save"].click()
        let tag = try XCTUnwrap((try snapshot()["activityTags"] as? [[String: Any]])?.first { $0["name"] as? String == "Focus" })
        let tagID = try XCTUnwrap(tag["id"] as? String)
        app.buttons["完成"].click()

        createTask("Untagged task")
        createTask("Tagged task")
        taskButton("Tagged task").click()
        let tasksBeforeAssignment = try snapshot()["tasks"] as! [[String: Any]]
        let taggedTask = try XCTUnwrap(tasksBeforeAssignment.first { $0["title"] as? String == "Tagged task" })
        let taskID = try XCTUnwrap(taggedTask["id"] as? String)
        let tagPicker = app.menuButtons["activityTag.picker." + taskID]
        XCTAssertTrue(tagPicker.waitForExistence(timeout: 5), app.debugDescription)
        tagPicker.click()
        let focusOption = app.menuItems["Focus"]
        XCTAssertTrue(focusOption.waitForExistence(timeout: 5), app.debugDescription)
        focusOption.click()

        let assignment = try XCTUnwrap((try snapshot()["tasks"] as! [[String: Any]])
            .first { $0["id"] as? String == taskID }?["activityTag"] as? [String: Any])
        XCTAssertEqual(assignment["tagID"] as? String, tagID)

        let filter = app.descendants(matching: .any).matching(identifier: "activityTag.filter").firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 5), app.debugDescription)
        filter.click()
        let filterOption = app.menuItems["Focus"]
        XCTAssertTrue(filterOption.waitForExistence(timeout: 5), app.debugDescription)
        filterOption.click()
        XCTAssertTrue(taskButton("Tagged task").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(taskButton("Untagged task").waitForNonExistence(timeout: 5), app.debugDescription)

        let finalTasks = try snapshot()["tasks"] as! [[String: Any]]
        XCTAssertEqual((finalTasks.first { $0["id"] as? String == taskID }?["activityTag"] as? [String: Any])?["tagID"] as? String, tagID)
    }

    private func openTagManager() {
        let managerButton = app.buttons["activityTag.manage"]
        XCTAssertTrue(managerButton.waitForExistence(timeout: 5), app.debugDescription)
        managerButton.click()
        XCTAssertTrue(app.buttons["activityTag.new"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func fillField(_ identifier: String, with value: String) {
        let field = app.textFields[identifier]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(value)
    }

    private func activityTagRow(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    private func taskButton(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mac.tasks.open.' AND label CONTAINS %@", title)).firstMatch
    }

    private func createTask(_ title: String) {
        app.buttons["mac.tasks.new"].click()
        let editor = app.textViews["mac.tasks.document"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3), app.debugDescription)
        editor.click()
        editor.typeText(title)
        app.buttons["mac.tasks.save"].click()
        XCTAssertTrue(taskButton(title).waitForExistence(timeout: 5), app.debugDescription)
    }

    private func snapshot() throws -> [String: Any] {
        let url = URL(fileURLWithPath: dataPath).appendingPathComponent("v2-snapshot.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }
}
