import Foundation
import XCTest
@testable import ToughTrialV2Core

private actor InitialMergeTransport: V2PlanningHTTPTransport {
    var document: V2ScheduleDocument
    var puts = 0
    init(_ document: V2ScheduleDocument) { self.document = document }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.httpMethod == "PUT" { puts += 1 }
        let body = try JSONSerialization.data(withJSONObject: ["type": "file", "sha": String(repeating: "a", count: 40), "encoding": "base64",
            "content": Data(try V2ScheduleMarkdown.encode(document).utf8).base64EncodedString()])
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    func writes() -> Int { puts }
}

@MainActor
final class V2ScheduleInitialMergeTests: XCTestCase {
    let location = V2GitHubScheduleLocation(owner: "qa", repository: "schedule", branch: "main", path: "schedule.md")
    func pair() throws -> (V2Engine, V2ScheduleDocument) {
        let local = V2Engine(), phone = V2Engine()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        _ = try local.createTask(title: "Same title", note: "Mac only", at: date)
        _ = try phone.createTask(title: "Same title", note: "Phone only", at: date)
        _ = try local.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        try local.configureScheduleGitHub(location)
        return (local, try phone.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong"))
    }
    func preview(_ local: V2Engine, _ remote: V2ScheduleDocument) async throws -> V2ScheduleInitialMerge {
        let transport = InitialMergeTransport(remote)
        let attempt = try local.beginScheduleSync()
        let result = try await V2ScheduleSynchronizer.synchronize(attempt,
            using: V2GitHubScheduleClient(location: location, token: "synthetic", transport: transport))
        try local.acceptScheduleSync(result, attempt: attempt)
        let writes = await transport.writes()
        XCTAssertEqual(writes, 0, "Preview must never upload")
        return try XCTUnwrap(local.snapshot.scheduleDocumentState?.github?.initialMerge)
    }
    func testPreviewCancelDoesNotChangeTasksAndBlocksAutomaticWrites() async throws {
        let (local, remote) = try pair(); let before = local.snapshot.tasks
        let proposal = try await preview(local, remote)
        XCTAssertEqual(local.snapshot.tasks, before)
        XCTAssertEqual(proposal.addedTaskCount, 1)
        XCTAssertThrowsError(try local.beginScheduleSync())
        try local.cancelInitialScheduleMerge(id: proposal.id)
        XCTAssertEqual(local.snapshot.tasks, before)
        XCTAssertNil(local.snapshot.scheduleDocumentState?.github?.initialMerge)
        XCTAssertEqual(local.snapshot.scheduleDocumentState?.github?.automaticSyncEnabled, false)
    }
    func testConfirmPreservesBothSameNamedTasksBackupAndRestartRetry() async throws {
        let (local, remote) = try pair(); let original = try local.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        let proposal = try await preview(local, remote)
        try local.confirmInitialScheduleMerge(id: proposal.id, resolutions: [])
        let state = try XCTUnwrap(local.snapshot.scheduleDocumentState)
        XCTAssertEqual(state.document.id, remote.id)
        XCTAssertEqual(Set(local.snapshot.tasks.map(\.id)), Set(original.tasks.map(\.id) + remote.tasks.map(\.id)))
        XCTAssertEqual(state.github?.initialMergeBackup, original)
        XCTAssertEqual(state.github?.baseline, remote)
        XCTAssertEqual(state.github?.requiresRetry, true)
        XCTAssertThrowsError(try local.confirmInitialScheduleMerge(id: proposal.id, resolutions: []))
        let store = V2JSONSnapshotStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("snapshot.json"))
        try store.save(local.snapshot)
        let restarted = try V2Engine.load(from: store)
        XCTAssertEqual(restarted.snapshot.scheduleDocumentState?.github?.initialMergeBackup, original)
        XCTAssertEqual(try restarted.beginScheduleSync().local.tasks.count, 2)
    }
    func testLocalEditInvalidatesConfirmationWithoutLosingIt() async throws {
        let (local, remote) = try pair(); let proposal = try await preview(local, remote)
        _ = try local.createTask(title: "New local edit")
        let before = local.snapshot
        XCTAssertThrowsError(try local.confirmInitialScheduleMerge(id: proposal.id, resolutions: []))
        XCTAssertEqual(local.snapshot, before)
    }
    func testConflictingSameIDNeedsExplicitChoiceAndPreservesOriginalBackup() async throws {
        let (local, _) = try pair()
        let original = try local.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        var remote = original; remote.id = "phone-document"; remote.tasks[0].title = "Phone changed title"
        let proposal = try await preview(local, remote)
        XCTAssertFalse(proposal.conflict.conflicts.isEmpty)
        XCTAssertThrowsError(try local.confirmInitialScheduleMerge(id: proposal.id, resolutions: []))
        let choices = proposal.conflict.conflicts.map { V2ScheduleConflictResolution(id: $0.id, choice: .remote) }
        try local.confirmInitialScheduleMerge(id: proposal.id, resolutions: choices)
        XCTAssertEqual(local.snapshot.tasks.first?.title, "Phone changed title")
        XCTAssertEqual(local.snapshot.scheduleDocumentState?.github?.initialMergeBackup, original)
    }
    func testPendingPreviewSurvivesRestartAndConfigChangeInvalidatesIt() async throws {
        let (local, remote) = try pair(); let proposal = try await preview(local, remote)
        let decoded = try JSONDecoder().decode(V2AppSnapshot.self, from: JSONEncoder().encode(local.snapshot))
        let restarted = V2Engine(snapshot: decoded)
        XCTAssertEqual(restarted.snapshot.scheduleDocumentState?.github?.initialMerge, proposal)
        try restarted.configureScheduleGitHub(.init(owner: "qa", repository: "another", branch: "main", path: "schedule.md"))
        XCTAssertThrowsError(try restarted.confirmInitialScheduleMerge(id: proposal.id, resolutions: []))
        XCTAssertEqual(restarted.snapshot.tasks, local.snapshot.tasks)
    }
    func testHierarchyAndExecutionFactsSurviveMergeAndRecovery() async throws {
        let (local, remote) = try pair()
        let parent = local.snapshot.tasks[0]
        let child = try local.createTask(title: "Child", parentID: parent.id)
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let segment = try local.startExecution(taskID: child.id, title: child.title, source: .normal, at: start)
        _ = try local.pauseExecution(segmentID: segment.id, at: start.addingTimeInterval(60))
        let originalSegments = local.snapshot.executionSegments
        let proposal = try await preview(local, remote)
        try local.confirmInitialScheduleMerge(id: proposal.id, resolutions: [])
        XCTAssertEqual(local.snapshot.tasks.first(where: { $0.id == child.id })?.parentID, parent.id)
        XCTAssertEqual(local.snapshot.executionSegments, originalSegments)
        _ = try local.restoreScheduleDocumentVersion(id: proposal.id)
        XCTAssertEqual(local.snapshot.tasks.count, 2)
        XCTAssertEqual(local.snapshot.executionSegments, originalSegments)
    }
    func testExistingBaselineCannotBeReboundByInitialMerge() async throws {
        let (local, remote) = try pair(); let attempt = try local.beginScheduleSync()
        try local.acceptScheduleSync(.synced(document: attempt.local, sha: "old"), attempt: attempt)
        do { _ = try await preview(local, remote); XCTFail("Must reject identity changes after sync") }
        catch { XCTAssertTrue(error is V2ScheduleSyncError) }
    }
}
