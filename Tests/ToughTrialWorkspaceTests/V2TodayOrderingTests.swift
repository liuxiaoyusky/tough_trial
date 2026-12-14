import XCTest
@testable import ToughTrialV2Core

final class V2TodayOrderingTests: XCTestCase {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        return calendar
    }
    var day: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 12))! }
    func at(_ hour: Int) -> Date { day.addingTimeInterval(Double(hour) * 3600) }

    func testLegacyTimerKeepsUniquePlanUntilThatIDIsAmbiguous() throws {
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: day, updatedAt: day) }
        snapshot.planItems = [.init(id: "shared", date: day, taskID: "a", title: "a")]
        snapshot.executionSegments = [.init(id: "history", taskID: nil, titleSnapshot: "先前的计时",
            startAt: at(8), endAt: at(9), endReason: .stopped, source: .normal, createdFromPlanItemID: "shared")]
        let engine = V2Engine(snapshot: snapshot)
        func durations() -> [TimeInterval] {
            engine.todaySnapshot(date: day, now: at(11), calendar: calendar).items
                .filter { $0.kind == .task && $0.planItemID == "shared" }.map(\.spentDuration)
        }
        XCTAssertEqual(durations(), [3600])
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.planItems.append(.init(id: "shared", date: day, taskID: "b", title: "b"))
        }
        XCTAssertEqual(durations(), [0, 0])
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.planItems.removeLast()
        }
        XCTAssertEqual(durations(), [3600])
    }

    func ids(_ engine: V2Engine) -> [String] {
        engine.todaySnapshot(date: day, now: at(23), calendar: calendar).items.map(\.id)
    }

    func testTaskPlanLookupTracksReassignmentReorderingFailedWritesAndUndo() throws {
        var value = V2AppSnapshot.empty
        value.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: day, updatedAt: day) }
        value.planItems = [
            .init(id: "p", date: day, taskID: "a", title: "移动"),
            .init(id: "q", date: day, taskID: "b", title: "不变"),
            .init(id: "r", date: day, taskID: "b", title: "已取消", status: .canceled)
        ]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = V2JSONSnapshotStore(fileURL: file)
        try store.save(value)
        let engine = try V2Engine.load(from: store)
        func compare() {
            for id in ["a", "b", "missing"] {
                XCTAssertEqual(engine.planItems(forTaskID: id), engine.snapshot.planItems.filter { $0.taskID == id })
            }
        }
        compare()
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.planItems[0].taskID = "b" }
        compare()
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.planItems.reverse() }
        compare()
        XCTAssertThrowsError(try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.planItems.removeAll()
            throw V2EngineError.blankTitle
        })
        compare()
        let receipt = try engine.setTaskCompletion(taskID: "b", completed: true, at: at(12), calendar: calendar)
        XCTAssertEqual(engine.planItems(forTaskID: "b").map(\.status), [.canceled, .completed, .completed])
        try engine.undoScheduleReceipt(id: receipt.id, at: at(13))
        compare()
        XCTAssertEqual(engine.planItems(forTaskID: "b").map(\.status), [.canceled, .planned, .planned])
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.planItems(forTaskID: "b"), engine.planItems(forTaskID: "b"))
        try reopened.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.planItems[1].taskID = "a" }
        let beforeFailure = engine.snapshot
        XCTAssertThrowsError(try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.planItems.removeFirst()
        }) { XCTAssertEqual($0 as? V2SnapshotStoreError, .fileChanged) }
        XCTAssertEqual(engine.snapshot, beforeFailure)
        compare()
        XCTAssertEqual(try V2Engine.load(from: store).planItems(forTaskID: "a"), reopened.planItems(forTaskID: "a"))
    }

    func testSameInstantSessionsKeepTheirOrderAcrossCacheRebuildAndReload() throws {
        var snapshot = V2AppSnapshot.empty
        let ids = ["d", "a", "c", "b", "e", "g", "f"]
        snapshot.executionSegments = ids.map { id in
            .init(id: "row-" + id, sessionID: id, taskID: nil, titleSnapshot: id, startAt: at(9),
                  endAt: at(10), endReason: .paused, source: .normal)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = V2JSONSnapshotStore(fileURL: file)
        for _ in 0..<2 {
            try store.save(snapshot)
            let engine = try V2Engine.load(from: store)
            let first = engine.todaySnapshot(date: day, now: at(12), calendar: calendar)
            XCTAssertEqual(first.sessions.map(\.id), ids.sorted())
            _ = engine.todaySnapshot(date: at(25), now: at(25), calendar: calendar)
            XCTAssertEqual(engine.todaySnapshot(date: day, now: at(12), calendar: calendar), first)
            snapshot.executionSegments.reverse()
        }
    }

    func testMidnightOffsetChangeKeepsNextDayExecutionOutOfTodayAndHistory() throws {
        var zone = calendar
        zone.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2018-11-04T03:00:00Z"))
        let next = start.addingTimeInterval(23 * 3600)
        var snapshot = V2AppSnapshot.empty
        snapshot.executionSegments = [start, next].enumerated().map { index, stamp in
            .init(id: "segment-\(index)", taskID: nil, titleSnapshot: "记录 \(index)", startAt: stamp,
                  endAt: stamp.addingTimeInterval(10), endReason: .stopped, source: .normal)
        }
        let engine = V2Engine(snapshot: snapshot)
        for (index, date) in [start, next].enumerated() {
            let today = engine.todaySnapshot(date: date, now: next.addingTimeInterval(1200), calendar: zone)
            XCTAssertEqual(today.items.map(\.title), ["记录 \(index)"])
            XCTAssertEqual(engine.executionSegments(on: date, calendar: zone).map(\.id), ["segment-\(index)"])
        }
    }

    func testCompletionAndUndoUseCurrentPositionsAfterReorderAndRejectNewDuplicateIDs() throws {
        var s = V2AppSnapshot.empty
        s.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: day, updatedAt: day) }
        s.planItems = ["a", "b"].map { .init(id: "p" + $0, date: day, taskID: $0, title: $0) }
        let engine = V2Engine(snapshot: s)
        let receipt = try engine.setTaskCompletion(taskID: "b", completed: true, at: at(2), calendar: calendar)
        XCTAssertEqual(engine.snapshot.planItems.last?.status, .completed)
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.tasks.reverse()
            $0.planItems.reverse()
        }
        try engine.undoScheduleReceipt(id: receipt.id, at: at(3))
        XCTAssertEqual(engine.snapshot.tasks, Array(s.tasks.reversed()))
        XCTAssertEqual(engine.snapshot.planItems, Array(s.planItems.reversed()))
        for duplicateTasks in [false, true] {
            try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next in
                if duplicateTasks { next.tasks[1].id = next.tasks[0].id }
                else { next.planItems[1].id = next.planItems[0].id }
            }
            let before = engine.snapshot
            XCTAssertThrowsError(try engine.setTaskCompletion(taskID: "b", completed: true, at: at(4), calendar: calendar))
            XCTAssertEqual(engine.snapshot, before)
            try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
                $0.tasks = Array(s.tasks.reversed())
                $0.planItems = Array(s.planItems.reversed())
            }
            let new = try engine.setTaskCompletion(taskID: "a", completed: true, at: at(5), calendar: calendar)
            XCTAssertEqual(engine.snapshot.tasks[1].status, .done)
            try engine.undoScheduleReceipt(id: new.id)
        }
    }

    func testCompletionKeepsClosedMarkersAfterPausedRowsWhenHistoryIsCached() throws {
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "a", title: "多段", createdAt: day, updatedAt: day)]
        s.executionSegments = [
            .init(id: "closed", sessionID: "stopped", taskID: "a", titleSnapshot: "多段",
                  startAt: at(2), endAt: at(3), endReason: .stopped, source: .normal),
            .init(id: "old", sessionID: "stopped", taskID: "a", titleSnapshot: "多段",
                  startAt: at(0), endAt: at(1), endReason: .paused, source: .normal),
            .init(id: "paused", sessionID: "pause", taskID: "a", titleSnapshot: "多段",
                  startAt: at(4), endAt: at(5), endReason: .paused, source: .normal)
        ]
        let engine = V2Engine(snapshot: s)
        _ = engine.todayPresentation(date: day, now: at(6), calendar: calendar)
        let receipt = try engine.setTaskCompletion(taskID: "a", completed: true, at: at(6), calendar: calendar)
        XCTAssertEqual(Array(engine.snapshot.executionSegments.prefix(3)), s.executionSegments)
        XCTAssertEqual(engine.snapshot.executionSegments.count, 4)
        XCTAssertEqual(engine.snapshot.executionSegments.last?.logicalSessionID, "pause")
        XCTAssertEqual(engine.snapshot.executionSegments.last?.endReason, .stopped)
        try engine.undoScheduleReceipt(id: receipt.id)
        XCTAssertEqual(engine.snapshot.executionSegments.count, 4)
        XCTAssertTrue(engine.todaySnapshot(date: day, now: at(7), calendar: calendar).sessions.isEmpty)
    }

    func testFinishedSessionsStayOutOfTheLiveIndexButCanStillBeResumedFromAnEarlierPause() throws {
        var s = V2AppSnapshot.empty
        s.executionSegments = [
            .init(id: "stop", sessionID: "old", taskID: nil, titleSnapshot: "历史",
                  startAt: at(2), endAt: at(3), endReason: .stopped, source: .normal),
            .init(id: "pause", sessionID: "old", taskID: nil, titleSnapshot: "历史",
                  startAt: at(0), endAt: at(1), endReason: .paused, source: .normal)
        ]
        let engine = V2Engine(snapshot: s)
        let range = day..<at(24)
        XCTAssertTrue(engine.executionsForDay(range).latest.isEmpty)
        XCTAssertEqual(engine.lifetimeDuration(taskID: nil, sessionID: "old", through: at(4)), 7200)
        XCTAssertThrowsError(try engine.resumeExecutionSession(sessionID: "old", at: at(4)))
        let resumed = try engine.resumeExecution(after: "pause", at: at(4))
        XCTAssertEqual(engine.executionsForDay(range).latest["old"]?.segment, resumed)
        XCTAssertEqual(engine.lifetimeDuration(taskID: nil, sessionID: "old", through: at(5)), 10800)
        let other = try engine.startExecution(taskID: nil, title: "另一个", source: .normal, at: at(5))
        XCTAssertEqual(engine.executionsForDay(range).latest.count, 2)
        XCTAssertEqual(engine.executionsForDay(range).latest[other.logicalSessionID]?.segment, other)
        XCTAssertEqual(engine.todaySnapshot(date: day, now: at(6), calendar: calendar),
                       V2Engine(snapshot: engine.snapshot).todaySnapshot(date: day, now: at(6), calendar: calendar))
    }

    func testWarmPauseResumeAndStopMatchFreshReadsIncludingSameInstantAndUnrelatedRunningTask() throws {
        let engine = V2Engine(snapshot: .empty)
        let a = try engine.createTask(title: "计时", at: day)
        let plan = try engine.addTaskToToday(taskID: a.id, date: day, calendar: calendar)
        func check(_ time: Date) {
            let warm = engine.todayPresentation(date: day, now: time, calendar: calendar)
            let fresh = V2Engine(snapshot: engine.snapshot, reconcileExecutions: false)
                .todayPresentation(date: day, now: time, calendar: calendar)
            XCTAssertEqual(warm.snapshot, fresh.snapshot)
            XCTAssertEqual(warm.todayTotals, fresh.todayTotals)
            XCTAssertEqual(warm.totals, fresh.totals)
            XCTAssertEqual(warm.openCount, fresh.openCount)
            XCTAssertEqual(warm.plans, fresh.plans)
        }
        check(day)
        let first = try engine.startExecution(taskID: a.id, title: "计时", source: .normal,
                                              at: at(1), createdFromPlanItemID: plan.id)
        _ = try engine.pauseExecutionSession(sessionID: first.logicalSessionID, at: at(2))
        check(at(2))
        let second = try engine.resumeExecutionSession(sessionID: first.logicalSessionID, at: at(2))
        _ = try engine.pauseExecution(segmentID: second.id, at: at(2))
        check(at(2))
        let other = try engine.startExecution(taskID: nil, title: "另一项", source: .zen, at: at(3))
        try engine.stopExecutionSession(sessionID: first.logicalSessionID, at: at(4))
        check(at(4))
        XCTAssertEqual(engine.openExecutionSegments(), [other])
        try engine.stopExecutionSession(sessionID: other.logicalSessionID, at: at(5))
        check(at(5))
        XCTAssertEqual(engine.lifetimeDuration(taskID: nil, sessionID: other.logicalSessionID, through: at(5)), 7200)
        let last = try engine.startExecution(taskID: a.id, title: "计时", source: .normal,
                                             at: at(23), createdFromPlanItemID: plan.id)
        _ = try engine.endExecution(segmentID: last.id, at: at(25))
        check(at(26))
        XCTAssertEqual(engine.lifetimeDuration(taskID: a.id, sessionID: last.logicalSessionID, through: at(26)), 10800)
    }

    func testWarmStartAndResumeUseFirstUsablePlanAndFirstSegmentWhenIDsRepeat() throws {
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "a", title: "可用", createdAt: day, updatedAt: day)]
        s.planItems = [
            .init(id: "p", date: day, taskID: "gone", title: "已取消", status: .canceled),
            .init(id: "p", date: day, taskID: "a", title: "可用")
        ]
        s.executionSegments = [
            .init(id: "s", sessionID: "first", taskID: "a", titleSnapshot: "可用", startAt: day,
                  endAt: at(1), endReason: .paused, source: .normal, createdFromPlanItemID: "p"),
            .init(id: "s", sessionID: "other", taskID: nil, titleSnapshot: "重复", startAt: at(1),
                  endAt: at(2), endReason: .stopped, source: .normal)
        ]
        let engine = V2Engine(snapshot: s)
        _ = engine.schedulePositions
        _ = engine.todaySnapshot(date: day, now: at(2), calendar: calendar)
        let resumed = try engine.resumeExecution(after: "s", at: at(3))
        XCTAssertEqual(resumed.logicalSessionID, "first")
        XCTAssertEqual(resumed.titleSnapshot, "可用")
        _ = try engine.endExecution(segmentID: resumed.id, at: at(4))
        let next = try engine.startExecution(taskID: "a", title: "", source: .normal, at: at(5), createdFromPlanItemID: "p")
        XCTAssertEqual(next.taskID, "a")
    }

    func testCompletionChecksDuplicateIDsAgainAfterReplacingOneExecution() throws {
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "task", title: "任务", createdAt: day, updatedAt: day)]
        s.executionSegments = ["first", "second"].map {
            .init(id: $0, taskID: "task", titleSnapshot: "记录", startAt: at(1), endAt: at(2), endReason: .stopped, source: .normal)
        }
        let engine = V2Engine(snapshot: s)
        _ = engine.todayPresentation(date: day, now: at(3), calendar: calendar)
        _ = try engine.setTaskCompletion(taskID: "task", completed: true, at: at(3), calendar: calendar)
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next in
            next.executionSegments[1].id = next.executionSegments[0].id
        }
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.setTaskCompletion(taskID: "task", completed: false, at: at(4), calendar: calendar))
        XCTAssertEqual(engine.snapshot, before)
    }

    func testTodayReusesClosedHistoryButResamplesOpenTimeAndRefreshesChangedFacts() throws {
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "a", title: "旧名", createdAt: at(-48), updatedAt: at(-48))]
        s.executionSegments = [.init(id: "past", taskID: "a", titleSnapshot: "旧名",
                                     startAt: at(-2), endAt: at(1), endReason: .stopped, source: .normal)]
        let engine = V2Engine(snapshot: s)
        func read(_ hour: Int) -> V2TodayPresentation {
            engine.todayPresentation(date: at(hour), now: at(hour), calendar: calendar)
        }
        XCTAssertEqual(read(2).todayTotals["a"], 3600)
        XCTAssertEqual(read(2).totals["a"], 10800)
        let timer = try engine.startExecution(taskID: "a", title: "进行中", source: .normal, at: at(3))
        XCTAssertEqual(read(4).openCount, 1)
        XCTAssertEqual(read(4).todayTotals["a"], 7200)
        XCTAssertEqual(read(6).todayTotals["a"], 14400)
        XCTAssertEqual(read(6).totals["a"], 21600)
        XCTAssertEqual(read(25).todayTotals["a"], 3600)
        XCTAssertEqual(read(4).todayTotals["a"], 7200)
        _ = try engine.endExecution(segmentID: timer.id, at: at(5))
        XCTAssertEqual(read(6).openCount, 0)
        XCTAssertEqual(read(6).todayTotals["a"], 10800)
        XCTAssertEqual(read(6).totals["a"], 18000)
        XCTAssertTrue(read(25).snapshot.items.isEmpty)
        _ = try engine.updateTaskDocument(id: "a", title: "新名", note: "", expectedTask: engine.snapshot.tasks[0], at: at(6))
        XCTAssertEqual(read(6).tasks["a"]?.title, "新名")
        XCTAssertEqual(read(6).snapshot.items.first?.title, "新名")
    }

    func testWarmTodayCrossesRuleMidnightInEitherDirectionAndTracksReplacedPlans() throws {
        let rule = V2RecurringRule(id: "west", taskID: "habit", timeZoneIdentifier: "America/Los_Angeles",
            createdAt: at(-48), versions: [.init(id: "v", effectiveDay: "2026-11-01", title: "阅读")])
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "habit", title: "模板", createdAt: day, updatedAt: day)]
        s.recurringRules = [rule]
        let west = try XCTUnwrap(rule.generatedPlanItem(at: at(16)))
        var fallback = west
        fallback.id = "fallback"
        fallback.dailyOccurrence?.timeZoneIdentifier = "invalid"
        s.planItems = [west, fallback]
        let engine = V2Engine(snapshot: s)
        func check(_ hour: Int, _ expected: [String], in zone: Calendar) {
            let date = at(hour)
            let warm = engine.todayPresentation(date: date, now: date, calendar: zone)
            let fresh = V2Engine(snapshot: engine.snapshot).todayPresentation(date: date, now: date, calendar: zone)
            XCTAssertEqual(warm.snapshot, fresh.snapshot)
            XCTAssertEqual(warm.plans, fresh.plans)
            XCTAssertEqual(Set(warm.snapshot.items.map(\.id)), Set(expected))
            XCTAssertEqual(engine.dailyTaskPresentation(at: date), engine.snapshot.dailyTaskPresentation(at: date))
        }
        check(15, [fallback.id], in: calendar)
        check(16, [west.id, fallback.id], in: calendar)
        check(15, [fallback.id], in: calendar)
        var pacific = calendar
        pacific.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        check(15, [], in: pacific)
        check(16, [west.id, fallback.id], in: calendar)
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.planItems[0].status = .canceled
            $0.planItems[1].title = "更新"
        }
        check(16, [fallback.id], in: calendar)
        XCTAssertEqual(engine.todaySnapshot(date: at(16), now: at(16), calendar: calendar).items.first?.title, "更新")
        XCTAssertTrue(engine.dailyTaskPresentation(at: at(16)).isEmpty)
    }

    func testDailyTaskRowsDoNotBorrowTimersFromAnotherTaskSharingThePlanID() throws {
        var seed = V2AppSnapshot.empty
        seed.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: day, updatedAt: day) }
        seed.recurringRules = seed.tasks.map {
            .init(id: "rule-\($0.id)", taskID: $0.id, createdAt: day,
                  versions: [.init(id: "v", effectiveDay: "2026-11-01", title: $0.title)])
        }
        var plans = try seed.recurringRules.map { try XCTUnwrap($0.generatedPlanItem(at: at(1))) }
        for i in plans.indices { plans[i].id = "shared" }
        seed.planItems = [plans[0]]
        seed.executionSegments = [.init(id: "paused", taskID: nil, titleSnapshot: "旧记录",
            startAt: at(1), endAt: at(2), endReason: .paused, source: .normal, createdFromPlanItemID: "shared")]
        let engine = V2Engine(snapshot: seed)
        func check(_ expected: [V2Task.Status], line: UInt = #line) {
            let date = at(4)
            _ = engine.todayPresentation(date: date, now: date, calendar: calendar)
            XCTAssertEqual(engine.dailyTaskPresentation(at: date).map(\.status), expected, line: line)
            XCTAssertEqual(engine.snapshot.dailyTaskPresentation(at: date).map(\.status), expected, line: line)
        }
        check([.paused])
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.planItems = plans }
        check([.notStarted, .notStarted])
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") {
            $0.executionSegments[0].taskID = "a"
            $0.executionSegments.append(.init(id: "running", taskID: "b", titleSnapshot: "b",
                startAt: at(3), source: .normal, createdFromPlanItemID: "shared"))
        }
        check([.paused, .active])
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.planItems.reverse() }
        check([.paused, .active])
    }

    func testDailyRowsHonorFirstRuleAndPlanAfterRuleReplacementAndReordering() throws {
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "t", title: "模板", createdAt: day, updatedAt: day)]
        s.recurringRules = ["a", "b"].map { id in
            V2RecurringRule(id: id, taskID: "t", createdAt: day,
                            versions: [.init(id: "v", effectiveDay: "2026-11-01", title: id)])
        }
        s.planItems = try s.recurringRules.map { try XCTUnwrap($0.generatedPlanItem(at: at(1))) }
        var duplicate = s.planItems[1]
        duplicate.title = "后来的同日记录"
        s.planItems.append(duplicate)
        let engine = V2Engine(snapshot: s)
        func check(_ title: String?) {
            let rows = engine.dailyTaskPresentation(at: at(1))
            XCTAssertEqual(rows.first?.title, title)
            XCTAssertEqual(rows, engine.snapshot.dailyTaskPresentation(at: at(1)))
        }
        check("a")
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.recurringRules.reverse() }
        check("b")
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.planItems.reverse() }
        check(duplicate.title)
        try engine.commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { $0.recurringRules.removeAll() }
        check("模板")
    }

    func testWarmTodayFindsOldSessionPlanAndDropsItAfterStop() throws {
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "t", title: "任务", createdAt: at(-48), updatedAt: day)]
        s.planItems = [.init(id: "p", date: at(-24), taskID: "t", title: "昨天")]
        let engine = V2Engine(snapshot: s)
        func read() -> V2TodayPresentation { engine.todayPresentation(date: day, now: at(3), calendar: calendar) }
        XCTAssertNil(read().plans["p"])
        let timer = try engine.startExecution(taskID: "t", title: "开始", source: .normal,
                                              at: at(1), createdFromPlanItemID: "p")
        XCTAssertEqual(read().plans["p"], s.planItems[0])
        _ = try engine.endExecution(segmentID: timer.id, at: at(2))
        XCTAssertNil(read().plans["p"])
    }

    func testOldPlansAndClosedSegmentsDoNotHideACrossZoneOccurrenceOrPausedSession() throws {
        let rule = V2RecurringRule(id: "daily", taskID: "habit", timeZoneIdentifier: "America/Los_Angeles",
            createdAt: at(-24 * 100), versions: [.init(id: "v", effectiveDay: "2026-08-01", title: "阅读")])
        let now = at(8)
        let daily = try XCTUnwrap(rule.generatedPlanItem(at: now))
        XCTAssertEqual(daily.dailyOccurrence?.localDay, "2026-11-11")
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "habit", title: "模板", createdAt: day, updatedAt: day),
                   .init(id: "normal", title: "普通", createdAt: day, updatedAt: day)]
        s.recurringRules = [rule]
        s.planItems = (1...90).compactMap { rule.generatedPlanItem(at: at(8 - 24 * $0)) }
        XCTAssertEqual(Set(s.planItems.map(\.id)).count, 90)
        s.planItems.append(daily)
        let stopped = V2ExecutionSegment(id: "stop", sessionID: "old", taskID: "normal",
            titleSnapshot: "结束", startAt: at(-24), endAt: at(-24), endReason: .stopped, source: .normal)
        let paused = V2ExecutionSegment(id: "pause", sessionID: "old", taskID: "normal",
            titleSnapshot: "暂停", startAt: at(-24), endAt: at(-24), endReason: .paused, source: .normal)
        let previous = V2ExecutionSegment(id: "past", sessionID: "habit-session", taskID: "habit",
            titleSnapshot: "阅读", startAt: at(-2), endAt: at(-1), endReason: .paused, source: .normal,
            createdFromPlanItemID: daily.id)
        let open = V2ExecutionSegment(id: "current", sessionID: "habit-session", taskID: "habit",
            titleSnapshot: "阅读", startAt: at(6), source: .normal, createdFromPlanItemID: daily.id)
        let unfinished = V2ExecutionSegment(id: "unfinished", taskID: "normal", titleSnapshot: "跨天暂停",
            startAt: at(-60), endAt: at(-59), endReason: .paused, source: .normal)
        for records in [[stopped, paused, previous, open, unfinished], [unfinished, open, previous, paused, stopped]] {
            s.executionSegments = records
            let engine = V2Engine(snapshot: s)
            let today = engine.todaySnapshot(date: now, now: now, calendar: calendar)
            XCTAssertEqual(today.items.map(\.id), [daily.id])
            XCTAssertEqual(today.items.first?.spentDuration, 3 * 3600)
            XCTAssertEqual(today.sessions.map(\.latestSegmentID), [open.id, unfinished.id])
            XCTAssertEqual(today.sessions.map(\.totalDuration), [2 * 3600, 0])
            XCTAssertEqual(engine.snapshot.dailyTaskPresentation(at: now).first?.status, .active)
            XCTAssertEqual(engine.dailyTaskPresentation(at: now), engine.snapshot.dailyTaskPresentation(at: now))
        }
    }

    func testCompletionTouchesOnlyMatchingPlansAndKeepsClosedHistoryThroughUndo() throws {
        var s = V2AppSnapshot.empty
        s.tasks = [.init(id: "a", title: "工作", status: .active, createdAt: day, updatedAt: day)]
        s.planItems = [
            .init(id: "old", date: at(-24), taskID: "a", title: "昨天"),
            .init(id: "p", date: day, taskID: "a", title: "上午"),
            .init(id: "cancel", date: day, taskID: "a", title: "不做", status: .canceled),
            .init(id: "q", date: at(15), taskID: "a", title: "下午"),
            .init(id: "future", date: at(24), taskID: "a", title: "明天")
        ]
        s.executionSegments = [
            .init(id: "pause", sessionID: "s", taskID: "a", titleSnapshot: "之前", startAt: at(-30),
                  endAt: at(-29), endReason: .paused, source: .normal),
            .init(id: "run", sessionID: "s", taskID: "a", titleSnapshot: "继续", startAt: at(11), source: .normal)
        ]
        let engine = V2Engine(snapshot: s)
        let receipt = try engine.setTaskCompletion(taskID: "a", completed: true, at: at(12), calendar: calendar)
        XCTAssertEqual(receipt.changes.map(\.entityID), ["a", "p", "q"])
        XCTAssertEqual(receipt.executionChanges?.map(\.before.id), ["run"])
        XCTAssertEqual(engine.snapshot.planItems.map(\.status), [.planned, .completed, .canceled, .completed, .planned])
        let closed = engine.snapshot.executionSegments
        XCTAssertEqual(closed.count, 2)
        XCTAssertEqual(closed.first, s.executionSegments.first)
        XCTAssertEqual(closed.last?.endAt, at(12))
        XCTAssertEqual(closed.last?.endReason, .stopped)
        try engine.undoScheduleReceipt(id: receipt.id, at: at(13))
        XCTAssertEqual(engine.snapshot.planItems, s.planItems)
        XCTAssertEqual(engine.snapshot.executionSegments, closed)
        XCTAssertEqual(engine.snapshot.tasks.first?.status, .paused)
    }

    func testUnlinkedTimeRequiresOneNonCanceledPlanAndClipsAtMidnight() {
        let segment = V2ExecutionSegment(id: "s", taskID: "a", titleSnapshot: "工作",
            startAt: at(-1), endAt: at(1), endReason: .stopped, source: .normal)
        var snapshot = V2AppSnapshot(planItems: [
            .init(id: "one", date: day, taskID: "a", title: "工作"),
            .init(id: "two", date: day, taskID: "a", title: "工作", status: .canceled),
            .init(id: "other", date: at(-1), taskID: "a", title: "昨天")
        ], executionSegments: [segment])
        func times() -> [TimeInterval] {
            V2Engine(snapshot: snapshot).todaySnapshot(date: day, now: at(2), calendar: calendar).items.map(\.spentDuration)
        }
        XCTAssertEqual(times(), [3600])
        snapshot.planItems[1].status = .planned
        XCTAssertEqual(times(), [0, 0])
        snapshot.executionSegments[0].createdFromPlanItemID = "two"
        XCTAssertEqual(times(), [0, 3600])
    }

    func testTimedPlansComeFirstIncludingMidnightAndCompleted() {
        let plans: [V2PlanItem] = [
            .init(id: "untimed-b", date: day, title: "读书"),
            .init(id: "evening", date: day, startAt: at(18), title: "晚间"),
            .init(id: "morning-b", date: day, startAt: at(9), title: "晨间二"),
            .init(id: "untimed-a", date: day, title: "早餐", status: .notCompleted),
            .init(id: "morning-a", date: day, startAt: at(9), title: "晨间一", status: .completed),
            .init(id: "midnight", date: day, startAt: day, title: "零点"),
            .init(id: "canceled", date: day, startAt: at(8), title: "取消", status: .canceled),
            .init(id: "tomorrow", date: at(24), startAt: at(25), title: "明天")
        ]
        let expected = ["midnight", "morning-a", "morning-b", "evening", "untimed-a", "untimed-b"]
        XCTAssertEqual(ids(V2Engine(snapshot: .init(planItems: plans))), expected)
        XCTAssertEqual(ids(V2Engine(snapshot: .init(planItems: plans.reversed()))), expected,
                       "Sync input order must not change the timeline")
    }

    func testCompletionRestoreAndReloadPreserveOrderAndFacts() throws {
        let engine = V2Engine()
        let untimed = try engine.quickInsertTodayTask(title: "读书", at: at(8), calendar: calendar)
        let late = try engine.quickInsertTodayTask(title: "18:00 散步", at: at(8), calendar: calendar)
        let early = try engine.quickInsertTodayTask(title: "09:00 早餐", at: at(8), calendar: calendar)
        let expected = [early.planItem.id, late.planItem.id, untimed.planItem.id]
        XCTAssertEqual(ids(engine), expected)
        _ = try engine.completeTask(id: early.task.id, at: at(10))
        XCTAssertEqual(ids(engine), expected)
        XCTAssertTrue(engine.todaySnapshot(date: day, now: at(10), calendar: calendar).items[0].isDone)
        _ = try engine.restoreTask(id: early.task.id, at: at(11))
        XCTAssertEqual(ids(engine), expected)
        let before = engine.snapshot
        let loaded = try JSONDecoder().decode(V2AppSnapshot.self, from: JSONEncoder().encode(before))
        XCTAssertEqual(ids(V2Engine(snapshot: loaded)), expected)
        XCTAssertEqual(engine.snapshot, before, "Reading the sorted timeline must not write data")
    }

    func testUnplannedExecutionUsesActualStartTime() throws {
        let engine = V2Engine(snapshot: .init(planItems: [
            .init(id: "untimed", date: day, title: "读书"),
            .init(id: "late", date: day, startAt: at(18), title: "散步")
        ]))
        let task = try engine.createTask(title: "临时工作", at: at(8))
        _ = try engine.startExecution(taskID: task.id, title: task.title, source: .normal, at: at(10))
        let items = engine.todaySnapshot(date: day, now: at(11), calendar: calendar).items
        XCTAssertEqual(items.map(\.title), ["临时工作", "散步", "读书"])
        XCTAssertEqual(items[0].plannedAt, at(10))
    }
}
