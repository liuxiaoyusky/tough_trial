import XCTest

@MainActor
final class V2CaptureReadingUITests: XCTestCase {
    private let markdownSource = #"""
        # 阅读测试

        这是 **加粗** 的正文。

        - 第一个项目
        - 第二个项目

        > 一段引用

        ```swift
        let count = 2
        print(count)
        ```

        | 项目 | 数量 |
        | --- | --- |
        | 记录 | 2 |
        """#

    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.terminate()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_CAPTURE"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_CAPTURE_READING"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["root.tab.morePlugins"].waitForExistence(timeout: 10))
        app.buttons["root.tab.morePlugins"].tap()
        app.buttons["morePlugins.open.capture"].tap()
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<8 where !element.isHittable {
            scroll.swipeUp()
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    private func openReader(id: String, in app: XCUIApplication) {
        let historyItem = app.buttons["capture.history.\(id)"]
        XCTAssertTrue(historyItem.waitForExistence(timeout: 5), app.debugDescription)
        reveal(historyItem, in: app)
        historyItem.tap()
        XCTAssertTrue(app.scrollViews["capture.reader"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func text(containing fragment: String, in reader: XCUIElement) -> XCUIElement {
        reader.descendants(matching: .staticText)
            .matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
    }

    private func revealText(_ fragment: String, in reader: XCUIElement, app: XCUIApplication) -> XCUIElement {
        let element = text(containing: fragment, in: reader)
        for _ in 0..<8 where !element.exists {
            reader.swipeUp()
        }
        XCTAssertTrue(element.exists, app.debugDescription)
        return element
    }

    private func tapAtEnd(of input: XCUIElement) {
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
    }

    func testReaderRendersMarkdownBlocksAndFontMenuChangesSize() {
        let app = launch()
        openReader(id: "reading-markdown", in: app)
        let reader = app.scrollViews["capture.reader"]

        XCTAssertTrue(text(containing: "阅读测试", in: reader).exists)
        XCTAssertTrue(text(containing: "加粗", in: reader).exists)
        XCTAssertFalse(text(containing: "# 阅读测试", in: reader).exists)
        XCTAssertFalse(text(containing: "**加粗**", in: reader).exists)
        XCTAssertTrue(revealText("第一个项目", in: reader, app: app).exists)
        XCTAssertTrue(revealText("一段引用", in: reader, app: app).exists)
        XCTAssertTrue(revealText("let count = 2", in: reader, app: app).exists)
        XCTAssertTrue(revealText("数量", in: reader, app: app).exists)

        let fontMenu = app.buttons["capture.reader.font"]
        XCTAssertTrue(fontMenu.waitForExistence(timeout: 5))
        fontMenu.tap()
        let small = app.buttons["小 · 16"]
        XCTAssertTrue(small.waitForExistence(timeout: 3), app.debugDescription)
        small.tap()
        XCTAssertEqual(fontMenu.value as? String, "16")
        fontMenu.tap()
        let large = app.buttons["大 · 22"]
        XCTAssertTrue(large.waitForExistence(timeout: 3), app.debugDescription)
        large.tap()
        XCTAssertEqual(fontMenu.value as? String, "22")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "capture-markdown-large"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testPreviewAndCancelKeepOriginalMarkdownAndComposerUntouched() {
        let app = launch()
        openReader(id: "reading-markdown", in: app)

        app.buttons["capture.reader.edit"].tap()
        let input = app.textViews["capture.reader.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, markdownSource)
        tapAtEnd(of: input)
        input.typeText("\n\n取消测试草稿")

        app.buttons["capture.reader.preview"].tap()
        let reader = app.scrollViews["capture.reader"]
        XCTAssertTrue(revealText("取消测试草稿", in: reader, app: app).exists)
        XCTAssertFalse(text(containing: "**加粗**", in: reader).exists)

        app.buttons["capture.reader.cancel"].tap()
        XCTAssertTrue(app.scrollViews["capture.reader"].waitForExistence(timeout: 5))
        XCTAssertFalse(text(containing: "取消测试草稿", in: app.scrollViews["capture.reader"]).exists)

        app.buttons["capture.reader.edit"].tap()
        XCTAssertTrue(app.textViews["capture.reader.input"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["capture.reader.input"].value as? String, markdownSource)
        app.buttons["capture.reader.cancel"].tap()
        app.buttons["capture.reader.close"].tap()
        XCTAssertEqual(app.textViews["capture.input"].value as? String, "")
    }

    func testSaveAndReopenPersistsEditedOriginalMarkdown() {
        let app = launch()
        openReader(id: "reading-markdown", in: app)

        app.buttons["capture.reader.edit"].tap()
        let input = app.textViews["capture.reader.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        tapAtEnd(of: input)
        input.typeText("\n\n保存后继续阅读")
        app.buttons["capture.reader.preview"].tap()
        var reader = app.scrollViews["capture.reader"]
        XCTAssertTrue(revealText("保存后继续阅读", in: reader, app: app).exists)

        let save = app.buttons["capture.reader.save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.scrollViews["capture.reader"].waitForExistence(timeout: 5))
        reader = app.scrollViews["capture.reader"]
        XCTAssertTrue(revealText("保存后继续阅读", in: reader, app: app).exists)

        app.buttons["capture.reader.close"].tap()
        openReader(id: "reading-markdown", in: app)
        reader = app.scrollViews["capture.reader"]
        XCTAssertTrue(revealText("保存后继续阅读", in: reader, app: app).exists)

        app.buttons["capture.reader.edit"].tap()
        let reopenedInput = app.textViews["capture.reader.input"]
        XCTAssertTrue(reopenedInput.waitForExistence(timeout: 5))
        XCTAssertEqual(reopenedInput.value as? String, markdownSource + "\n\n保存后继续阅读")
    }

    func testReaderSaveIsDisabledForWhitespaceOnlyDraft() {
        let app = launch()
        openReader(id: "reading-plain", in: app)
        app.buttons["capture.reader.edit"].tap()

        let input = app.textViews["capture.reader.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        let original = input.value as? String ?? ""
        tapAtEnd(of: input)
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count))
        input.typeText("  \n")

        XCTAssertEqual(input.value as? String, "  \n")
        XCTAssertFalse(app.buttons["capture.reader.save"].isEnabled)
    }
}
