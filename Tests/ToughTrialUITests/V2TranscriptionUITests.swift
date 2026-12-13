import XCTest

final class V2TranscriptionUITests: XCTestCase {
    @MainActor func testRefinementContinuesAfterLeavingModuleAndBackgrounding() {
        checkBackgroundRefinement(mode: "background", wait: 22)
    }

    @MainActor func testContinuedProcessingOnDeviceWhenExplicitlySelected() throws {
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_RECORD_ID"] != nil else {
            throw XCTSkip("Requires explicit device selection; uses synthetic text only")
        }
        checkBackgroundRefinement(mode: "continued", wait: 52)
    }

    @MainActor private func checkBackgroundRefinement(mode: String, wait: TimeInterval) {
        let app = open("complete", refinementMode: mode)
        app.buttons["transcription.transcript.open"].tap()
        app.buttons["transcription.reading.refine"].tap()
        XCTAssertTrue(app.buttons["transcription.reading.cancel"].waitForExistence(timeout: 5))
        if mode == "continued" {
            XCTAssertTrue(app.staticTexts["可切换页面或 App，系统正在支持后台处理。"].waitForExistence(timeout: 8))
        }
        let transcriptNavigation = app.navigationBars["逐字稿"]
        transcriptNavigation.buttons.element(boundBy: 0).tap()
        // The system's continued-processing banner can consume the first navigation tap.
        if !transcriptNavigation.waitForNonExistence(timeout: 3) {
            transcriptNavigation.buttons.element(boundBy: 0).tap()
        }
        XCTAssertTrue(transcriptNavigation.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["取消整理"].waitForExistence(timeout: 5))
        let libraryBack = app.navigationBars.buttons.matching(NSPredicate(format: "identifier == 'BackButton' AND label == '转录'")).firstMatch
        XCTAssertTrue(libraryBack.waitForExistence(timeout: 5)); libraryBack.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transcription.open.'")).firstMatch.waitForExistence(timeout: 5))
        // Close the module sheet, then switch to an unrelated in-app page.
        app.swipeDown(velocity: .fast)
        let today = app.buttons["root.tab.today"]
        XCTAssertTrue(today.waitForExistence(timeout: 5)); today.tap()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        Thread.sleep(forTimeInterval: wait)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        app.buttons["root.tab.morePlugins"].tap()
        let transcriptionModule = app.buttons["morePlugins.open.transcription"]
        if !transcriptionModule.waitForExistence(timeout: 3) {
            app.buttons["root.tab.morePlugins"].tap()
        }
        XCTAssertTrue(transcriptionModule.waitForExistence(timeout: 5)); transcriptionModule.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transcription.open.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        app.buttons["transcription.transcript.open"].tap()
        XCTAssertTrue(app.staticTexts["已在后台完成的合成整理稿。"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["transcription.reading.cancel"].exists)
        app.segmentedControls["transcription.reading.version"].buttons["原始稿"].tap()
        XCTAssertTrue(app.staticTexts["这是本机保存的测试逐字稿。"].exists)
    }

    @MainActor func testPersonalTranscriptionNavigationSyncEntry() throws {
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_RECORD_ID"] != nil else {
            throw XCTSkip("Requires explicit personal-device selection")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_DEVICE_KEEP_AWAKE"] = "1"
        app.launch()
        let tab = app.buttons["root.tab.transcription"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10)); tab.tap()
        let sync = app.buttons["sync.status.open"]
        XCTAssertTrue(sync.isHittable); sync.tap()
        XCTAssertTrue(app.scrollViews["sync.status.content"].waitForExistence(timeout: 5))
        app.buttons["sync.status.close"].tap()
        XCTAssertTrue(app.navigationBars["转录"].waitForExistence(timeout: 5))
        XCTAssertTrue(sync.isHittable)
    }

    @MainActor func testPersonalRecordingReadingWhenExplicitlySelected() throws {
        guard let id = ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_RECORD_ID"] else {
            throw XCTSkip("Requires explicit personal-device record selection")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_DEVICE_KEEP_AWAKE"] = "1"
        app.launch()
        if app.buttons["root.tab.transcription"].exists { app.buttons["root.tab.transcription"].tap() }
        else {
            app.buttons["root.tab.morePlugins"].tap()
            app.buttons["morePlugins.open.transcription"].tap()
        }
        let row = app.buttons["transcription.open.\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10)); row.tap()
        app.buttons["transcription.summary.open"].tap()
        let summaryEnd = app.staticTexts["transcription.summary.end"]
        reveal(summaryEnd, in: app.scrollViews["transcription.summary.scroll"])
        XCTAssertLessThan(summaryEnd.frame.maxY, app.frame.maxY - 20)
        let summaryImage = XCTAttachment(screenshot: app.screenshot())
        summaryImage.name = "personal-summary-before-back"; summaryImage.lifetime = .keepAlways; add(summaryImage)
        app.navigationBars["自动摘要"].buttons.element(boundBy: 0).tap()
        let detailScroll = app.scrollViews["transcription.detail.scroll"]
        let returned = detailScroll.waitForExistence(timeout: 5)
        let backImage = XCTAttachment(screenshot: app.screenshot())
        backImage.name = "personal-summary-after-back"; backImage.lifetime = .keepAlways; add(backImage)
        XCTAssertTrue(returned, "摘要返回应显示记录详情")
        let open = app.buttons["transcription.transcript.open"]
        reveal(open, in: app.scrollViews["transcription.detail.scroll"]); open.tap()
        let scroll = app.scrollViews["transcription.text.scroll"]
        let versions = app.segmentedControls["transcription.reading.version"]
        XCTAssertTrue(versions.waitForExistence(timeout: 10))
        let end = app.staticTexts["transcription.transcript.end"]
        reveal(end, in: scroll)
        XCTAssertLessThan(end.frame.maxY, app.frame.maxY - 20)
        reveal(versions, in: scroll, up: false)
        versions.buttons["原始稿"].tap()
        let seek = app.buttons.matching(identifier: "transcription.transcript.seek").firstMatch
        reveal(seek, in: scroll); seek.tap()
        reveal(app.buttons["transcription.audio.play"], in: scroll, up: false)
        XCTAssertEqual(app.buttons["transcription.audio.play"].label, "暂停原录音")
        app.buttons["transcription.audio.play"].tap()
        versions.buttons["整理稿"].tap()
        XCTAssertTrue(versions.buttons["整理稿"].isSelected)
    }

    @MainActor private func reveal(_ element: XCUIElement, in scroll: XCUIElement, up: Bool = true) {
        for _ in 0..<25 {
            if element.exists && element.isHittable { return }
            if up { scroll.swipeUp() } else { scroll.swipeDown() }
        }
        XCTAssertTrue(element.isHittable)
    }

    @MainActor func testLongSummaryAndTranscriptScrollBothDirectionsAndSeek() {
        let app = open("reading")
        let detailImage = XCTAttachment(screenshot: app.screenshot())
        detailImage.name = "reading-detail"; detailImage.lifetime = .keepAlways; add(detailImage)
        app.buttons["transcription.summary.open"].tap()
        let summaryScroll = app.scrollViews["transcription.summary.scroll"]
        XCTAssertTrue(summaryScroll.waitForExistence(timeout: 5))
        let firstSummary = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '摘要第1段。'")).firstMatch
        XCTAssertTrue(firstSummary.isHittable)
        let summaryImage = XCTAttachment(screenshot: app.screenshot())
        summaryImage.name = "reading-summary"; summaryImage.lifetime = .keepAlways; add(summaryImage)
        let summaryEnd = app.staticTexts["transcription.summary.end"]
        reveal(summaryEnd, in: summaryScroll)
        XCTAssertLessThan(summaryEnd.frame.maxY, app.frame.maxY - 20)
        reveal(firstSummary, in: summaryScroll, up: false)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let fullText = app.buttons["transcription.transcript.open"]
        reveal(fullText, in: app.scrollViews["transcription.detail.scroll"])
        fullText.tap()
        let scroll = app.scrollViews["transcription.text.scroll"]
        let versions = app.segmentedControls["transcription.reading.version"]
        XCTAssertTrue(versions.waitForExistence(timeout: 5))
        XCTAssertTrue(versions.buttons["整理稿"].isSelected)
        let readingImage = XCTAttachment(screenshot: app.screenshot())
        readingImage.name = "reading-transcript"; readingImage.lifetime = .keepAlways; add(readingImage)
        let seek = app.buttons.matching(identifier: "transcription.transcript.seek").firstMatch
        reveal(seek, in: scroll)
        XCTAssertTrue(seek.label.contains("00:00 – 05:00"))
        seek.tap()
        reveal(app.buttons["transcription.audio.play"], in: scroll, up: false)
        XCTAssertEqual(app.buttons["transcription.audio.play"].label, "暂停原录音")
        app.buttons["transcription.audio.play"].tap()
        versions.buttons["原始稿"].tap()
        XCTAssertTrue(versions.buttons["原始稿"].isSelected)
        let end = app.staticTexts["transcription.transcript.end"]
        reveal(end, in: scroll)
        XCTAssertLessThan(end.frame.maxY, app.frame.maxY - 20)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "transcription-last-paragraph"; screenshot.lifetime = .keepAlways; add(screenshot)
        reveal(versions, in: scroll, up: false)
        versions.buttons["整理稿"].tap()
        XCTAssertTrue(versions.buttons["整理稿"].isSelected)
        app.buttons["transcription.transcript.edit"].tap()
        XCTAssertTrue(app.textViews["transcription.transcript.input"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertTrue(versions.buttons["整理稿"].isSelected)
    }

    @MainActor private func open(_ fixture: String, refinementMode: String = "slow") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_TRANSCRIPTION"] = fixture
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_REFINEMENT"] = refinementMode
        app.launchEnvironment["TOUGH_TRIAL_DEVICE_KEEP_AWAKE"] = "1"
        app.terminate()
        app.launch()
        let more = app.buttons["root.tab.morePlugins"]
        XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
        let module = app.buttons["morePlugins.open.transcription"]
        XCTAssertTrue(module.waitForExistence(timeout: 5)); module.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transcription.open.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        XCTAssertTrue(app.staticTexts["转录测试录音"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor func testAppleEmptyOrUnavailableFailureRetainsFileAndReadableFeedback() {
        let app = open("draft")
        let provider = app.segmentedControls["transcription.provider"]
        provider.buttons["苹果原生"].tap()
        app.buttons["transcription.start"].tap()
        let issue = app.descendants(matching: .any)["transcription.issue"].firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["transcription.start"].exists)
        XCTAssertFalse(app.buttons["transcription.diagnostics.copy"].exists)
        app.staticTexts["诊断信息"].tap()
        let details = app.staticTexts["transcription.diagnostics.text"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(details.label.contains("modelPreparation") || details.label.contains("recognition"))
        XCTAssertFalse(details.label.contains("fixture.wav"))
        let copy = app.buttons["transcription.diagnostics.copy"]
        copy.tap()
        XCTAssertEqual(copy.label, "已复制诊断信息")
        app.staticTexts["诊断信息"].tap()
        XCTAssertFalse(copy.exists)
        let feedback = XCTAttachment(screenshot: app.screenshot())
        feedback.name = "transcription-readable-retry"; feedback.lifetime = .keepAlways; add(feedback)
        app.buttons["transcription.transcript.open"].tap()
        XCTAssertTrue(app.buttons["transcription.audio.play"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["transcription.reading.refine"].isEnabled)
        app.buttons["transcription.audio.play"].tap()
        XCTAssertEqual(app.buttons["transcription.audio.play"].label, "暂停原录音")
        app.buttons["transcription.audio.play"].tap()
        XCTAssertEqual(app.buttons["transcription.audio.play"].label, "播放原录音")
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "transcription-original-retained"; image.lifetime = .keepAlways; add(image)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        XCTAssertTrue(provider.buttons["苹果原生"].isSelected,
                      "查看原文件返回后必须保留所选的本地识别方式")
        app.staticTexts["诊断信息"].tap()
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        app.staticTexts["诊断信息"].tap()
    }

    @MainActor func testProcessingKeepsSavedContentReadableAndPreventsEditing() {
        let app = open("processing")
        XCTAssertFalse(app.buttons["transcription.summary.edit"].isEnabled)
        XCTAssertFalse(app.buttons["transcription.summary.retry"].isEnabled)
        XCTAssertTrue(app.staticTexts["测试摘要"].exists)
        XCTAssertTrue(app.staticTexts["转录中暂时无法编辑；暂停后可以修改已保存的内容。"].exists)
        app.buttons["transcription.transcript.open"].tap()
        XCTAssertTrue(app.buttons["transcription.audio.play"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["transcription.transcript.edit"].isEnabled)
        XCTAssertFalse(app.buttons["transcription.reading.refine"].isEnabled)
        app.buttons["transcription.audio.play"].tap()
        XCTAssertEqual(app.buttons["transcription.audio.play"].label, "暂停原录音")
        app.buttons["transcription.audio.play"].tap()
        XCTAssertEqual(app.buttons["transcription.audio.play"].label, "播放原录音")
    }

    @MainActor func testEditCancelSaveAndDeleteConfirmation() {
        let app = open("complete")
        app.buttons["transcription.summary.edit"].tap()
        let summary = app.textViews["transcription.summary.input"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5)); summary.tap(); summary.typeText(" cancelled")
        app.buttons["取消"].tap()
        XCTAssertTrue(app.staticTexts["测试摘要"].exists)
        app.buttons["transcription.summary.edit"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5)); summary.tap(); summary.typeText(" saved")
        let savedSummary = (summary.value as! String).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(savedSummary.contains("saved"))
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts[savedSummary].waitForExistence(timeout: 5))
        app.buttons["transcription.transcript.open"].tap()
        app.buttons["transcription.transcript.edit"].tap()
        let transcript = app.textViews["transcription.transcript.input"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 5)); transcript.tap(); transcript.typeText(" saved")
        let savedTranscript = transcript.value as! String
        XCTAssertTrue(savedTranscript.contains("saved"))
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts[savedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)].waitForExistence(timeout: 5))
        app.buttons["transcription.transcript.edit"].tap()
        XCTAssertTrue(transcript.waitForExistence(timeout: 5))
        XCTAssertEqual(transcript.value as? String, savedTranscript, "阅读排版不应改写原始文字")
        app.buttons["取消"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["transcription.record.menu"].tap()
        app.buttons["删除记录与原文件"].tap()
        if app.buttons["取消"].exists { app.buttons["取消"].tap() }
        else { app.otherElements["PopoverDismissRegion"].tap() }
        XCTAssertTrue(app.staticTexts["转录测试录音"].exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "transcription-readable-detail"; image.lifetime = .keepAlways; add(image)
        app.buttons["transcription.record.menu"].tap()
        app.buttons["删除记录与原文件"].tap()
        app.buttons["删除"].tap()
        XCTAssertTrue(app.staticTexts["把声音留成可查的文字"].waitForExistence(timeout: 5))
    }

    @MainActor func testCancelReadingRetainsSavedVersionsAndAllowsRetry() {
        let app = open("reading")
        let open = app.buttons["transcription.transcript.open"]
        reveal(open, in: app.scrollViews["transcription.detail.scroll"]); open.tap()
        let refine = app.buttons["transcription.reading.refine"]
        XCTAssertTrue(refine.waitForExistence(timeout: 5)); refine.tap()
        XCTAssertFalse(app.buttons["transcription.transcript.edit"].isEnabled)
        let cancel = app.buttons["transcription.reading.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5)); cancel.tap()
        XCTAssertTrue(app.staticTexts["已取消整理，原始稿已保留。"].waitForExistence(timeout: 5))
        XCTAssertTrue(refine.isEnabled)
        let versions = app.segmentedControls["transcription.reading.version"]
        XCTAssertTrue(versions.buttons["整理稿"].isSelected)
        versions.buttons["原始稿"].tap()
        XCTAssertTrue(versions.buttons["原始稿"].isSelected)
        refine.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 5)); cancel.tap()
        XCTAssertTrue(refine.waitForExistence(timeout: 5))
    }
}
