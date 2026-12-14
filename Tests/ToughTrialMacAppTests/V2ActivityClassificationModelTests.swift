import XCTest
@testable import ToughTrialMac
import ToughTrialV2Core

@MainActor
final class V2ActivityClassificationModelTests: XCTestCase {
    private func model(_ engine: V2Engine, client: any V2ActivityTagClient, file: URL) -> V2ActivityClassificationModel {
        V2ActivityClassificationModel(engine: engine, fileURL: file, client: { client }, onChange: {})
    }
    private func waitForFinish(_ model: V2ActivityClassificationModel) async throws {
        for _ in 0..<300 {
            if !model.isRunning { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Classification queue did not finish")
    }

    func testResumeSkipsObsoleteQueueInOnePassAndPreservesOutstandingWork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("queue.json")
        let engine = V2Engine(snapshot: .empty)
        let first = try engine.createTask(title: "原有任务")
        let manual = try engine.createTask(title: "人工确认")
        let second = try engine.createTask(title: "等待分类")
        let added = try engine.createTask(title: "后来新增")
        let userTag = engine.snapshot.activityTags[0].id
        _ = try engine.setTaskActivityTag(taskID: manual.id, tagID: userTag)
        let obsolete = (0..<10_000).map { "missing-\($0)" }
        let queued = obsolete + [second.id, manual.id, first.id, second.id]
        try JSONSerialization.data(withJSONObject: ["automaticIDs": queued, "history": []]).write(to: file)
        var requests = 0
        let model = V2ActivityClassificationModel(engine: engine, fileURL: file, client: {
            requests += 1
            throw V2AIProviderSettingsError.invalidValue("未连接")
        }, onChange: {})
        XCTAssertEqual(model.automaticPendingCount, 3)
        model.resumeAutomatic()
        try await waitForFinish(model)
        XCTAssertEqual(requests, 1)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(saved["automaticIDs"] as? [String], [second.id, first.id, added.id])
        let restored = self.model(engine, client: ActivityTagFake(tagID: V2ActivityTag.health.id), file: file)
        restored.resumeAutomatic()
        try await waitForFinish(restored)
        XCTAssertEqual(restored.automaticPendingCount, 0)
        XCTAssertEqual(engine.task(id: manual.id)?.activityTag?.tagID, userTag)
        for id in [first.id, second.id, added.id] {
            XCTAssertEqual(engine.task(id: id)?.activityTag?.tagID, V2ActivityTag.health.id)
        }
    }

    func testEmptyReconciledQueueDoesNotReloadObsoleteIDsOrDiscardHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("queue.json")
        let history = V2ActivityClassificationModel.Batch(ids: ["removed"])
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([history]))
        try JSONSerialization.data(withJSONObject: ["automaticIDs": ["removed"], "history": encoded]).write(to: file)
        for _ in 0..<2 {
            let engine = V2Engine(snapshot: .empty)
            let model = self.model(engine, client: ActivityTagFake(tagID: V2ActivityTag.health.id), file: file)
            model.resumeAutomatic()
            XCTAssertFalse(model.isRunning)
            XCTAssertEqual(model.automaticPendingCount, 0)
            XCTAssertEqual(model.history.map(\.id), [history.id])
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            XCTAssertEqual(saved["automaticIDs"] as? [String], [])
        }
    }

    func testRemovedTaskDuringAutomaticClassificationDoesNotConsumeNextTask() async throws {
        let engine = V2Engine(snapshot: .empty)
        let receipt = try engine.applyScheduleProposal(.init(summary: "新增", operations: [
            .init(kind: .createTask, title: "临时", note: "")
        ]), requestID: "temporary")
        let removedID = try XCTUnwrap(engine.snapshot.tasks.first?.id)
        let keep = try engine.createTask(title: "保留")
        let client = PausedFirstClassification()
        let queue = V2ActivityClassificationModel(engine: engine, fileURL: nil, client: { client }, onChange: {})
        queue.resumeAutomatic()
        for _ in 0..<300 {
            if await client.isWaiting { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let firstRequest = await client.requests
        XCTAssertEqual(firstRequest, [removedID])
        try engine.undoScheduleReceipt(id: receipt.id)
        queue.observeNewTasks()
        XCTAssertEqual(queue.automaticPendingCount, 1)
        await client.release()
        try await waitForFinish(queue)
        let requests = await client.requests
        XCTAssertEqual(requests, [removedID, keep.id])
        XCTAssertEqual(queue.automaticPendingCount, 0)
        XCTAssertEqual(engine.snapshot.tasks.map(\.id), [keep.id])
        XCTAssertEqual(engine.task(id: keep.id)?.activityTag?.tagID, V2ActivityTag.health.id)
    }

    func testExistingUnclassifiedTasksResumeAfterConfigurationRecovers() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = V2Engine(snapshot: .empty)
        let walking = try engine.createTask(title: "轻松走动一分钟")
        let manual = try engine.createTask(title: "手动任务")
        _ = try engine.setTaskActivityTag(taskID: manual.id, tagID: engine.snapshot.activityTags[0].id)
        var connected = false
        let model = V2ActivityClassificationModel(engine: engine, fileURL: dir.appendingPathComponent("q.json"), client: {
            guard connected else { throw V2AIProviderSettingsError.invalidValue("请连接 AI") }
            return ActivityTagFake(tagID: V2ActivityTag.health.id)
        }, onChange: {})
        XCTAssertEqual(model.automaticPendingCount, 1)
        model.resumeAutomatic(); try await waitForFinish(model)
        XCTAssertNil(engine.snapshot.tasks.first { $0.id == walking.id }?.activityTag)
        XCTAssertNotNil(model.message)
        connected = true
        model.resumeAutomatic(); try await waitForFinish(model)
        XCTAssertEqual(model.automaticPendingCount, 0)
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == walking.id }?.activityTag?.tagID, V2ActivityTag.health.id)
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == manual.id }?.activityTag?.source, .manual)
        let new = try engine.createTask(title: "跑步")
        model.observeNewTasks(); try await waitForFinish(model)
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == new.id }?.activityTag?.tagID, V2ActivityTag.health.id)
    }
    func testQueuedTaskManuallyClearedIsNotOverwritten() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = V2Engine(snapshot: .empty)
        let task = try engine.createTask(title: "走动")
        let model = model(engine, client: ActivityTagFake(tagID: V2ActivityTag.health.id), file: dir.appendingPathComponent("q.json"))
        _ = try engine.setTaskActivityTag(taskID: task.id, tagID: nil)
        model.resumeAutomatic(); try await waitForFinish(model)
        XCTAssertNil(engine.snapshot.tasks.first?.activityTag)
        XCTAssertEqual(model.automaticPendingCount, 0)
    }
    func testHealthWithConfiguredServiceWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_LIVE_ACTIVITY_TAG_TEST"] == "1" else { throw XCTSkip("Opt-in live service test") }
        let settings = V2AIProviderSettingsStore.load()
        guard settings.isEnabled else { throw XCTSkip("No configured AI service") }
        let client = V2OpenAICompatibleActivityTagClient(configuration: try settings.agentConfiguration())
        let task = V2Task(id: "synthetic-walking", title: "轻松走动一分钟", createdAt: Date(), updatedAt: Date())
        let outcome = try await client.classify(.init(task: task, ancestorTitles: ["健康生活"], tags: V2ActivityTag.initial))
        XCTAssertEqual(outcome, .tagged(tagID: V2ActivityTag.health.id))
    }
    func testBatchIncludesArchivedPersistsAndUndoProtectsManualChange() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("queue.json")
        let engine = V2Engine(snapshot: .empty)
        let a = try engine.createTask(title: "A"), b = try engine.createTask(title: "B")
        try engine.archiveTask(id: b.id)
        let tag = engine.snapshot.activityTags[0], manual = engine.snapshot.activityTags[1]
        let model = model(engine, client: ActivityTagFake(tagID: tag.id), file: file)
        model.startAll(); try await waitForFinish(model)
        XCTAssertEqual(model.batch?.processed.count, 2)
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == b.id }?.status, .archived)
        XCTAssertTrue(engine.snapshot.tasks.allSatisfy { $0.activityTag?.tagID == tag.id })
        _ = try engine.setTaskActivityTag(taskID: a.id, tagID: manual.id)
        let reopened = self.model(engine, client: ActivityTagFake(tagID: tag.id), file: file)
        XCTAssertEqual(reopened.batch?.processed.count, 2)
        reopened.undoBatch()
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == a.id }?.activityTag?.tagID, manual.id)
        XCTAssertNil(engine.snapshot.tasks.first { $0.id == b.id }?.activityTag)
    }
    func testCancelledAndStaleAIResultsDoNotOverwriteUser() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = V2Engine(snapshot: .empty), task = try engine.createTask(title: "A")
        let ai = engine.snapshot.activityTags[0], manual = engine.snapshot.activityTags[1]
        let model = model(engine, client: ActivityTagFake(tagID: ai.id, delay: true), file: directory.appendingPathComponent("q.json"))
        model.startAll()
        try await Task.sleep(for: .milliseconds(30))
        _ = try engine.setTaskActivityTag(taskID: task.id, tagID: manual.id)
        try await waitForFinish(model)
        XCTAssertEqual(engine.snapshot.tasks.first?.activityTag?.tagID, manual.id)
        XCTAssertEqual(model.batch?.failures.count, 1)
        model.resume()
        try await Task.sleep(for: .milliseconds(30))
        model.cancel()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.snapshot.tasks.first?.activityTag?.tagID, manual.id)
        XCTAssertFalse(model.isRunning)
    }
}

private actor PausedFirstClassification: V2ActivityTagClient {
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var requests: [String] = []
    var isWaiting: Bool { gate != nil }

    func classify(_ request: V2ActivityTagRequest) async throws -> V2ActivityTagOutcome {
        requests.append(request.task.id)
        if requests.count == 1 { await withCheckedContinuation { gate = $0 } }
        return .tagged(tagID: V2ActivityTag.health.id)
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}

private struct ActivityTagFake: V2ActivityTagClient {
    var tagID: String
    var delay = false
    func classify(_ request: V2ActivityTagRequest) async throws -> V2ActivityTagOutcome {
        if delay { try await Task.sleep(for: .milliseconds(100)) }
        return .tagged(tagID: tagID)
    }
}
