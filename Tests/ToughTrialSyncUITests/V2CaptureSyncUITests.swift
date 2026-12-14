import XCTest

@MainActor
final class V2CaptureSyncUITests: XCTestCase {
    private var app: XCUIApplication!
    private var directory: String!
    override func tearDownWithError() throws {
        app?.terminate()
        if let directory { try? FileManager.default.removeItem(atPath: directory) }
    }
    private func launch(_ mode: String) {
        continueAfterFailure = false
        directory = NSTemporaryDirectory() + "capture-sync-ui-" + UUID().uuidString
        app = XCUIApplication()
        app.terminate()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_CAPTURE_SYNC"] = mode
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let entries = app.buttons.matching(identifier: "sync.status.open")
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 15))
        // The Mac sidebar and Today can both show sync status.
        press(entries.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? entries.firstMatch)
    }
    private func reveal(_ item: XCUIElement) {
        for _ in 0..<7 where !item.isHittable {
            #if os(macOS)
            app.sheets.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -280)
            #else
            app.swipeUp()
            #endif
        }
        XCTAssertTrue(item.isHittable, app.debugDescription)
    }
    private func press(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout: 6), app.debugDescription)
        reveal(item)
        #if os(macOS)
        item.click()
        #else
        item.tap()
        #endif
    }
    private func status(_ text: String) {
        let element = app.staticTexts["capture.sync.status"]
        XCTAssertTrue(element.waitForExistence(timeout: 6), app.debugDescription)
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 12) == .completed,
                      app.debugDescription)
    }
    func testEnableReceivesSourceAndPauseRetainsIt() throws {
        launch("disabled")
        let toggle = app.descendants(matching: .any)["capture.sync.enabled"].firstMatch
        press(toggle)
        status("已同步")
        press(app.buttons["capture.sync.now"])
        status("已同步")
        press(toggle)
        XCTAssertFalse(app.staticTexts["capture.sync.status"].exists)
        press(app.buttons["sync.status.close"])
        #if os(iOS)
        press(app.buttons["root.tab.morePlugins"])
        press(app.buttons["morePlugins.open.capture"])
        press(app.buttons["capture.history.sync-demo"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "从另一端同步的记录")).firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        #else
        let file = URL(fileURLWithPath: directory).appendingPathComponent("v2-snapshot.json")
        let snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let capture = try XCTUnwrap(snapshot["capture"] as? [String: Any])
        let entries = try XCTUnwrap(capture["entries"] as? [[String: Any]])
        let history = entries.filter { $0["id"] as? String == "sync-demo" }
        XCTAssertEqual(history.count, 2)
        for (revision, text) in [(1, "共同的原文"), (2, "从另一端同步的记录")] {
            let entry = try XCTUnwrap(history.first { $0["revision"] as? Int == revision })
            let blocks = try XCTUnwrap(entry["blocks"] as? [[String: Any]])
            XCTAssertTrue(blocks.contains { ($0["text"] as? String)?.contains(text) == true })
        }
        #endif
    }
    func testOfflineFeedbackRetryAndClose() {
        launch("offline")
        press(app.buttons["capture.sync.now"])
        status("同步未完成")
        XCTAssertTrue(app.staticTexts["capture.sync.feedback"].exists)
        press(app.buttons["capture.sync.now"])
        status("已同步")
        press(app.buttons["sync.status.close"])
        XCTAssertTrue(app.buttons.matching(identifier: "sync.status.open").firstMatch.exists)
    }
    func testConflictCancelThenChooseVersion() {
        launch("conflict")
        status("冲突待处理")
        press(app.buttons["capture.sync.conflict.sync-demo"])
        XCTAssertTrue(app.buttons["capture.sync.choose.0"].waitForExistence(timeout: 6))
        press(app.buttons["capture.sync.conflict.cancel"])
        status("冲突待处理")
        press(app.buttons["capture.sync.conflict.sync-demo"])
        press(app.buttons["capture.sync.choose.0"])
        status("已同步")
        XCTAssertFalse(app.buttons["capture.sync.conflict.sync-demo"].exists)
        press(app.buttons["sync.status.close"])
    }
    func testUnconnectedExplainsDisabledToggle() {
        launch("unconnected")
        let toggle = app.descendants(matching: .any)["capture.sync.enabled"].firstMatch
        reveal(toggle)
        XCTAssertFalse(toggle.isEnabled)
        XCTAssertTrue(app.staticTexts["先连接私有 GitHub 数据仓库，再开启随手记同步。"].exists)
        press(app.buttons["sync.status.close"])
    }
}
