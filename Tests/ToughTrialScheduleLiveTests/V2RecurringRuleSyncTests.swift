import Foundation
import XCTest
@testable import ToughTrialV2Core

private struct RecurringRuleProbeClient: V2ScheduleClient {
    var providerLabel: String { "Synthetic" }
    var expectedRules: [V2RecurringRule]
    var taskID: String
    func generate(_ request: V2ScheduleRequest) async throws -> V2ScheduleOutcome {
        XCTAssertEqual(request.snapshot.recurringRules, expectedRules)
        XCTAssertNotNil(request.snapshot.planItems.first?.dailyOccurrence)
        return .proposal(.init(summary: "完成当天每日任务", operations: [
            .init(kind: .completeTask, targetID: taskID)
        ]))
    }
}

private actor RecurringRuleTransport: V2PlanningHTTPTransport {
    var document: V2ScheduleDocument
    var onFirstWrite: V2ScheduleDocument?
    var revision = 1
    var reads = 0
    var expectedSHAs: [String] = []
    var sha: String { String(format: "%040x", revision) }
    init(_ document: V2ScheduleDocument, onFirstWrite: V2ScheduleDocument? = nil) {
        self.document = document
        self.onFirstWrite = onFirstWrite
    }
    func state() -> (V2ScheduleDocument, Int, [String], String) { (document, reads, expectedSHAs, sha) }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let payload: [String: Any]
        if request.httpMethod == "PUT" {
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! [String: Any]
            expectedSHAs.append(try XCTUnwrap(body["sha"] as? String))
            if let concurrent = onFirstWrite {
                document = concurrent
                onFirstWrite = nil
                revision += 1
                return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!)
            }
            XCTAssertEqual(body["sha"] as? String, sha)
            let content = try XCTUnwrap(body["content"] as? String)
            document = try V2ScheduleMarkdown.decode(XCTUnwrap(String(data: XCTUnwrap(Data(base64Encoded: content)), encoding: .utf8)))
            revision += 1
            payload = ["content": ["sha": sha]]
        } else {
            reads += 1
            payload = ["type": "file", "sha": sha, "encoding": "base64",
                "content": Data(try V2ScheduleMarkdown.encode(document).utf8).base64EncodedString()]
        }
        return (try JSONSerialization.data(withJSONObject: payload),
            HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class V2RecurringRuleSyncTests: XCTestCase {
    let location = V2GitHubScheduleLocation(owner: "qa", repository: "daily", branch: "main", path: "schedule.md")

    func day(_ value: String = "2026-11-05", zone: String = "Asia/Hong_Kong") -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: zone)!
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)!
    }

    func fixture(zone: String = "Asia/Hong_Kong") -> V2ScheduleDocument {
        let version = V2RecurringRuleVersion(id: "version-1", effectiveDay: "2026-11-05", title: "Read & reflect", note: "3 pages\n  keep <!-- notes --> & detail\n")
        let rule = V2RecurringRule(id: "rule-1", taskID: "daily-task:rule-1", timeZoneIdentifier: zone,
            createdAt: day(zone: zone), versions: [version])
        let task = V2Task(id: rule.taskID, title: version.title, note: version.note,
            createdAt: rule.createdAt, updatedAt: rule.createdAt)
        let occurrence = V2DailyOccurrence(ruleID: rule.id, localDay: "2026-11-05", templateVersionID: version.id,
            timeZoneIdentifier: zone, originalTitle: version.title, originalNote: version.note)
        let plan = V2PlanItem(id: occurrence.planID, date: day(zone: zone), taskID: task.id,
            title: version.title, note: version.note, dailyOccurrence: occurrence)
        return .init(id: "daily-document", timeZoneIdentifier: "Asia/Hong_Kong", taskContexts: [], tasks: [task],
            planItems: [plan], executionSegments: [], activityTags: V2ActivityTag.initial, recurringRules: [rule])
    }

    func engine(_ document: V2ScheduleDocument) -> V2Engine {
        V2Engine(snapshot: .init(taskContexts: document.taskContexts, tasks: document.tasks,
            planItems: document.planItems, executionSegments: document.executionSegments,
            scheduleDocumentState: .init(document: document), activityTags: document.activityTags,
            recurringRules: document.recurringRules))
    }

    func testConcurrentScheduleRoundTripsKeepEachLocalDayAndFractionalTime() async throws {
        let zones = ["Asia/Kathmandu", "America/St_Johns", "Pacific/Kiritimati", "Europe/Paris"]
        let documents = zones.map { zone -> V2ScheduleDocument in
            var doc = fixture(zone: zone)
            doc.timeZoneIdentifier = zone
            let start = doc.planItems[0].date.addingTimeInterval(23 * 3600 + 59 * 60 + 0.125)
            doc.planItems[0].startAt = start
            doc.planItems[0].endAt = start.addingTimeInterval(120.25)
            return doc
        }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for offset in zones.indices {
                group.addTask {
                    for i in 0..<(documents.count * 2) {
                        let doc = documents[(i + offset) % documents.count]
                        let markdown = try V2ScheduleMarkdown.encode(doc)
                        guard markdown.contains("2026-11-05 23:59–00:01"),
                              try V2ScheduleMarkdown.decode(markdown) == doc else { return false }
                    }
                    return true
                }
            }
            for try await correct in group { XCTAssertTrue(correct) }
        }
    }

    func testTimestampPrecisionAndOffsetsSurviveInterleavedFormattingAndBadInput() throws {
        let utc = "2001-01-01T00:00:00.123456789Z"
        let offset = "2001-01-01T05:45:00.123456789+05:45"
        let instant = try XCTUnwrap(V2ScheduleDateCoding.decode(offset))
        XCTAssertEqual(V2ScheduleDateCoding.encode(instant), utc)
        XCTAssertNil(V2ScheduleDateCoding.decode("2001-01-01T00:00:00.1234567890Z"))
        XCTAssertNil(V2ScheduleDateCoding.decode("2001-01-01T00:00:00.Z"))
        XCTAssertEqual(V2ScheduleDateCoding.decode("2001-01-01T00:00:00Z"), Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(V2ScheduleDateCoding.decode(utc), instant)
        XCTAssertEqual(V2ScheduleDateCoding.encode(Date(timeIntervalSinceReferenceDate: -0.25)),
                       "2000-12-31T23:59:59.750000000Z")
    }

    func testMarkdownAndJSONRoundTripAllDailyFieldsAndManualBody() throws {
        for status in [V2PlanItem.Status.planned, .completed, .notCompleted, .canceled, .convertedToExecution] {
            var document = fixture(zone: "America/New_York")
            document.planItems[0].title = "My edited title | with & markup"
            document.planItems[0].note = "Edited\n\n  indented\n<!-- metadata --> & end\n"
            document.planItems[0].status = status
            document.planItems[0].startAt = document.planItems[0].date.addingTimeInterval(123.125)
            document.planItems[0].endAt = document.planItems[0].date.addingTimeInterval(623.5)
            let markdown = try V2ScheduleMarkdown.encode(document)
            XCTAssertTrue(markdown.contains("version=\"5\""))
            XCTAssertEqual(try V2ScheduleMarkdown.decode(markdown), document)
            XCTAssertEqual(try JSONDecoder().decode(V2ScheduleDocument.self, from: JSONEncoder().encode(document)), document)
        }
        for note in [nil, "", "\n"] as [String?] {
            var document = fixture()
            document.planItems[0].note = note
            XCTAssertEqual(try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(document)), document)
        }
    }

    func testVersionFiveRequiresOneStrictRuleSectionAndValidMetadata() throws {
        let markdown = try V2ScheduleMarkdown.encode(fixture())
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(markdown.replacingOccurrences(of: "## 每日规则", with: "")))
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(markdown.replacingOccurrences(of: "## 每日规则", with: "## 每日规则\n## 每日规则")))
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(markdown.replacingOccurrences(of: "payload=\"", with: "payload=\"!")))
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(markdown.replacingOccurrences(of: "version=\"5\"", with: "version=\"6\"")))
        var legacy = fixture()
        legacy.version = 4
        XCTAssertThrowsError(try V2ScheduleMarkdown.encode(legacy))
    }

    func testInvalidRuleAndOccurrenceReferencesNeverImport() throws {
        let valid = fixture()
        let changes: [(inout V2ScheduleDocument) -> Void] = [
            { $0.recurringRules.append($0.recurringRules[0]) },
            { $0.recurringRules[0].taskID = "missing" },
            { $0.recurringRules[0].timeZoneIdentifier = "Invalid/Zone" },
            { $0.recurringRules[0].versions = [] },
            { $0.recurringRules[0].versions[0].effectiveDay = "2026-02-30" },
            { $0.recurringRules[0].versions.append($0.recurringRules[0].versions[0]) },
            { $0.planItems[0].dailyOccurrence?.ruleID = "missing" },
            { $0.planItems[0].dailyOccurrence?.templateVersionID = "missing" },
            { $0.planItems[0].dailyOccurrence?.originalTitle = "Tampered" },
            { $0.planItems[0].dailyOccurrence?.originalNote = "Tampered" },
            { $0.planItems[0].dailyOccurrence?.timeZoneIdentifier = "UTC" },
            { $0.planItems[0].dailyOccurrence?.localDay = "2026-11-06" },
            { $0.planItems[0].id = "wrong-id" },
            { $0.planItems[0].taskID = nil },
            { $0.planItems[0].dailyOccurrence = nil },
            { $0.planItems[0].dailyOccurrence = nil; $0.planItems[0].id = "manual"; $0.planItems[0].status = .notCompleted }
        ]
        for change in changes {
            var invalid = valid
            change(&invalid)
            XCTAssertThrowsError(try V2ScheduleMarkdown.validate(invalid))
        }
    }

    func testV1ThroughV4HaveNoRulesAndJSONMissingRulesDefaultsEmpty() throws {
        for version in 1...4 {
            let document = V2ScheduleDocument(version: version, id: "old", timeZoneIdentifier: "UTC",
                taskContexts: [], tasks: [], planItems: [], executionSegments: [])
            XCTAssertEqual(try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(document)).recurringRules, [])
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as! [String: Any]
            json.removeValue(forKey: "recurringRules")
            let decoded = try JSONDecoder().decode(V2ScheduleDocument.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(decoded.recurringRules, [])
        }
    }

    func testOfflineInitialCompletionUsesOnlyVerifiedDailyVirtualBase() throws {
        let planned = fixture()
        var completed = planned
        completed.planItems[0].status = .completed
        for pair in [(planned, completed), (completed, planned)] {
            let merged = try V2ScheduleMerge.merge(base: planned.emptyScheduleBaseline(), local: pair.0, remote: pair.1)
            XCTAssertEqual(merged.conflicts, [])
            XCTAssertEqual(merged.document.planItems.count, 1)
            XCTAssertEqual(merged.document.planItems[0].status, .completed)
        }
        var local = planned, remote = planned
        local.planItems[0].title = "Local edit"
        remote.planItems[0].title = "Remote edit"
        remote.planItems[0].status = .completed
        let realEdits = try V2ScheduleMerge.merge(base: planned.emptyScheduleBaseline(), local: local, remote: remote)
        XCTAssertTrue(realEdits.conflicts.contains { $0.objectType == .planItem && $0.field == "title" })
        var manual = planned
        manual.recurringRules = []
        manual.planItems[0].dailyOccurrence = nil
        manual.planItems[0].id = "manual-plan"
        var manualComplete = manual
        manualComplete.planItems[0].status = .completed
        XCTAssertTrue(try V2ScheduleMerge.merge(base: manual.emptyScheduleBaseline(), local: manual,
            remote: manualComplete).conflicts.contains { $0.objectType == .planItem && $0.field == "status" })
    }

    func testCanceledDailyRowsSurviveMissingRemoteRowsAndConflictingOutcomeNeedsChoice() throws {
        let base = fixture()
        var local = base, remote = base
        local.planItems[0].status = .canceled
        remote.planItems = []
        let merged = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.document.planItems[0].status, .canceled)
        remote.planItems = base.planItems
        remote.planItems[0].status = .completed
        let conflict = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertTrue(conflict.conflicts.contains { $0.field == "status" })
    }

    func testLegacyMissingRuleSectionAndPlanMetadataInheritBase() throws {
        let base = fixture()
        var legacy = base
        legacy.version = 4
        legacy.recurringRules = []
        legacy.planItems[0].note = nil
        legacy.planItems[0].dailyOccurrence = nil
        legacy.planItems[0].title = "Edited by legacy document"
        legacy = try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(legacy))
        let merged = try V2ScheduleMerge.merge(base: base, local: base, remote: legacy)
        XCTAssertEqual(merged.conflicts, [])
        XCTAssertEqual(merged.document.recurringRules, base.recurringRules)
        XCTAssertEqual(merged.document.planItems[0].note, base.planItems[0].note)
        XCTAssertEqual(merged.document.planItems[0].dailyOccurrence, base.planItems[0].dailyOccurrence)
        XCTAssertEqual(merged.document.planItems[0].title, "Edited by legacy document")
        XCTAssertEqual(merged.document.version, 5)
    }

    func testConcurrentRuleVersionsAreAtomicAndAllChoicesResolve() throws {
        let base = fixture()
        var local = base, remote = base
        local.recurringRules[0].versions.append(.init(id: "local-version", effectiveDay: "2026-11-06", title: "Local future"))
        remote.recurringRules[0].versions.append(.init(id: "remote-version", effectiveDay: "2026-11-06", title: "Remote future", isPaused: true))
        let merged = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.conflicts.count, 1)
        XCTAssertEqual(merged.conflicts.first?.objectType, .recurringRule)
        let conflict = V2ScheduleSyncConflict(base: base, local: local, remote: remote, remoteSHA: "preserved-sha", conflicts: merged.conflicts)
        for (choice, expected) in [(V2ScheduleConflictResolution.Choice.local, local), (.remote, remote), (.base, base)] {
            let resolved = try V2ScheduleConflictResolver.resolve(conflict,
                using: merged.conflicts.map { .init(id: $0.id, choice: choice) })
            XCTAssertEqual(resolved.recurringRules, expected.recurringRules)
            XCTAssertEqual(resolved.planItems, base.planItems)
        }
    }

    func testImportRestoreAndSyncAcceptCopyRulesAndKeepSHA() throws {
        let document = fixture()
        let empty = engine(document.emptyScheduleBaseline())
        _ = try empty.importScheduleDocument(document, expectedSnapshot: empty.snapshot, requestID: "import-daily")
        XCTAssertEqual(empty.snapshot.recurringRules, document.recurringRules)
        XCTAssertEqual(try empty.prepareScheduleDocument(timeZoneIdentifier: "UTC").recurringRules, document.recurringRules)
        _ = try empty.restoreScheduleDocumentVersion(id: "import-daily")
        XCTAssertTrue(empty.snapshot.recurringRules.isEmpty)
        XCTAssertTrue(empty.snapshot.planItems.isEmpty)
        let device = engine(document)
        try device.configureScheduleGitHub(location)
        let attempt = try device.beginScheduleSync()
        var remote = document
        remote.recurringRules[0].versions.append(.init(id: "future", effectiveDay: "2026-11-06", title: "Tomorrow"))
        try device.acceptScheduleSync(.synced(document: remote, sha: "exact-sha"), attempt: attempt)
        XCTAssertEqual(device.snapshot.recurringRules, remote.recurringRules)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.sha, "exact-sha")
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.requiresRetry, false)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.lastReport?.recurringRules?.added, 1)
    }

    func testInitialMergeBackupAndConfirmationPreserveRulesAndCompletion() throws {
        let local = fixture()
        var remote = local
        remote.id = "phone-document"
        remote.planItems[0].status = .completed
        let proposal = try V2ScheduleInitialMerge(local: local, remote: remote, sha: "phone-sha")
        XCTAssertEqual(proposal.conflict.conflicts, [])
        let device = engine(local)
        try device.configureScheduleGitHub(location)
        let attempt = try device.beginScheduleSync()
        try device.acceptScheduleSync(.initialMerge(proposal), attempt: attempt)
        let pending = try XCTUnwrap(device.snapshot.scheduleDocumentState?.github?.initialMerge)
        try device.confirmInitialScheduleMerge(id: pending.id, resolutions: [])
        XCTAssertEqual(device.snapshot.recurringRules, local.recurringRules)
        XCTAssertEqual(device.snapshot.planItems.first?.status, .completed)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.initialMergeBackup, local)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.sha, "phone-sha")
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.requiresRetry, true)
    }

    func testMigrationBacksUpExactLegacySnapshotAndRoundTripsRules() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("snapshot.json")
        var old = V2AppSnapshot.empty
        old.schemaVersion = 4
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var json = try JSONSerialization.jsonObject(with: encoder.encode(old)) as! [String: Any]
        json.removeValue(forKey: "recurringRules")
        let bytes = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        try bytes.write(to: url)
        let store = V2JSONSnapshotStore(fileURL: url)
        XCTAssertEqual(try store.load().schemaVersion, V2AppSnapshot.currentSchemaVersion)
        XCTAssertEqual(try Data(contentsOf: url.appendingPathExtension("schema-4.backup")), bytes)
        let snapshot = engine(fixture()).snapshot
        try store.save(snapshot)
        XCTAssertEqual(try store.load(), snapshot)
    }

    func testFirstDailySyncCanRestoreThenMergeAndSyncAgain() async throws {
        let shared = fixture()
        let remote = RecurringRuleTransport(shared)
        let device = engine(shared.emptyScheduleBaseline())
        try device.configureScheduleGitHub(location)
        let firstAttempt = try device.beginScheduleSync()
        let firstResult = try await V2ScheduleSynchronizer.synchronize(firstAttempt,
            using: V2GitHubScheduleClient(location: location, token: "synthetic", transport: remote))
        try device.acceptScheduleSync(firstResult, attempt: firstAttempt)
        XCTAssertEqual(device.snapshot.recurringRules, shared.recurringRules)
        XCTAssertEqual(device.snapshot.planItems, shared.planItems)
        let syncVersion = try XCTUnwrap(device.snapshot.scheduleDocumentState?.versions.first { $0.id == firstAttempt.id })
        XCTAssertEqual(syncVersion.source, .sync)
        let restored = try device.restoreScheduleDocumentVersion(id: syncVersion.id)
        XCTAssertTrue(restored.tasks.isEmpty)
        XCTAssertTrue(restored.planItems.isEmpty)
        XCTAssertTrue(restored.recurringRules.isEmpty)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.baseline, shared)
        let remerged = try V2ScheduleMerge.merge(base: shared, local: restored, remote: shared)
        XCTAssertEqual(remerged.conflicts, [])
        XCTAssertEqual(remerged.document.tasks, shared.tasks)
        XCTAssertEqual(remerged.document.planItems, shared.planItems)
        XCTAssertEqual(remerged.document.recurringRules, shared.recurringRules)
        let secondAttempt = try device.beginScheduleSync()
        let secondResult = try await V2ScheduleSynchronizer.synchronize(secondAttempt,
            using: V2GitHubScheduleClient(location: location, token: "synthetic", transport: remote))
        try device.acceptScheduleSync(secondResult, attempt: secondAttempt)
        XCTAssertEqual(device.snapshot.tasks, shared.tasks)
        XCTAssertEqual(device.snapshot.planItems, shared.planItems)
        XCTAssertEqual(device.snapshot.recurringRules, shared.recurringRules)
        XCTAssertNil(device.snapshot.scheduleDocumentState?.github?.conflict)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.requiresRetry, false)
        let remoteState = await remote.state()
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.sha, remoteState.3)
        XCTAssertTrue(remoteState.2.isEmpty, "Restoring local state must not delete a shared rule or force an upload")
    }

    func testMissingRuleRowsKeepBaseWhileExplicitEndedVersionPropagates() throws {
        let base = fixture()
        let empty = base.emptyScheduleBaseline()
        for (local, remote) in [(empty, base), (base, empty), (empty, empty)] {
            let result = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
            XCTAssertEqual(result.conflicts, [])
            XCTAssertEqual(result.document.tasks, base.tasks)
            XCTAssertEqual(result.document.planItems, base.planItems)
            XCTAssertEqual(result.document.recurringRules, base.recurringRules)
        }
        var ended = base
        var version = base.recurringRules[0].versions[0]
        version.id = "explicit-ended-version"
        version.effectiveDay = "2026-11-06"
        version.isEnded = true
        ended.recurringRules[0].versions.append(version)
        for (local, remote) in [(empty, ended), (ended, empty)] {
            let result = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
            XCTAssertEqual(result.conflicts, [])
            XCTAssertEqual(result.document.recurringRules, ended.recurringRules)
            XCTAssertEqual(result.document.recurringRules[0].version(on: "2026-11-06")?.isEnded, true)
            XCTAssertEqual(result.document.planItems, base.planItems)
        }
    }

    func testSynchronizerUploadsOfflineDailyCompletionWithReadSHAAndConverges() async throws {
        let planned = fixture()
        var completed = planned
        completed.planItems[0].status = .completed
        let remote = RecurringRuleTransport(planned)
        let device = engine(completed)
        try device.configureScheduleGitHub(location)
        let attempt = try device.beginScheduleSync()
        let result = try await V2ScheduleSynchronizer.synchronize(attempt,
            using: V2GitHubScheduleClient(location: location, token: "synthetic", transport: remote))
        try device.acceptScheduleSync(result, attempt: attempt)
        let firstState = await remote.state()
        XCTAssertEqual(firstState.0.planItems[0].status, .completed)
        XCTAssertEqual(firstState.2, [String(format: "%040x", 1)])
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.sha, firstState.3)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.requiresRetry, false)
        let other = engine(planned)
        try other.configureScheduleGitHub(location)
        let otherAttempt = try other.beginScheduleSync()
        let otherResult = try await V2ScheduleSynchronizer.synchronize(otherAttempt,
            using: V2GitHubScheduleClient(location: location, token: "synthetic", transport: remote))
        try other.acceptScheduleSync(otherResult, attempt: otherAttempt)
        XCTAssertEqual(other.snapshot.planItems, device.snapshot.planItems)
        let finalState = await remote.state()
        XCTAssertEqual(finalState.2.count, 1, "Reading the same occurrence must not reset it or create a second upload")
    }

    func testSynchronizerReReadsAfter409AndPreservesConflictingDailyOutcomes() async throws {
        let planned = fixture()
        var completed = planned, skipped = planned
        completed.planItems[0].status = .completed
        skipped.planItems[0].status = .notCompleted
        let remote = RecurringRuleTransport(planned, onFirstWrite: skipped)
        let device = engine(completed)
        try device.configureScheduleGitHub(location)
        let attempt = try device.beginScheduleSync()
        let result = try await V2ScheduleSynchronizer.synchronize(attempt,
            using: V2GitHubScheduleClient(location: location, token: "synthetic", transport: remote))
        guard case let .conflict(conflict) = result else { return XCTFail("Two actual outcome edits require a choice") }
        let remoteState = await remote.state()
        XCTAssertEqual(remoteState.1, 2)
        XCTAssertEqual(remoteState.2, [String(format: "%040x", 1)])
        XCTAssertEqual(remoteState.0.planItems[0].status, .notCompleted)
        XCTAssertEqual(conflict.remoteSHA, remoteState.3)
        try device.acceptScheduleSync(result, attempt: attempt)
        XCTAssertEqual(device.snapshot.planItems[0].status, .completed)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.conflict?.remoteSHA, remoteState.3)
        XCTAssertEqual(device.snapshot.scheduleDocumentState?.github?.requiresRetry, true)
    }

    func testRuleConflictKeepsReferencedHistoryWithoutChangingChosenFuture() throws {
        var base = fixture()
        base.planItems = []
        var local = base, remote = base
        let localVersion = V2RecurringRuleVersion(id: "local-future", effectiveDay: "2026-11-06", title: "Local future")
        let remoteVersion = V2RecurringRuleVersion(id: "remote-generation", effectiveDay: "2026-11-07", title: "Remote generated", note: "Frozen origin")
        local.recurringRules[0].versions.append(localVersion)
        remote.recurringRules[0].versions.append(remoteVersion)
        let origin = V2DailyOccurrence(ruleID: "rule-1", localDay: "2026-11-07", templateVersionID: remoteVersion.id,
            timeZoneIdentifier: "Asia/Hong_Kong", originalTitle: remoteVersion.title, originalNote: remoteVersion.note)
        remote.planItems = [.init(id: origin.planID, date: day("2026-11-07"), taskID: remote.tasks[0].id,
            title: "Manual edit stays", status: .completed, note: "Manual body", dailyOccurrence: origin)]
        let merge = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merge.conflicts.count, 1)
        XCTAssertEqual(merge.conflicts[0].objectType, .recurringRule)
        XCTAssertEqual(merge.document.recurringRules[0].versions, local.recurringRules[0].versions)
        XCTAssertEqual(merge.document.recurringRules[0].historicalVersions, [remoteVersion])
        let conflict = V2ScheduleSyncConflict(base: base, local: local, remote: remote, remoteSHA: "exact-history-sha", conflicts: merge.conflicts)
        for (choice, expected) in [(V2ScheduleConflictResolution.Choice.local, local), (.remote, remote), (.base, base)] {
            let resolved = try V2ScheduleConflictResolver.resolve(conflict,
                using: merge.conflicts.map { .init(id: $0.id, choice: choice) })
            XCTAssertEqual(resolved.planItems, remote.planItems)
            XCTAssertEqual(resolved.recurringRules[0].versions, expected.recurringRules[0].versions)
            XCTAssertEqual(resolved.recurringRules[0].version(on: "2026-12-01"), expected.recurringRules[0].version(on: "2026-12-01"))
            if choice == .remote { XCTAssertNil(resolved.recurringRules[0].historicalVersions) }
            else { XCTAssertEqual(resolved.recurringRules[0].historicalVersions, [remoteVersion]) }
            XCTAssertEqual(try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(resolved)), resolved)
        }
    }

    func testRemoteDailyCompletionReturnsStoppedRunningExecution() async throws {
        let template = fixture()
        let device = engine(template)
        let startedAt = day().addingTimeInterval(10)
        let completedAt = startedAt.addingTimeInterval(40)
        let segment = try device.startExecution(taskID: template.tasks[0].id, title: "", source: .zen, at: startedAt)
        var document = device.snapshot.scheduleDocument(using: template)
        document.remoteRequests = [.init(id: "remote-running-complete", prompt: "完成今天的读书", createdAt: startedAt)]
        let result = try await V2ScheduleRemoteProcessor.processNext(in: document,
            using: RecurringRuleProbeClient(expectedRules: document.recurringRules, taskID: template.tasks[0].id), at: completedAt)
        let updated = try XCTUnwrap(result)
        let stopped = try XCTUnwrap(updated.executionSegments.first { $0.id == segment.id })
        XCTAssertEqual(stopped.endAt, completedAt)
        XCTAssertEqual(stopped.endReason, .stopped)
        XCTAssertEqual(stopped.startAt, segment.startAt)
        XCTAssertEqual(stopped.logicalSessionID, segment.logicalSessionID)
        XCTAssertEqual(stopped.createdFromPlanItemID, template.planItems[0].id)
        XCTAssertEqual(stopped.source, .zen)
        XCTAssertEqual(updated.executionSegments.count, 1)
        XCTAssertEqual(updated.planItems[0].status, .completed)
        XCTAssertNotEqual(updated.tasks[0].status, .done)
        XCTAssertEqual(updated.remoteRequests[0].status, .processed)
        let restarted = engine(try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(updated)))
        XCTAssertTrue(restarted.openExecutionSegments().isEmpty)
    }

    func testRemoteDailyCompletionPreservesPauseAndReturnsStoppedTerminal() async throws {
        let template = fixture()
        let device = engine(template)
        let startedAt = day().addingTimeInterval(10)
        let completedAt = startedAt.addingTimeInterval(40)
        let segment = try device.startExecution(taskID: template.tasks[0].id, title: "", source: .normal, at: startedAt)
        let paused = try device.pauseExecution(segmentID: segment.id, at: startedAt.addingTimeInterval(15))
        var document = device.snapshot.scheduleDocument(using: template)
        document.remoteRequests = [.init(id: "remote-paused-complete", prompt: "完成今天的读书", createdAt: startedAt)]
        let result = try await V2ScheduleRemoteProcessor.processNext(in: document,
            using: RecurringRuleProbeClient(expectedRules: document.recurringRules, taskID: template.tasks[0].id), at: completedAt)
        let updated = try XCTUnwrap(result)
        XCTAssertEqual(updated.executionSegments.first { $0.id == segment.id }, paused)
        XCTAssertEqual(updated.executionSegments.count, 2)
        let terminal = try XCTUnwrap(updated.executionSegments.last)
        XCTAssertNotEqual(terminal.id, paused.id)
        XCTAssertEqual(terminal.logicalSessionID, segment.logicalSessionID)
        XCTAssertEqual(terminal.startAt, completedAt)
        XCTAssertEqual(terminal.endAt, completedAt)
        XCTAssertEqual(terminal.endReason, .stopped)
        XCTAssertEqual(terminal.createdFromPlanItemID, template.planItems[0].id)
        XCTAssertEqual(updated.planItems[0].status, .completed)
        XCTAssertNotEqual(updated.tasks[0].status, .done)
        let restarted = engine(try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(updated)))
        XCTAssertTrue(restarted.openExecutionSegments().isEmpty)
        XCTAssertThrowsError(try restarted.resumeExecution(after: paused.id, at: completedAt.addingTimeInterval(5)))
        let processedAgain = try await V2ScheduleRemoteProcessor.processNext(in: updated,
            using: RecurringRuleProbeClient(expectedRules: document.recurringRules, taskID: template.tasks[0].id), at: completedAt.addingTimeInterval(10))
        XCTAssertNil(processedAgain, "A processed remote request must not append another terminal marker")
    }

    func testRemoteProcessorPreservesRulesAndDailyOccurrence() async throws {
        var document = fixture()
        document.remoteRequests = [.init(id: "remote-request", prompt: "更新任务正文", createdAt: day())]
        let result = try await V2ScheduleRemoteProcessor.processNext(in: document,
            using: RecurringRuleProbeClient(expectedRules: document.recurringRules, taskID: document.tasks[0].id), at: day().addingTimeInterval(10))
        let updated = try XCTUnwrap(result)
        XCTAssertEqual(updated.recurringRules, document.recurringRules)
        XCTAssertEqual(updated.planItems[0].dailyOccurrence, document.planItems[0].dailyOccurrence)
        XCTAssertEqual(updated.planItems[0].status, .completed)
        XCTAssertEqual(updated.remoteRequests[0].status, .processed)
        XCTAssertEqual(updated.tasks[0].status, .notStarted)
        XCTAssertNil(updated.tasks[0].completedAt)
    }
}
