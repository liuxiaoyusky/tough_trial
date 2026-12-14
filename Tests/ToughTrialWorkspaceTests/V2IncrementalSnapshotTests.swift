import Darwin
import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2IncrementalSnapshotTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: V2JSONSnapshotStore {
        V2JSONSnapshotStore(fileURL: folder.appendingPathComponent("v2-snapshot.json"))
    }
    private let date = Date(timeIntervalSince1970: 1_795_000_000)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func readWholeFile() throws -> V2AppSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(V2AppSnapshot.self, from: Data(contentsOf: store.fileURL))
    }

    func testUndoCreationCannotDeleteAnotherTaskSharingItsIDAfterReload() throws {
        let original = V2Engine()
        let receipt = try original.applyScheduleProposal(.init(summary: "创建 A", operations: [
            .init(kind: .createTask, title: "任务 A", note: "回执中的正文")
        ]), requestID: "create-a", at: date)
        var legacy = original.snapshot
        let a = try XCTUnwrap(legacy.tasks.first)
        var b = a
        b.title = "任务 B"
        b.note = "回执中没有的正文"
        legacy.tasks.append(b)
        try store.save(legacy)
        let engine = try V2Engine.load(from: store)
        let before = engine.snapshot
        let bytes = try Data(contentsOf: store.fileURL)
        let revision = engine.revision
        XCTAssertEqual(engine.task(id: a.id), a)
        XCTAssertThrowsError(try engine.undoScheduleReceipt(id: receipt.id, at: date)) {
            XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptConflict(a.id))
        }
        XCTAssertThrowsError(try engine.planTask(a, on: date))
        XCTAssertThrowsError(try engine.updateTaskDocument(id: a.id, title: "误改", note: "", expectedTask: a))
        XCTAssertThrowsError(try engine.updateTask(id: a.id, title: "改错", note: "", parentID: nil, contextID: nil, kind: nil))
        XCTAssertThrowsError(try engine.createTask(title: "不确定的上级", parentID: a.id))
        XCTAssertThrowsError(try engine.startExecution(taskID: a.id, title: a.title, source: .normal, at: date))
        XCTAssertThrowsError(try engine.completeTask(id: a.id, at: date))
        XCTAssertThrowsError(try engine.restoreTask(id: a.id, at: date))
        XCTAssertThrowsError(try engine.archiveTask(id: a.id, at: date))
        XCTAssertEqual(engine.revision, revision)
        XCTAssertEqual(engine.snapshot, before)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes)
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.snapshot.tasks, [a, b])
        XCTAssertNil(try XCTUnwrap(reopened.snapshot.scheduleReceipts.first).undoneAt)
    }

    func testUndoRejectsDuplicateReceiptIDsWithoutConsumingEitherReceipt() throws {
        let writer = V2Engine()
        let receipt = try writer.applyScheduleProposal(.init(summary: "创建", operations: [
            .init(kind: .createTask, title: "保留")
        ]), requestID: "create", at: date)
        var legacy = writer.snapshot
        legacy.scheduleReceipts.append(receipt)
        try store.save(legacy)
        let engine = try V2Engine.load(from: store)
        let loaded = engine.snapshot
        XCTAssertEqual(loaded.scheduleReceipts, [receipt, receipt])
        XCTAssertEqual(loaded.tasks, legacy.tasks)
        let before = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try engine.undoScheduleReceipt(id: receipt.id, at: date)) {
            XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptConflict(receipt.id))
        }
        XCTAssertEqual(try Data(contentsOf: store.fileURL), before)
        XCTAssertEqual(engine.snapshot, loaded)
        XCTAssertEqual(try V2Engine.load(from: store).snapshot, loaded)
    }

    func testUndoOfLastTaskAndPlanDoesNotOrphanLaterReferences() throws {
        let writer = V2Engine()
        let child = try writer.createTask(title: "先前的任务", at: date)
        let receipt = try writer.applyScheduleProposal(.init(summary: "创建并安排", operations: [
            .init(kind: .createTask, localID: "new", title: "新增"),
            .init(kind: .scheduleTask, localID: "new", day: "2026-12-14", startMinute: 500, durationMinutes: 30)
        ]), requestID: "create-both", at: date)
        let task = try XCTUnwrap(writer.snapshot.tasks.last)
        let plan = try XCTUnwrap(writer.snapshot.planItems.last)
        XCTAssertEqual(plan.taskID, task.id)
        for field in ["child", "otherPlan", "segmentTask", "segmentPlan", "reintroduced"] {
            var snapshot = writer.snapshot
            let expected: String
            switch field {
            case "child", "reintroduced":
                snapshot.tasks[0].parentID = task.id
                if field == "reintroduced" {
                    // Old receipts can remove and restore the same ID in one operation.
                    snapshot.scheduleReceipts[0].changes.append(.init(taskID: task.id, before: task, after: task))
                }
                expected = child.id
            case "otherPlan":
                snapshot.planItems.insert(.init(id: "other", date: date, taskID: task.id, title: "另一天"), at: 0)
                expected = "other"
            default:
                snapshot.executionSegments = [.init(id: "run", taskID: field == "segmentTask" ? task.id : child.id,
                    titleSnapshot: "已执行", startAt: date, endAt: date, endReason: .stopped, source: .normal,
                    createdFromPlanItemID: field == "segmentPlan" ? plan.id : nil)]
                expected = "run"
            }
            try store.save(snapshot)
            let engine = try V2Engine.load(from: store)
            let before = engine.snapshot
            let bytes = try Data(contentsOf: store.fileURL)
            XCTAssertThrowsError(try engine.undoScheduleReceipt(id: receipt.id, at: date), field) {
                XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptDanglingReference(expected), field)
            }
            XCTAssertEqual(engine.snapshot, before, field)
            XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes, field)
        }
    }

    func testUndoRechecksHistoricalLinksAfterAnUnrelatedCommit() throws {
        var initial = V2AppSnapshot.empty
        initial.tasks = ["current", "old"].map { .init(id: $0, title: $0, createdAt: date, updatedAt: date) }
        initial.planItems = [.init(id: "plan", date: date, taskID: "old", title: "历史计划")]
        initial.executionSegments = [.init(id: "segment", taskID: "old", titleSnapshot: "历史执行",
            startAt: date, endAt: date, endReason: .stopped, source: .normal, createdFromPlanItemID: "plan")]
        let danglingPlan = ["taskID", "planOwner", "restoredTaskID", "restoredPlanOwner"]
        let danglingSegment = ["planID", "segmentOwner", "segmentPlan", "restoredPlanID"]
        for field in danglingPlan + danglingSegment {
            try store.save(initial)
            let engine = try V2Engine.load(from: store)
            let first = try engine.setTaskCompletion(taskID: "current", completed: true, at: date)
            try engine.undoScheduleReceipt(id: first.id, at: date)
            let next = try engine.setTaskCompletion(taskID: "current", completed: true, at: date)
            try engine.commitHost { snapshot in
                switch field {
                case "taskID": snapshot.tasks[1].id = "replacement"
                case "planID": snapshot.planItems[0].id = "replacement"
                case "planOwner": snapshot.planItems[0].taskID = "missing"
                case "segmentOwner": snapshot.executionSegments[0].taskID = "missing"
                case "segmentPlan": snapshot.executionSegments[0].createdFromPlanItemID = "missing"
                case "restoredTaskID":
                    var restored = initial.tasks[1]
                    restored.id = "replacement"
                    snapshot.scheduleReceipts[1].changes.append(.init(taskID: "old", before: restored, after: initial.tasks[1]))
                case "restoredPlanID", "restoredPlanOwner":
                    var restored = initial.planItems[0]
                    if field == "restoredPlanID" { restored.id = "replacement" } else { restored.taskID = "missing" }
                    snapshot.scheduleReceipts[1].changes.append(.init(planItemID: "plan", before: restored, after: initial.planItems[0]))
                default: XCTFail("未覆盖的引用变化")
                }
            }
            let before = engine.snapshot
            let revision = engine.revision
            let bytes = try Data(contentsOf: store.fileURL)
            XCTAssertThrowsError(try engine.undoScheduleReceipt(id: next.id, at: date), field) {
                let id = danglingPlan.contains(field) ? "plan" : "segment"
                XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptDanglingReference(id), field)
            }
            XCTAssertEqual(engine.revision, revision, field)
            XCTAssertEqual(engine.snapshot, before, field)
            XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes, field)
        }
    }

    func testDailyCompletionDoesNotCloseAClockBelongingToAnotherTask() throws {
        let writer = V2Engine()
        let rule = try writer.createRecurringRule(title: "每日", timeZoneIdentifier: "UTC", at: date)
        let other = try writer.createTask(title: "另一个任务", at: date)
        let plan = try XCTUnwrap(writer.dailyPlanItem(taskID: rule.taskID, at: date))
        var legacy = writer.snapshot
        legacy.executionSegments = [.init(id: "foreign", taskID: other.id, titleSnapshot: other.title,
            startAt: date, source: .normal, createdFromPlanItemID: plan.id)]
        let engine = V2Engine(snapshot: legacy)
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.setDailyPlanStatus(planItemID: plan.id, status: .completed, at: date)) {
            XCTAssertEqual($0 as? V2EngineError, .planExecutionMismatch(plan.id))
        }
        XCTAssertEqual(engine.snapshot, before)
    }

    func testDuplicatePlanIDsCannotChangeAnotherDayOrProduceAnEmptyReceipt() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: date)
        let yesterday = today.addingTimeInterval(-86_400)
        var value = V2AppSnapshot.empty
        value.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: yesterday, updatedAt: yesterday) }
        let rule = V2DailyOccurrence(ruleID: "r", localDay: String(ISO8601DateFormatter().string(from: yesterday).prefix(10)),
                                     templateVersionID: "v", timeZoneIdentifier: "UTC", originalTitle: "a", originalNote: "")
        value.planItems = [
            .init(id: rule.planID, date: today, taskID: "b", title: "今天 B"),
            .init(id: rule.planID, date: yesterday, taskID: "a", title: "昨天 A", dailyOccurrence: rule)
        ]
        try store.save(value)
        let engine = try V2Engine.load(from: store)
        let original = try Data(contentsOf: store.fileURL)
        let before = engine.snapshot
        let revision = engine.revision
        XCTAssertEqual(engine.todaySnapshot(date: today, now: date, calendar: calendar).items.map(\.taskID), ["b"])
        for status in [V2PlanItem.Status.completed, .planned, .notCompleted] {
            XCTAssertThrowsError(try engine.setDailyPlanStatus(planItemID: rule.planID, status: status, at: date))
        }
        XCTAssertThrowsError(try engine.completeTodayItem(planItemID: rule.planID, taskID: "b", at: date))
        XCTAssertThrowsError(try engine.restoreTodayItem(planItemID: rule.planID, taskID: "b", at: date))
        XCTAssertThrowsError(try engine.completePlanItem(id: rule.planID))
        XCTAssertThrowsError(try engine.restorePlanItem(id: rule.planID))
        XCTAssertEqual(engine.revision, revision)
        XCTAssertEqual(engine.snapshot, before)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), original)
        XCTAssertEqual(try V2Engine.load(from: store).snapshot, before)
    }

    func testRescheduledPlanRetainsExactTitleBytesOnDiskAndRestart() throws {
        let original = "\u{00e9}"
        let edited = "e\u{0301}"
        let engine = try V2Engine.load(from: store)
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.planItems = [.init(id: "p", date: Calendar.current.startOfDay(for: date), title: original)]
        }
        func reminder(_ model: V2Engine) throws -> String {
            try XCTUnwrap(model.snapshot.outbox.first { $0.kind == .taskReminders }?.id)
        }
        let priorJob = try reminder(engine)
        let priorRevision = engine.workspaceRevision
        let receipt = try engine.applyScheduleProposal(.init(summary: "改标题", operations: [
            .init(kind: .reschedulePlanItem, targetID: "p", title: edited)
        ]), requestID: "raw-title", at: date)
        let reopened = try V2Engine.load(from: store)
        XCTAssertNotEqual(engine.workspaceRevision, priorRevision)
        let editedJob = try reminder(reopened)
        XCTAssertNotEqual(editedJob, priorJob)
        for snapshot in [engine.snapshot, try readWholeFile(), reopened.snapshot] {
            XCTAssertEqual(Array(try XCTUnwrap(snapshot.planItems.first).title.utf8), Array(edited.utf8))
        }
        XCTAssertEqual(receipt.changes.count, 1)
        let reopenedRevision = reopened.workspaceRevision
        try reopened.undoScheduleReceipt(id: receipt.id, at: date.addingTimeInterval(1))
        XCTAssertNotEqual(reopened.workspaceRevision, reopenedRevision)
        XCTAssertNotEqual(try reminder(reopened), editedJob)
        XCTAssertEqual(Array(try XCTUnwrap(readWholeFile().planItems.first).title.utf8), Array(original.utf8))

        let restoredRevision = reopened.workspaceRevision
        let restoredJobs = reopened.snapshot.outbox
        try reopened.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.planItems = $0.planItems.map { $0 }
        }
        XCTAssertEqual(reopened.workspaceRevision, restoredRevision)
        XCTAssertEqual(reopened.snapshot.outbox, restoredJobs)
    }

    func testPlanPageComparesAllOriginalTextIncludingSameLengthCombiningMarks() throws {
        let prefix = String(repeating: "中文", count: 32) + "\0"
        let a = prefix + "a\u{301}\u{327}"
        let b = prefix + "a\u{327}\u{301}"
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.utf8.count, b.utf8.count)
        XCTAssertNotEqual(Array(a.utf8), Array(b.utf8))
        let daily = V2DailyOccurrence(ruleID: a, localDay: a, templateVersionID: a,
                                      timeZoneIdentifier: a, originalTitle: a, originalNote: a)
        let original = V2PlanItem(id: a, date: date, taskID: a, title: a, sourceDraftID: a, note: a, dailyOccurrence: daily)
        let changes: [(inout V2PlanItem) -> Void] = [
            { $0.id = b }, { $0.taskID = b }, { $0.title = b }, { $0.sourceDraftID = b }, { $0.note = b },
            { $0.dailyOccurrence?.ruleID = b }, { $0.dailyOccurrence?.localDay = b },
            { $0.dailyOccurrence?.templateVersionID = b }, { $0.dailyOccurrence?.timeZoneIdentifier = b },
            { $0.dailyOccurrence?.originalTitle = b }, { $0.dailyOccurrence?.originalNote = b },
            { $0.status = .completed }, { $0.date.addTimeInterval(1) },
            { $0.startAt = $0.date }, { $0.endAt = $0.date }, { $0.dailyOccurrence = nil },
            { $0.taskID = nil }, { $0.note = nil }, { $0.sourceDraftID = nil }
        ]
        var before = V2AppSnapshot.empty
        before.planItems = [original]
        let saved = try V2SnapshotImage(before, reusing: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for (index, change) in changes.enumerated() {
            var after = before
            change(&after.planItems[0])
            XCTAssertFalse(V2PlanItem.sameStoredValue(original, after.planItems[0]), "field \(index)")
            XCTAssertFalse(V2PlanItem.sameStoredValue(after.planItems[0], original), "field \(index)")
            let image = try V2SnapshotImage(after, reusing: saved)
            let decoded = try V2SnapshotImage.read(image.data()).snapshot
            XCTAssertEqual(try encoder.encode(decoded.planItems), try encoder.encode(after.planItems), "field \(index)")
        }
    }

    func testSavedTaskPositionsTrackIdentityAcrossPageBoundariesAndRestarts() throws {
        var seed = V2AppSnapshot.empty
        seed.tasks = (0..<67).map { .init(id: "t\($0)", title: "任务 \($0)", createdAt: date, updatedAt: date) }
        try store.save(seed)
        let engine = try V2Engine.load(from: store)
        let original = engine.taskIdentityRevision
        XCTAssertEqual(engine.schedulePositions.tasks["t64"], 64)
        try engine.commitHost {
            $0.tasks[31].title = "页尾"
            $0.tasks[32].title = "页首"
            $0.tasks[66].note = "最后一条"
        }
        XCTAssertEqual(engine.taskIdentityRevision, original)
        XCTAssertEqual(engine.task(id: "t32")?.title, "页首")
        try engine.commitHost { $0.tasks.swapAt(31, 64) }
        XCTAssertEqual(engine.taskIdentityRevision, original + 1)
        XCTAssertEqual(engine.schedulePositions.tasks["t64"], 31)
        XCTAssertEqual(engine.schedulePositions.tasks["t31"], 64)
        try engine.commitHost { $0.tasks[66].id = "t32" }
        XCTAssertEqual(engine.taskIdentityRevision, original + 2)
        XCTAssertEqual(engine.duplicateTaskIDs, ["t32"])
        XCTAssertNil(engine.schedulePositions.tasks["t66"])
        try engine.commitHost { $0.tasks.removeLast() }
        XCTAssertEqual(engine.taskIdentityRevision, original + 3)
        XCTAssertTrue(engine.duplicateTaskIDs.isEmpty)
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.snapshot.tasks, engine.snapshot.tasks)
        XCTAssertEqual(reopened.schedulePositions.tasks, engine.schedulePositions.tasks)
    }

    func testSavedPlanIndexesTrackEditedRowsAndDropChangedMembershipAcrossPages() throws {
        let rule = V2RecurringRule(id: "rule", taskID: "daily", timeZoneIdentifier: "UTC",
            createdAt: date.addingTimeInterval(-86_400), versions: [.init(id: "v", effectiveDay: "2020-01-01", title: "阅读")])
        var seed = V2AppSnapshot.empty
        seed.tasks = ["daily", "first", "second"].map { .init(id: $0, title: $0, createdAt: date, updatedAt: date) }
        seed.recurringRules = [rule]
        let oldDay = date.addingTimeInterval(-172_800)
        seed.planItems = (0..<65).map { .init(id: "p\($0)", date: oldDay, taskID: "first", title: "旧计划") }
        seed.planItems[32] = try XCTUnwrap(rule.generatedPlanItem(at: date))
        seed.planItems[64].date = date
        try store.save(seed)
        let engine = try V2Engine.load(from: store)
        var image = try V2SnapshotImage.read(Data(contentsOf: store.fileURL))
        func compare() throws {
            let warm = engine.todayPresentation(date: date, now: date, calendar: rule.calendar)
            let fresh = try V2Engine.load(from: store)
            let cold = fresh.todayPresentation(date: date, now: date, calendar: rule.calendar)
            XCTAssertEqual(warm.snapshot, cold.snapshot)
            XCTAssertEqual(warm.plans, cold.plans)
            XCTAssertEqual(engine.dailyTaskPresentation(at: date), fresh.snapshot.dailyTaskPresentation(at: date))
            for task in seed.tasks {
                XCTAssertEqual(engine.planItems(forTaskID: task.id), fresh.snapshot.planItems.filter { $0.taskID == task.id })
            }
        }
        func change(keepsRows: Bool, line: UInt = #line, _ edit: (inout [V2PlanItem]) -> Void) throws {
            try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { edit(&$0.planItems) }
            let next = try V2SnapshotImage(engine.snapshot, reusing: image)
            XCTAssertEqual(next.hasSamePlanSelection(as: image), keepsRows, line: line)
            image = next
            try compare()
        }
        try compare()
        // An exported file has no page boundaries until its first engine save.
        try change(keepsRows: false) { $0[64].note = "首次保存" }
        try change(keepsRows: true) {
            $0[32].status = .completed
            $0[64].title = "新标题"
            $0[64].startAt = date
        }
        try change(keepsRows: true) { $0[32].status = .planned; $0[64].note = "正文" }
        try change(keepsRows: false) { $0[0].date = date }
        try change(keepsRows: false) { $0[64].taskID = "second" }
        try change(keepsRows: false) { $0[32].status = .canceled }
        try change(keepsRows: false) { $0[32].status = .planned }
        try change(keepsRows: false) { $0[32].dailyOccurrence?.localDay = "2019-01-01" }
        try change(keepsRows: false) { $0[0].id = $0[64].id }
        try change(keepsRows: true) { $0[0].title = "同号不同标题" }
        try change(keepsRows: false) { $0.swapAt(0, 64) }
        try change(keepsRows: false) { $0.removeLast() }
    }

    func testOlderWriterCannotOverwriteAReplacedFileOrEmitCommit() throws {
        let first = try V2Engine.load(from: store)
        let task = try first.createTask(title: "同一条", at: date)
        let second = try V2Engine.load(from: store)
        let untouched = first.snapshot
        let revision = first.revision
        var notifications = 0
        first.onCommandCommitted = { _ in notifications += 1 }

        _ = try second.updateTaskDocument(id: task.id, title: "新内容", note: "", expectedTask: task, at: date)
        let bytes = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try first.updateTaskDocument(
            id: task.id, title: "旧窗口", note: "", expectedTask: task, at: date
        ))
        XCTAssertEqual(first.snapshot, untouched)
        XCTAssertEqual(first.revision, revision)
        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes)
        XCTAssertEqual(try readWholeFile().tasks.first?.title, "新内容")
    }

    func testTwoEmptyReadersDoNotOverwriteFirstCreation() throws {
        let a = try V2Engine.load(from: store)
        let b = try V2Engine.load(from: store)
        _ = try a.createTask(title: "已落盘", at: date)
        XCTAssertThrowsError(try b.createTask(title: "不可覆盖", at: date))
        XCTAssertTrue(b.snapshot.tasks.isEmpty)
        XCTAssertEqual(try readWholeFile().tasks, a.snapshot.tasks)
    }

    func testLegacyBytesAndFailedReplacementKeepReceiptsAndAllowRetry() throws {
        let source = V2Engine()
        let task = try source.createTask(title: "旧版内容", at: date)
        _ = try source.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        let legacy = try V2JSONSnapshotStore.encodeForStorage(source.snapshot)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try legacy.write(to: store.fileURL)
        let engine = try V2Engine.load(from: store)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), legacy)
        let receipt = try engine.updateTaskDocument(
            id: task.id, title: "新标题", note: "第一段\n\"\\🙂", expectedTask: task, at: date
        )
        let saved = try Data(contentsOf: store.fileURL)
        let state = engine.snapshot
        try Data("broken".utf8).write(to: store.fileURL, options: .atomic)
        XCTAssertThrowsError(try engine.undoScheduleReceipt(id: receipt.id, at: date))
        XCTAssertEqual(engine.snapshot, state)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), Data("broken".utf8))
        try saved.write(to: store.fileURL, options: .atomic)
        try engine.undoScheduleReceipt(id: receipt.id, at: date)
        XCTAssertEqual(try readWholeFile().tasks, source.snapshot.tasks)
        XCTAssertEqual(try readWholeFile().scheduleReceipts.first?.undoneAt, date)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["v2-snapshot.json"])
    }
}

extension V2IncrementalSnapshotTests {
    private func sample() throws -> V2AppSnapshot {
        var s = V2AppSnapshot.empty
        s.tasks = (0..<97).map { index in
            .init(id: "t\(index)", title: "任务 \(index)", note: "列表\n  \"scheduleDocumentState\" : {},\n  \"scheduleReceipts\" : []",
                  createdAt: date, updatedAt: date)
        }
        s.planItems = [.init(id: "p", date: date, taskID: "t32", title: "原有排期")]
        s.executionSegments = (0..<70).map { i in
            .init(id: "s\(i)", taskID: "t0", titleSnapshot: "执行记录", startAt: date,
                  endAt: date.addingTimeInterval(2), endReason: .stopped, source: .normal)
        }
        let engine = V2Engine(snapshot: s)
        let doc = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        var state = V2ScheduleDocumentState(document: doc)
        state.fileBaseline = doc
        state.bookmark = Data([0, 128, 255])
        state.fileName = "日程.md"
        state.lastFileReadAt = date
        state.lastFileWriteAt = date.addingTimeInterval(1)
        let location = V2GitHubScheduleLocation(owner: "test", repository: "offline", branch: "main", path: "s.md")
        var github = V2ScheduleGitHubState(location: location)
        github.baseline = doc
        github.lastSyncedAt = date
        github.lastSuccessfulDocument = doc
        state.github = github
        state.versions = [.init(id: "v1", createdAt: date, source: .sync, before: doc, after: doc)]
        s.scheduleDocumentState = state
        s.captureSyncState = .init(enabled: true, location: location, document: .init(datasetID: "fixture"))
        return s
    }

    private func verify(_ image: V2SnapshotImage, _ expected: V2AppSnapshot,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        let bytes = image.data()
        let normal = try V2JSONSnapshotStore.encodeForStorage(expected)
        let a = try JSONSerialization.jsonObject(with: bytes) as? NSDictionary
        let b = try JSONSerialization.jsonObject(with: normal) as? NSDictionary
        XCTAssertNotNil(a, file: file, line: line)
        XCTAssertTrue(a == b, "The incremental file must contain exactly the normal fields", file: file, line: line)
        let read = try V2SnapshotImage.read(bytes)
        XCTAssertTrue(read.snapshot == expected, file: file, line: line)
        XCTAssertEqual(read.data(), bytes, file: file, line: line)
    }

    func testProposalAppendsAroundEditsToEarlierPagesAndUndoesAfterReopening() throws {
        try store.save(sample())
        let engine = try V2Engine.load(from: store)
        let initial = engine.snapshot
        let receipt = try engine.applyScheduleProposal(.init(summary: "新增并修改旧任务", operations: [
            .init(kind: .createTask, title: "第一条新任务"),
            .init(kind: .updateTask, targetID: "t0", title: "第一行改名"),
            .init(kind: .createTask, title: "第二条新任务")
        ]), requestID: "create-edit-create", at: date)
        let saved = try readWholeFile()
        XCTAssertEqual(saved.tasks.first?.title, "第一行改名")
        XCTAssertEqual(saved.tasks.suffix(2).map(\.title), ["第一条新任务", "第二条新任务"])
        XCTAssertEqual(saved.tasks, engine.snapshot.tasks)
        let reopened = try V2Engine.load(from: store)
        try reopened.undoScheduleReceipt(id: receipt.id, at: date)
        XCTAssertEqual(try readWholeFile().tasks, initial.tasks)
        XCTAssertEqual(try V2Engine.load(from: store).snapshot.tasks, initial.tasks)
    }

    func testExecutionChangesBeforeUnchangedLastSegmentRefreshTheWorkspace() throws {
        try store.save(sample())
        let engine = try V2Engine.load(from: store)
        let last = engine.snapshot.executionSegments.last
        let revision = engine.workspaceRevision
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.executionSegments[0].note = "更正第一条"
        }
        XCTAssertEqual(engine.snapshot.executionSegments.last, last)
        XCTAssertNotEqual(engine.workspaceRevision, revision)
        XCTAssertEqual(try readWholeFile().executionSegments.first?.note, "更正第一条")
    }

    func testTrackedRowsPreserveSeparatePagesAndEditsToTheLastPartialPage() throws {
        var initial = try sample()
        initial.planItems = (0..<67).map { V2PlanItem(id: "p\($0)", date: date, title: "é") }
        let previous = try V2SnapshotImage(initial, reusing: nil)
        let edits = V2SnapshotEdits()
        var next = initial
        for i in [0, 31, 32, 96] {
            edits.tasks.update(&next.tasks, at: i) { $0.note = "编辑 \(i)" }
        }
        edits.tasks.removeLast(from: &next.tasks)
        var replacement = initial.tasks[96]
        replacement.title = "替代最后一项"
        edits.tasks.append(replacement, to: &next.tasks)
        edits.plans.update(&next.planItems, at: 32) { $0.title = "e\u{301}" }
        edits.executions.update(&next.executionSegments, at: 31) { $0.note = "保留本段备注" }
        edits.executions.removeLast(from: &next.executionSegments)
        XCTAssertEqual(edits.tasks.changedIndices(from: initial.tasks, to: next.tasks), IndexSet([0, 31, 32, 96]))
        let image = try V2SnapshotImage(next, reusing: previous, edits: edits)
        try verify(image, next)
        let reopened = try V2SnapshotImage.read(image.data()).snapshot
        XCTAssertEqual(Array(reopened.planItems[32].title.utf8), Array("e\u{301}".utf8))
        XCTAssertEqual(reopened.tasks.last?.title, "替代最后一项")
        XCTAssertEqual(reopened.executionSegments.count, 69)
    }

    func testUntrackedEditsBeforeBetweenOrAfterTrackedRowsInvalidateTheShortcut() throws {
        let initial = try sample()
        let previous = try V2SnapshotImage(initial, reusing: nil)
        for outside in 0...2 {
            let edits = V2SnapshotEdits()
            var next = initial
            for step in 0...2 {
                if step == outside {
                    next.tasks[66].note = "不能被旧页覆盖"
                } else {
                    edits.tasks.update(&next.tasks, at: step) { $0.title = "任务修改 \(step)" }
                }
            }
            XCTAssertNil(edits.tasks.changedIndices(from: initial.tasks, to: next.tasks))
            let image = try V2SnapshotImage(next, reusing: previous, edits: edits)
            try verify(image, next)
            XCTAssertEqual(try V2SnapshotImage.read(image.data()).snapshot.tasks[66].note, "不能被旧页覆盖")
        }
    }


    @MainActor
    func testPreparationKeepsOriginalBytesAndDetectsReplacementBeforeFirstEdit() async throws {
        let initial = try sample()
        try store.save(initial)
        let raw = try Data(contentsOf: store.fileURL)
        var original = try V2SnapshotImage.read(raw)
        original.prepareForFirstEdit()
        XCTAssertEqual(original.data(), raw)
        XCTAssertTrue(original.matches(raw))
        let edits = V2SnapshotEdits()
        var next = original.snapshot
        edits.tasks.update(&next.tasks, at: 96) { $0.note = "首次编辑" }
        let first = try V2SnapshotImage(next, reusing: original, edits: edits)
        try verify(first, next)
        XCTAssertTrue(first.hasSameTaskIDs(as: original))
        XCTAssertTrue(first.hasSamePlanSelection(as: original))
        let engine = try await V2Engine.open(from: store)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), raw)
        XCTAssertEqual(engine.revision, 0)
        var external = initial
        external.tasks[1].note = "另一位写入者"
        try store.save(external)
        let replaced = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try engine.updateTaskDocument(id: "t96", title: "改名", note: "", at: date)) {
            XCTAssertEqual($0 as? V2SnapshotStoreError, .fileChanged)
        }
        XCTAssertEqual(engine.snapshot, initial)
        XCTAssertEqual(engine.revision, 0)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), replaced)
    }

    func testPagesPreserveOrderDuplicatesShrinksAndOptionalFields() throws {
        var s = try sample()
        var previous = try V2SnapshotImage(s, reusing: nil)
        try verify(previous, s)
        for index in [0, 31, 32, 64, 96] {
            s.tasks[index].title = "换行\n\"引号\"\\\t\(index)📓"
            let next = try V2SnapshotImage(s, reusing: previous)
            XCTAssertGreaterThan(next.commonPrefix(with: previous).bytes, 4096)
            try verify(next, s)
            previous = next
        }
        s.tasks.insert(s.tasks[1], at: 0)
        s.executionSegments.swapAt(32, 63)
        s.executionSegments.append(s.executionSegments[0])
        s.captureSyncState?.lastSyncedAt = date
        s.scheduleDocumentState?.github?.requiresRetry = false
        let changed = try V2SnapshotImage(s, reusing: previous)
        try verify(changed, s)
        s.scheduleDocumentState?.versions.removeAll()
        s.tasks.removeLast(66)
        s.executionSegments.removeAll()
        s.captureSyncState = nil
        let shrunk = try V2SnapshotImage(s, reusing: changed)
        try verify(shrunk, s)
        s.scheduleDocumentState = nil
        try verify(V2SnapshotImage(s, reusing: shrunk), s)
        try verify(V2SnapshotImage(.empty, reusing: previous), .empty)
    }

    func testLegacyAndCompactFirstSaveReuseHistoryWithoutSwallowingOtherKeys() throws {
        var s = try sample()
        let legacy = try V2JSONSnapshotStore.encodeForStorage(s)
        let compact = try V2SnapshotImage(s, reusing: nil).data()
        let elsewhere = ",\n  \"scheduleReceipts\" : "
        let reordered = try XCTUnwrap(String(data: legacy, encoding: .utf8)).replacingOccurrences(
            of: elsewhere, with: ",\n  \"extra\" : {\"active\":true}" + elsewhere
        )
        XCTAssertNotEqual(legacy, Data(reordered.utf8))
        for data in [legacy, compact, Data(reordered.utf8)] {
            let original = try V2SnapshotImage.read(data)
            XCTAssertTrue(original.snapshot == s)
            XCTAssertEqual(original.data(), data)
            var next = s
            next.tasks[0].title = "重启后的第一次修改"
            let updated = try V2SnapshotImage(next, reusing: original)
            try verify(updated, next)
            if data == compact {
                XCTAssertGreaterThan(updated.commonPrefix(with: original).bytes, 4096)
            }
        }
        s.scheduleDocumentState?.document.tasks[0].title = "文件变化"
        let newer = try V2SnapshotImage(s, reusing: V2SnapshotImage.read(legacy))
        try verify(newer, s)
    }

    func testAtomicCompletionAndUndoAfterSwitchingRunningTaskAndReopening() throws {
        try store.save(sample())
        let e = try V2Engine.load(from: store)
        let first = try e.startExecution(taskID: "t0", title: "原计时", source: .normal, at: date)
        let second = try e.startExecution(taskID: "t32", title: "新计时", source: .normal, at: date.addingTimeInterval(4))
        let opened = try readWholeFile()
        XCTAssertEqual(opened.executionSegments.first { $0.id == first.id }?.endAt, date.addingTimeInterval(4))
        XCTAssertEqual(opened.executionSegments.filter { $0.endAt == nil }.map(\.id), [second.id])
        let r = try e.setTaskCompletion(taskID: "t32", completed: true, at: date.addingTimeInterval(7))
        let engine = try V2Engine.load(from: store)
        XCTAssertEqual(engine.snapshot.tasks[32].status, .done)
        XCTAssertEqual(engine.snapshot.planItems.first?.status, .completed)
        XCTAssertEqual(engine.snapshot.scheduleReceipts.last?.id, r.id)
        XCTAssertEqual(Set(engine.snapshot.outbox.map(\.kind)), [.taskReminders, .scheduleSync])
        XCTAssertTrue(engine.snapshot.executionSegments.allSatisfy { $0.endAt != nil })
        try engine.undoScheduleReceipt(id: r.id, at: date.addingTimeInterval(9))
        let restored = try readWholeFile()
        XCTAssertEqual(restored.tasks[32].status, .paused)
        XCTAssertEqual(restored.planItems.first?.status, .planned)
        XCTAssertEqual(restored.executionSegments, engine.snapshot.executionSegments)
        XCTAssertEqual(restored.executionSegments.first { $0.id == second.id }?.endAt, date.addingTimeInterval(7))
        XCTAssertEqual(restored.scheduleReceipts.last?.undoneAt, date.addingTimeInterval(9))
        XCTAssertEqual(restored.scheduleDocumentState?.versions.count, 1)
        let job = try XCTUnwrap(restored.outbox.first)
        try engine.finishOutboxJob(id: job.id)
        XCTAssertFalse(try readWholeFile().outbox.contains { $0.id == job.id })
    }
}

extension V2IncrementalSnapshotTests {
    func testReopenPreservesValidatedPageBytesOnFirstEditWithoutTrustingAmbiguousBoundaries() throws {
        var snapshot = try sample()
        snapshot.scheduleDocumentState = nil
        snapshot.tasks[0].note = "正文\n\"planItems\":[\n],\n\n标点"
        let raw = try V2SnapshotImage(snapshot, reusing: nil).data()
        let text = try XCTUnwrap(String(data: raw, encoding: .utf8))
        let spaced = text.replacingOccurrences(of: "\"title\":\"任务 90\"", with: "\"title\":  \"任务 90\"")
        XCTAssertNotEqual(text, spaced)
        let reopened = try V2SnapshotImage.read(Data(spaced.utf8))
        XCTAssertEqual(reopened.data(), Data(spaced.utf8))
        XCTAssertEqual(reopened.snapshot, snapshot)
        snapshot.tasks[0].title = "仅改第一项"
        let edited = try V2SnapshotImage(snapshot, reusing: reopened)
        XCTAssertNotNil(edited.data().range(of: Data("\"title\":  \"任务 90\"".utf8)))
        try verify(edited, snapshot)

        // A user may reformat or edit the JSON without preserving the writer's page lengths.
        let reformatted = spaced.replacingOccurrences(of: ",\n", with: ", ")
        let ordinary = try V2SnapshotImage.read(Data(reformatted.utf8))
        XCTAssertEqual(ordinary.snapshot, reopened.snapshot)
        try verify(V2SnapshotImage(snapshot, reusing: ordinary), snapshot)
        let corrupt = spaced.replacingOccurrences(of: "\"title\":  \"任务 90\"", with: "\"title\":false")
        XCTAssertThrowsError(try V2SnapshotImage.read(Data(corrupt.utf8)))
    }

    func testReopenUsesWholeDocumentSemanticsForShortPagesNestedKeysAndDuplicateKeys() throws {
        var value = try sample()
        value.scheduleDocumentState = nil
        let text = String(decoding: try V2SnapshotImage(value, reusing: nil).data(), as: UTF8.self)
        let first = try XCTUnwrap(text.range(of: "\n\"executionSegments\":["))
        let last = try XCTUnwrap(text.range(of: "],\n\n", range: first.upperBound..<text.endIndex))
        let pages = String(text[first.lowerBound..<last.upperBound])
        let short = try XCTUnwrap(text.range(of: "},{", range: first.upperBound..<last.lowerBound))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let partial = text.replacingCharacters(in: short, with: "},\n{")
        let nested = "{\"unused\":{" + pages + "\"end\":true}," + text.dropFirst()
        let duplicate = "{\"tasks\":[]," + text.dropFirst()
        for input in [partial, nested, duplicate] {
            let data = Data(input.utf8)
            let expected = try decoder.decode(V2AppSnapshot.self, from: data)
            let read = try V2SnapshotImage.read(data)
            XCTAssertTrue(read.snapshot == expected)
            XCTAssertEqual(read.data(), data)
            var next = expected
            next.executionSegments.removeLast(38)
            next.planItems.removeAll()
            next.tasks.append(.init(id: "new", title: "新增", createdAt: date, updatedAt: date))
            try verify(V2SnapshotImage(next, reusing: read), next)
        }
        let invalid = Data(text.replacingCharacters(in: short, with: "},\nnull,\n{").utf8)
        XCTAssertThrowsError(try decoder.decode(V2AppSnapshot.self, from: invalid))
        XCTAssertThrowsError(try V2SnapshotImage.read(invalid))
    }

    func testHistoricalPlansReuseUntouchedPagesAndPreserveTheLastOccurrence() throws {
        var s = V2AppSnapshot.empty
        s.planItems = (0..<67).map {
            V2PlanItem(id: "plan-\($0)", date: date, taskID: nil, title: "计划 \($0)", note: "历史正文 \($0)")
        }
        let original = try V2SnapshotImage(s, reusing: nil)
        let pages = Set(original.blocks.filter { $0.data.range(of: Data("历史正文".utf8)) != nil }.map(ObjectIdentifier.init))
        XCTAssertEqual(pages.count, 3)
        s.tasks.append(.init(id: "other", title: "新任务", createdAt: date, updatedAt: date))
        let edited = try V2SnapshotImage(s, reusing: original)
        XCTAssertEqual(edited.blocks.filter { pages.contains(ObjectIdentifier($0)) }.count, 3)
        s.planItems[32].status = .completed
        let changed = try V2SnapshotImage(s, reusing: edited)
        XCTAssertEqual(changed.blocks.filter { pages.contains(ObjectIdentifier($0)) }.count, 2)
        try verify(changed, s)
        s.planItems.swapAt(31, 32)
        s.planItems.removeLast(2)
        let shrunk = try V2SnapshotImage(s, reusing: changed)
        try verify(shrunk, s)
        s.planItems.insert(s.planItems[0], at: 0)
        try verify(V2SnapshotImage(s, reusing: shrunk), s)
    }

    func testPartialLastPagesNeverReintroduceRemovedTasksExecutionsOrReceipts() throws {
        let value = try sample()
        let receipt = V2ScheduleReceipt(id: "r", requestID: "cr", summary: "回执", changes: [], createdAt: date)
        for (from, to) in [(2, 1), (32, 31), (34, 33), (98, 31), (33, 32), (1, 0)] {
            var s = V2AppSnapshot.empty
            s.tasks = Array(repeating: value.tasks[0], count: from)
            s.executionSegments = Array(repeating: value.executionSegments[0], count: from)
            s.planItems = Array(repeating: V2PlanItem(id: "p", date: date, taskID: nil, title: "计划"), count: from)
            s.scheduleReceipts = Array(repeating: receipt, count: from)
            let original = try V2SnapshotImage(s, reusing: nil)
            let reopened = try V2SnapshotImage.read(original.data())
            s.tasks.removeLast(from - to)
            s.executionSegments.removeLast(from - to)
            s.planItems.removeLast(from - to)
            s.scheduleReceipts.removeLast(from - to)
            for before in [original, reopened] {
                let saved = try V2SnapshotImage.read(V2SnapshotImage(s, reusing: before).data())
                XCTAssertEqual(saved.snapshot.tasks.count, to, "tasks \(from) → \(to)")
                XCTAssertEqual(saved.snapshot.executionSegments.count, to, "executions \(from) → \(to)")
                XCTAssertEqual(saved.snapshot.planItems.count, to, "plans \(from) → \(to)")
                XCTAssertEqual(saved.snapshot.scheduleReceipts.count, to, "receipts \(from) → \(to)")
            }
        }
    }

    func testUndoneAdditionStaysGoneAfterHostSaveAndRestart() throws {
        let e = try V2Engine.load(from: store)
        let a = try e.createTask(title: "保留 A", at: date)
        let r = try e.applyScheduleProposal(.init(summary: "临时新增", operations: [
            .init(kind: .createTask, title: "撤销 B", note: "")
        ]), requestID: "new-b", at: date)
        XCTAssertEqual(try readWholeFile().tasks.count, 2)
        try e.undoScheduleReceipt(id: r.id, at: date.addingTimeInterval(2))
        XCTAssertEqual(e.snapshot.tasks, [a])
        XCTAssertEqual(try readWholeFile().tasks.map(\.id), [a.id])
        try e.requestSideEffect(.taskReminders, at: date.addingTimeInterval(3))
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.snapshot.tasks.map(\.id), [a.id])
        XCTAssertEqual(reopened.snapshot.planItems, e.snapshot.planItems)
        XCTAssertEqual(reopened.snapshot.outbox, e.snapshot.outbox)
        XCTAssertEqual(reopened.snapshot.scheduleReceipts.last?.undoneAt, date.addingTimeInterval(2))
    }

    func testExplicitSnapshotMustMatchTheFileBeforeFirstCommit() throws {
        try store.save(sample())
        let stale = V2Engine(snapshot: try store.load(), store: store)
        let active = try V2Engine.load(from: store)
        _ = try active.createTask(title: "后来新增", at: date)
        let bytes = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try stale.persist())
        XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes)
        let current = V2Engine(snapshot: try store.load(), store: store)
        _ = try current.createTask(title: "基线一致可写", at: date)
        XCTAssertEqual(try readWholeFile().tasks.count, active.snapshot.tasks.count + 1)
    }

    func testFirstSaveUsesBaselineBeforeReconcilingOpenExecution() throws {
        var original = try sample()
        original.tasks[0].status = .paused
        original.executionSegments[0].endAt = nil
        original.executionSegments[0].endReason = nil
        for injected in [true, false] {
            try store.save(original)
            let engine = try injected ? V2Engine(snapshot: store.load(), store: store) : V2Engine.load(from: store)
            XCTAssertEqual(engine.snapshot.tasks[0].status, .active)
            try engine.persist()
            let saved = try readWholeFile()
            XCTAssertEqual(saved.tasks[0].status, .active)
            XCTAssertEqual(saved.executionSegments, original.executionSegments)
            _ = try engine.createTask(title: "继续修改", at: date)
            XCTAssertEqual(try readWholeFile().tasks.count, original.tasks.count + 1)
        }
        try store.save(original)
        let old = V2Engine(snapshot: try store.load(), store: store)
        try store.save(old.snapshot)
        let external = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try old.createTask(title: "不得覆盖已校正的外部版本", at: date))
        XCTAssertEqual(try Data(contentsOf: store.fileURL), external)
        XCTAssertEqual(old.revision, 0)
    }
}

extension V2IncrementalSnapshotTests {
    func testInPlaceEditWithRestoredModificationTimeCannotContaminateClonedPrefix() throws {
        try store.save(sample())
        let e = try V2Engine.load(from: store)
        try e.persist()
        let url = store.fileURL
        var before = stat()
        XCTAssertEqual(lstat(url.path, &before), 0)
        let old = try Data(contentsOf: url)
        let position = try XCTUnwrap(old.range(of: Data("任务 0".utf8))).lowerBound
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(position))
        try handle.write(contentsOf: Data("任务 X".utf8))
        try handle.close()
        let times = [before.st_atimespec, before.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, url.path, times, 0), 0)
        var after = stat()
        XCTAssertEqual(lstat(url.path, &after), 0)
        XCTAssertEqual(after.st_mtimespec.tv_nsec, before.st_mtimespec.tv_nsec)
        XCTAssertEqual(after.st_mtimespec.tv_sec, before.st_mtimespec.tv_sec)
        XCTAssertEqual(after.st_ino, before.st_ino)
        let external = try Data(contentsOf: url)
        XCTAssertEqual(external.count, old.count)
        XCTAssertNotEqual(external, old)
        XCTAssertThrowsError(try e.createTask(title: "过期提交", at: date))
        XCTAssertEqual(e.revision, 0)
        XCTAssertEqual(try Data(contentsOf: url), external)
    }

    func testOrdinaryOpenCanReadDuringStagingButAllWritersRespectTheLock() throws {
        let original = try sample()
        try store.save(original)
        let fd = open(folder.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        let temporary = folder.appendingPathComponent(".v2-snapshot.json.toughtrial-stage-" + UUID().uuidString)
        let other = folder.appendingPathComponent(".different.json.toughtrial-stage-" + UUID().uuidString)
        let ordinary = folder.appendingPathComponent(".v2-snapshot.json.toughtrial-stage-not-a-uuid")
        let link = folder.appendingPathComponent(".v2-snapshot.json.toughtrial-stage-" + UUID().uuidString)
        for file in [temporary, other, ordinary] { try Data("partial".utf8).write(to: file) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: ordinary)
        let reader = try V2Engine.load(from: store)
        XCTAssertTrue(reader.snapshot == original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertThrowsError(try reader.createTask(title: "并发写入", at: date))
        XCTAssertThrowsError(try store.save(.empty))
        XCTAssertTrue(try readWholeFile() == original)
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        XCTAssertTrue(try store.load() == original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        for url in [other, ordinary, link] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path)) }
        _ = try reader.createTask(title: "可重试", at: date)
        XCTAssertEqual(try readWholeFile().tasks.last?.title, "可重试")
    }

    func testMigrationRespectsWriterLockAndBacksUpOnlyTheActualSource() throws {
        var old = try sample()
        old.schemaVersion = 5
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = try V2JSONSnapshotStore.encodeForStorage(old)
        try source.write(to: store.fileURL)
        let backup = store.fileURL.appendingPathExtension("schema-5.backup")
        let fd = open(folder.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertEqual(try Data(contentsOf: store.fileURL), source)
        old.tasks[0].title = "迁移前的一次更新"
        let latest = try V2JSONSnapshotStore.encodeForStorage(old)
        try latest.write(to: store.fileURL, options: .atomic)
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        let loaded = try V2Engine.load(from: store)
        XCTAssertEqual(loaded.snapshot.tasks[0].title, old.tasks[0].title)
        XCTAssertEqual(try Data(contentsOf: backup), latest)
        _ = try loaded.createTask(title: "迁移后新增", at: date)
        XCTAssertEqual(try store.load().tasks.count, old.tasks.count + 1)
        XCTAssertEqual(try Data(contentsOf: backup), latest)
    }
}

extension V2IncrementalSnapshotTests {
    func testUnexpectedEmptyFileIsNotARecoveryOfAnAbsentFile() throws {
        let engine = try V2Engine.load(from: store)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: store.fileURL)
        XCTAssertThrowsError(try engine.createTask(title: "不可覆盖空文件", at: date))
        XCTAssertTrue(try Data(contentsOf: store.fileURL).isEmpty)
        XCTAssertEqual(engine.revision, 0)
    }

    func testRollingHistoryCachesOnlyMatchingVersionsIncludingWhenIDsRepeat() throws {
        var s = try sample()
        let template = try XCTUnwrap(s.scheduleDocumentState?.versions.first)
        var history = (0..<20).map { i -> V2ScheduleDocumentVersion in
            var v = template
            v.id = "version-\(i)"
            v.after.tasks[0].title = "版本 \(i)"
            return v
        }
        s.scheduleDocumentState?.versions = history
        let before = try V2SnapshotImage(s, reusing: nil)
        history.removeFirst()
        var last = template
        last.id = "version-20"
        s.scheduleDocumentState?.versions = history + [last]
        let rolled = try V2SnapshotImage(s, reusing: before)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let previousVersions = Set(before.blocks.filter {
            (try? decoder.decode(V2ScheduleDocumentVersion.self, from: $0.data)) != nil
        }.map(ObjectIdentifier.init))
        XCTAssertEqual(previousVersions.count, 20)
        XCTAssertEqual(rolled.blocks.filter { previousVersions.contains(ObjectIdentifier($0)) }.count, 19)

        last.id = history[1].id
        last.before.tasks[0].title = "相同标识和不同原文"
        history.append(last)
        s.scheduleDocumentState?.versions = history
        let after = try V2SnapshotImage(s, reusing: before)
        let whole = try decoder.decode(V2AppSnapshot.self, from: after.data())
        XCTAssertTrue(whole.scheduleDocumentState?.versions == history)
        XCTAssertEqual(whole.scheduleDocumentState?.versions.last?.before.tasks[0].title, "相同标识和不同原文")
        let ids = Set(before.blocks.filter { $0.data.count > 4096 }.map(ObjectIdentifier.init))
        XCTAssertGreaterThanOrEqual(after.blocks.filter { ids.contains(ObjectIdentifier($0)) }.count, 19)
    }

    func testRepeatedVersionIDsPreserveDistinctUnicodeSpellings() throws {
        var s = try sample()
        var first = try XCTUnwrap(s.scheduleDocumentState?.versions.first)
        first.before.tasks[0].title = "\u{E9}"
        var second = first
        second.before.tasks[0].title = "e\u{301}"
        let originals = [first, second]
        let spellings = originals.map { Array($0.before.tasks[0].title.utf8) }
        XCTAssertNotEqual(spellings[0], spellings[1])
        s.scheduleDocumentState?.versions = originals
        let initial = try V2SnapshotImage(s, reusing: nil)
        s.tasks[0].title = "无关编辑"
        let next = try V2SnapshotImage(s, reusing: initial)
        let decoded = try XCTUnwrap(V2SnapshotImage.read(next.data()).snapshot.scheduleDocumentState?.versions)
        XCTAssertEqual(decoded.map { Array($0.before.tasks[0].title.utf8) }, spellings)
    }
}
