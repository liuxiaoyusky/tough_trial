import XCTest
import ToughTrialV2Core

final class V2TaskActionTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_792_460_000)
    var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    func engine() -> V2Engine {
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = ["parent", "child", "other"].map { .init(id: $0, title: $0, createdAt: now, updatedAt: now) }
        return V2Engine(snapshot: snapshot)
    }

    func testCompletingSwitchedTaskKeepsClosedTimeAndLeavesCurrentTaskRunning() throws {
        let e = engine()
        let first = try e.startExecution(taskID: "child", title: "child", source: .normal, at: now)
        let other = try e.startExecution(taskID: "other", title: "other", source: .normal, at: now)
        let receipt = try e.setTaskCompletion(taskID: "child", completed: true, at: now.addingTimeInterval(30), calendar: calendar)
        XCTAssertEqual(e.snapshot.executionSegments.first { $0.id == first.id }?.endAt, now)
        XCTAssertNil(e.snapshot.executionSegments.first { $0.id == other.id }?.endAt)
        try e.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(40))
        XCTAssertNotEqual(e.snapshot.tasks.first { $0.id == "child" }?.status, .active)
        XCTAssertEqual(e.snapshot.executionSegments.first { $0.id == first.id }?.endAt, now)
    }

    func testOrdinaryCompletionKeepsPausedHistoryImmutableAndEndsSession() throws {
        let e = engine()
        let first = try e.startExecution(taskID: "child", title: "child", source: .normal, at: now)
        try e.pauseExecution(segmentID: first.id, at: now.addingTimeInterval(10))
        let closed = e.snapshot.executionSegments
        _ = try e.setTaskCompletion(taskID: "child", completed: true, at: now.addingTimeInterval(30), calendar: calendar)
        XCTAssertEqual(e.snapshot.executionSegments.first, closed.first)
        XCTAssertFalse(e.todaySnapshot(date: now, now: now.addingTimeInterval(31)).sessions.contains { $0.taskID == "child" })
    }

    func testTodayIsIdempotentAndDateEditCancelUndoKeepTaskIdentity() throws {
        let e = engine(), child = engine().snapshot.tasks[1]
        let receipt = try e.planTask(child, on: now, at: now, calendar: calendar)
        _ = try e.planTask(child, on: now, at: now, calendar: calendar)
        XCTAssertEqual(e.snapshot.planItems.count, 1)
        XCTAssertEqual(e.snapshot.tasks[1], child)
        XCTAssertTrue(e.snapshot.executionSegments.isEmpty)
        let plan = try XCTUnwrap(e.snapshot.planItems.first)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        let move = try e.planTask(child, on: tomorrow, replacing: plan, at: now, calendar: calendar)
        XCTAssertEqual(e.snapshot.planItems.first?.id, plan.id)
        XCTAssertEqual(e.snapshot.planItems.first?.date, calendar.startOfDay(for: tomorrow))
        try e.undoScheduleReceipt(id: move.id)
        XCTAssertEqual(e.snapshot.planItems.first, plan)
        let cancel = try e.applyScheduleProposal(.init(summary: "取消", operations: [.init(kind: .cancelPlanItem, targetID: plan.id)]), requestID: "cancel")
        XCTAssertEqual(e.snapshot.planItems.first?.status, .canceled)
        XCTAssertEqual(e.snapshot.tasks[1].id, child.id)
        try e.undoScheduleReceipt(id: cancel.id)
        try e.undoScheduleReceipt(id: receipt.id)
        XCTAssertTrue(e.snapshot.planItems.isEmpty)
    }

    func testAttachIsAtomicPreventsCyclesAndDoesNotRewriteUnchangedDescendants() throws {
        let e = engine(), tasks = e.snapshot.tasks
        let receipt = try e.attachTasks([tasks[1], tasks[2]], to: tasks[0], at: now.addingTimeInterval(1))
        XCTAssertEqual(e.snapshot.tasks.filter { $0.parentID == "parent" }.count, 2)
        XCTAssertEqual(V2GrowthTree.roots(in: e.snapshot.tasks).map(\.id), ["parent"])
        let before = e.snapshot
        XCTAssertThrowsError(try e.attachTasks([e.snapshot.tasks[0]], to: e.snapshot.tasks[1]))
        XCTAssertEqual(e.snapshot, before)
        _ = try e.applyScheduleProposal(.init(summary: "改标题", operations: [.init(kind: .updateTask, targetID: "parent", title: "new")]), requestID: "edit", at: now.addingTimeInterval(2))
        XCTAssertEqual(e.snapshot.tasks[1].updatedAt, now.addingTimeInterval(1))
        XCTAssertEqual(e.snapshot.tasks[2].updatedAt, now.addingTimeInterval(1))
        // Undo relationship against its unmodified children; parent title changes don't erase their identities.
        try e.undoScheduleReceipt(id: receipt.id)
        XCTAssertNil(e.snapshot.tasks[1].parentID)
        XCTAssertEqual(e.snapshot.tasks.map(\.id), tasks.map(\.id))
    }

    func testHistoryIncludesPriorDaysWithoutInventingTimeAndRepeatedCompletionKeepsTimestamp() throws {
        let e = engine()
        let prior = now.addingTimeInterval(-86400 * 40)
        let receipt = try e.setTaskCompletion(taskID: "child", completed: true, at: prior, calendar: calendar)
        _ = try e.setTaskCompletion(taskID: "child", completed: true, at: now, calendar: calendar)
        XCTAssertEqual(e.snapshot.tasks[1].completedAt, prior)
        let history = e.taskCompletionHistory(calendar: calendar)
        XCTAssertEqual(history.map(\.taskID), ["child"])
        XCTAssertEqual(history.first?.detail, "未记录用时")
        try e.undoScheduleReceipt(id: receipt.id)
        XCTAssertTrue(e.taskCompletionHistory().isEmpty)
    }

    func testNoOpEditDoesNotBumpUpdateTime() throws {
        let e = engine(), before = engine().snapshot.tasks
        _ = try e.applyScheduleProposal(.init(summary: "未改内容", operations: [.init(kind: .updateTask, targetID: "child", title: "child", note: "")]), requestID: "noop", at: now.addingTimeInterval(100))
        XCTAssertEqual(e.snapshot.tasks, before)
        let receipt = try e.updateTaskClassification(id: "child", title: "  child  ", note: "",
            kind: nil, expectedTask: before[1], at: now.addingTimeInterval(200))
        XCTAssertTrue(receipt.changes.isEmpty)
        XCTAssertEqual(e.snapshot.tasks, before)
    }

    func testEditorAndScheduleApplyTheSameDocumentFieldsAndUndo() throws {
        let manual = engine(), assistant = engine()
        let date = now.addingTimeInterval(60)
        let note = "第一段\n\n  第二段 "
        let original = manual.snapshot.tasks[1]
        let edited = try manual.updateTaskDocument(id: original.id, title: " 新标题 ", note: note,
            expectedTask: original, at: date)
        let proposal = V2ScheduleProposal(summary: "修改", operations: [
            .init(kind: .updateTask, targetID: original.id, title: " 新标题 ", note: note)
        ])
        let applied = try assistant.applyScheduleProposal(proposal, requestID: "document-edit", at: date)
        XCTAssertEqual(edited.changes, applied.changes)
        XCTAssertEqual(manual.snapshot.tasks[1].note, note)
        XCTAssertEqual(manual.snapshot.tasks, assistant.snapshot.tasks)
        XCTAssertEqual(try assistant.applyScheduleProposal(proposal, requestID: "document-edit"), applied)
        XCTAssertThrowsError(try manual.updateTaskDocument(id: original.id, title: "旧版", note: "", expectedTask: original))
        try manual.undoScheduleReceipt(id: edited.id)
        try assistant.undoScheduleReceipt(id: applied.id)
        XCTAssertEqual(manual.snapshot.tasks[1], original)
        XCTAssertEqual(manual.snapshot.tasks, assistant.snapshot.tasks)
    }

    func testCrossContextMovePreservesDeepAndWideBranchesAndHistory() throws {
        var snapshot = engine().snapshot
        let date = now.addingTimeInterval(60)
        snapshot.taskContexts = ["source", "destination"].map {
            .init(id: $0, title: $0, colorName: "blue", createdAt: now, updatedAt: now)
        }
        snapshot.tasks[0].contextID = "source"
        snapshot.tasks[2].contextID = "destination"
        for index in 0..<64 {
            let parentID = index > 0 && index < 32 ? "branch-\(index - 1)" : "parent"
            snapshot.tasks.append(.init(id: "branch-\(index)", contextID: "source", parentID: parentID,
                title: "Branch \(index)", status: index == 15 ? .archived : .notStarted,
                createdAt: now, updatedAt: now, archivedAt: index == 15 ? now : nil))
        }
        snapshot.planItems = [.init(id: "plan", date: calendar.startOfDay(for: now), taskID: "branch-31", title: "Plan")]
        snapshot.executionSegments = [.init(id: "closed", taskID: "branch-31", titleSnapshot: "Old title",
            startAt: now, endAt: date, endReason: .stopped, source: .normal, createdFromPlanItemID: "plan")]
        let branchIDs = ["parent"] + snapshot.tasks.dropFirst(3).map(\.id)
        XCTAssertEqual(V2GrowthTree.descendantIDs(of: "parent", in: snapshot.tasks), Set(branchIDs.dropFirst()))

        let manual = V2Engine(snapshot: snapshot)
        try manual.updateTask(id: "parent", title: "parent", note: "", parentID: "other",
            contextID: "destination", kind: nil, at: date)
        for growth in [true, false] {
            let e = V2Engine(snapshot: snapshot)
            let receipt = growth
                ? try e.moveGrowthTask(snapshot.tasks[0], to: snapshot.tasks[2], at: date)
                : try e.attachTasks([snapshot.tasks[0]], to: snapshot.tasks[2], at: date)
            let changedIDs = receipt.changes.map(\.entityID)
            XCTAssertEqual(changedIDs.count, branchIDs.count)
            XCTAssertEqual(Set(changedIDs), Set(branchIDs))
            XCTAssertEqual(changedIDs.first, "parent")
            if growth { XCTAssertEqual(changedIDs, branchIDs) }
            XCTAssertEqual(receipt.executionChanges, growth ? nil : [])
            XCTAssertEqual(e.snapshot.tasks[0].parentID, "other")
            for (current, original) in zip(e.snapshot.tasks.dropFirst(3), snapshot.tasks.dropFirst(3)) {
                var expected = original
                expected.contextID = "destination"
                expected.updatedAt = date
                XCTAssertEqual(current, expected)
            }
            XCTAssertEqual(e.snapshot.tasks[1], snapshot.tasks[1])
            if !growth { XCTAssertEqual(e.snapshot.tasks, manual.snapshot.tasks) }
            try e.undoScheduleReceipt(id: receipt.id, at: date)
            XCTAssertEqual(e.snapshot.tasks, snapshot.tasks)
            XCTAssertEqual(e.snapshot.planItems, snapshot.planItems)
            XCTAssertEqual(e.snapshot.executionSegments, snapshot.executionSegments)
        }
    }

    func testPlacementBatchUsesLatestHierarchyAndRollsBackNewCycle() throws {
        var snapshot = engine().snapshot
        snapshot.tasks[1].parentID = "parent"
        let e = V2Engine(snapshot: snapshot)
        let fails = V2ScheduleProposal(summary: "Cycle after the first change", operations: [
            .init(kind: .updateTask, targetID: "child", parentID: "other"),
            .init(kind: .updateTask, targetID: "other", parentID: "child")
        ])
        XCTAssertThrowsError(try e.applyScheduleProposal(fails, requestID: "cycle", expectedSnapshot: snapshot)) {
            XCTAssertEqual($0 as? V2EngineError, .taskHierarchyCycle)
        }
        XCTAssertEqual(e.snapshot, snapshot)
        let succeeds = V2ScheduleProposal(summary: "Reverse the branch", operations: [
            .init(kind: .updateTask, targetID: "child", clearParent: true),
            .init(kind: .updateTask, targetID: "parent", parentID: "child")
        ])
        let receipt = try e.applyScheduleProposal(succeeds, requestID: "reverse", at: now, expectedSnapshot: snapshot)
        XCTAssertEqual(receipt.changes.map(\.entityID), ["child", "parent"])
        XCTAssertNil(e.snapshot.tasks[1].parentID)
        XCTAssertEqual(e.snapshot.tasks[0].parentID, "child")
        try e.undoScheduleReceipt(id: receipt.id, at: now)
        XCTAssertEqual(e.snapshot.tasks, snapshot.tasks)
    }

    func testScheduleRejectsStaleDescendantMembershipInEitherSnapshot() throws {
        let original = engine().snapshot
        var changed = original
        changed.tasks.append(.init(id: "new-child", parentID: "parent", title: "New", createdAt: now, updatedAt: now))
        let proposal = V2ScheduleProposal(summary: "Move parent", operations: [
            .init(kind: .updateTask, targetID: "parent", parentID: "other")
        ])
        for (current, expected) in [(original, changed), (changed, original)] {
            let e = V2Engine(snapshot: current)
            XCTAssertThrowsError(try e.applyScheduleProposal(proposal, requestID: "stale", expectedSnapshot: expected)) {
                XCTAssertEqual($0 as? V2EngineError, .staleScheduleProposal("new-child"))
            }
            XCTAssertEqual(e.snapshot, current)
        }
    }

    func testArchiveTraversesArchivedNodesAndPreservesRoleSpecificDates() throws {
        var snapshot = engine().snapshot
        snapshot.tasks[1].parentID = "parent"
        snapshot.tasks[1].status = .archived
        snapshot.tasks[1].archivedAt = now
        snapshot.tasks[2].parentID = "child"
        let date = now.addingTimeInterval(60)
        let manual = V2Engine(snapshot: snapshot)
        try manual.archiveTask(id: "parent", at: date)
        XCTAssertEqual(manual.snapshot.tasks.map(\.archivedAt), [date, date, date])

        let assistant = V2Engine(snapshot: snapshot)
        let receipt = try assistant.applyScheduleProposal(.init(summary: "Archive branch", operations: [
            .init(kind: .archiveTask, targetID: "parent")
        ]), requestID: "archive", at: date)
        XCTAssertEqual(receipt.changes.map(\.entityID), ["parent", "other"])
        XCTAssertEqual(assistant.snapshot.tasks.map(\.archivedAt), [date, now, date])
        try assistant.undoScheduleReceipt(id: receipt.id, at: date)
        XCTAssertEqual(assistant.snapshot.tasks, snapshot.tasks)
    }

    func testProposalUndoKeepsNewDailyOccurrenceAndRemovesOnlyExplicitAdditions() throws {
        let first = engine()
        let rule = try first.createRecurringRule(title: "早餐", timeZoneIdentifier: "UTC", at: now)
        var initial = first.snapshot
        let existing = V2PlanItem(id: "prior", date: now, taskID: "other", title: "原计划")
        initial.planItems.append(existing)
        let e = V2Engine(snapshot: initial)
        let tomorrow = now.addingTimeInterval(86_400)
        let receipt = try e.applyScheduleProposal(.init(summary: "一起安排", operations: [
            .init(kind: .reschedulePlanItem, targetID: "prior", title: "改时间"),
            .init(kind: .updateTask, targetID: "other", note: "保留原编号"),
            .init(kind: .createTask, localID: "new", title: "第一版"),
            .init(kind: .updateTask, localID: "new", title: "最终版"),
            .init(kind: .completeTask, targetID: rule.taskID),
            .init(kind: .scheduleTask, localID: "new", day: "2026-12-14")
        ]), requestID: "mixed", at: tomorrow, calendar: calendar)
        let task = try XCTUnwrap(e.snapshot.tasks.last)
        let daily = try XCTUnwrap(e.dailyPlanItem(taskID: rule.taskID, at: tomorrow))
        let newPlan = try XCTUnwrap(e.snapshot.planItems.last)
        XCTAssertEqual(task.title, "最终版")
        XCTAssertEqual(newPlan.taskID, task.id)
        guard receipt.changes.count == 5 else { return XCTFail("应保留两个任务和三条计划的变动") }
        XCTAssertEqual(receipt.changes.map(\.entityID), ["other", task.id, "prior", daily.id, newPlan.id])
        XCTAssertNil(receipt.changes[1].beforeTask)
        XCTAssertEqual(receipt.changes[1].afterTask, task)
        XCTAssertEqual(receipt.changes[2].beforePlanItem, existing)
        XCTAssertNil(receipt.changes[4].beforePlanItem)
        var planned = daily
        planned.status = .planned
        XCTAssertEqual(daily.status, .completed)
        XCTAssertEqual(receipt.changes[3].beforePlanItem, planned)
        try e.undoScheduleReceipt(id: receipt.id, at: tomorrow)
        XCTAssertEqual(e.snapshot.tasks, initial.tasks)
        XCTAssertEqual(e.snapshot.planItems, initial.planItems + [planned])
    }

    func testReceiptsRejectAmbiguousTaskWritesAndUndoProtectsExecutionChanges() throws {
        var snapshot = engine().snapshot
        snapshot.tasks[1].parentID = "parent"
        var duplicate = snapshot.tasks[1]
        duplicate.title = "Duplicate child"
        snapshot.tasks.append(duplicate)
        let e = V2Engine(snapshot: snapshot)
        XCTAssertThrowsError(try e.applyScheduleProposal(.init(summary: "Edit ambiguous child", operations: [
            .init(kind: .updateTask, targetID: "child", title: "Edited")
        ]), requestID: "first-child", at: now, expectedSnapshot: snapshot))
        XCTAssertEqual(e.snapshot, snapshot)
        let receipt = try e.applyScheduleProposal(.init(summary: "Edit other", operations: [
            .init(kind: .updateTask, targetID: "other", title: "Edited")
        ]), requestID: "other", at: now, expectedSnapshot: snapshot)
        XCTAssertEqual(receipt.changes.map(\.beforeTask), [snapshot.tasks[2]])
        XCTAssertEqual(e.snapshot.tasks.last, duplicate)
        try e.undoScheduleReceipt(id: receipt.id, at: now)
        XCTAssertEqual(e.snapshot.tasks, snapshot.tasks)

        let first = V2ExecutionSegment(id: "same-id", taskID: "child", titleSnapshot: "First",
            startAt: now, endAt: now, endReason: .stopped, source: .normal)
        var second = first
        second.titleSnapshot = "Second"
        snapshot.tasks.removeLast()
        snapshot.executionSegments = [first, second]
        let withHistory = V2Engine(snapshot: snapshot)
        let historyReceipt = try withHistory.applyScheduleProposal(.init(summary: "Change title", operations: [
            .init(kind: .updateTask, targetID: "child", title: "Edited")
        ]), requestID: "duplicate-history", at: now)
        XCTAssertEqual(historyReceipt.executionChanges, [.init(before: first, after: second)])
        let beforeUndo = withHistory.snapshot
        XCTAssertThrowsError(try withHistory.undoScheduleReceipt(id: historyReceipt.id, at: now)) {
            XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptConflict(first.id))
        }
        XCTAssertEqual(withHistory.snapshot, beforeUndo)
    }

    func testLegacyUndoRequiresUniqueRowsBeforeRestoringTheSameIDInOrder() throws {
        var snapshot = engine().snapshot
        let child = snapshot.tasks[1]
        var duplicate = child
        duplicate.title = "Duplicate"
        snapshot.tasks.insert(duplicate, at: 2)
        var restoredChild = child
        restoredChild.title = "Restored"
        let receipt = V2ScheduleReceipt(id: "legacy", requestID: "legacy", summary: "Legacy receipt", changes: [
            .init(taskID: child.id, before: nil, after: child),
            .init(taskID: child.id, before: restoredChild, after: child)
        ], createdAt: now)
        snapshot.scheduleReceipts = [receipt]
        let e = V2Engine(snapshot: snapshot)
        XCTAssertThrowsError(try e.undoScheduleReceipt(id: receipt.id, at: now)) {
            XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptConflict(child.id))
        }
        XCTAssertEqual(e.snapshot, snapshot)
        snapshot.tasks.remove(at: 2)
        let unambiguous = V2Engine(snapshot: snapshot)
        try unambiguous.undoScheduleReceipt(id: receipt.id, at: now)
        XCTAssertEqual(unambiguous.snapshot.tasks, [snapshot.tasks[0], snapshot.tasks[2], restoredChild])
    }

    func testUndoStillRejectsAnUnrelatedDanglingHistoricalPlan() throws {
        let e = engine()
        let receipt = try e.setTaskCompletion(taskID: "child", completed: true, at: now, calendar: calendar)
        var legacy = e.snapshot
        legacy.planItems = [.init(id: "today", date: now, taskID: "other", title: "Today"),
                            .init(id: "old", date: now.addingTimeInterval(-86400), taskID: "missing", title: "Old")]
        let reopened = V2Engine(snapshot: legacy)
        let before = reopened.snapshot
        let revision = reopened.revision
        XCTAssertThrowsError(try reopened.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(1))) {
            XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptDanglingReference("old"))
        }
        XCTAssertEqual(reopened.snapshot, before)
        XCTAssertEqual(reopened.revision, revision)
    }

    func testUndoCannotRestoreAParentThatHasSinceBecomeADescendant() throws {
        var snapshot = engine().snapshot
        snapshot.tasks[1].parentID = "parent"
        let e = V2Engine(snapshot: snapshot)
        let detach = try e.attachTasks([snapshot.tasks[1]], to: nil, at: now)
        let move = try e.attachTasks([e.snapshot.tasks[0]], to: e.snapshot.tasks[1], at: now.addingTimeInterval(1))
        let beforeUndo = e.snapshot
        let revision = e.revision
        XCTAssertThrowsError(try e.undoScheduleReceipt(id: detach.id, at: now.addingTimeInterval(2))) {
            XCTAssertEqual($0 as? V2EngineError, .scheduleReceiptConflict("child"))
        }
        XCTAssertEqual(e.snapshot, beforeUndo)
        XCTAssertEqual(e.revision, revision)
        try e.undoScheduleReceipt(id: move.id, at: now.addingTimeInterval(3))
        try e.undoScheduleReceipt(id: detach.id, at: now.addingTimeInterval(4))
        XCTAssertEqual(e.snapshot.tasks, snapshot.tasks)
    }

    func testGrowthCompletionRejectsAmbiguousIDsWithoutChangingHistory() throws {
        var original = engine().snapshot
        original.planItems = [.init(id: "plan", date: now, taskID: "child", title: "Today")]
        original.executionSegments = [.init(id: "segment", taskID: "child", titleSnapshot: "First",
            startAt: now, endAt: now, endReason: .stopped, source: .normal)]
        for collection in ["tasks", "plans", "history"] {
            var snapshot = original
            switch collection {
            case "tasks": snapshot.tasks.append(original.tasks[1])
            case "plans": snapshot.planItems.append(original.planItems[0])
            default:
                var duplicate = original.executionSegments[0]
                duplicate.titleSnapshot = "Another session"
                snapshot.executionSegments.append(duplicate)
            }
            let e = V2Engine(snapshot: snapshot)
            XCTAssertThrowsError(try e.setGrowthTaskCompletion(snapshot.tasks[1], completed: true, at: now), collection)
            XCTAssertEqual(e.snapshot, snapshot, collection)
            XCTAssertEqual(e.revision, 0, collection)
        }
    }

    func testDailyStatusReceiptsKeepExecutionOrderAndExcludeNewTerminalMarker() throws {
        let setup = engine()
        let rule = try setup.createRecurringRule(title: "Daily", timeZoneIdentifier: "UTC", at: now, ruleID: "daily")
        var original = setup.snapshot
        let plan = try XCTUnwrap(original.planItems.first)
        original.executionSegments = ["z-open", "paused", "a-open"].map { id in
            .init(id: id, taskID: rule.taskID, titleSnapshot: "Daily", startAt: now,
                endAt: id == "paused" ? now : nil, endReason: id == "paused" ? .paused : nil,
                source: .normal, createdFromPlanItemID: plan.id)
        }
        let date = now.addingTimeInterval(60)
        for assistant in [false, true] {
            let e = V2Engine(snapshot: original, reconcileExecutions: false)
            let receipt = assistant
                ? try e.applyScheduleProposal(.init(summary: "Complete daily", operations: [
                    .init(kind: .completeTask, targetID: rule.taskID)
                ]), requestID: "daily-completion", at: date)
                : try e.setDailyPlanStatus(planItemID: plan.id, status: .completed, at: date)
            let closed = e.snapshot.executionSegments
            guard closed.count == 4 else { return XCTFail("Expected three original segments and one terminal marker") }
            let changes = [0, 2].map { index -> V2GrowthExecutionChange in
                let segment = original.executionSegments[index]
                var stopped = segment
                stopped.endAt = date
                stopped.endReason = .stopped
                XCTAssertEqual(closed[index], stopped)
                return .init(before: segment, after: stopped)
            }
            XCTAssertEqual(receipt.executionChanges, changes)
            XCTAssertEqual(closed[1], original.executionSegments[1])
            XCTAssertEqual(closed[3].logicalSessionID, closed[1].logicalSessionID)
            XCTAssertEqual(closed[3].createdFromPlanItemID, plan.id)
            XCTAssertEqual(closed[3].taskID, rule.taskID)
            XCTAssertEqual(closed[3].startAt, date)
            XCTAssertEqual(closed[3].endAt, date)
            XCTAssertEqual(closed[3].endReason, .stopped)
            try e.undoScheduleReceipt(id: receipt.id, at: date)
            XCTAssertEqual(e.snapshot.planItems, original.planItems)
            XCTAssertEqual(e.snapshot.executionSegments, closed)
            if !assistant {
                let noChangeToHistory = try e.setDailyPlanStatus(planItemID: plan.id, status: .completed, at: date)
                XCTAssertNil(noChangeToHistory.executionChanges)
            }
        }
    }
}
