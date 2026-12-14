import XCTest

@MainActor
final class V2GrowthTreeUITests: XCTestCase {
    func testDirectionTreeCreatesBranchesAndCanBeUndone() {
        let app = makeEmptyApp()
        app.buttons["growth.directions.create"].tap()
        XCTAssertTrue(app.buttons["growth.roots"].waitForExistence(timeout: 5))
        app.buttons["growth.nodeNavigator"].tap()
        let branch = app.buttons["growth.navigate.00000000-0000-4000-8000-000000000006"]
        XCTAssertTrue(branch.waitForExistence(timeout: 3), app.debugDescription)
        branch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.staticTexts["growth.detail.title"].label, "个人系统")
        app.buttons["growth.detail.close"].tap()
        app.buttons["growth.zoomIn"].tap()
        app.buttons["growth.zoomOut"].tap()
        app.buttons["growth.fit"].tap()
        saveScreenshot(app, "iPhone 长期方向树")
        app.buttons["growth.undo"].tap()
        XCTAssertTrue(app.buttons["growth.directions.create"].waitForExistence(timeout: 3))
        app.terminate()
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testEmptyGrowthFormCanCancelAndCreateTheSixStepExample() {
        let app = makeEmptyApp()
        XCTAssertTrue(app.buttons["growth.create"].waitForExistence(timeout: 5))

        app.buttons["growth.create"].tap()
        let save = app.buttons["growth.form.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertFalse(save.isEnabled, "A growth tree cannot be saved before its six steps are filled")
        app.buttons["growth.form.cancel"].tap()
        XCTAssertTrue(app.buttons["growth.create"].waitForExistence(timeout: 3))

        app.buttons["growth.create"].tap()
        app.buttons["growth.form.example"].tap()
        XCTAssertTrue(save.isEnabled)
        XCTAssertEqual(app.textFields["growth.group.0"].value as? String, "读谱与初弹")
        XCTAssertEqual(app.textFields["growth.group.1"].value as? String, "打磨难段")
        XCTAssertEqual(app.textFields["growth.group.2"].value as? String, "连贯演奏")

        let first = app.textViews["growth.seed.0"]
        let second = app.textViews["growth.seed.1"]
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        XCTAssertTrue(second.exists)
        let originalFirst = first.value as? String
        let originalSecond = second.value as? String
        XCTAssertTrue(originalFirst?.hasPrefix("看懂主旋律曲谱") == true)
        XCTAssertTrue(originalSecond?.hasPrefix("慢速完整弹一遍") == true)
        app.buttons["growth.seed.up.1"].tap()
        XCTAssertEqual(first.value as? String, originalSecond)
        XCTAssertEqual(second.value as? String, originalFirst)

        save.tap()
        let sixEditor = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.'")).firstMatch
        XCTAssertTrue(sixEditor.waitForExistence(timeout: 5), app.debugDescription)
        saveScreenshot(app, "iPhone 成长树总览")
        openNode(containing: "慢速完整弹一遍", in: app)
        XCTAssertEqual(app.staticTexts["growth.detail.title"].label, "慢速完整弹一遍")
        XCTAssertTrue(app.buttons["growth.complete"].exists)
    }

    func testSavingGrowthDocumentKeepsBlankLinesWhenReopened() {
        let app = makeAppWithExampleTree()
        openNode(containing: "看懂主旋律曲谱", in: app)
        app.buttons["growth.edit"].tap()
        let editor = app.textViews["growth.form.document"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.press(forDuration: 1)
        let selectAll = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["全选", "Select All"])).firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5))
        selectAll.tap()
        let text = "First phrase\n\n One line\n\nFinish\n"
        editor.typeText(text)
        XCTAssertEqual(editor.value as? String, text)
        app.buttons["growth.form.save"].tap()
        openNode(containing: "First phrase", in: app)
        app.buttons["growth.edit"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, text)
    }

    func testGrowthTaskCompletionHasVisibleFeedbackAndCanBeUndone() {
        let app = makeAppWithExampleTree()
        openNode(containing: "看懂主旋律曲谱", in: app)

        let complete = app.buttons["growth.complete"]
        XCTAssertTrue(complete.waitForExistence(timeout: 3))
        XCTAssertEqual(complete.label, "标记完成")
        complete.tap()
        saveScreenshot(app, "iPhone 成长任务完成")
        XCTAssertEqual(complete.label, "恢复未完成", "The detail action must reflect the saved completion state")
        app.buttons["growth.detail.close"].tap()

        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.' AND label CONTAINS '1/6'")).firstMatch.exists)
        let receipt = app.staticTexts["growth.receipt"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 3), "Saving completion must leave visible feedback")
        let undo = app.buttons["growth.undo"]
        XCTAssertTrue(undo.exists)
        undo.tap()
        XCTAssertTrue(receipt.waitForExistence(timeout: 3))
        XCTAssertEqual(receipt.label, "已撤销")

        openNode(containing: "看懂主旋律曲谱", in: app)
        XCTAssertEqual(app.buttons["growth.complete"].label, "标记完成", "Undo must restore the task to incomplete")
    }

    func testGrowthChildAndLargerParentKeepTheOriginalSix() {
        let app = makeAppWithExampleTree()
        openNode(containing: "看懂主旋律曲谱", in: app)
        reveal(app.buttons["growth.child"], in: app)
        app.buttons["growth.child"].tap()
        let document = app.textViews["growth.form.document"]
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        let save = app.buttons["growth.form.save"]
        XCTAssertFalse(save.isEnabled)
        document.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let child = "Practice transition\nRepeat twice"
        document.typeText(child)
        XCTAssertEqual(document.value as? String, child)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(document.waitForNonExistence(timeout: 5))
        app.buttons["growth.fit"].tap()
        openNode(containing: "Practice transition", in: app)
        XCTAssertTrue(app.staticTexts["弹会《爱乐之城》 / 读谱与初弹 / 看懂主旋律曲谱"].exists)
        app.buttons["growth.detail.close"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.' AND label CONTAINS '0/6'")).firstMatch.exists)

        app.buttons["growth.menu"].tap()
        app.buttons["长成更大的树"].tap()
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        document.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        document.typeText("Making music")
        XCTAssertEqual(document.value as? String, "Making music")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(document.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["growth.roots"].label.contains("Making music"))
        app.buttons["growth.undo"].tap()
        XCTAssertTrue(app.buttons["growth.roots"].label.contains("弹会《爱乐之城》"))
        openNode(containing: "Practice transition", in: app)
    }

    func testGrowthCanvasFoldPanZoomAndFocus() {
        let app = makeAppWithExampleTree()
        let fold = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.fold.' AND label CONTAINS '读谱与初弹'")).firstMatch
        for _ in 0..<3 { if fold.exists { break }; app.buttons["growth.zoomIn"].tap() }
        XCTAssertTrue(fold.exists, app.debugDescription)
        fold.tap()
        XCTAssertFalse(nodeButton(containing: "看懂主旋律曲谱", in: app).exists)
        app.buttons["growth.nodeNavigator"].tap()
        XCTAssertTrue(app.buttons["打磨难段"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["看懂主旋律曲谱"].exists, "Collapsed descendants must also be absent from the navigator")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30)).tap()
        fold.tap()
        openNode(containing: "看懂主旋律曲谱", in: app)
        app.buttons["growth.detail.close"].tap()
        let root = nodeButton(containing: "弹会《爱乐之城》", in: app)
        app.buttons["growth.fit"].tap()
        let before = root.frame
        app.buttons["growth.zoomIn"].tap()
        XCTAssertNotEqual(root.frame, before)
        app.buttons["growth.zoomOut"].tap()
        app.buttons["growth.fit"].tap()
        let canvas = app.descendants(matching: .any)["growth.canvas"]
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let old = root.frame
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 30, dy: 22)))
        XCTAssertGreaterThan(abs(root.frame.midX - old.midX), 10)
        app.buttons["growth.fit"].tap()
        openNode(containing: "看懂主旋律曲谱", in: app)
        reveal(app.buttons["growth.focus"], in: app)
        app.buttons["growth.focus"].tap()
        XCTAssertTrue(app.buttons["growth.up"].waitForExistence(timeout: 5))
        app.buttons["growth.up"].tap()
        XCTAssertTrue(app.buttons["growth.whole"].exists)
        app.buttons["growth.whole"].tap()
        XCTAssertFalse(app.buttons["growth.up"].exists)
        openNode(containing: "看懂主旋律曲谱", in: app)
        reveal(app.buttons["growth.focus"], in: app)
        app.buttons["growth.focus"].tap()
        app.buttons["growth.fit"].tap()
        XCTAssertFalse(app.buttons["growth.up"].exists, "Fit the whole tree must clear the previous focus")
        app.buttons["growth.add"].tap()
        XCTAssertTrue(app.staticTexts["弹会《爱乐之城》"].exists)
        XCTAssertFalse(app.staticTexts["弹会《爱乐之城》 / 读谱与初弹 / 看懂主旋律曲谱"].exists)
        app.buttons["growth.form.cancel"].tap()
        saveScreenshot(app, "iPhone 成长树画布操作后")
    }

    func testMovingIntoACollapsedOtherTreeRevealsTheTask() {
        let app = makeAppWithExampleTree()
        app.buttons["growth.roots"].tap()
        app.buttons["种一棵新树"].tap()
        app.buttons["growth.form.example"].tap()
        let goal = app.textViews["growth.form.document"]
        goal.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
        goal.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 256))
        goal.typeText("Music library")
        XCTAssertEqual(goal.value as? String, "Music library")
        app.buttons["growth.form.save"].tap()
        let rootFold = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.fold.' AND label CONTAINS 'Music library'")).firstMatch
        XCTAssertTrue(rootFold.waitForExistence(timeout: 4))
        rootFold.tap()
        app.buttons["growth.roots"].tap()
        app.buttons["弹会《爱乐之城》"].tap()
        openNode(containing: "看懂主旋律曲谱", in: app)
        reveal(app.buttons["growth.move"], in: app)
        app.buttons["growth.move"].tap()
        let destination = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tree.destination.node.' AND label CONTAINS 'Music library'")).firstMatch
        reveal(destination, in: app)
        destination.tap()
        app.buttons["tree.destination.move"].tap()
        XCTAssertTrue(app.buttons["growth.roots"].label.contains("Music library"))
        XCTAssertTrue(nodeButton(containing: "看懂主旋律曲谱", in: app).waitForExistence(timeout: 4))
        openNode(containing: "看懂主旋律曲谱", in: app)
        XCTAssertTrue(app.staticTexts["Music library"].exists)
    }

    func testLayeredDestinationBrowseCancelCreateAndUndo() {
        let app = makeAppWithExampleTree()
        let treeRoot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.fold.' AND label CONTAINS '弹会《爱乐之城》'")).firstMatch
        let rootID = treeRoot.identifier.components(separatedBy: ".").last!
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.fold.' AND label CONTAINS '读谱与初弹'")).firstMatch
        let groupID = group.identifier.components(separatedBy: ".").last!
        openNode(containing: "慢速完整弹一遍", in: app)
        reveal(app.buttons["growth.move"], in: app); app.buttons["growth.move"].tap()
        let root = app.buttons["tree.destination.node." + rootID]
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["tree.destination.node." + groupID].exists)
        root.tap()
        app.buttons["tree.destination.node." + groupID].tap()
        XCTAssertFalse(app.buttons["tree.destination.move"].isEnabled)
        app.buttons["tree.destination.back"].tap()
        app.buttons["tree.destination.roots"].tap()
        app.buttons["tree.destination.new"].tap()
        XCTAssertFalse(app.buttons["tree.destination.create"].isEnabled)
        app.buttons["tree.destination.cancelNew"].tap()
        app.buttons["growth.form.cancel"].tap()
        openNode(containing: "慢速完整弹一遍", in: app)
        reveal(app.buttons["growth.move"], in: app); app.buttons["growth.move"].tap()
        let newTree = app.buttons["tree.destination.new"]
        let sheetReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            newTree.exists && newTree.isHittable && app.buttons["growth.form.cancel"].frame.minY < 120
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [sheetReady], timeout: 5), .completed)
        newTree.tap()
        XCTAssertTrue(app.textFields["tree.destination.title"].waitForExistence(timeout: 5))
        app.textFields["tree.destination.title"].tap()
        app.textFields["tree.destination.title"].typeText("Course production")
        app.buttons["tree.destination.create"].tap()
        XCTAssertTrue(app.staticTexts["growth.receipt"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["growth.roots"].label.contains("Course production"))
        app.buttons["growth.undo"].tap()
        XCTAssertEqual(app.staticTexts["growth.receipt"].label, "已撤销")
        openNode(containing: "慢速完整弹一遍", in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '读谱与初弹'")).firstMatch.exists)
    }

    func testListMoveIntoBranchAndCollectLooseTasks() {
        let app = makeAppWithExampleTree()
        let rootID = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.fold.' AND label CONTAINS '弹会《爱乐之城》'")).firstMatch.identifier.components(separatedBy: ".").last!
        let groupID = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.fold.' AND label CONTAINS '读谱与初弹'")).firstMatch.identifier.components(separatedBy: ".").last!
        app.buttons["tasks.lens.list"].tap()
        app.buttons["tasks.capture.open"].tap()
        let input = app.textViews["tasks.capture.document"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("Loose check")
        app.buttons["tasks.capture.submit"].tap()
        let done = app.buttons["完成：Loose check"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let taskID = done.identifier.replacingOccurrences(of: "tasks.complete.", with: "")
        let join = app.buttons["tasks.quick.tree." + taskID]
        join.tap()
        let search = app.textFields["tree.destination.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText("NoSuchTree")
        XCTAssertTrue(app.staticTexts["当前层没有匹配项"].exists)
        app.buttons["task.actions.cancel"].tap()
        XCTAssertEqual(join.label, "加入成长树")
        join.tap()
        let root = app.buttons["tree.destination.node." + rootID]
        XCTAssertTrue(root.waitForExistence(timeout: 5)); root.tap()
        app.buttons["tree.destination.node." + groupID].tap()
        app.buttons["tree.destination.move"].tap()
        XCTAssertEqual(join.label, "调整树位置")
        join.tap()
        XCTAssertTrue(app.buttons["tree.destination.detach"].waitForExistence(timeout: 5))
        app.buttons["tree.destination.detach"].tap()
        app.buttons["tasks.quick.undo." + taskID].tap()
        join.tap(); root.tap(); app.buttons["tree.destination.node." + groupID].tap()
        XCTAssertFalse(app.buttons["tree.destination.move"].isEnabled)
        app.buttons["task.actions.cancel"].tap()
        // A second standalone task exercises the explicit collector and its undo.
        app.buttons["tasks.capture.open"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("Collect check")
        app.buttons["tasks.capture.submit"].tap()
        app.buttons["tasks.lens.structure"].tap()
        app.buttons["growth.menu"].tap()
        let collect = app.buttons["growth.collectLoose"]
        XCTAssertTrue(collect.waitForExistence(timeout: 5)); collect.tap()
        XCTAssertTrue(app.buttons["growth.roots"].label.contains("未分类"))
        XCTAssertTrue(app.staticTexts["growth.receipt"].label.contains("已收纳"))
        app.buttons["growth.undo"].tap()
        XCTAssertEqual(app.staticTexts["growth.receipt"].label, "已撤销")
        app.buttons["growth.menu"].tap(); collect.tap()
        app.buttons["growth.menu"].tap()
        XCTAssertFalse(collect.isEnabled)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 {
            if element.isHittable { return }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    private func makeAppWithExampleTree() -> XCUIApplication {
        let app = makeEmptyApp()
        app.buttons["growth.create"].tap()
        app.buttons["growth.form.example"].tap()
        app.buttons["growth.form.save"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.six.'")).firstMatch.waitForExistence(timeout: 5))
        return app
    }

    private func makeEmptyApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let tasks = app.buttons["root.tab.tasks"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 5), app.debugDescription)
        tasks.tap()
        let structure = app.buttons["tasks.lens.structure"]
        XCTAssertTrue(structure.waitForExistence(timeout: 5), app.debugDescription)
        structure.tap()
        return app
    }

    private func nodeButton(containing title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.node.' AND label CONTAINS %@", title)).firstMatch
    }

    private func openNode(containing title: String, in app: XCUIApplication) {
        let node = nodeButton(containing: title, in: app)
        if node.waitForExistence(timeout: 2) {
            node.tap()
        } else {
            // In an overview, crowded nodes are reached through the canvas navigator.
            app.buttons["growth.nodeNavigator"].tap()
            let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'growth.navigate.' AND label == %@", title)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 3))
            XCTAssertTrue(item.isHittable)
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.staticTexts["growth.detail.title"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.staticTexts["growth.detail.title"].label, title)
    }

    private func saveScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
