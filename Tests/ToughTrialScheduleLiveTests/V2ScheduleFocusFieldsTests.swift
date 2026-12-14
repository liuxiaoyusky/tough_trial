import XCTest
@testable import ToughTrialV2Core

final class V2ScheduleFocusFieldsTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    private func document(_ version: Int, energy: V2TaskEnergyLevel? = nil, step: String? = nil) -> V2ScheduleDocument {
        .init(version: version, id: "focus", timeZoneIdentifier: "UTC", taskContexts: [],
              tasks: [.init(id: "task", title: "任务", createdAt: date, updatedAt: date, energyLevel: energy, firstStep: step)],
              planItems: [], executionSegments: [])
    }

    func testEachLegacyVersionKeepsItsWireFormatAndMissingJSONKeys() throws {
        for version in 1...6 {
            let legacy = document(version)
            let wire = try V2ScheduleMarkdown.encode(legacy)
            XCTAssertEqual(try V2ScheduleMarkdown.decode(wire), legacy)
            XCTAssertFalse(wire.contains("energyLevel"))
            XCTAssertFalse(wire.contains("firstStep"))
            XCTAssertEqual(try V2ScheduleMerge.merge(base: legacy, local: legacy, remote: legacy).document.version, version)
            let engine = V2Engine(snapshot: .init(tasks: legacy.tasks, scheduleDocumentState: .init(document: legacy), activityTags: []))
            XCTAssertEqual(try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, version)
            let task = try JSONDecoder().decode(V2Task.self, from: JSONEncoder().encode(legacy.tasks[0]))
            XCTAssertNil(task.energyLevel)
            XCTAssertNil(task.firstStep)
        }
    }

    func testExplicitWritePromotesAndUndoClearNeverDowngrades() throws {
        let legacy = document(6)
        let engine = V2Engine(snapshot: .init(tasks: legacy.tasks, scheduleDocumentState: .init(document: legacy), activityTags: []))
        let noChange = try engine.updateTaskFocus(id: "task", energyLevel: nil, firstStep: " \n ", at: date + 1)
        XCTAssertTrue(noChange.changes.isEmpty)
        XCTAssertEqual(engine.task(id: "task")?.updatedAt, date)
        XCTAssertEqual(try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, 6)
        let first = try engine.updateTaskFocus(id: "task", energyLevel: .deep, firstStep: "  试一遍  ", at: date + 2)
        XCTAssertEqual(first.changes.first?.afterTask?.firstStep, "试一遍")
        XCTAssertEqual(try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, 7)
        XCTAssertEqual(document(1, step: "仅第一步").version, 7)
        let clear = try engine.updateTaskFocus(id: "task", energyLevel: nil, firstStep: nil, at: date + 3)
        let current = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        XCTAssertEqual(current.version, 7)
        let wire = try V2ScheduleMarkdown.encode(current)
        XCTAssertTrue(wire.contains("energyLevel=null"))
        XCTAssertTrue(wire.contains("firstStep=null"))
        XCTAssertEqual(try V2ScheduleMarkdown.decode(wire), current)
        try engine.undoScheduleReceipt(id: clear.id)
        XCTAssertEqual(engine.task(id: "task")?.energyLevel, .deep)
        try engine.undoScheduleReceipt(id: first.id)
        XCTAssertEqual(engine.task(id: "task"), legacy.tasks[0])
        XCTAssertEqual(try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, 7)
    }

    func testV7TailAuthorityEscapingAndMalformedInput() throws {
        let original = document(7, energy: .deep, step: "写 \"A\" --> &amp; \\\n第二行")
        let wire = try V2ScheduleMarkdown.encode(original)
        XCTAssertEqual(try V2ScheduleMarkdown.decode(wire), original)
        var lines = wire.components(separatedBy: "\n")
        let inline = try XCTUnwrap(lines.firstIndex(where: { $0.contains("tough-trial:task ") }))
        let tail = try XCTUnwrap(lines.firstIndex(where: { $0.contains("tough-trial:task-meta ") }))
        lines[inline] = lines[inline].replacingOccurrences(of: "energyLevel=\"deep\"", with: "energyLevel=null")
        XCTAssertEqual(try V2ScheduleMarkdown.decode(lines.joined(separator: "\n")), original)
        let valid = lines[tail]
        for replacement in ["", " energyLevel=\"heavy\"", " energyLevel=\"\""] {
            lines[tail] = valid.replacingOccurrences(of: " energyLevel=\"deep\"", with: replacement)
            XCTAssertThrowsError(try V2ScheduleMarkdown.decode(lines.joined(separator: "\n")))
        }
        lines[tail] = valid.replacingOccurrences(of: "id=\"task\"", with: "id=\"different\"")
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(lines.joined(separator: "\n")))
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(wire.replacingOccurrences(of: "version=\"7\"", with: "version=\"6\"")))
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(wire.replacingOccurrences(of: "version=\"7\"", with: "version=\"8\""))) {
            XCTAssertEqual($0 as? V2ScheduleMarkdownError, .unsupportedVersion(8))
        }
    }

    func testOlderPeerRetainsBaselineAndV7CanClearFields() throws {
        let base = document(7, energy: .deep, step: "第一步")
        var oldClient = document(6)
        oldClient.tasks[0].title = "旧端编辑"
        var current = base
        current.tasks[0].firstStep = nil
        let result = try V2ScheduleMerge.merge(base: base, local: current, remote: oldClient)
        XCTAssertTrue(result.conflicts.isEmpty)
        XCTAssertEqual(result.document.tasks[0].title, "旧端编辑")
        XCTAssertEqual(result.document.tasks[0].energyLevel, .deep)
        XCTAssertNil(result.document.tasks[0].firstStep)
        let opposite = try V2ScheduleMerge.merge(base: base, local: oldClient, remote: current)
        XCTAssertEqual(opposite.document, result.document)
    }

    func testDisjointSameAndConflictingFieldEditsAndResolution() throws {
        let base = document(6)
        let local = document(7, energy: .deep)
        let remote = document(7, step: "另一步")
        let combined = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertTrue(combined.conflicts.isEmpty)
        XCTAssertEqual(combined.document.tasks[0].energyLevel, .deep)
        XCTAssertEqual(combined.document.tasks[0].firstStep, "另一步")
        XCTAssertTrue(try V2ScheduleMerge.merge(base: base, local: local, remote: local).conflicts.isEmpty)

        let changedBase = document(7, energy: .light, step: "原步骤")
        let conflictingLocal = document(7, energy: .deep, step: "本机")
        let conflictingRemote = document(7, step: "对端")
        let result = try V2ScheduleMerge.merge(base: changedBase, local: conflictingLocal, remote: conflictingRemote)
        XCTAssertEqual(Set(result.conflicts.map(\.field)), ["energyLevel", "firstStep"])
        let energy = try XCTUnwrap(result.conflicts.first { $0.field == "energyLevel" })
        XCTAssertEqual(energy.focusFieldDisplayName, "精力档")
        XCTAssertEqual(energy.focusFieldDisplayValue(energy.local), "攻克难关")
        XCTAssertEqual(energy.focusFieldDisplayValue(energy.remote), "未指定")

        let conflict = V2ScheduleSyncConflict(base: changedBase, local: conflictingLocal, remote: conflictingRemote,
                                              remoteSHA: "sha", conflicts: result.conflicts)
        let resolved = try V2ScheduleConflictResolver.resolve(conflict, using: result.conflicts.map {
            .init(id: $0.id, choice: $0.field == "energyLevel" ? .remote : .base)
        })
        XCTAssertEqual(resolved.version, 7)
        XCTAssertNil(resolved.tasks[0].energyLevel)
        XCTAssertEqual(resolved.tasks[0].firstStep, "原步骤")
    }

    func testDeletionAgainstEditRequiresChoiceAndArchivesExplicitRemoval() throws {
        let base = document(7, energy: .deep)
        var deleted = base
        deleted.tasks = []
        let edited = document(7, energy: .light, step: "保留")
        let result = try V2ScheduleMerge.merge(base: base, local: deleted, remote: edited)
        let item = try XCTUnwrap(result.conflicts.first)
        XCTAssertEqual(result.conflicts.count, 1)
        XCTAssertEqual(item.field, "presence")
        let conflict = V2ScheduleSyncConflict(base: base, local: deleted, remote: edited, remoteSHA: "sha", conflicts: result.conflicts)
        let keep = try V2ScheduleConflictResolver.resolve(conflict, using: [.init(id: item.id, choice: .remote)])
        XCTAssertEqual(keep.tasks[0].firstStep, "保留")
        let remove = try V2ScheduleConflictResolver.resolve(conflict, using: [.init(id: item.id, choice: .local)])
        XCTAssertEqual(remove.tasks[0].status, .archived)
        let nextSync = try V2ScheduleMerge.merge(base: edited, local: remove, remote: edited)
        XCTAssertTrue(nextSync.conflicts.isEmpty)
        XCTAssertEqual(nextSync.document.tasks[0].status, .archived)
        XCTAssertEqual(try V2ScheduleMerge.merge(base: base, local: deleted, remote: base).document.tasks, base.tasks)
    }

    func testFutureDocumentCannotOverwriteStateOrBeMergedOrWritten() throws {
        let local = document(6)
        let future = document(8)
        let engine = V2Engine(snapshot: .init(tasks: local.tasks, scheduleDocumentState: .init(document: local), activityTags: []))
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.importScheduleDocument(future, expectedSnapshot: before, requestID: "future"))
        XCTAssertThrowsError(try V2ScheduleMerge.merge(base: local, local: local, remote: future))
        XCTAssertThrowsError(try V2ScheduleMarkdown.encode(future))
        XCTAssertThrowsError(try engine.recordScheduleFileWrite(future))
        XCTAssertEqual(engine.snapshot, before)
    }
}

extension V2ScheduleFocusFieldsTests {
    func testFileImportAndRestoreRespectV7AndCheckLaterEdits() throws {
        let legacy = document(6)
        var state = V2ScheduleDocumentState(document: legacy)
        state.fileBaseline = legacy
        let engine = V2Engine(snapshot: .init(tasks: legacy.tasks, scheduleDocumentState: state, activityTags: []))
        let incoming = document(7, energy: .deep, step: "导入")
        let applied = try engine.importScheduleDocument(incoming, expectedSnapshot: engine.snapshot, requestID: "first")
        XCTAssertEqual(applied, incoming)
        XCTAssertEqual(engine.task(id: "task")?.firstStep, "导入")
        let restored = try engine.restoreScheduleDocumentVersion(id: "first")
        XCTAssertEqual(restored.version, 7)
        XCTAssertEqual(restored.tasks, legacy.tasks)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.fileBaseline, incoming)

        let stale = V2Engine(snapshot: .init(tasks: legacy.tasks, scheduleDocumentState: state, activityTags: []))
        _ = try stale.importScheduleDocument(incoming, expectedSnapshot: stale.snapshot, requestID: "first")
        _ = try stale.updateTaskFocus(id: "task", energyLevel: .light, firstStep: "后续改动")
        XCTAssertThrowsError(try stale.restoreScheduleDocumentVersion(id: "first")) {
            XCTAssertEqual($0 as? V2ScheduleDocumentError, .laterChanges)
        }
        XCTAssertEqual(stale.task(id: "task")?.firstStep, "后续改动")
    }
}
