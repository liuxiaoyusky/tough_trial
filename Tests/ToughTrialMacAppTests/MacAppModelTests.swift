import XCTest
import Combine
import AppKit
import ToughTrialV2Core
@testable import ToughTrialMac

@MainActor
final class MacAppModelTests: XCTestCase {
    func testClockDoesNotRepublishAnUnchangedWorkspace() async throws {
        let store = V2AppStore(engine: V2Engine())
        var updates = 0
        let subscription = store.$state.dropFirst().sink { _ in updates += 1 }
        let clock = Task { await store.runClock() }
        defer { clock.cancel(); subscription.cancel() }
        try await Task.sleep(for: .milliseconds(1250))
        XCTAssertEqual(updates, 0)
    }

    func testStartPublishesOnceAndClockOnlyRefreshesAtMidnightOrCommit() throws {
        let engine = V2Engine()
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let task = try engine.quickInsertTodayTask(title: "计时", at: now).task
        let store = V2AppStore(engine: engine)
        var updates = 0
        let subscription = store.$state.dropFirst().sink { _ in updates += 1 }
        defer { subscription.cancel() }
        store.startTodayItem(try XCTUnwrap(store.todayTimelineItems.first), at: now)
        store.refreshCommittedChanges()
        let session = try XCTUnwrap(store.todayRunningSessions.first)
        XCTAssertEqual(store.state.selectedTaskID, task.id)
        for offset in 1...60 { store.updateClock(at: now.addingTimeInterval(Double(offset))) }
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(session.elapsedSinceSample(at: now.addingTimeInterval(60)), 60)
        let nextDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        store.updateClock(at: nextDay)
        XCTAssertEqual(updates, 2)
        XCTAssertEqual(store.todayRunningSessions.first?.totalElapsedSeconds, 3600)
        try engine.pauseExecutionSession(sessionID: session.id, at: nextDay.addingTimeInterval(1))
        store.updateClock(at: nextDay.addingTimeInterval(2))
        XCTAssertEqual(updates, 3)
        let paused = try XCTUnwrap(store.state.activeSessions.first)
        XCTAssertEqual(paused.elapsedSinceSample(at: nextDay.addingTimeInterval(99)), 0)
        store.startZen(planItemID: session.planItemID, taskID: task.id, title: task.title, at: nextDay.addingTimeInterval(100))
        XCTAssertEqual(store.zenSession?.status, .running)
    }

    func testClockGeneratesDailyPlanAtRuleMidnight() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = utc.startOfDay(for: Date()).addingTimeInterval(15 * 3600)
        let engine = V2Engine()
        let store = V2AppStore(engine: engine, calendar: utc)
        _ = try engine.createRecurringRule(title: "每天", note: "", timeZoneIdentifier: "Asia/Hong_Kong", at: now)
        store.updateClock(at: now)
        XCTAssertEqual(engine.snapshot.planItems.count, 1)
        store.updateClock(at: now.addingTimeInterval(3600))
        store.updateClock(at: now.addingTimeInterval(3601))
        XCTAssertEqual(engine.snapshot.planItems.count, 2)
        XCTAssertEqual(store.state.timelineItems.count, 1)
        XCTAssertEqual(store.state.timelineItems.first?.id, engine.snapshot.planItems.last?.id)
    }

    func testLargeWorkspaceProjectionAndIdleTicks() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43200)
        for n in [100, 300, 600, 1000] {
            var snapshot = V2AppSnapshot()
            for i in 0..<n {
                let date = now.addingTimeInterval(Double(i-n)-4000000)
                snapshot.tasks.append(.init(id: "task-\(i)", parentID: i % 5 == 0 ? nil : "task-\(i-i%5)",
                    title: "Task \(i)", createdAt: date, updatedAt: date))
            }
            for i in 0..<(3*n) {
                let t = now.addingTimeInterval(-86400-Double(i)*1200)
                snapshot.executionSegments.append(.init(id: "s-\(i)", taskID: snapshot.tasks[i%n].id,
                    titleSnapshot: "sample", startAt: t, endAt: t.addingTimeInterval(300), endReason: .stopped, source: .normal))
            }
            for i in 0..<(n == 100 ? 12 : 20) {
                snapshot.planItems.append(.init(id: "p-\(i)", date: now, taskID: snapshot.tasks[i].id, title: "example"))
            }
            let store = V2AppStore(engine: V2Engine(snapshot: snapshot))
            let times = (1...9).map { _ -> Double in
                let start = ProcessInfo.processInfo.systemUptime
                store.refreshProjection(at: now)
                return (ProcessInfo.processInfo.systemUptime - start) * 1000
            }
            let flat = store.state.flattenTasks()
            XCTAssertEqual(flat.map(\.id), snapshot.tasks.map(\.id))
            XCTAssertTrue(flat.allSatisfy { $0.spentMinutes == 15 })
            var updates = 0
            let subscription = store.$state.dropFirst().sink { _ in updates += 1 }
            let begin = ProcessInfo.processInfo.systemUptime
            for i in 1...1000 { store.updateClock(at: now.addingTimeInterval(Double(i))) }
            let elapsed = ProcessInfo.processInfo.systemUptime - begin
            subscription.cancel()
            XCTAssertEqual(updates, 0)
            print("Projection tasks=\(n) medianMS=\(times.sorted()[4]) idle1000MS=\(elapsed * 1000) updates=\(updates)")
        }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mac-app-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testTaskSurfacesShareOneEngineAndPersist() async throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        XCTAssertTrue(model.store.engine === model.workspace.engine)
        model.workspace.beginNew()
        model.workspace.updateText("跨页面任务\n正文不丢失", isComposing: false)
        XCTAssertTrue(model.workspace.save())
        await Task.yield()
        model.store.refreshProjection(at: Date())
        let task = try XCTUnwrap(model.store.engine.snapshot.tasks.first)
        XCTAssertEqual(model.store.state.flattenTasks().first?.title, "跨页面任务")
        XCTAssertNotNil(model.store.setTaskCompletion(taskID: task.id, completed: true))
        await Task.yield()
        model.workspace.refresh()
        XCTAssertEqual(model.workspace.tasks.first?.status, .done)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.workspace.tasks.first?.note, "正文不丢失")
        XCTAssertEqual(restored.workspace.tasks.first?.status, .done)
    }

    func testCaptureAndRecallSurviveNavigationAndRestart() throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        model.capture.draft = "本机记录：下午完成了验收"
        model.select(.recall)
        XCTAssertEqual(model.page, .recall)
        model.store.updateRecallText("今天完成了桌面验证。")
        model.select(.tasks)
        XCTAssertFalse(model.store.isRecallDirty)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.capture.state.latestEntries.first?.blocks.first?.text, "本机记录：下午完成了验收")
        XCTAssertEqual(restored.store.recallText, "今天完成了桌面验证。")
    }

    func testPendingNewTaskPreservedWithoutImplicitCreation() throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        model.workspace.beginNew()
        model.workspace.updateText("还没决定的草稿", isComposing: false)
        model.select(.assistant)
        XCTAssertTrue(model.store.engine.snapshot.tasks.isEmpty)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.workspace.draft?.text, "还没决定的草稿")
        XCTAssertTrue(restored.workspace.tasks.isEmpty)
    }

    func testFileAttachmentPersistsWithMacDirectory() throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        let bytes = Data("Synthetic attachment".utf8)
        model.capture.attachFiles([V2PickedFile(data: bytes, fileName: "verification.txt", kind: .document)])
        XCTAssertNil(model.capture.issue)
        let asset = try XCTUnwrap(model.capture.state.assets.first)
        XCTAssertEqual(try model.capture.assets.data(for: asset), bytes)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.capture.state.latestEntries.first?.blocks.last?.assetID, asset.id)
        XCTAssertEqual(try restored.capture.assets.data(for: asset), bytes)
    }

    func testCorruptSnapshotRefusesToReplaceExistingFile() throws {
        let url = try directory()
        let original = Data("not-json".utf8)
        let file = url.appendingPathComponent("v2-snapshot.json")
        try original.write(to: file)
        XCTAssertThrowsError(try MacAppModel(directory: url))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
    func testShutdownFlushesComposerAndKeepsWindowOnFailure() async throws {
        let model = try MacAppModel(directory: directory())
        var flushed = 0
        model.assistant.flushVisibleDraft = { flushed += 1; return false }
        let rejected = await model.shutdown()
        XCTAssertFalse(rejected)
        XCTAssertEqual(flushed, 1)
        XCTAssertFalse(model.isShuttingDown)
        XCTAssertNotNil(model.closeIssue)
        model.assistant.flushVisibleDraft = { flushed += 1; return true }
        let accepted = await model.shutdown()
        XCTAssertTrue(accepted)
        XCTAssertEqual(flushed, 3)
    }

    func testPlanUsesSavedTextAndSourceNavigationPreservesNewDraft() throws {
        let model = try MacAppModel(directory: directory())
        model.workspace.beginNew()
        model.workspace.updateText("原始标题", isComposing: false)
        XCTAssertTrue(model.workspace.save())
        let id = try XCTUnwrap(model.workspace.selectedID)
        model.workspace.updateText("新标题\n新正文", isComposing: false)
        model.openTaskPlan(id)
        XCTAssertEqual(model.store.planningSourceTask?.title, "新标题")
        XCTAssertEqual(model.store.planningSourceTask?.subtitle, "新正文")
        model.workspace.beginNew()
        model.workspace.updateText("不能覆盖这个草稿", isComposing: false)
        model.select(.assistant)
        model.openSourceTask(id)
        XCTAssertEqual(model.page, .assistant)
        XCTAssertNotNil(model.closeIssue)
        XCTAssertEqual(model.workspace.draft?.text, "不能覆盖这个草稿")
    }

    func testSystemPanelsKeepTheirDelegate() {
        let appDelegate = MacAppDelegate()
        let panel = NSPanel()
        // NSWindowDelegate has no required methods.
        let panelDelegate = PanelDelegate()
        panel.identifier = NSUserInterfaceItemIdentifier("workspace")
        panel.delegate = panelDelegate
        appDelegate.observeMainWindow(panel)
        XCTAssertTrue(panel.delegate === panelDelegate)
        let window = NSWindow()
        window.identifier = NSUserInterfaceItemIdentifier("workspace")
        appDelegate.observeMainWindow(window)
        XCTAssertTrue(window.delegate === appDelegate)
    }

    private final class PanelDelegate: NSObject, NSWindowDelegate {}

}
