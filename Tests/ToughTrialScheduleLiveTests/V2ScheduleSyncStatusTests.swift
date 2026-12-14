import XCTest
@testable import ToughTrialV2Core

@MainActor
final class V2ScheduleSyncStatusTests: XCTestCase {
    private let location = V2GitHubScheduleLocation(owner: "test", repository: "sync", branch: "main", path: "schedule.md")
    private let date = Date(timeIntervalSince1970: 1_790_000_000)
    private func engine() throws -> V2Engine {
        let engine = V2Engine()
        _ = try engine.createTask(title: "Original", at: date)
        _ = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        try engine.configureScheduleGitHub(location)
        return engine
    }
    private func sync(_ engine: V2Engine) throws {
        let attempt = try engine.beginScheduleSync()
        try engine.acceptScheduleSync(.synced(document: attempt.local, sha: "test"), attempt: attempt, at: date)
    }
    private func status(_ engine: V2Engine, busy: Bool = false, error: Bool = false, enabled: Bool = true) -> V2ScheduleSyncStatus {
        let state = engine.snapshot.scheduleDocumentState!
        return .resolve(github: state.github, document: engine.snapshot.scheduleDocument(using: state.document),
            enabled: enabled, busy: busy, hasError: error)
    }
    func testRepeatedStatusReadsFollowLocalEditsAndBaselineOnlyChanges() throws {
        let engine = try engine()
        try sync(engine)
        let base = try XCTUnwrap(engine.snapshot.scheduleDocumentState?.github?.baseline)
        for _ in 0..<2 { XCTAssertFalse(engine.hasLocalScheduleChanges) }
        let version = engine.workspaceRevision
        var different = base
        different.tasks[0].title = "来自另一端"
        try engine.commitHost { $0.scheduleDocumentState?.github?.baseline = different }
        XCTAssertEqual(engine.workspaceRevision, version)
        XCTAssertTrue(engine.hasLocalScheduleChanges)
        XCTAssertEqual(status(engine), .pending)
        try engine.commitHost { $0.scheduleDocumentState?.github?.baseline = base }
        XCTAssertFalse(engine.hasLocalScheduleChanges)
        try engine.commitHost { $0.tasks[0].title = "新标题" }
        XCTAssertTrue(engine.hasLocalScheduleChanges)
        try engine.commitHost { $0.tasks[0].title = base.tasks[0].title }
        XCTAssertFalse(engine.hasLocalScheduleChanges)
        try engine.commitHost { $0.scheduleDocumentState?.github?.requiresRetry = true }
        XCTAssertFalse(engine.hasLocalScheduleChanges)
        XCTAssertEqual(status(engine), .pending)
    }

    func testSavedPageComparisonTracksLateRowsRestoresAndRemoteOnlyEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("local.json"))
        let original = try engine()
        try original.commitHost { value in
            for i in 1...70 {
                var task = value.tasks[0]
                task.id = "t\(i)"
                value.tasks.append(task)
                value.planItems.append(.init(id: "p\(i)", date: date, taskID: task.id, title: "计划"))
                value.executionSegments.append(.init(id: "e\(i)", taskID: task.id, titleSnapshot: "记录",
                    startAt: date, endAt: date.addingTimeInterval(60), endReason: .stopped, source: .normal))
            }
        }
        try sync(original)
        try file.save(original.snapshot)
        let subject = try V2Engine.load(from: file)
        let base = try XCTUnwrap(subject.snapshot.scheduleDocumentState?.github?.baseline)
        func check(_ expected: Bool, line: UInt = #line) {
            let state = subject.snapshot.scheduleDocumentState!
            let direct = state.github?.baseline != subject.snapshot.scheduleDocument(using: state.document)
            XCTAssertEqual(direct, expected, line: line)
            XCTAssertEqual(subject.hasLocalScheduleChanges, direct, line: line)
            XCTAssertEqual(subject.hasLocalScheduleChanges, direct, line: line)
        }
        check(false)
        try subject.commitHost { $0.tasks[68].title = "末页" }
        check(true)
        try subject.commitHost { $0.tasks[68].title = base.tasks[68].title }
        check(false)
        try subject.commitHost { $0.planItems[32].title = "页边界" }
        check(true)
        try subject.commitHost { $0.planItems[32].title = base.planItems[32].title }
        check(false)
        try subject.commitHost { $0.executionSegments[69].note = "末条" }
        check(true)
        try subject.commitHost { $0.executionSegments[69].note = "" }
        check(false)
        try subject.commitHost { $0.scheduleDocumentState?.github?.baseline?.executionSegments[68].note = "远端" }
        check(true)
        try subject.commitHost { $0.scheduleDocumentState?.github?.baseline = base }
        check(false)
        try subject.commitHost { $0.scheduleDocumentState?.github?.baseline?.tasks[0].title = "远端" }
        check(true)
        try subject.commitHost { $0.scheduleDocumentState?.github?.baseline = base }
        check(false)
        try subject.commitHost { $0.scheduleDocumentState?.github?.baseline?.planItems[32].title = "远端" }
        check(true)
        try subject.commitHost { $0.scheduleDocumentState?.github?.baseline = base }
        check(false)
        try subject.commitHost { $0.scheduleDocumentState?.document.preamble = "元数据也要比较" }
        check(true)
        try subject.commitHost { $0.scheduleDocumentState?.document.preamble = base.preamble }
        check(false)
        try subject.commitHost { $0.tasks.swapAt(0, 70) }
        check(true)
        try subject.commitHost { $0.tasks.swapAt(0, 70) }
        check(false)
        try subject.commitHost { $0.executionSegments.removeLast() }
        check(true)
        XCTAssertTrue(try V2Engine.load(from: file).hasLocalScheduleChanges)
    }

    func testStatusDoesNotReadTheDocumentUntilItNeedsToCompareContent() throws {
        let engine = try engine()
        try sync(engine)
        var github = try XCTUnwrap(engine.snapshot.scheduleDocumentState?.github)
        var reads = 0
        func compare() -> Bool { reads += 1; return engine.hasLocalScheduleChanges }
        func resolve(_ enabled: Bool = true, busy: Bool = false, error: Bool = false) -> V2ScheduleSyncStatus {
            .resolve(github: github, hasLocalChanges: compare(), enabled: enabled, busy: busy, hasError: error)
        }
        XCTAssertEqual(resolve(false), .disabled)
        XCTAssertEqual(resolve(busy: true), .syncing)
        XCTAssertEqual(resolve(error: true), .failed)
        github.requiresRetry = true
        XCTAssertEqual(resolve(), .pending)
        github.requiresRetry = false
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(resolve(), .synced)
        XCTAssertEqual(reads, 1)
    }

    func testFirstSyncAndUploadOnlyCountsPersistAcrossReload() throws {
        let engine = try engine()
        XCTAssertEqual(status(engine), .awaitingFirstSync)
        try sync(engine)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.lastReport?.tasks.added, 1)
        _ = try engine.createTask(title: "Added", at: date)
        _ = try engine.applyScheduleProposal(.init(summary: "Edit", operations: [
            .init(kind: .updateTask, targetID: engine.snapshot.tasks[0].id, title: "Updated")
        ]), requestID: "edit", at: date.addingTimeInterval(5))
        XCTAssertEqual(status(engine), .pending)
        try sync(engine)
        let decoded = try JSONDecoder().decode(V2AppSnapshot.self, from: JSONEncoder().encode(engine.snapshot))
        XCTAssertEqual(decoded.scheduleDocumentState?.github?.lastReport?.tasks.added, 1)
        XCTAssertEqual(decoded.scheduleDocumentState?.github?.lastReport?.tasks.updated, 1)
        XCTAssertEqual(status(V2Engine(snapshot: decoded)), .synced)
    }
    func testDownloadAndLateLocalEditsAreCountedSeparately() throws {
        let engine = try engine(); try sync(engine)
        let attempt = try engine.beginScheduleSync()
        var remote = attempt.local
        remote.tasks[0].note = "Remote note"
        remote.tasks.append(.init(id: "remote-task", title: "Remote", createdAt: date, updatedAt: date))
        _ = try engine.createTask(title: "Late local edit", at: date)
        try engine.acceptScheduleSync(.synced(document: remote, sha: "remote"), attempt: attempt, at: date)
        let report = try XCTUnwrap(engine.snapshot.scheduleDocumentState?.github?.lastReport)
        XCTAssertEqual(report.tasks.added, 1)
        XCTAssertEqual(report.tasks.updated, 1)
        XCTAssertEqual(engine.snapshot.tasks.count, 3)
        XCTAssertEqual(status(engine), .pending)
        try sync(engine)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.lastReport?.tasks.added, 1)
    }
    func testNoOpAndCollectionReorderingDoNotInventChanges() throws {
        let engine = try engine(); _ = try engine.createTask(title: "Second", at: date); try sync(engine)
        try sync(engine)
        let report = try XCTUnwrap(engine.snapshot.scheduleDocumentState?.github?.lastReport)
        XCTAssertTrue(report.tasks.isEmpty); XCTAssertFalse(report.documentChanged)
        let document = engine.snapshot.scheduleDocumentState!.document
        var reordered = document; reordered.tasks.reverse()
        XCTAssertTrue(V2ScheduleSyncReport(previous: document, document: reordered, at: date).tasks.isEmpty)
    }
    func testFailureRemainsVisibleAndPreservesSuccessfulReport() throws {
        let engine = try engine(); try sync(engine)
        let report = engine.snapshot.scheduleDocumentState?.github?.lastReport
        try engine.failScheduleSyncPreparation(location: location, failure: .authorization)
        let restored = V2Engine(snapshot: try JSONDecoder().decode(V2AppSnapshot.self, from: JSONEncoder().encode(engine.snapshot)))
        XCTAssertEqual(status(restored), .failed)
        XCTAssertEqual(restored.snapshot.scheduleDocumentState?.github?.lastReport, report)
        XCTAssertEqual(status(restored, busy: true), .syncing)
        XCTAssertEqual(status(restored, enabled: false), .disabled)
        try sync(restored)
        XCTAssertEqual(status(restored), .synced)
        XCTAssertEqual(status(restored, error: true), .failed)
    }
    func testPreparationFailureDoesNotChangeNewDestinationOrActiveAttempt() throws {
        let engine = try engine()
        let attempt = try engine.beginScheduleSync()
        let before = engine.snapshot.scheduleDocumentState?.github
        try engine.failScheduleSyncPreparation(location: location, failure: .authorization)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github, before)
        try engine.failScheduleSync(attempt, failure: .network)
        try engine.configureScheduleGitHub(.init(owner: "test", repository: "new", branch: "main", path: "schedule.md"))
        try engine.failScheduleSyncPreparation(location: location, failure: .authorization)
        XCTAssertNil(engine.snapshot.scheduleDocumentState?.github?.lastFailure)
    }
    func testInterruptedAttemptPreparationFailureSurvivesAnotherRestart() throws {
        let engine = try engine(); try sync(engine)
        var legacy = engine.snapshot
        legacy.scheduleDocumentState?.github?.lastSuccessfulDocument = nil
        let restarted = V2Engine(snapshot: legacy)
        let attempt = try restarted.beginScheduleSync()
        XCTAssertEqual(restarted.snapshot.scheduleDocumentState?.github?.lastSuccessfulDocument, attempt.baseline)
        let interrupted = V2Engine(snapshot: restarted.snapshot)
        try interrupted.failScheduleSyncPreparation(location: location, expectedAttemptID: attempt.id, failure: .authorization)
        let decoded = try JSONDecoder().decode(V2AppSnapshot.self, from: JSONEncoder().encode(interrupted.snapshot))
        XCTAssertNil(decoded.scheduleDocumentState?.github?.activeAttemptID)
        XCTAssertEqual(decoded.scheduleDocumentState?.github?.lastFailure, .authorization)
        XCTAssertEqual(status(V2Engine(snapshot: decoded)), .failed)
    }
    func testConflictFromInFlightEditDoesNotReportCleanSuccess() throws {
        let engine = try engine(); try sync(engine)
        let before = engine.snapshot.scheduleDocumentState!.github!
        let attempt = try engine.beginScheduleSync()
        var remote = attempt.local; remote.tasks[0].title = "Remote title"
        _ = try engine.applyScheduleProposal(.init(summary: "Edit", operations: [
            .init(kind: .updateTask, targetID: remote.tasks[0].id, title: "Local title")
        ]), requestID: "late-edit", at: date.addingTimeInterval(1))
        try engine.acceptScheduleSync(.synced(document: remote, sha: "remote"), attempt: attempt, at: date.addingTimeInterval(10))
        let github = engine.snapshot.scheduleDocumentState!.github!
        XCTAssertNotNil(github.conflict)
        XCTAssertEqual(status(engine, error: true), .conflict(github.conflict!.conflicts.count))
        XCTAssertEqual(github.lastReport, before.lastReport)
        XCTAssertEqual(github.lastSyncedAt, before.lastSyncedAt)
        XCTAssertEqual(github.lastSuccessfulDocument, before.lastSuccessfulDocument)
    }
    func testResolvedConflictCountsFromLastSuccessfulRound() throws {
        let engine = try engine(); try sync(engine)
        let base = engine.snapshot.scheduleDocumentState!.document
        _ = try engine.applyScheduleProposal(.init(summary: "Edit", operations: [
            .init(kind: .updateTask, targetID: base.tasks[0].id, title: "Local title")
        ]), requestID: "local-edit", at: date.addingTimeInterval(1))
        var remote = base; remote.tasks[0].title = "Remote title"
        remote.tasks.append(.init(id: "remote-new", title: "Remote added", createdAt: date, updatedAt: date))
        let attempt = try engine.beginScheduleSync()
        let merged = try V2ScheduleMerge.merge(base: base, local: attempt.local, remote: remote)
        try engine.acceptScheduleSync(.conflict(.init(base: base, local: attempt.local, remote: remote, remoteSHA: "remote", conflicts: merged.conflicts)), attempt: attempt)
        let conflict = engine.snapshot.scheduleDocumentState!.github!.conflict!
        try engine.applyScheduleConflictResolution(conflictID: conflict.id, resolutions: conflict.conflicts.map { .init(id: $0.id, choice: .remote) })
        try sync(engine)
        let report = engine.snapshot.scheduleDocumentState!.github!.lastReport!
        XCTAssertEqual(report.tasks.added, 1); XCTAssertEqual(report.tasks.updated, 1)
    }
    func testOldSnapshotWithoutSummaryStillDecodes() throws {
        let engine = try engine(); try sync(engine)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(engine.snapshot)) as! [String: Any]
        var state = object["scheduleDocumentState"] as! [String: Any]
        var github = state["github"] as! [String: Any]
        github.removeValue(forKey: "lastReport"); github.removeValue(forKey: "lastSuccessfulDocument")
        state["github"] = github; object["scheduleDocumentState"] = state
        let decoded = try JSONDecoder().decode(V2AppSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.scheduleDocumentState?.github?.lastReport)
        XCTAssertEqual(status(V2Engine(snapshot: decoded)), .synced)
    }
    func testOldConflictRetainsPreviousSuccessfulBaselineForCounts() throws {
        let engine = try engine(); try sync(engine)
        let base = engine.snapshot.scheduleDocumentState!.document
        var local = base; local.tasks[0].title = "Local"
        var remote = base; remote.tasks[0].title = "Remote"
        remote.tasks.append(.init(id: "remote-new", title: "Remote added", createdAt: date, updatedAt: date))
        let merged = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        let conflict = V2ScheduleSyncConflict(base: base, local: local, remote: remote, remoteSHA: "remote", conflicts: merged.conflicts)
        var legacy = engine.snapshot
        legacy.tasks = local.tasks
        legacy.scheduleDocumentState?.github?.conflict = conflict
        legacy.scheduleDocumentState?.github?.lastReport = nil
        legacy.scheduleDocumentState?.github?.lastSuccessfulDocument = nil
        let restarted = V2Engine(snapshot: legacy)
        try restarted.applyScheduleConflictResolution(conflictID: conflict.id, resolutions: conflict.conflicts.map { .init(id: $0.id, choice: .remote) })
        try sync(restarted)
        XCTAssertEqual(restarted.snapshot.scheduleDocumentState?.github?.lastReport?.tasks.added, 1)
        XCTAssertEqual(restarted.snapshot.scheduleDocumentState?.github?.lastReport?.tasks.updated, 1)
    }
    func testInitialMergeAndUnconnectedStates() throws {
        XCTAssertEqual(V2ScheduleSyncStatus.resolve(github: nil, document: nil, enabled: true, busy: false, hasError: false), .notConnected)
        let engine = try engine(), other = try self.engine()
        let attempt = try engine.beginScheduleSync()
        let remote = other.snapshot.scheduleDocumentState!.document
        try engine.acceptScheduleSync(.initialMerge(try .init(local: attempt.local, remote: remote, sha: "other")), attempt: attempt)
        XCTAssertEqual(status(engine), .awaitingMerge)
        XCTAssertNil(engine.snapshot.scheduleDocumentState?.github?.lastReport)
    }
}
