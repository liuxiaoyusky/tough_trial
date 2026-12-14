import XCTest
#if os(macOS)
import Carbon
#endif

@MainActor
final class V2GitHubFlowUITests: XCTestCase {
    private var app: XCUIApplication!
    private var directory: String!
    #if os(macOS)
    private var previousInputSource: TISInputSource?
    private var selectedInputSourceID: String?
    #endif
    private let candidate = "schedule.github.flow.candidate.ui-test/repository-65@main:personal/schedule.md"

    @MainActor override func tearDown() async throws {
        app?.terminate()
        #if os(macOS)
        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        if let previousInputSource, let id = TISGetInputSourceProperty(current, kTISPropertyInputSourceID),
           Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String == selectedInputSourceID {
            XCTAssertEqual(TISSelectInputSource(previousInputSource), noErr)
        }
        #endif
        if let directory { try? FileManager.default.removeItem(atPath: directory) }
    }
    private func launch(_ mode: String = "multiple", simple: Bool = false) {
        continueAfterFailure = false
        directory = NSTemporaryDirectory() + "github-flow-ui-" + UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["TOUGH_TRIAL_UI_TESTING"] = "1"
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_GITHUB_FLOW"] = mode
        app.launchEnvironment["TOUGH_TRIAL_UI_TEST_GITHUB_RUN"] = UUID().uuidString
        app.launchEnvironment["TOUGH_TRIAL_MAC_DATA_DIR"] = directory
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        #if os(macOS)
        app.activate()
        // Enter literal repository names and paths without leaving an IME candidate open.
        let keyboard = TISCopyCurrentASCIICapableKeyboardInputSource().takeRetainedValue()
        if let id = TISGetInputSourceProperty(keyboard, kTISPropertyInputSourceID) {
            previousInputSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
            selectedInputSourceID = Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
            XCTAssertEqual(TISSelectInputSource(keyboard), noErr)
        }
        #endif
        press("sync.status.open")
        press("sync.status.settings")
        if simple { return }
        if mode == "single" {
            // One match opens the simple confirmation automatically.
            press("schedule.github.flow.cancel")
        }
        press("schedule.github.advanced")
        let search = app.textFields["schedule.github.repoSearch"]
        reveal(search)
        click(search); search.typeText("repository-65\n")
        press("schedule.github.repo.65")
    }
    private func taskRow(_ title: String) -> XCUIElement {
        #if os(macOS)
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                    "mac.tasks.open.", title + ", 添加：")
        #else
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "tasks.list.open.", title)
        #endif
        return app.buttons.matching(predicate).firstMatch
    }

    func testSimpleUniqueScheduleNeedsOnlyOneConfirmation() {
        launch("single", simple: true)
        label("schedule.github.flow.confirmationNotice", contains: "两端不同的任务都会保留")
        XCTAssertFalse(app.textFields["schedule.github.flow.branch"].exists)
        XCTAssertFalse(app.textFields["schedule.github.repoSearch"].exists)
        XCTAssertTrue(app.buttons["保留并连接"].exists)
        press("schedule.github.flow.primary")
        label("schedule.github.flow.resultCounts", contains: "3")
        XCTAssertFalse(app.buttons["schedule.github.flow.confirmMerge"].exists)
        press("schedule.github.flow.viewTasks")
        XCTAssertTrue(taskRow("已同步当前任务").waitForExistence(timeout: 10))
    }
    func testSimpleMultipleSchedulesRequireChoosingOneAndCancelDoesNotConnect() {
        launch("multiple", simple: true)
        let chosen = "schedule.github.simple.target.ui-test/repository-65@main:personal/schedule.md"
        press(chosen)
        label("schedule.github.flow.confirmationNotice", contains: "两端不同的任务都会保留")
        press("schedule.github.flow.cancel")
        XCTAssertFalse(app.staticTexts["日程已同步"].exists)
        XCTAssertTrue(app.buttons["schedule.github.advanced"].waitForExistence(timeout: 10))
    }
    func testSimpleFailureRetriesWithoutCreatingAnotherSchedule() {
        launch("retry", simple: true)
        label("schedule.github.simple.error", contains: "查找暂时未完成")
        XCTAssertFalse(app.buttons["schedule.github.simple.create"].exists)
        press("schedule.github.simple.retry")
        press("schedule.github.simple.target.ui-test/repository-65@main:personal/schedule.md")
        label("schedule.github.flow.confirmationNotice", contains: "两端不同的任务都会保留")
    }
    func testSimpleEmptyAccountExplicitlyPreparesStorage() {
        launch("empty", simple: true)
        press("schedule.github.simple.create")
        label("schedule.github.flow.confirmationNotice", contains: "两端不同的任务都会保留")
        XCTAssertTrue(app.staticTexts["你的同步空间已准备好"].exists)
        press("schedule.github.flow.cancel")
        XCTAssertTrue(app.buttons["schedule.github.advanced"].waitForExistence(timeout: 10))
    }
    func testSimpleCancelledSearchCanStartAgain() {
        launch("slow", simple: true)
        press("schedule.github.simple.cancel")
        press("schedule.github.simple.retry")
        press("schedule.github.simple.target.ui-test/repository-65@main:personal/schedule.md")
        label("schedule.github.flow.confirmationNotice", contains: "两端不同的任务都会保留")
    }
    func testSimpleUniqueCancellationStaysOnSettingsAndCanOpenAdvanced() {
        launch("single", simple: true)
        label("schedule.github.flow.confirmationNotice", contains: "两端不同的任务都会保留")
        press("schedule.github.flow.cancel")
        Thread.sleep(forTimeInterval: 2)
        press("schedule.github.advanced")
        XCTAssertTrue(app.textFields["schedule.github.repoSearch"].waitForExistence(timeout: 10))
    }
    private func click(_ item: XCUIElement) {
        #if os(macOS)
        item.click()
        #else
        item.tap()
        #endif
    }
    private func reveal(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout: 15), app.debugDescription)
        #if os(macOS)
        app.activate()
        return
        #else
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists && item.frame.maxY > keyboard.frame.minY - 110 {
            // Start the drag in the form. A full-screen swipe starts on the software keyboard.
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.23))
            from.press(forDuration: 0.05, thenDragTo: to)
        }
        for _ in 0..<8 where !item.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(item.isHittable, app.debugDescription)
        #endif
    }
    private func press(_ id: String) {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("toughtrial-github-ui-trace.txt")
        let previous = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (previous + "\n" + Date().description + " press " + id).write(to: file, atomically: true, encoding: .utf8)
        let matches = app.buttons.matching(identifier: id)
        #if os(macOS)
        let button = id == "sync.status.open" && matches.count > 1 ? matches.element(boundBy: matches.count - 1) : matches.firstMatch
        #else
        let button = matches.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? matches.firstMatch
        #endif
        XCTAssertTrue(button.waitForExistence(timeout: 15), app.debugDescription)
        if id.hasPrefix("schedule.github.repo.") {
            let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "repository-before-selection"; attachment.lifetime = .keepAlways; add(attachment)
            click(button)
        } else { reveal(button); click(button) }
    }
    private func label(_ id: String, contains text: String) {
        let item = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15), app.debugDescription)
        if text.isEmpty { return }
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: item)], timeout: 15), .completed)
    }
    private func connectAndMerge(confirm: Bool = true) {
        label("schedule.github.flow.discoverySummary", contains: "2 份")
        XCTAssertFalse(app.buttons["schedule.github.flow.primary"].isEnabled)
        press(candidate)
        press("schedule.github.flow.primary")
        label("schedule.github.flow.confirmationNotice", contains: "点“连接并同步”后")
        XCTAssertTrue(app.staticTexts["personal/schedule.md"].exists)
        press("schedule.github.flow.primary")
        label("schedule.github.flow.mergePending", contains: "尚未合并")
        XCTAssertTrue(app.buttons["schedule.github.flow.confirmMerge"].isEnabled)
        guard confirm else { return }
        press("schedule.github.flow.confirmMerge")
        label("schedule.github.flow.resultCounts", contains: "3")
    }
    func testMultiFilePreviewMergeAndViewCurrentTasks() {
        launch(); connectAndMerge()
        press("schedule.github.flow.viewTasks")
        XCTAssertTrue(taskRow("已同步当前任务").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["schedule.github.flow.viewTasks"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "github-import-current"; attachment.lifetime = .keepAlways; add(attachment)
        #if os(macOS)
        app.terminate(); app.launch()
        press("mac.nav.tasks.任务")
        XCTAssertTrue(taskRow("已同步当前任务").waitForExistence(timeout: 10))
        #endif
    }
    func testMergeAndViewCompletedTasks() {
        launch(); connectAndMerge()
        press("schedule.github.flow.viewCompleted")
        XCTAssertTrue(taskRow("已同步完成任务").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(taskRow("已同步当前任务").exists)
        #if os(iOS)
        press("tasks.lens.structure")
        XCTAssertTrue(app.buttons["growth.roots"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["growth.roots"].label.contains("成长树示例"))
        press("growth.fit")
        #endif
    }
    func testCancelSelectionDoesNotSaveBinding() {
        launch("single")
        label("schedule.github.flow.discoverySummary", contains: "1 份")
        XCTAssertTrue(app.buttons["schedule.github.flow.primary"].isEnabled)
        press("schedule.github.flow.primary")
        press("schedule.github.flow.back")
        press("schedule.github.flow.cancel")
        XCTAssertTrue(app.textFields["schedule.github.repoSearch"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["schedule.github.automatic"].exists)
    }
    private func replace(_ id: String, with value: String) {
        let field = app.textFields[id]
        reveal(field); click(field)
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        field.typeText(value)
        #else
        let old = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value)
        #endif
        XCTAssertEqual(field.value as? String, value)
    }
    func testManualPathWorksAfterFailedDiscoveryAndCancelLeavesBindingUnchanged() {
        launch("retry")
        label("schedule.github.flow.error", contains: "")
        replace("schedule.github.flow.manualPath", with: "personal/schedule.md")
        press("schedule.github.flow.verifyPath")
        label("schedule.github.flow.confirmationNotice", contains: "点“连接并同步”后")
        press("schedule.github.flow.cancel")
        XCTAssertTrue(app.textFields["schedule.github.repoSearch"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["schedule.github.automatic"].exists)
    }
    func testEmptyRepositoryBranchAndExplicitNewFile() {
        launch("empty")
        label("schedule.github.flow.discoverySummary", contains: "0 份")
        replace("schedule.github.flow.branch", with: "release")
        press("schedule.github.flow.scanBranch")
        label("schedule.github.flow.discoverySummary", contains: "0 份")
        replace("schedule.github.flow.newPath", with: "personal/new-schedule.md")
        press("schedule.github.flow.primary")
        label("schedule.github.flow.confirmationNotice", contains: "点“连接并同步”后")
        XCTAssertTrue(app.staticTexts["personal/new-schedule.md"].exists)
        XCTAssertTrue(app.staticTexts["release"].exists)
        press("schedule.github.flow.primary")
        label("schedule.github.flow.resultCounts", contains: "0")
        press("schedule.github.flow.viewTasks")
        XCTAssertTrue(taskRow("手机保留任务").waitForExistence(timeout: 10))
    }
    func testCancelMergeKeepsOnlyLocalTasks() {
        launch(); connectAndMerge(confirm: false)
        press("schedule.github.flow.cancelMerge")
        label("schedule.github.flow.resultTitle", contains: "已取消合并")
        press("schedule.github.flow.viewTasks")
        XCTAssertTrue(taskRow("手机保留任务").waitForExistence(timeout: 10))
        XCTAssertFalse(taskRow("已同步当前任务").exists)
    }

    func testDiscoveryFailureCanRetryWithoutShowingEmptyState() {
        launch("retry")
        label("schedule.github.flow.error", contains: "")
        XCTAssertFalse(app.textFields["schedule.github.flow.newPath"].exists)
        press("schedule.github.flow.primary")
        label("schedule.github.flow.discoverySummary", contains: "2 份")
        XCTAssertFalse(app.buttons["schedule.github.flow.primary"].isEnabled)
    }
}
