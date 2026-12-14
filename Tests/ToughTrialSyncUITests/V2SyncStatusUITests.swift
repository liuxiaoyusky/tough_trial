import XCTest

@MainActor
final class V2SyncStatusUITests: XCTestCase {
    private var app: XCUIApplication!
    private var directory: String!

    override func tearDownWithError() throws {
        app?.terminate()
        if let directory { try? FileManager.default.removeItem(atPath: directory) }
    }

    private func launch(_ mode: String) {
        continueAfterFailure = false
        directory = NSTemporaryDirectory() + "sync-status-ui-" + UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_SYNC_STATUS"] = mode
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
        XCTAssertTrue(app.buttons.matching(identifier: "sync.status.open").firstMatch.waitForExistence(timeout: 15))
    }

    #if os(macOS)
    private func scrollMacContent(by deltaY: CGFloat) {
        let scrollView = app.sheets.scrollViews.firstMatch
        if scrollView.exists {
            scrollView.scroll(byDeltaX: 0, deltaY: deltaY)
        }
    }

    private func clickMac(_ element: XCUIElement) {
        for _ in 0..<3 where !element.isHittable { scrollMacContent(by: -350) }
        element.click()
    }
    #endif

    private func visibleButton(_ id: String) -> XCUIElement {
        let matches = app.buttons.matching(identifier: id)
        return matches.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? matches.firstMatch
    }

    private func press(_ id: String) {
        let button = visibleButton(id)
        XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
        #if os(macOS)
        clickMac(button)
        #else
        if !button.isHittable { app.swipeUp() }
        button.tap()
        #endif
    }
    private func waitLabel(_ element: XCUIElement, contains text: String) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        XCTAssertTrue(predicate.evaluate(with: element)
            || XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 12) == .completed,
            "Expected \(text), got \(element.label) / \(String(describing: element.value))")
    }

    func testManualSyncCloseWhileBusyAndNoOpResult() {
        launch("pending")
        waitLabel(visibleButton("sync.status.open"), contains: "待同步")
        press("sync.status.open"); press("sync.status.now")
        XCTAssertFalse(app.buttons["sync.status.now"].isEnabled)
        waitLabel(app.staticTexts["sync.status.current"], contains: "正在同步")
        press("sync.status.close")
        waitLabel(visibleButton("sync.status.open"), contains: "已同步")
        press("sync.status.open")
        waitLabel(app.staticTexts["sync.status.changes.tasks"], contains: "新增 1 · 更新 1")
        press("sync.status.now")
        waitLabel(app.staticTexts["sync.status.feedback"], contains: "本次手动同步完成")
        waitLabel(app.staticTexts["sync.status.changes.tasks"], contains: "新增 0 · 更新 0")
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "sync-success"; screenshot.lifetime = .keepAlways; add(screenshot)
        press("sync.status.close")
        #if os(macOS)
        app.terminate(); app.launch(); press("sync.status.open")
        waitLabel(app.staticTexts["sync.status.changes.tasks"], contains: "新增 0 · 更新 0")
        #endif
    }

    func testFailureRemainsVisibleAndRetrySucceeds() {
        launch("offline")
        press("sync.status.open"); press("sync.status.now")
        waitLabel(app.staticTexts["sync.status.feedback"], contains: "同步未完成")
        XCTAssertTrue(app.staticTexts["sync.status.error"].exists)
        press("sync.status.close")
        waitLabel(visibleButton("sync.status.open"), contains: "同步未完成")
        press("sync.status.open"); press("sync.status.now")
        waitLabel(app.staticTexts["sync.status.feedback"], contains: "本次手动同步完成")
        XCTAssertFalse(app.staticTexts["sync.status.error"].exists)
    }

    func testOversizedScheduleExplainsLimitAndAllowsManualRetry() {
        launch("oversized")
        waitLabel(visibleButton("sync.status.open"), contains: "同步未完成")
        press("sync.status.open")
        waitLabel(app.staticTexts["sync.status.error"], contains: "1 MB")
        waitLabel(app.staticTexts["sync.status.error"], contains: "本地修改已保留")
        press("sync.status.now")
        waitLabel(app.staticTexts["sync.status.feedback"], contains: "本次手动同步完成")
        XCTAssertFalse(app.staticTexts["sync.status.error"].exists)
        waitLabel(app.staticTexts["sync.status.changes.tasks"], contains: "新增 1 · 更新 1")
    }

    func testConflictDisablesSyncAndOpensResolutionPage() {
        launch("conflict")
        waitLabel(visibleButton("sync.status.open"), contains: "冲突待处理")
        press("sync.status.open")
        XCTAssertFalse(app.buttons["sync.status.now"].isEnabled)
        press("sync.status.settings")
        for _ in 0..<5 where !app.buttons["schedule.github.conflict.resolve"].exists {
            #if os(macOS)
            scrollMacContent(by: -350)
            #else
            app.swipeUp()
            #endif
        }
        XCTAssertTrue(app.buttons["schedule.github.conflict.resolve"].waitForExistence(timeout: 5), app.debugDescription)
        #if os(macOS)
        clickMac(app.buttons["完成"])
        #else
        app.buttons["完成"].tap()
        #endif
        press("sync.status.close")
        waitLabel(visibleButton("sync.status.open"), contains: "冲突待处理")
    }

    func testExplorationConflictOffersManualChoicesAndSyncsAfterConfirmation() {
        launch("exploration-conflict")
        press("sync.status.open")
        press("sync.status.now")
        waitLabel(app.staticTexts["sync.status.current"], contains: "冲突待处理")

        press("sync.status.settings")
        let pickerPrefix = "schedule.github.conflict.manual.choice."
        let pickers = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", pickerPrefix)
        )
        for _ in 0..<5 where pickers.count == 0 {
            #if os(macOS)
            scrollMacContent(by: -350)
            #else
            app.swipeUp()
            #endif
        }
        XCTAssertGreaterThan(pickers.count, 0, app.debugDescription)

        XCTAssertFalse(app.buttons["schedule.github.conflict.manual.confirm"].isEnabled)
        for index in 0..<pickers.count {
            let picker = pickers.element(boundBy: index)
            #if os(macOS)
            clickMac(picker)
            let localChoice = app.menuItems["本机"].firstMatch
            XCTAssertTrue(localChoice.waitForExistence(timeout: 5), app.debugDescription)
            localChoice.click()
            #else
            if !picker.isHittable { app.swipeUp() }
            picker.tap()
            let localChoice = app.buttons["本机"]
            XCTAssertTrue(localChoice.waitForExistence(timeout: 5), app.debugDescription)
            localChoice.tap()
            #endif
        }

        press("schedule.github.conflict.manual.confirm")
        waitLabel(app.staticTexts["schedule.github.status"], contains: "日程已同步")
        #if os(macOS)
        clickMac(app.buttons["完成"])
        #else
        app.buttons["完成"].tap()
        #endif
        waitLabel(app.staticTexts["sync.status.current"], contains: "已同步")
    }

    func testUnconnectedExplainsDisabledActionAndCanClose() {
        launch("unconnected")
        press("sync.status.open")
        waitLabel(app.staticTexts["sync.status.current"], contains: "未连接同步")
        XCTAssertFalse(app.buttons["sync.status.now"].isEnabled)
        XCTAssertTrue(app.staticTexts["尚无成功同步记录"].exists)
        press("sync.status.close")
        XCTAssertTrue(visibleButton("sync.status.open").exists)
    }
}
