import XCTest

final class ToughTrialRecallAzureDeviceTests: XCTestCase {
    @MainActor
    func testPersonalRecallSummaryCancelAndClose() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Authorized physical phone only")
        #else
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_AZURE_READONLY_UI"] == "1" else {
            throw XCTSkip("Explicit personal-phone opt-in required")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_EMPTY"] = "0"
        app.launchEnvironment["TOUGH_TRIAL_DEVICE_KEEP_AWAKE"] = "1"
        app.launch()
        if app.buttons["root.tab.recall"].exists { app.buttons["root.tab.recall"].tap() }
        else {
            app.buttons["root.tab.morePlugins"].tap()
            let recall = app.buttons["morePlugins.open.recall"]
            XCTAssertTrue(recall.waitForExistence(timeout: 5))
            recall.tap()
        }
        let open = app.buttons["recall.analysis.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let generate = app.buttons["recall.analysis.generate"]
        XCTAssertTrue(generate.waitForExistence(timeout: 5))
        if app.staticTexts["recall.analysis.empty"].exists {
            XCTAssertFalse(generate.isEnabled)
            XCTAssertTrue(app.buttons["recall.analysis.latest"].exists)
            app.buttons["recall.analysis.latest"].tap()
        }
        XCTAssertTrue(generate.isEnabled)
        generate.tap()
        let cancel = app.buttons["recall.analysis.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(generate.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["recall.analysis.result"].exists)
        generate.tap()
        let result = app.staticTexts["AI 观察"]
        XCTAssertTrue(result.waitForExistence(timeout: 90), "Real Azure evidence-based summary must appear")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "依据：")).count > 0)
        app.buttons["recall.analysis.close"].tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertFalse(result.exists, "Closed results must not overwrite or become recall records")
        app.buttons["recall.analysis.close"].tap()
        print("AZURE_RECALL_UI_PASS cancel=true summary=true cited=true close=true")
        #endif
    }
}
