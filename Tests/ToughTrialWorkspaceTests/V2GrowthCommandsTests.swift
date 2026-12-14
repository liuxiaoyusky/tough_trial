import XCTest
import ToughTrialV2Core

final class V2GrowthCommandsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_792_460_000)
    func planted() throws -> V2Engine {
        let engine = V2Engine(snapshot: .empty)
        try engine.createGrowthTree(goal: .init(title: "弹会一首歌"), seeds: (1...6).map { .init(title: "第\($0)步", note: "成功标准\($0)") }, at: now)
        return engine
    }
    func task(_ engine: V2Engine, _ id: String) throws -> V2Task { try XCTUnwrap(engine.snapshot.tasks.first { $0.id == id }) }

    func testRenamingAGrowthTaskKeepsItsFormattedBodyAndUndo() throws {
        let engine = try planted()
        let original = engine.snapshot.tasks[1]
        let note = "\n    保持手腕放松\r\n\r\n第二段  \n"
        let formatted = V2GrowthTaskDraft(document: "  慢速练习  \r\n" + note)
        let receipt = try engine.editGrowthTask(original, draft: formatted, at: now.addingTimeInterval(1))
        let saved = try task(engine, original.id)
        XCTAssertEqual(saved.title, "慢速练习")
        XCTAssertEqual(saved.note, note)
        let renamed = V2GrowthTaskDraft(document: "放慢节拍\n" + saved.note)
        let renameReceipt = try engine.editGrowthTask(saved, draft: renamed, at: now.addingTimeInterval(2))
        XCTAssertEqual(try task(engine, original.id).note, note)
        try engine.undoScheduleReceipt(id: renameReceipt.id)
        XCTAssertEqual(try task(engine, original.id), saved)
        XCTAssertFalse(receipt.changes.isEmpty)
    }

    func testReorderingSeedsKeepsTheirOriginalUpdateDates() throws {
        let engine = try planted()
        let root = engine.snapshot.tasks[0]
        let ids = try XCTUnwrap(root.growth?.initialTaskIDs)
        let seeds = try ids.map { try task(engine, $0) }
        let drafts = seeds.reversed().map { (id: $0.id, draft: V2GrowthTaskDraft(title: $0.title, note: $0.note)) }
        let receipt = try engine.saveGrowthSeeds(root: root, originals: seeds, orderedDrafts: drafts, at: now.addingTimeInterval(1))
        XCTAssertEqual(try ids.map { try task(engine, $0) }, seeds)
        XCTAssertEqual(receipt.changes.map(\.entityID), [root.id])
        let reordered = try task(engine, root.id)
        XCTAssertEqual(reordered.growth?.initialTaskIDs, Array(ids.reversed()))
        let unchanged = try engine.saveGrowthSeeds(root: reordered, originals: seeds, orderedDrafts: drafts, at: now.addingTimeInterval(2))
        XCTAssertTrue(unchanged.changes.isEmpty)
    }

    func testOpeningALegacyMultilineTitleAndSavingKeepsTheOriginalFields() throws {
        var snapshot = try planted().snapshot
        snapshot.tasks[1].title = "旧标题\n副标题"
        snapshot.tasks[1].note = "\n    练习四小节\n"
        let engine = V2Engine(snapshot: snapshot)
        let original = snapshot.tasks[1]
        let document = V2TaskDocumentContent.join(title: original.title, note: original.note)
        let draft = V2GrowthTaskDraft(document: document, original: original)
        let receipt = try engine.editGrowthTask(original, draft: draft, at: now.addingTimeInterval(60))
        XCTAssertTrue(receipt.changes.isEmpty)
        XCTAssertEqual(try task(engine, original.id), original)
    }

    func testSixAtomicAndExtraTaskNeverChangesSeedMembership() throws {
        let engine = try planted(), root = try XCTUnwrap(engine.snapshot.tasks.first)
        let ids = try XCTUnwrap(root.growth?.initialTaskIDs)
        XCTAssertEqual(engine.snapshot.tasks.count, 7); XCTAssertEqual(ids.count, 6)
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.createGrowthTree(goal: .init(title: "无效"), seeds: Array(repeating: .init(title: " "), count: 6)))
        XCTAssertEqual(engine.snapshot, before)
        let receipt = try engine.addGrowthTask(to: root, draft: .init(title: "第七步"), at: now)
        XCTAssertEqual(try task(engine, root.id).growth?.initialTaskIDs, ids)
        XCTAssertEqual(engine.snapshot.tasks.count, 8)
        try engine.undoScheduleReceipt(id: receipt.id)
        XCTAssertEqual(engine.snapshot.tasks, before.tasks)
    }

    func testCompletedBranchMovesAndNewParentUndoPreservesIdentityAndRecords() throws {
        let engine = try planted(), root = try XCTUnwrap(engine.snapshot.tasks.first)
        let childID = root.growth!.initialTaskIDs![0]
        try engine.setGrowthTaskCompletion(task(engine, childID), completed: true, at: now)
        let child = try task(engine, childID)
        try engine.addGrowthTask(to: child, draft: .init(title: "继续练习"), at: now)
        XCTAssertEqual(try task(engine, childID).status, .done)
        let before = engine.snapshot
        let moved = try engine.moveGrowthTask(child, to: task(engine, root.growth!.initialTaskIDs![1]), at: now)
        let after = try task(engine, childID)
        XCTAssertEqual(after.id, child.id); XCTAssertEqual(after.completedAt, child.completedAt)
        XCTAssertEqual(after.growth?.colorKey, child.growth?.colorKey)
        XCTAssertEqual(after.status, .done)
        let nested = try XCTUnwrap(engine.snapshot.tasks.first { $0.title == "继续练习" })
        XCTAssertThrowsError(try engine.moveGrowthTask(after, to: nested))
        try engine.undoScheduleReceipt(id: moved.id)
        XCTAssertEqual(engine.snapshot.tasks, before.tasks)
        let parentReceipt = try engine.addGrowthTask(to: root, draft: .init(title: "玩音乐"), asParent: true, at: now)
        let parent = try XCTUnwrap(engine.snapshot.tasks.first { $0.title == "玩音乐" })
        XCTAssertEqual(try task(engine, root.id).parentID, parent.id)
        XCTAssertEqual(try task(engine, root.id).growth?.initialTaskIDs, root.growth?.initialTaskIDs)
        try engine.undoScheduleReceipt(id: parentReceipt.id)
        XCTAssertEqual(engine.snapshot.tasks, before.tasks)
    }

    func testCompletionTouchesOnlyLivePlansForThisTaskAndDayInSourceOrder() throws {
        var snapshot = try planted().snapshot
        let task = snapshot.tasks[1], other = snapshot.tasks[2]
        snapshot.planItems = [
            .init(id: "z", date: now, taskID: task.id, title: "上午"),
            .init(id: "old", date: now.addingTimeInterval(-86400), taskID: task.id, title: "之前"),
            .init(id: "off", date: now, taskID: task.id, title: "取消", status: .canceled),
            .init(id: "same", date: now, taskID: task.id, title: "已做", status: .completed),
            .init(id: "other", date: now, taskID: other.id, title: "其他"),
            .init(id: "a", date: now, taskID: task.id, title: "下午")
        ]
        let engine = V2Engine(snapshot: snapshot)
        let receipt = try engine.setGrowthTaskCompletion(task, completed: true, at: now)
        XCTAssertEqual(receipt.changes.map(\.entityID), [task.id, "z", "a"])
        XCTAssertEqual(engine.snapshot.planItems.map(\.status),
                       [.completed, .planned, .canceled, .completed, .planned, .completed])
        XCTAssertNil(receipt.executionChanges)
        try engine.undoScheduleReceipt(id: receipt.id, at: now)
        XCTAssertEqual(engine.snapshot.tasks, snapshot.tasks)
        XCTAssertEqual(engine.snapshot.planItems, snapshot.planItems)
    }

    func testFutureRunningTaskCannotPartiallyCommitCompletionOrChangeReceipts() throws {
        let engine = try planted()
        let taskID = engine.snapshot.tasks[1].id
        _ = try engine.startExecution(taskID: taskID, title: "未到时间", source: .normal, at: now)
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.setGrowthTaskCompletion(before.tasks[1], completed: true,
                                                                at: now.addingTimeInterval(-1)))
        XCTAssertEqual(engine.snapshot, before)
    }

    func testCompletionStopsTimerUndoLeavesFinalTimeAndChildrenUntouched() throws {
        let engine = try planted(), root = try XCTUnwrap(engine.snapshot.tasks.first)
        let childID = root.growth!.initialTaskIDs![0]
        _ = try engine.startExecution(taskID: childID, title: "练习", source: .normal, at: now)
        let running = try task(engine, childID)
        let receipt = try engine.setGrowthTaskCompletion(running, completed: true, at: now.addingTimeInterval(30))
        XCTAssertEqual(try task(engine, childID).status, .done)
        XCTAssertEqual(engine.snapshot.executionSegments.last?.endAt, now.addingTimeInterval(30))
        XCTAssertFalse(engine.snapshot.executionSegments.contains { $0.endAt == nil })
        try engine.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(60))
        XCTAssertEqual(try task(engine, childID).status, .paused)
        XCTAssertEqual(engine.snapshot.executionSegments.last?.endAt, now.addingTimeInterval(30))
        XCTAssertEqual(try task(engine, root.id).status, .notStarted)
        try engine.setGrowthTaskCompletion(task(engine, root.id), completed: true, at: now.addingTimeInterval(61))
        XCTAssertEqual(try task(engine, childID).status, .paused)
    }

    func testSixReadingOrderIndependentFromTreeAndStaleEditProtected() throws {
        let engine = try planted(), root = try XCTUnwrap(engine.snapshot.tasks.first)
        let originals = try root.growth!.initialTaskIDs!.map { try task(engine, $0) }
        let drafts = originals.reversed().map { (id: $0.id, draft: V2GrowthTaskDraft(title: $0.title + "改", note: $0.note)) }
        try engine.saveGrowthSeeds(root: root, originals: originals, orderedDrafts: drafts, at: now.addingTimeInterval(1))
        XCTAssertEqual(try task(engine, root.id).growth?.initialTaskIDs, originals.reversed().map(\.id))
        for item in originals { XCTAssertEqual(try task(engine, item.id).growth?.order, item.growth?.order) }
        XCTAssertThrowsError(try engine.editGrowthTask(originals[0], draft: .init(title: "过期编辑")))
    }

    func testCompletingPausedOrResumedTaskDoesNotRewriteSyncedHistory() throws {
        for resume in [false, true] {
            let engine = try planted(), child = engine.snapshot.tasks[1]
            let first = try engine.startExecution(taskID: child.id, title: child.title, source: .normal, at: now)
            _ = try engine.pauseExecution(segmentID: first.id, at: now.addingTimeInterval(10))
            let base = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
            if resume { _ = try engine.resumeExecutionSession(sessionID: first.logicalSessionID, at: now.addingTimeInterval(20)) }
            try engine.setGrowthTaskCompletion(task(engine, child.id), completed: true, at: now.addingTimeInterval(30))
            let local = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
            XCTAssertEqual(local.executionSegments.first { $0.id == first.id }, base.executionSegments.first)
            XCTAssertTrue(try V2ScheduleMerge.merge(base: base, local: local, remote: base).conflicts.isEmpty)
            XCTAssertFalse(engine.todaySnapshot(date: now, now: now.addingTimeInterval(31)).sessions.contains { $0.taskID == child.id })
        }
    }

    func testInstantPauseCompleteRoundTripAndExplicitResumeAfterUndo() throws {
        let engine = try planted(), child = engine.snapshot.tasks[1]
        let first = try engine.startExecution(taskID: child.id, title: child.title, source: .normal, at: now)
        _ = try engine.pauseExecution(segmentID: first.id, at: now)
        let receipt = try engine.setGrowthTaskCompletion(task(engine, child.id), completed: true, at: now)
        XCTAssertFalse(engine.todaySnapshot(date: now, now: now).sessions.contains { $0.taskID == child.id })
        let document = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        let decoded = try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(document))
        XCTAssertEqual(decoded.executionSegments.max(by: V2ExecutionSegment.precedes)?.endReason, .stopped)
        let count = engine.snapshot.executionSegments.count
        try engine.setGrowthTaskCompletion(task(engine, child.id), completed: true, at: now)
        XCTAssertEqual(engine.snapshot.executionSegments.count, count)
        try engine.undoScheduleReceipt(id: receipt.id, at: now)
        let resumed = try engine.resumeTaskExecution(taskID: child.id, at: now.addingTimeInterval(5))
        XCTAssertNotEqual(resumed.logicalSessionID, first.logicalSessionID)
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == first.id }?.endReason, .paused)
        XCTAssertEqual(try task(engine, child.id).status, .active)
    }

    func testRootReorderDoesNotAdoptLooseTasksAndGroupedSixAreRealBranches() throws {
        let engine = try planted(), root = engine.snapshot.tasks[0]
        _ = try engine.createTask(title: "散碎任务", at: now)
        try engine.createGrowthTree(goal: .init(title: "另一棵树"), seeds: (1...6).map { .init(title: "\($0)") },
            groups: ["起步", "练习", "演奏"], at: now.addingTimeInterval(1))
        try engine.reorderGrowthTask(root, offset: 1, at: now.addingTimeInterval(2))
        XCTAssertEqual(V2GrowthTree.roots(in: engine.snapshot.tasks).count, 2)
        XCTAssertNil(engine.snapshot.tasks.first { $0.title == "散碎任务" }?.growth)
        let grouped = try XCTUnwrap(engine.snapshot.tasks.first { $0.title == "另一棵树" })
        XCTAssertEqual(V2GrowthTree.children(of: grouped.id, in: engine.snapshot.tasks).count, 3)
        XCTAssertEqual(grouped.growth?.initialTaskIDs?.count, 6)
    }

    func testSnapshotMigrationBackupAndRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("snapshot.json"), store = V2JSONSnapshotStore(fileURL: url)
        var old = V2AppSnapshot.empty; old.schemaVersion = 2
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        let bytes = try encoder.encode(old); try bytes.write(to: url)
        XCTAssertEqual(try store.load().schemaVersion, V2AppSnapshot.currentSchemaVersion)
        XCTAssertEqual(try Data(contentsOf: url.appendingPathExtension("schema-2.backup")), bytes)
        let engine = try planted(); try store.save(engine.snapshot)
        XCTAssertEqual(try store.load().tasks, engine.snapshot.tasks)
        var future = engine.snapshot; future.schemaVersion = 99
        try encoder.encode(future).write(to: url)
        XCTAssertThrowsError(try store.load())
    }

    func testMarkdownVersionAndMergePreserveGrowthAndResolveMetadataConflicts() throws {
        let engine = try planted()
        let base = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        XCTAssertEqual(base.version, 3)
        let markdown = try V2ScheduleMarkdown.encode(base)
        XCTAssertEqual(try V2ScheduleMarkdown.decode(markdown).tasks, base.tasks)
        XCTAssertThrowsError(try V2ScheduleMarkdown.decode(markdown.replacingOccurrences(of: "version=\"3\"", with: "version=\"99\"")))
        var legacy = base; legacy.tasks = []; legacy.activityTags = []; legacy.version = 1
        XCTAssertEqual(try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(legacy)).version, 1)
        var local = base, remote = base
        local.tasks[0].growth?.initialTaskIDs?.swapAt(0, 1)
        remote.tasks[0].growth?.initialTaskIDs?.swapAt(4, 5)
        let merged = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.conflicts.filter { $0.field == "growth" }.count, 1)
        let conflict = V2ScheduleSyncConflict(base: base, local: local, remote: remote, remoteSHA: "test", conflicts: merged.conflicts)
        let resolved = try V2ScheduleConflictResolver.resolve(conflict, using: merged.conflicts.map { .init(id: $0.id, choice: .remote) })
        XCTAssertEqual(resolved.tasks[0].growth, remote.tasks[0].growth)
        XCTAssertEqual(resolved.version, 3)
    }
}
