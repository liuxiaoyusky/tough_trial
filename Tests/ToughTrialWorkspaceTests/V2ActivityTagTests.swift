import XCTest
import ToughTrialV2Core

final class V2ActivityTagTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_460_000)

    private func task(_ engine: V2Engine, _ id: String) throws -> V2Task {
        try XCTUnwrap(engine.snapshot.tasks.first { $0.id == id })
    }

    private func document(tags: [V2ActivityTag], tasks: [V2Task]) -> V2ScheduleDocument {
        V2ScheduleDocument(
            version: 3,
            id: "activity-tag-test",
            timeZoneIdentifier: "Asia/Hong_Kong",
            taskContexts: [],
            tasks: tasks,
            planItems: [],
            executionSegments: [],
            activityTags: tags
        )
    }

    func testInitialCatalogHasStableIdentityAndHealth() {
        XCTAssertEqual(V2ActivityTag.initial.count, 15)
        XCTAssertEqual(V2ActivityTag.stableID(for: " Food "), V2ActivityTag.stableID(for: "food"))
    }

    func testManualAssignmentBlocksOlderAIResultAndIgnoredSuggestionStaysLocal() throws {
        let engine = V2Engine(snapshot: .empty)
        let task = try engine.createTask(title: "完成研究", at: now)
        let inputRevision = try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: task.id, in: engine.snapshot))
        let catalogRevision = engine.snapshot.activityTagCatalogRevision
        let suggestion = try engine.recordActivityTagSuggestion(
            taskID: task.id,
            name: "研究整理",
            group: "个人",
            reason: "任务内容主要是整理研究材料。",
            expectedInputFingerprint: inputRevision,
            expectedCatalogRevision: catalogRevision
        )
        let pending = try XCTUnwrap(suggestion.activityTagSuggestion)
        _ = try engine.ignoreActivityTagSuggestion(
            taskID: task.id,
            expectedInputFingerprint: inputRevision,
            expectedSuggestion: pending
        )
        XCTAssertEqual(try self.task(engine, task.id).activityTagSuggestion?.status, .ignored)

        let tag = try XCTUnwrap(engine.snapshot.activityTags.first)
        let assigned = try engine.setTaskActivityTag(taskID: task.id, tagID: tag.id, at: now)
        XCTAssertEqual(assigned.activityTag, .init(tagID: tag.id, source: .manual))
        XCTAssertNil(assigned.activityTagSuggestion)
        XCTAssertThrowsError(try engine.applyAIActivityTag(
            taskID: task.id,
            tagID: tag.id,
            expectedInputFingerprint: inputRevision,
            expectedCatalogRevision: catalogRevision,
            at: now
        ))
        XCTAssertEqual(try self.task(engine, task.id).activityTag?.source, .manual)
    }

    func testBatchFingerprintProtectsManualEditDuringAuthorizedOverrideAndKeepsOneReceipt() throws {
        let engine = V2Engine(snapshot: .empty)
        let first = try engine.createTask(title: "第一项", at: now)
        let second = try engine.createTask(title: "第二项", at: now)
        let firstTag = try XCTUnwrap(engine.snapshot.activityTags[0])
        let secondTag = try XCTUnwrap(engine.snapshot.activityTags[1])
        _ = try engine.setTaskActivityTag(taskID: first.id, tagID: firstTag.id, at: now)
        let staleFingerprint = try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: first.id, in: engine.snapshot))
        _ = try engine.setTaskActivityTag(taskID: first.id, tagID: secondTag.id, at: now.addingTimeInterval(1))

        XCTAssertThrowsError(try engine.applyActivityTagBatch([
            .init(taskID: first.id, tagID: firstTag.id, expectedInputFingerprint: staleFingerprint)
        ], expectedCatalogRevision: engine.snapshot.activityTagCatalogRevision,
           allowReplacingManual: true, at: now.addingTimeInterval(2)))
        XCTAssertEqual(try self.task(engine, first.id).activityTag, .init(tagID: secondTag.id, source: .manual))

        let batchID = "large-batch"
        let firstReceipt = try engine.applyActivityTagBatch([
            .init(taskID: first.id, tagID: firstTag.id,
                  expectedInputFingerprint: try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: first.id, in: engine.snapshot)))
        ], expectedCatalogRevision: engine.snapshot.activityTagCatalogRevision,
           allowReplacingManual: true, batchID: batchID, at: now.addingTimeInterval(3))
        let appendedReceipt = try engine.applyActivityTagBatch([
            .init(taskID: second.id, tagID: firstTag.id,
                  expectedInputFingerprint: try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: second.id, in: engine.snapshot)))
        ], expectedCatalogRevision: engine.snapshot.activityTagCatalogRevision,
           batchID: batchID, at: now.addingTimeInterval(4))
        XCTAssertEqual(firstReceipt.id, batchID)
        XCTAssertEqual(appendedReceipt.changes.map(\.taskID), [first.id, second.id])
        XCTAssertEqual(engine.snapshot.activityTagBatchReceipts.count, 1)
    }

    func testOlderSuggestionCanBeAcceptedAfterAnotherCatalogAddition() throws {
        let engine = V2Engine(snapshot: .empty)
        let first = try engine.createTask(title: "跑步", at: now)
        let second = try engine.createTask(title: "力量训练", at: now)
        let originalRevision = engine.snapshot.activityTagCatalogRevision
        let firstFingerprint = try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: first.id, in: engine.snapshot))
        let secondFingerprint = try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: second.id, in: engine.snapshot))
        try engine.recordActivityTagSuggestion(taskID: first.id, name: "跑步", group: "个人",
            reason: "跑步活动", expectedInputFingerprint: firstFingerprint, expectedCatalogRevision: originalRevision)
        try engine.recordActivityTagSuggestion(taskID: second.id, name: "健身", group: "个人",
            reason: "力量训练", expectedInputFingerprint: secondFingerprint, expectedCatalogRevision: originalRevision)

        _ = try engine.acceptActivityTagSuggestion(taskID: first.id, expectedInputFingerprint: firstFingerprint,
            expectedCatalogRevision: originalRevision)
        let currentRevision = engine.snapshot.activityTagCatalogRevision
        let accepted = try engine.acceptActivityTagSuggestion(taskID: second.id,
            expectedInputFingerprint: secondFingerprint, expectedCatalogRevision: currentRevision)
        XCTAssertEqual(accepted.tag.name, "健身")
        XCTAssertEqual(accepted.task.activityTag?.tagID, accepted.tag.id)
    }

    func testDoneAndArchivedTasksCanReceiveManualTags() throws {
        let tag = try XCTUnwrap(V2ActivityTag.initial.first)
        let tasks = [
            V2Task(id: "done", title: "已完成任务", status: .done, createdAt: now, updatedAt: now, completedAt: now),
            V2Task(id: "archived", title: "归档任务", status: .archived, createdAt: now, updatedAt: now)
        ]
        let engine = V2Engine(snapshot: V2AppSnapshot(tasks: tasks))
        try engine.setTaskActivityTag(taskID: "done", tagID: tag.id, at: now)
        try engine.setTaskActivityTag(taskID: "archived", tagID: tag.id, at: now)
        XCTAssertEqual(try self.task(engine, "done").activityTag?.tagID, tag.id)
        XCTAssertEqual(try self.task(engine, "archived").activityTag?.tagID, tag.id)
    }

    func testBatchUndoRestoresOnlyAssignmentsThatStillMatchReceipt() throws {
        let engine = V2Engine(snapshot: .empty)
        let first = try engine.createTask(title: "第一项", at: now)
        let second = try engine.createTask(title: "第二项", at: now)
        let firstTag = try XCTUnwrap(engine.snapshot.activityTags[0])
        let secondTag = try XCTUnwrap(engine.snapshot.activityTags[1])
        let revision = engine.snapshot.activityTagCatalogRevision
        let batch = try engine.applyActivityTagBatch([
            .init(taskID: first.id, tagID: firstTag.id,
                  expectedInputFingerprint: try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: first.id, in: engine.snapshot))),
            .init(taskID: second.id, tagID: firstTag.id,
                  expectedInputFingerprint: try XCTUnwrap(V2ActivityTag.inputFingerprint(taskID: second.id, in: engine.snapshot)))
        ], expectedCatalogRevision: revision, at: now)

        _ = try engine.setTaskActivityTag(taskID: second.id, tagID: secondTag.id, at: now.addingTimeInterval(1))
        let undo = try engine.undoActivityTagBatch(id: batch.id, at: now.addingTimeInterval(2))
        XCTAssertEqual(undo.restoredTaskIDs, [first.id])
        XCTAssertEqual(undo.skippedTaskIDs, [second.id])
        XCTAssertNil(try self.task(engine, first.id).activityTag)
        XCTAssertEqual(try self.task(engine, second.id).activityTag, .init(tagID: secondTag.id, source: .manual))

        let repeatedUndo = try engine.undoActivityTagBatch(id: batch.id, at: now.addingTimeInterval(3))
        XCTAssertTrue(repeatedUndo.restoredTaskIDs.isEmpty)
        XCTAssertEqual(repeatedUndo.skippedTaskIDs, [first.id, second.id])
    }

    func testMarkdownRoundTripCarriesCatalogAndAssignmentButNotSuggestion() throws {
        let tag = try XCTUnwrap(V2ActivityTag.initial.first)
        let suggestion = V2ActivityTagSuggestion(
            name: "新候选",
            group: "个人",
            reason: "本地候选",
            taskFingerprint: "input",
            catalogRevision: "catalog"
        )
        let task = V2Task(
            id: "task-1",
            title: "研究活动标签",
            createdAt: now,
            updatedAt: now,
            activityTag: .init(tagID: tag.id, source: .ai),
            activityTagRevision: "revision-1",
            activityTagSuggestion: suggestion
        )
        let source = document(tags: V2ActivityTag.initial, tasks: [task])
        let markdown = try V2ScheduleMarkdown.encode(source)
        let decoded = try V2ScheduleMarkdown.decode(markdown)
        XCTAssertEqual(decoded.version, 3)
        XCTAssertEqual(decoded.activityTags, source.activityTags)
        XCTAssertEqual(decoded.tasks.first?.activityTag, task.activityTag)
        XCTAssertEqual(decoded.tasks.first?.activityTagRevision, "revision-1")
        XCTAssertNil(decoded.tasks.first?.activityTagSuggestion)
        XCTAssertTrue(markdown.contains("## 活动标签"))
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(
            markdown.replacingOccurrences(of: "version=\"3\"", with: "version=\"5\"")
        ))
    }

    func testMergeTracksCatalogFieldsAndTreatsTaskAssignmentAsOneConflict() throws {
        let tags = Array(V2ActivityTag.initial.prefix(2))
        let task = V2Task(id: "task-1", title: "任务", createdAt: now, updatedAt: now)
        let base = document(tags: tags, tasks: [task])
        var local = base
        var remote = base
        local.activityTags[0].description = "本机说明"
        remote.activityTags[1].description = "远端说明"
        local.tasks[0].activityTag = .init(tagID: tags[0].id, source: .manual)
        remote.tasks[0].activityTag = .init(tagID: tags[1].id, source: .ai)

        let merged = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.document.activityTags[0].description, "本机说明")
        XCTAssertEqual(merged.document.activityTags[1].description, "远端说明")
        XCTAssertEqual(merged.conflicts.filter { $0.objectType == .task && $0.field == "activityTag" }.count, 1)
        let conflict = V2ScheduleSyncConflict(
            base: base,
            local: local,
            remote: remote,
            remoteSHA: "sha",
            conflicts: merged.conflicts
        )
        let resolved = try V2ScheduleConflictResolver.resolve(
            conflict,
            using: merged.conflicts.map { .init(id: $0.id, choice: .remote) }
        )
        XCTAssertEqual(resolved.tasks[0].activityTag, remote.tasks[0].activityTag)
        XCTAssertEqual(resolved.activityTags[0].description, "本机说明")
        XCTAssertEqual(resolved.activityTags[1].description, "远端说明")
    }

    func testConflictingCatalogFieldCanBeResolvedByID() throws {
        let tag = try XCTUnwrap(V2ActivityTag.initial.first)
        let base = document(tags: [tag], tasks: [])
        var local = base
        var remote = base
        local.activityTags[0].description = "本机修改"
        remote.activityTags[0].description = "远端修改"
        let merge = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        let conflict = try XCTUnwrap(merge.conflicts.first { $0.objectType == .activityTag })
        XCTAssertEqual(conflict.field, "description")
        let syncConflict = V2ScheduleSyncConflict(
            base: base,
            local: local,
            remote: remote,
            remoteSHA: "sha",
            conflicts: merge.conflicts
        )
        let resolved = try V2ScheduleConflictResolver.resolve(
            syncConflict,
            using: merge.conflicts.map { .init(id: $0.id, choice: .remote) }
        )
        XCTAssertEqual(resolved.activityTags.first?.description, "远端修改")
    }

    func testSchemaThreeSnapshotGetsCatalogOnVersionedMigration() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("snapshot.json")
        var old = V2AppSnapshot.empty
        old.schemaVersion = 3
        let encoded = try JSONEncoder().encode(old)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "activityTags")
        object.removeValue(forKey: "activityTagBatchReceipts")
        let bytes = try JSONSerialization.data(withJSONObject: object)
        try bytes.write(to: url)

        let migrated = try V2JSONSnapshotStore(fileURL: url).load()
        XCTAssertEqual(migrated.schemaVersion, V2AppSnapshot.currentSchemaVersion)
        XCTAssertEqual(migrated.activityTags, V2ActivityTag.initial)
        XCTAssertEqual(try Data(contentsOf: url.appendingPathExtension("schema-3.backup")), bytes)
    }
}
