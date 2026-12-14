import XCTest
import Carbon

@MainActor
final class MacGrowthTreeUITests: XCTestCase {
    private var app: XCUIApplication!
    private var dataPath: String!
    private var previousInputSource: TISInputSource?
    private var selectedInputSourceID: String?

    override func setUpWithError() throws {
        continueAfterFailure = false
        previousInputSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        dataPath = NSTemporaryDirectory() + "mac-growth-tree-ui-" + UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = dataPath
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()

        let available = ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].compactMap { id -> (String, TISInputSource)? in
            guard let sources = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
                  let source = sources.first else { return nil }
            return (id, source)
        }
        let keyboard = try XCTUnwrap(available.first, "English automation requires an enabled English keyboard")
        selectedInputSourceID = keyboard.0
        XCTAssertEqual(TISSelectInputSource(keyboard.1), noErr)
        let tasks = app.buttons["mac.nav.tasks.任务"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 10), app.debugDescription)
        tasks.click()
        XCTAssertTrue(app.buttons["mac.tasks.lens.结构"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["mac.tasks.lens.结构"].click()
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

    func testGrowthTreeCanKeepAndCancelDraftThenCreateSixAndCompleteUndo() throws {
        XCTAssertTrue(app.buttons["growth.create"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["growth.create"].click()
        let save = app.buttons["growth.form.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertFalse(save.isEnabled)

        let goal = app.textViews["growth.form.document"]
        XCTAssertTrue(goal.waitForExistence(timeout: 3))
        goal.click()
        goal.typeText("Piano goal\nNew learner")
        app.buttons["growth.form.keepDraft"].click()
        let resume = app.buttons["growth.resumeDraft"]
        XCTAssertTrue(resume.waitForExistence(timeout: 3))
        resume.click()
        XCTAssertEqual(goal.value as? String, "Piano goal\nNew learner")
        app.buttons["growth.form.cancel"].click()
        XCTAssertTrue(app.buttons["growth.create"].waitForExistence(timeout: 3))

        app.buttons["growth.create"].click()
        app.buttons["growth.form.example"].click()
        XCTAssertTrue(save.isEnabled)
        XCTAssertEqual(app.textFields["growth.group.0"].value as? String, "读谱与初弹")
        XCTAssertEqual(app.textFields["growth.group.1"].value as? String, "打磨难段")
        XCTAssertEqual(app.textFields["growth.group.2"].value as? String, "连贯演奏")
        let first = app.textViews["growth.seed.0"]
        let second = app.textViews["growth.seed.1"]
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        let originalFirst = first.value as? String
        let originalSecond = second.value as? String
        app.buttons["growth.seed.up.1"].click()
        XCTAssertEqual(first.value as? String, originalSecond)
        XCTAssertEqual(second.value as? String, originalFirst)
        save.click()

        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.'")).firstMatch.waitForExistence(timeout: 5))
        openNode(containing: "慢速完整弹一遍")
        let complete = app.buttons["growth.complete"]
        XCTAssertEqual(complete.label, "标记完成")
        complete.click()
        XCTAssertEqual(complete.label, "恢复未完成")
        app.buttons["growth.detail.close"].click()
        XCTAssertTrue(app.staticTexts["growth.receipt"].waitForExistence(timeout: 3))
        app.buttons["growth.undo"].click()
        XCTAssertEqual(displayedText(app.staticTexts["growth.receipt"]), "已撤销")
        openNode(containing: "慢速完整弹一遍")
        XCTAssertEqual(app.buttons["growth.complete"].label, "标记完成")
    }

    func testGrowthEditorReopensWithIndentationAndBlankLinesIntact() {
        createExampleTree()
        openNode(containing: "慢速完整弹一遍")
        app.buttons["growth.edit"].click()
        let editor = app.textViews["growth.form.document"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let text = "Slow practice\n\n    First four bars\n\nSecond phrase\n"
        replaceDocument(editor, with: text)
        XCTAssertEqual(editor.value as? String, text)
        app.buttons["growth.form.save"].click()
        openNode(containing: "Slow practice")
        app.buttons["growth.edit"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, text)
    }

    func testGrowthBranchEditAddMoveFoldFocusAndCanvasControls() throws {
        createExampleTree()
        openNode(containing: "慢速完整弹一遍")

        app.buttons["growth.edit"].click()
        let document = app.textViews["growth.form.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 3))
        replaceDocument(document, with: "Slow practice revised\nKeep both hands relaxed")
        app.buttons["growth.form.cancel"].click()
        XCTAssertTrue(nodeButton(containing: "慢速完整弹一遍").waitForExistence(timeout: 5))
        openNode(containing: "慢速完整弹一遍")
        XCTAssertEqual(displayedText(app.staticTexts["growth.detail.title"]), "慢速完整弹一遍", "Cancel must leave the saved title unchanged")

        app.buttons["growth.edit"].click()
        let edit = app.textViews["growth.form.document"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        replaceDocument(edit, with: "Slow practice revised\nKeep both hands relaxed")
        XCTAssertEqual(edit.value as? String, "Slow practice revised\nKeep both hands relaxed")
        app.buttons["growth.form.save"].click()
        XCTAssertTrue(edit.waitForNonExistence(timeout: 3), app.debugDescription)
        let saved = try savedTasks()
        let revised = try XCTUnwrap(saved.first { $0["title"] as? String == "Slow practice revised" })
        XCTAssertEqual(revised["note"] as? String, "Keep both hands relaxed")
        openNode(containing: "Slow practice revised")
        XCTAssertEqual(displayedText(app.staticTexts["growth.detail.title"]), "Slow practice revised")

        app.buttons["growth.child"].click()
        let childDraft = app.textViews["growth.form.document"]
        XCTAssertTrue(childDraft.waitForExistence(timeout: 3))
        childDraft.click()
        childDraft.typeText("Relaxed hand shape\nKeep an even wrist")
        app.buttons["growth.form.save"].click()
        XCTAssertTrue(nodeButton(containing: "Relaxed hand shape").waitForExistence(timeout: 5), app.debugDescription)

        let parentNode = anyTreeTarget(containing: "Slow practice revised")
        let childNode = nodeButton(containing: "Relaxed hand shape")
        let targetGroup = anyTreeTarget(containing: "打磨难段")
        XCTAssertTrue(parentNode.exists && childNode.exists && targetGroup.exists, app.debugDescription)
        let parentID = taskID(from: parentNode.identifier)
        let childID = taskID(from: childNode.identifier)
        let targetGroupID = taskID(from: targetGroup.identifier)
        openNode(containing: "Slow practice revised")
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 3))
        app.buttons["growth.move"].click()
        XCTAssertTrue(app.buttons["tree.destination.detach"].waitForExistence(timeout: 3))
        let treeRootID = taskID(from: anyTreeTarget(containing: "弹会《爱乐之城》").identifier)
        app.buttons["tree.destination.node." + treeRootID].click()
        XCTAssertFalse(app.buttons["tree.destination.node.\(parentID)"].exists, "A task cannot be moved below itself")
        XCTAssertFalse(app.buttons["tree.destination.node.\(childID)"].exists, "A task cannot be moved below one of its descendants")
        let target = app.buttons["tree.destination.node.\(targetGroupID)"]
        XCTAssertTrue(target.exists, app.debugDescription)
        target.click()
        app.buttons["tree.destination.move"].click()

        openNode(containing: "Slow practice revised")
        app.buttons["growth.focus"].click()
        XCTAssertTrue(app.buttons["growth.up"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["growth.whole"].exists)
        app.buttons["growth.up"].click()
        XCTAssertTrue(app.buttons["growth.up"].exists, "Moving from a leaf to its parent should retain the focused path")
        app.buttons["growth.whole"].click()

        let fit = app.buttons["growth.fit"]
        let zoomIn = app.buttons["growth.zoomIn"]
        let zoomOut = app.buttons["growth.zoomOut"]
        XCTAssertTrue(fit.waitForExistence(timeout: 3))
        XCTAssertTrue(zoomIn.exists && zoomOut.exists)
        zoomIn.click()
        zoomOut.click()
        fit.click()

        let canvas = app.descendants(matching: .any)["growth.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 3))
        let node = app.buttons["growth.fold." + treeRootID]
        XCTAssertTrue(node.waitForExistence(timeout: 3), app.debugDescription)
        let oldFrame = node.frame
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.15))
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: -70, dy: 18)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(node.frame.midX, oldFrame.midX - 70, accuracy: 4, "Dragging empty canvas space should pan the tree")
        XCTAssertEqual(node.frame.midY, oldFrame.midY + 18, accuracy: 4)

        let groupID = taskID(from: targetGroup.identifier)
        let fold = app.buttons["growth.fold.\(groupID)"]
        XCTAssertTrue(fold.waitForExistence(timeout: 3), app.debugDescription)
        fold.click()
        XCTAssertFalse(anyTreeTarget(containing: "Slow practice revised").exists, "Folding the destination branch must hide its child nodes")
    }

    private func savedTasks() throws -> [[String: Any]] {
        let url = URL(fileURLWithPath: dataPath).appendingPathComponent("v2-snapshot.json")
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(saved["tasks"] as? [[String: Any]])
    }

    func testLayeredDestinationBrowseCancelNewTreeAndUndo() throws {
        createExampleTree()
        let rootID = taskID(from: anyTreeTarget(containing: "弹会《爱乐之城》").identifier)
        let groupID = taskID(from: anyTreeTarget(containing: "读谱与初弹").identifier)
        openNode(containing: "慢速完整弹一遍")
        app.buttons["growth.move"].click()
        let root = app.buttons["tree.destination.node." + rootID]
        XCTAssertTrue(root.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["tree.destination.node." + groupID].exists)
        root.click()
        app.buttons["tree.destination.node." + groupID].click()
        XCTAssertFalse(app.buttons["tree.destination.move"].isEnabled)
        XCTAssertTrue(displayedText(app.staticTexts["tree.destination.path"]).contains("读谱与初弹"))
        app.buttons["tree.destination.back"].click()
        app.buttons["tree.destination.roots"].click()
        let search = app.textFields["tree.destination.search"]
        search.click(); search.typeText("NoSuchTree")
        XCTAssertFalse(root.exists)
        search.typeKey("a", modifierFlags: .command); search.typeKey(.delete, modifierFlags: [])
        app.buttons["tree.destination.new"].click()
        XCTAssertFalse(app.buttons["tree.destination.create"].isEnabled)
        app.buttons["tree.destination.cancelNew"].click()
        app.buttons["growth.form.cancel"].click()
        openNode(containing: "慢速完整弹一遍")
        app.buttons["growth.move"].click()
        app.buttons["tree.destination.new"].click()
        app.textFields["tree.destination.title"].click()
        app.textFields["tree.destination.title"].typeText("Course production")
        app.buttons["tree.destination.create"].click()
        XCTAssertTrue(app.staticTexts["growth.receipt"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.menuButtons["growth.roots"].title, "Course production")
        let moved = try savedTasks()
        let newRootID = try XCTUnwrap(moved.first { $0["title"] as? String == "Course production" }?["id"] as? String)
        let child = try XCTUnwrap(moved.first { $0["title"] as? String == "慢速完整弹一遍" })
        let childID = try XCTUnwrap(child["id"] as? String)
        XCTAssertEqual(child["parentID"] as? String, newRootID)
        app.buttons["growth.undo"].click()
        XCTAssertEqual(displayedText(app.staticTexts["growth.receipt"]), "已撤销")
        let restored = try savedTasks()
        XCTAssertFalse(restored.contains { $0["id"] as? String == newRootID })
        XCTAssertEqual(restored.first { $0["id"] as? String == childID }?["parentID"] as? String, groupID)
        openNode(containing: "慢速完整弹一遍")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '读谱与初弹' OR value CONTAINS '读谱与初弹'")).firstMatch.exists)
    }

    private func displayedText(_ element: XCUIElement) -> String {
        element.label.isEmpty ? (element.value as? String ?? "") : element.label
    }

    private func createExampleTree() {
        app.buttons["growth.create"].click()
        app.buttons["growth.form.example"].click()
        app.buttons["growth.form.save"].click()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.'")).firstMatch.waitForExistence(timeout: 5))
    }

    private func openNode(containing title: String) {
        let node = nodeButton(containing: title)
        if node.waitForExistence(timeout: 2) { node.click() }
        else {
            app.descendants(matching: .any)["growth.nodeNavigator"].click()
            let option = app.menuItems[title]
            XCTAssertTrue(option.waitForExistence(timeout: 3), app.debugDescription)
            option.click()
        }
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func nodeButton(containing title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.node.' AND label CONTAINS %@", title)).firstMatch
    }

    private func anyTreeTarget(containing title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "(identifier BEGINSWITH 'growth.node.' OR identifier BEGINSWITH 'growth.fold.') AND label CONTAINS %@", title)).firstMatch
    }

    private func taskID(from identifier: String) -> String {
        identifier.components(separatedBy: ".").last ?? ""
    }

    private func replaceDocument(_ editor: XCUIElement, with value: String) {
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(value)
    }
}
