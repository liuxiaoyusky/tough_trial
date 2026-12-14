import XCTest
import ToughTrialV2Core

final class V2SingleExecutionTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_792_460_000)

    func testWarmSwitchIncludesPlanAndDayBoundariesAndReentrantCommit() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let day = calendar.startOfDay(for: t)
        let e = V2Engine()
        let a = try e.createTask(title: "A", at: day)
        let b = try e.createTask(title: "B", at: day)
        let plan = try e.addTaskToToday(taskID: a.id, date: day, calendar: calendar)
        func check(_ now: Date) {
            let fresh = V2Engine(snapshot: e.snapshot, reconcileExecutions: false)
            let x = e.todayPresentation(date: day, now: now, calendar: calendar)
            let y = fresh.todayPresentation(date: day, now: now, calendar: calendar)
            XCTAssertEqual(x.snapshot, y.snapshot)
            XCTAssertEqual(x.totals, y.totals)
            XCTAssertEqual(x.todayTotals, y.todayTotals)
            XCTAssertEqual(x.openCount, y.openCount)
            XCTAssertEqual(e.dailyTaskPresentation(at: now), fresh.dailyTaskPresentation(at: now))
        }
        check(day)
        let first = try e.startExecution(taskID: a.id, title: "A", source: .normal,
                                         at: day.addingTimeInterval(-10), createdFromPlanItemID: plan.id)
        check(day)
        _ = try e.startExecution(taskID: b.id, title: "B", source: .normal, at: day)
        check(day.addingTimeInterval(1))
        _ = try e.resumeExecutionSession(sessionID: first.logicalSessionID, at: day)
        check(day.addingTimeInterval(3))
        e.onCommandCommitted = { [weak e] _ in
            guard let e else { return }
            e.onCommandCommitted = nil
            do {
                let running = try XCTUnwrap(e.openExecutionSegments().first)
                _ = try e.pauseExecution(segmentID: running.id, at: day.addingTimeInterval(6))
            } catch { XCTFail("Nested pause failed: \(error)") }
        }
        _ = try e.startExecution(taskID: b.id, title: "B", source: .normal, at: day.addingTimeInterval(4))
        XCTAssertTrue(e.openExecutionSegments().isEmpty)
        check(day.addingTimeInterval(7))
    }

    func testSwitchResumeAndLifetimeMatchFreshProjectionAcrossReorderedHistory() throws {
        let e = V2Engine()
        let a = try e.createTask(title: "A", at: t)
        let b = try e.createTask(title: "B", at: t)
        let start = try e.startExecution(taskID: a.id, title: "A", source: .normal, at: t)
        func verify(_ seconds: Double, expectedA: Double, expectedB: Double) {
            let now = t.addingTimeInterval(seconds)
            let fresh = V2Engine(snapshot: e.snapshot, reconcileExecutions: false)
            XCTAssertEqual(e.todaySnapshot(date: now, now: now), fresh.todaySnapshot(date: now, now: now))
            XCTAssertEqual(e.openExecutionSegments(), fresh.openExecutionSegments())
            XCTAssertEqual(e.lifetimeDuration(taskID: a.id, sessionID: start.logicalSessionID, through: now), expectedA)
            XCTAssertEqual(e.lifetimeDuration(taskID: b.id, sessionID: "", through: now), expectedB)
        }
        verify(10, expectedA: 10, expectedB: 0)
        let second = try e.startExecution(taskID: b.id, title: "B", source: .normal, at: t.addingTimeInterval(10))
        verify(15, expectedA: 10, expectedB: 5)
        let before = e.snapshot
        XCTAssertThrowsError(try e.resumeExecutionSession(sessionID: start.logicalSessionID, at: t))
        XCTAssertEqual(e.snapshot, before)
        verify(17, expectedA: 10, expectedB: 7)
        let resumed = try e.resumeExecutionSession(sessionID: start.logicalSessionID, at: t.addingTimeInterval(20))
        verify(22, expectedA: 12, expectedB: 10)
        XCTAssertEqual(try e.resumeExecutionSession(sessionID: start.logicalSessionID, at: t.addingTimeInterval(22)), resumed)
        let reordered = V2Engine(snapshot: {
            var value = e.snapshot
            value.executionSegments.reverse()
            return value
        }())
        _ = reordered.todaySnapshot(date: t, now: t.addingTimeInterval(22))
        try reordered.stopExecutionSession(sessionID: start.logicalSessionID, at: t.addingTimeInterval(25))
        XCTAssertEqual(reordered.snapshot.executionSegments.first?.id, resumed.id)
        XCTAssertEqual(reordered.snapshot.executionSegments.first?.endAt, t.addingTimeInterval(25))
        XCTAssertEqual(reordered.snapshot.executionSegments.last?.endAt, t.addingTimeInterval(10))
        let again = try reordered.resumeExecutionSession(sessionID: second.logicalSessionID, at: t.addingTimeInterval(30))
        XCTAssertEqual(again.taskID, b.id)
        XCTAssertEqual(reordered.openExecutionSegments(), [again])
    }

    func testSwitchResumeAndIdempotentStart() throws {
        let e = V2Engine(snapshot: .empty)
        let a = try e.createTask(title: "A", at: t), b = try e.createTask(title: "B", at: t)
        let first = try e.startExecution(taskID: a.id, title: "A", source: .normal, at: t)
        let repeated = try e.startExecution(taskID: a.id, title: "A", source: .normal, at: t.addingTimeInterval(5))
        XCTAssertEqual(first.id, repeated.id)
        let second = try e.startExecution(taskID: b.id, title: "B", source: .normal, at: t.addingTimeInterval(10))
        XCTAssertEqual(e.openExecutionSegments().map(\.id), [second.id])
        XCTAssertEqual(e.snapshot.executionSegments.first?.endAt, second.startAt)
        XCTAssertEqual(e.snapshot.tasks.first?.status, .paused)
        let resumed = try e.resumeTaskExecution(taskID: a.id, at: t.addingTimeInterval(20))
        XCTAssertEqual(resumed.logicalSessionID, first.logicalSessionID)
        XCTAssertEqual(e.openExecutionSegments().map(\.id), [resumed.id])
        XCTAssertEqual(e.snapshot.executionSegments.first { $0.id == second.id }?.endAt, resumed.startAt)
        XCTAssertEqual(try e.resumeTaskExecution(taskID: a.id, at: t.addingTimeInterval(21)).id, resumed.id)
        try e.pauseExecution(segmentID: resumed.id, at: t.addingTimeInterval(30))
        XCTAssertTrue(e.openExecutionSegments().isEmpty)
    }
    func testFailedSwitchLeavesPriorRunningAndZenSharesRule() throws {
        let e = V2Engine(snapshot: .empty)
        let a = try e.createTask(title: "A", at: t)
        _ = try e.startExecution(taskID: a.id, title: "A", source: .normal, at: t)
        let before = e.snapshot
        XCTAssertThrowsError(try e.startExecution(taskID: "missing", title: "B", source: .normal, at: t.addingTimeInterval(10)))
        XCTAssertEqual(e.snapshot, before)
        XCTAssertThrowsError(try e.startExecution(taskID: nil, title: "Zen", source: .zen, at: t.addingTimeInterval(-1)))
        XCTAssertEqual(e.snapshot, before)
        let zen = try e.startExecution(taskID: nil, title: "Zen", source: .zen, at: t.addingTimeInterval(10))
        XCTAssertEqual(e.openExecutionSegments().map(\.id), [zen.id])
        XCTAssertEqual(e.snapshot.tasks.first?.status, .paused)
    }
    func testCompleteStopsCurrentWithoutStartingPausedTask() throws {
        let e = V2Engine(snapshot: .empty)
        let a = try e.createTask(title: "A", at: t), b = try e.createTask(title: "B", at: t)
        _ = try e.startExecution(taskID: a.id, title: "A", source: .normal, at: t)
        _ = try e.startExecution(taskID: b.id, title: "B", source: .normal, at: t.addingTimeInterval(10))
        _ = try e.completeTask(id: b.id, at: t.addingTimeInterval(20))
        XCTAssertTrue(e.openExecutionSegments().isEmpty)
        XCTAssertEqual(e.snapshot.tasks.first?.status, .paused)
        XCTAssertEqual(e.snapshot.tasks.last?.status, .done)
    }
    func testTodayCompletionStopsTimerAndCancelledPlanResumeLeavesCurrentUntouched() throws {
        let e = V2Engine(snapshot: .empty)
        let a = try e.quickInsertTodayTask(title: "A", at: t)
        let b = try e.quickInsertTodayTask(title: "B", at: t)
        let first = try e.startExecution(taskID: a.task.id, title: "A", source: .zen,
            at: t, createdFromPlanItemID: a.planItem.id)
        _ = try e.startExecution(taskID: b.task.id, title: "B", source: .normal,
            at: t.addingTimeInterval(10), createdFromPlanItemID: b.planItem.id)
        var imported = e.snapshot
        imported.planItems[0].status = .canceled
        let reopened = V2Engine(snapshot: imported)
        let before = reopened.snapshot
        XCTAssertThrowsError(try reopened.resumeExecution(after: first.id, at: t.addingTimeInterval(15)))
        XCTAssertEqual(reopened.snapshot, before)
        try reopened.completeTodayItem(planItemID: b.planItem.id, taskID: b.task.id, at: t.addingTimeInterval(20))
        XCTAssertTrue(reopened.openExecutionSegments().isEmpty)
        XCTAssertEqual(reopened.snapshot.planItems[1].status, .completed)
        XCTAssertEqual(reopened.snapshot.executionSegments.last?.endAt, t.addingTimeInterval(20))
    }
    func testLegacyConflictNeedsExplicitChoiceAndKeepsPastOverlap() throws {
        var snapshot = V2AppSnapshot.empty
        snapshot.executionSegments = [
            .init(id: "a", taskID: nil, titleSnapshot: "A", startAt: t, source: .normal),
            .init(id: "b", taskID: nil, titleSnapshot: "B", startAt: t.addingTimeInterval(10), source: .zen)
        ]
        let e = V2Engine(snapshot: snapshot)
        XCTAssertEqual(e.snapshot.executionSegments, snapshot.executionSegments)
        _ = e.todaySnapshot(date: t, now: t.addingTimeInterval(20))
        XCTAssertThrowsError(try e.startExecution(taskID: nil, title: "C", source: .normal, at: t.addingTimeInterval(20)))
        XCTAssertThrowsError(try e.resolveRunningExecutions(keeping: "a", expectedOpenIDs: ["a"], at: t.addingTimeInterval(20)))
        try e.resolveRunningExecutions(keeping: "b", expectedOpenIDs: ["a", "b"], at: t.addingTimeInterval(20))
        XCTAssertEqual(e.openExecutionSegments().map(\.id), ["b"])
        XCTAssertEqual(e.snapshot.executionSegments.first?.startAt, t)
        XCTAssertEqual(e.snapshot.executionSegments.first?.endAt, t.addingTimeInterval(20))
    }

}
