import XCTest
@testable import ToughTrialV2Core

@MainActor
final class V2ScheduleBackgroundSyncTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_790_000_000)
    private let location = V2GitHubScheduleLocation(owner: "test", repository: "offline", branch: "main", path: "schedule.md")

    private func configured() throws -> V2Engine {
        let engine = V2Engine()
        _ = try engine.createTask(title: "Original", at: date)
        _ = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        try engine.configureScheduleGitHub(location)
        return engine
    }

    func testFutureScheduleIsRejectedBeforeUpload() async throws {
        let engine = try configured()
        _ = try engine.updateTaskFocus(id: engine.snapshot.tasks[0].id, energyLevel: .deep, firstStep: nil)
        let attempt = try engine.beginScheduleSync()
        let current = engine.snapshot
        let markdown = try V2ScheduleMarkdown.encode(attempt.local)
        let remote = SyncTestRemote(content: markdown.replacingOccurrences(of: "version=\"7\"", with: "version=\"8\""))
        let client = V2GitHubScheduleClient(location: location, token: "synthetic", transport: remote)
        do {
            _ = try await V2ScheduleSynchronizer.transfer(attempt, using: client)
            XCTFail("Future schedule must stop before upload")
        } catch {
            XCTAssertEqual(error as? V2ScheduleMarkdownError, .unsupportedVersion(8))
        }
        let writes = await remote.writes
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(engine.snapshot, current)
    }

    func testFileRestoreRefusesAmbiguousHistoryAndRecords() throws {
        let original = try configured().snapshot
        let before = try XCTUnwrap(original.scheduleDocumentState?.document)
        var after = before
        after.tasks[0].title = "Imported"
        let version = V2ScheduleDocumentVersion(id: "file", createdAt: date, source: .fileImport, before: before, after: after)
        for collision in ["version", "before", "after", "current"] {
            var snapshot = original
            snapshot.tasks = after.tasks
            snapshot.scheduleDocumentState?.document = after
            snapshot.scheduleDocumentState?.versions = [version]
            switch collision {
            case "version": snapshot.scheduleDocumentState?.versions.append(version)
            case "before": snapshot.scheduleDocumentState?.versions[0].before.tasks.append(before.tasks[0])
            case "after": snapshot.scheduleDocumentState?.versions[0].after.tasks.append(after.tasks[0])
            default: snapshot.tasks.append(after.tasks[0])
            }
            let engine = V2Engine(snapshot: snapshot)
            XCTAssertThrowsError(try engine.restoreScheduleDocumentVersion(id: "file"), collision)
            XCTAssertEqual(engine.revision, 0, collision)
            XCTAssertEqual(engine.snapshot, snapshot, collision)
        }
    }

    func testFileRestoreKeepsUnrelatedOrderAndRejectsLaterRawTitleChanges() throws {
        let writer = V2Engine()
        let item = try writer.quickInsertTodayTask(title: "Original", at: date)
        for title in ["Two", "Three", "Four"] { _ = try writer.createTask(title: title, at: date) }
        let before = try writer.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        var after = before
        after.tasks.removeSubrange(1...2)
        after.planItems[0].title = "\u{e9}"
        var snapshot = writer.snapshot
        snapshot.tasks = after.tasks
        snapshot.planItems = after.planItems
        snapshot.scheduleDocumentState?.document = after
        snapshot.scheduleDocumentState?.versions = [
            .init(id: "file", createdAt: date, source: .fileImport, before: before, after: after)
        ]
        let engine = V2Engine(snapshot: snapshot)
        let later = try engine.createTask(title: "Independent", at: date)
        let restored = try engine.restoreScheduleDocumentVersion(id: "file")
        XCTAssertEqual(restored.tasks.map(\.id), before.tasks.map(\.id) + [later.id])
        XCTAssertEqual(restored.planItems, [item.planItem])

        snapshot.planItems[0].title = "e\u{301}"
        let newer = V2Engine(snapshot: snapshot)
        XCTAssertThrowsError(try newer.restoreScheduleDocumentVersion(id: "file")) {
            XCTAssertEqual($0 as? V2ScheduleDocumentError, .laterChanges)
        }
        XCTAssertEqual(newer.revision, 0)
        XCTAssertEqual(Array(newer.snapshot.planItems[0].title.utf8), Array("e\u{301}".utf8))
    }

    func testPreparationRunsOffMainAndPublishesOnOwner() async throws {
        let engine = try configured()
        var committed = [String]()
        engine.onCommandCommitted = { command in
            XCTAssertTrue(Thread.isMainThread)
            committed.append(command.id)
        }
        let onMain = try await engine.commitScheduleSync(commandID: "core.sync.begin", validate: {
            XCTAssertTrue(Thread.isMainThread)
        }) { _ in Thread.isMainThread }
        XCTAssertFalse(onMain)
        XCTAssertEqual(committed, ["core.sync.begin"])
    }

    func testFileTransactionsRecheckAuthorizationAndKeepConcurrentEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("local.json"))
        let engine = try V2Engine.load(from: file)
        _ = try engine.createTask(title: "Original", at: date)
        let document = try await engine.prepareScheduleDocument(timeZoneIdentifier: "UTC", validate: {})
        try await engine.recordScheduleFileWrite(document, bookmark: Data([1]), fileName: "a.md", at: date, validate: {})
        var edited = document
        edited.tasks[0].title = "From file"
        let text = try await V2ScheduleMarkdown.encodeInBackground(edited)
        let incoming = try await V2ScheduleMarkdown.decodeInBackground(text)
        let start = engine.revision
        do {
            _ = try await engine.importScheduleDocument(incoming, expectedRevision: start, requestID: "r") {
                _ = try engine.createTask(title: "In flight", at: self.date)
            }
            XCTFail("A read must not overwrite an edit made while preparing the merge")
        } catch V2ScheduleDocumentError.stale {}
        XCTAssertEqual(try file.load().tasks.map(\.title), ["Original", "In flight"])
        XCTAssertEqual(engine.revision, start + 1)
        let rev = engine.revision
        let merged = try await engine.importScheduleDocument(incoming, expectedRevision: rev, requestID: "r", at: date, validate: {})
        XCTAssertEqual(merged.tasks.map(\.title), ["From file", "In flight"])
        _ = try await engine.importScheduleDocument(incoming, expectedRevision: rev, requestID: "r", at: date, validate: {})
        XCTAssertEqual(engine.revision, rev + 1)
        let bytes = try Data(contentsOf: file.fileURL)
        do {
            _ = try await engine.restoreScheduleDocumentVersion(id: "r") { throw CancellationError() }
            XCTFail("Revoked authorization must stop publication")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: file.fileURL), bytes)
        XCTAssertEqual(engine.snapshot.tasks.first?.title, "From file")
        _ = try await engine.restoreScheduleDocumentVersion(id: "r", at: date, validate: {})
        let restored = try V2Engine.load(from: file).snapshot
        XCTAssertEqual(restored.tasks.map(\.title), ["Original", "In flight"])
        XCTAssertEqual(restored.scheduleDocumentState?.fileBaseline?.tasks.first?.title, "From file")
        XCTAssertEqual(restored.scheduleDocumentState?.versions.map(\.source), [.fileImport, .restore])
    }

    func testRebaseBeforeBothCommitsPreservesLocalEditsAndDurableUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("snapshot.json"))
        let engine = V2Engine(snapshot: try configured().snapshot, store: store)
        var validations = 0
        let attempt = try await engine.beginScheduleSync {
            validations += 1
            if validations == 1 { _ = try engine.createTask(title: "During preparation", at: self.date) }
        }
        XCTAssertEqual(attempt.local.tasks.map(\.title), ["Original", "During preparation"])
        XCTAssertEqual(try store.load().scheduleDocumentState?.github?.activeAttemptID, attempt.id)
        var response = attempt.local
        response.tasks[0].title = "Remote"
        var undoID: String?
        try await engine.acceptScheduleSync(attempt.received(response, sha: "one"), at: date) {
            if undoID == nil {
                let task = engine.snapshot.tasks[1]
                undoID = try engine.updateTaskDocument(id: task.id, title: "During merge", note: task.note,
                                                       expectedTask: task, at: self.date).id
            }
        }
        XCTAssertEqual(engine.revision, 4)
        let disk = try V2Engine.load(from: store)
        XCTAssertEqual(disk.snapshot.tasks.map(\.title), ["Remote", "During merge"])
        XCTAssertEqual(disk.snapshot.outbox.map(\.id), engine.snapshot.outbox.map(\.id))
        let state = try XCTUnwrap(disk.snapshot.scheduleDocumentState)
        XCTAssertEqual(state.github?.baseline, response)
        XCTAssertEqual(state.github?.requiresRetry, true)
        XCTAssertNil(state.github?.activeAttemptID)
        XCTAssertEqual(state.versions.map(\.id), [attempt.id])
        XCTAssertEqual(state.versions[0].before.tasks[1].title, "During merge")
        try disk.undoScheduleReceipt(id: XCTUnwrap(undoID), at: date)
        XCTAssertEqual(disk.snapshot.tasks.map(\.title), ["Remote", "During preparation"])
    }

    func testCompetingChangeDuringMergeStillProducesConflict() async throws {
        let engine = try configured()
        let attempt = try engine.beginScheduleSync()
        var remote = attempt.local
        remote.tasks[0].title = "Remote"
        try await engine.acceptScheduleSync(attempt.received(remote, sha: "conflict")) {
            let task = engine.snapshot.tasks[0]
            if task.title == "Original" {
                try engine.updateTaskDocument(id: task.id, title: "Local", note: "", expectedTask: task, at: self.date)
            }
        }
        let state = try XCTUnwrap(engine.snapshot.scheduleDocumentState)
        XCTAssertEqual(engine.snapshot.tasks[0].title, "Local")
        XCTAssertEqual(state.github?.conflict?.remote.tasks[0].title, "Remote")
        XCTAssertEqual(state.github?.conflict?.local.tasks[0].title, "Local")
        XCTAssertEqual(state.github?.requiresRetry, true)
        XCTAssertTrue(state.versions.isEmpty)
    }

    func testSupersededAttemptCannotPublishOrClearNewAttempt() async throws {
        let engine = try configured()
        let old = try engine.beginScheduleSync()
        var replacement: V2ScheduleSyncAttempt?
        do {
            try await engine.acceptScheduleSync(old.received(old.local, sha: "old")) {
                if replacement == nil { replacement = try engine.beginScheduleSync() }
            }
            XCTFail("Superseded response was applied")
        } catch V2ScheduleSyncError.staleAttempt {}
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.activeAttemptID, try XCTUnwrap(replacement).id)
        XCTAssertNil(engine.snapshot.scheduleDocumentState?.github?.sha)
        XCTAssertEqual(engine.revision, 5)
    }

    func testReconfiguredDestinationCannotBeUsedByPendingBegin() async throws {
        let engine = try configured()
        var other = location
        other.path = "changed.md"
        do {
            _ = try await engine.beginScheduleSync {
                if engine.snapshot.scheduleDocumentState?.github?.location != other {
                    try engine.configureScheduleGitHub(other)
                }
            }
            XCTFail("Old credentials must not start a new destination")
        } catch V2ScheduleSyncError.staleAttempt {}
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.location, other)
        XCTAssertNil(engine.snapshot.scheduleDocumentState?.github?.activeAttemptID)
    }

    func testRevokedTicketKeepsSnapshotAndCallbacksUntouched() async throws {
        let engine = try configured()
        let attempt = try engine.beginScheduleSync()
        let before = engine.snapshot
        var calls = 0
        engine.onCommandCommitted = { _ in calls += 1 }
        enum Revoked: Error { case ticket }
        do {
            try await engine.acceptScheduleSync(attempt.received(attempt.local, sha: "one")) {
                throw Revoked.ticket
            }
            XCTFail("Ticket must be checked before applying prepared data")
        } catch Revoked.ticket {}
        XCTAssertEqual(engine.snapshot, before)
        XCTAssertEqual(calls, 0)
    }

    func testFailureCleanupRebasesAndCannotAcknowledgeANewerAttempt() async throws {
        let engine = try configured()
        let attempt = try engine.beginScheduleSync()
        var edited = false
        try await engine.recordScheduleSyncFailure(location: location, expectedAttemptID: attempt.id, failure: .network) {
            if !edited {
                _ = try engine.createTask(title: "While offline", at: self.date)
                edited = true
            }
        }
        XCTAssertEqual(engine.snapshot.tasks.last?.title, "While offline")
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.lastFailure, .network)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.requiresRetry, true)
        XCTAssertNil(engine.snapshot.scheduleDocumentState?.github?.activeAttemptID)
        let latest = try engine.beginScheduleSync()
        let revision = engine.revision
        try await engine.recordScheduleSyncFailure(location: location, expectedAttemptID: attempt.id, failure: .other) {}
        XCTAssertEqual(engine.revision, revision)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.activeAttemptID, latest.id)
        XCTAssertNil(engine.snapshot.scheduleDocumentState?.github?.lastFailure)
    }

    func testOldPreparationFailureCannotReplaceNewSuccessWhenBothHaveNoActiveID() async throws {
        let engine = try configured()
        var completed = false
        var committed = [String]()
        engine.onCommandCommitted = { committed.append($0.id) }
        let before = engine.revision
        try await engine.recordScheduleSyncFailure(location: location, expectedAttemptID: nil, failure: .authorization) {
            if !completed {
                let latest = try engine.beginScheduleSync()
                try engine.acceptScheduleSync(.synced(document: latest.local, sha: "new"), attempt: latest, at: self.date)
                completed = true
            }
        }
        let github = try XCTUnwrap(engine.snapshot.scheduleDocumentState?.github)
        XCTAssertEqual(engine.revision, before + 2)
        XCTAssertEqual(committed, ["core.sync.begin", "core.sync.accept"])
        XCTAssertEqual(github.sha, "new")
        XCTAssertEqual(github.lastSyncedAt, date)
        XCTAssertNil(github.lastFailure)
        XCTAssertFalse(github.requiresRetry)
    }

    func testConfirmedUploadCannotBypassModuleGeneration() async throws {
        let engine = try configured()
        let attempt = try engine.beginScheduleSync()
        let response = try await V2ScheduleSynchronizer.transfer(attempt, using:
            V2GitHubScheduleClient(location: location, token: "fixture", transport: SyncTestRemote()))
        XCTAssertTrue(response.uploaded)
        let state = engine.snapshot
        do {
            try await engine.acceptScheduleSync(response) {
                let runtime = engine.moduleRuntime
                let original = runtime.preferences
                var disabled = original
                disabled.disabled.insert("core.sync")
                runtime.update(preferences: disabled)
                runtime.update(preferences: original)
            }
            XCTFail("An upload cannot authorize a revoked command")
        } catch V2ModuleRuntimeError.stale {}
        XCTAssertEqual(engine.snapshot, state)
    }

    func testReadOnlyTransferRemainsCancellable() async throws {
        let engine = try configured()
        let client = V2GitHubScheduleClient(location: location, token: "fixture", transport: SyncTestRemote())
        let first = try engine.beginScheduleSync()
        try engine.acceptScheduleSync(try await V2ScheduleSynchronizer.synchronize(first, using: client), attempt: first)
        let next = try engine.beginScheduleSync()
        let read = try await V2ScheduleSynchronizer.transfer(next, using: client)
        XCTAssertFalse(read.uploaded)
        let state = engine.snapshot
        let task = Task { @MainActor in
            try await engine.acceptScheduleSync(read) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await task.value
            XCTFail("A cancelled read should not write")
        } catch is CancellationError {}
        XCTAssertEqual(engine.snapshot, state)
    }

    func testFailedAtomicWriteDoesNotPublishPreparedResult() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try configured()
        let attempt = try original.beginScheduleSync()
        let engine = V2Engine(snapshot: original.snapshot, store: .init(fileURL: directory))
        var calls = 0
        engine.onCommandCommitted = { _ in calls += 1 }
        do {
            try await engine.acceptScheduleSync(attempt.received(attempt.local, sha: "fail")) {}
            XCTFail("A directory cannot be overwritten as a file")
        } catch is CocoaError {}
        XCTAssertEqual(engine.snapshot, original.snapshot)
        XCTAssertEqual(engine.revision, 0)
        XCTAssertEqual(calls, 0)
    }

    func testConfirmedUploadSurvivesCancellationAndResendsUserRevert() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("snapshot.json"))
        let engine = V2Engine(snapshot: try configured().snapshot, store: store)
        let remote = SyncTestRemote()
        let client = V2GitHubScheduleClient(location: location, token: "fixture", transport: remote)
        let first = try engine.beginScheduleSync()
        try engine.acceptScheduleSync(try await V2ScheduleSynchronizer.synchronize(first, using: client), attempt: first)
        let id = engine.snapshot.tasks[0].id
        try engine.updateTaskDocument(id: id, title: "Uploaded", note: "", at: date.addingTimeInterval(1))
        let attempt = try engine.beginScheduleSync()
        try engine.updateTaskDocument(id: id, title: "Original", note: "", at: date.addingTimeInterval(2))
        let response = try await V2ScheduleSynchronizer.transfer(attempt, using: client)
        XCTAssertTrue(response.uploaded)
        let finish = Task { @MainActor in
            do {
                try await engine.acceptScheduleSync(response) {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            } catch is CancellationError {
                try engine.failScheduleSync(attempt, failure: .other)
            }
        }
        try await finish.value
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.snapshot.scheduleDocumentState?.github?.baseline?.tasks[0].title, "Uploaded")
        XCTAssertEqual(reopened.snapshot.tasks[0].title, "Original")
        XCTAssertEqual(reopened.snapshot.scheduleDocumentState?.github?.requiresRetry, true)
        let retry = try reopened.beginScheduleSync()
        try reopened.acceptScheduleSync(try await V2ScheduleSynchronizer.synchronize(retry, using: client), attempt: retry)
        XCTAssertEqual(reopened.snapshot.tasks[0].title, "Original")
        let latest = try await remote.title()
        XCTAssertEqual(latest, "Original")
        let writes = await remote.writes
        XCTAssertEqual(writes, 3)
    }

    func testPreviouslyCyclicCandidateRebasesWhenLocalMoveIsUndone() async throws {
        let engine = try configured()
        let a = engine.snapshot.tasks[0]
        let b = try engine.createTask(title: "Second", at: date)
        let attempt = try engine.beginScheduleSync()
        var remote = attempt.local
        remote.tasks[0].parentID = b.id
        let move = try engine.moveGrowthTask(b, to: a, at: date)
        XCTAssertThrowsError(try engine.acceptScheduleSync(.synced(document: remote, sha: "cycle"), attempt: attempt)) {
            guard case V2ScheduleMergeError.invalidDocument = $0 else { return XCTFail("Expected a cycle, got \($0)") }
        }
        var rolledBack = false
        try await engine.acceptScheduleSync(attempt.received(remote, sha: "valid")) {
            if !rolledBack {
                try engine.undoScheduleReceipt(id: move.id, at: self.date)
                rolledBack = true
            }
        }
        XCTAssertTrue(rolledBack)
        XCTAssertEqual(engine.snapshot.tasks[0].parentID, b.id)
        XCTAssertNil(engine.snapshot.tasks[1].parentID)
        XCTAssertNil(engine.snapshot.scheduleDocumentState?.github?.lastFailure)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.github?.sha, "valid")
    }

    func testRebindingOriginalLocationDoesNotAuthorizeOldRequest() async throws {
        let engine = try configured()
        let first = try engine.beginScheduleSync()
        try engine.acceptScheduleSync(.synced(document: first.local, sha: "first"), attempt: first)
        var other = location
        other.path = "other.md"
        var changed = false
        do {
            _ = try await engine.beginScheduleSync {
                if !changed {
                    try engine.configureScheduleGitHub(other)
                    try engine.configureScheduleGitHub(self.location)
                    changed = true
                }
            }
            XCTFail("Changing away and back requires new consent")
        } catch V2ScheduleSyncError.staleAttempt {}
        let state = try XCTUnwrap(engine.snapshot.scheduleDocumentState?.github)
        XCTAssertEqual(state.location, location)
        XCTAssertNil(state.lastSyncedAt)
        XCTAssertNil(state.activeAttemptID)
    }

    func testUnixDateRoundingAfterReopenDoesNotEvictRecoverableVersions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("snapshot.json"))
        let engine = V2Engine(snapshot: try configured().snapshot, store: store)
        let precise = Date(timeIntervalSinceReferenceDate: 820_100_000.0.nextUp)
        for index in 1...20 {
            let attempt = try engine.beginScheduleSync()
            var remote = attempt.local
            remote.tasks[0].title = "Revision \(index)"
            remote.tasks[0].updatedAt = precise
            try engine.acceptScheduleSync(.synced(document: remote, sha: "\(index)"), attempt: attempt)
        }
        let original = try XCTUnwrap(engine.snapshot.scheduleDocumentState?.github?.baseline)
        let wire = try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(original))
        let saved = try XCTUnwrap(store.load().scheduleDocumentState)
        XCTAssertEqual(saved.versions.count, 20)
        XCTAssertNotEqual(saved.document.tasks[0].updatedAt, precise)
        XCTAssertEqual(saved.document.tasks[0].updatedAt.timeIntervalSince1970, precise.timeIntervalSince1970)
        for _ in 0..<2 {
            let reopened = try V2Engine.load(from: store)
            let read = try await reopened.beginScheduleSync {}
            try await reopened.acceptScheduleSync(read.received(wire, sha: "20")) {}
            let state = try XCTUnwrap(reopened.snapshot.scheduleDocumentState)
            XCTAssertEqual(state.versions.map(\.id), saved.versions.map(\.id))
            XCTAssertEqual(state.github?.baseline, wire)
            XCTAssertEqual(state.github?.requiresRetry, false)
            XCTAssertEqual(state.github?.lastReport?.tasks.updated, 0)
            XCTAssertEqual(state.github?.lastReport?.documentChanged, false)
        }
        let latest = try V2Engine.load(from: store)
        let attempt = try latest.beginScheduleSync()
        var changed = wire
        changed.tasks[0].updatedAt = precise.addingTimeInterval(0.000_001)
        try await latest.acceptScheduleSync(attempt.received(changed, sha: "21")) {}
        let updated = try XCTUnwrap(latest.snapshot.scheduleDocumentState)
        XCTAssertEqual(updated.versions.map(\.id), saved.versions.dropFirst().map(\.id) + [attempt.id])
        XCTAssertEqual(updated.github?.lastReport?.tasks.updated, 1)
        XCTAssertEqual(updated.versions.last?.after, changed)
    }

    func testUnchangedRowsStillRequireValidIDsAndImmutableHistory() throws {
        let engine = try configured()
        var base = try engine.beginScheduleSync().local
        base.executionSegments = [.init(id: "e", taskID: base.tasks[0].id, titleSnapshot: "Original",
            startAt: date, endAt: date.addingTimeInterval(60), endReason: .stopped, source: .normal)]
        let same = try V2ScheduleMerge.merge(base: base, local: base, remote: base)
        XCTAssertEqual(same.document, base)
        XCTAssertTrue(same.conflicts.isEmpty)
        var invalid = base
        invalid.executionSegments.append(invalid.executionSegments[0])
        XCTAssertThrowsError(try V2ScheduleMerge.merge(base: invalid, local: invalid, remote: invalid))
        var tampered = base
        tampered.executionSegments[0].endAt = date.addingTimeInterval(120)
        let result = try V2ScheduleMerge.merge(base: base, local: tampered, remote: tampered)
        XCTAssertTrue(result.conflicts.contains { $0.objectID == "e" && $0.field == "endAt" })
        XCTAssertEqual(result.document.executionSegments, base.executionSegments)
    }
}

private extension V2ScheduleSyncAttempt {
    func received(_ document: V2ScheduleDocument, sha: String) -> V2ScheduleSyncTransfer {
        .init(attempt: self, result: .synced(document: document, sha: sha), uploaded: false)
    }
}

private actor SyncTestRemote: V2PlanningHTTPTransport {
    private var content: String?
    private(set) var writes = 0

    init(content: String? = nil) {
        self.content = content
    }

    func title() throws -> String? {
        guard let content else { return nil }
        return try V2ScheduleMarkdown.decode(content).tasks.first?.title
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let sha = String(format: "%040x", writes)
        let payload: [String: Any]
        let status: Int
        if request.httpMethod == "PUT" {
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["sha"] as? String, content == nil ? nil : sha)
            let bytes = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(body["content"] as? String)))
            content = String(decoding: bytes, as: UTF8.self)
            writes += 1
            status = writes == 1 ? 201 : 200
            payload = ["content": ["sha": String(format: "%040x", writes)]]
        } else if let content {
            status = 200
            payload = ["type": "file", "sha": sha, "encoding": "base64",
                       "content": Data(content.utf8).base64EncodedString()]
        } else {
            status = 404
            payload = [:]
        }
        return (try JSONSerialization.data(withJSONObject: payload),
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
