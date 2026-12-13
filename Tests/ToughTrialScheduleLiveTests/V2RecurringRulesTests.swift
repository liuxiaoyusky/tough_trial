import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2RecurringRulesTests: XCTestCase {
    private func date(_ string: String) -> Date { ISO8601DateFormatter().date(from: string)! }

    func testGenerationUsesHKDayAndIsIdempotentIncludingCanceledOccurrence() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T15:59:00Z")
        let rule = try engine.createRecurringRule(title: "读书", note: "读三页", at: now, ruleID: "reading")
        let initial = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: now))
        XCTAssertEqual(initial.id, "daily:reading:2026-11-05")
        XCTAssertEqual(initial.date, date("2026-11-04T16:00:00Z"))
        XCTAssertEqual(initial.note, "读三页")
        var commits = 0
        engine.onCommandCommitted = { _ in commits += 1 }
        XCTAssertEqual(try engine.ensureDailyPlanItems(at: now.addingTimeInterval(20)), [])
        XCTAssertEqual(commits, 0)
        let next = try engine.ensureDailyPlanItems(at: date("2026-11-05T16:00:00Z"))
        XCTAssertEqual(next.map(\.id), ["daily:reading:2026-11-06"])
        XCTAssertEqual(engine.snapshot.tasks.count, 1)
        var snapshot = engine.snapshot
        snapshot.planItems[1].status = .canceled
        let restarted = V2Engine(snapshot: snapshot)
        XCTAssertTrue(try restarted.ensureDailyPlanItems(at: date("2026-11-05T18:00:00Z")).isEmpty)
        XCTAssertEqual(restarted.snapshot.planItems[1].status, .canceled)
        XCTAssertEqual(try engine.ensureDailyPlanItems(at: date("2026-11-08T04:00:00Z")).map(\.id), ["daily:reading:2026-11-08"])
        XCTAssertFalse(engine.snapshot.planItems.contains { $0.dailyOccurrence?.localDay == "2026-11-07" })
    }

    func testVersionsFreezeTodayAndPauseResumeTomorrowWithoutResurrection() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "运动", note: "十个蹲起", at: now)
        let initial = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: now))
        _ = try engine.editRecurringRule(id: rule.id, title: "每日运动", note: "任选一项", at: now)
        _ = try engine.setRecurringRulePaused(id: rule.id, paused: true, at: now.addingTimeInterval(1))
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: now), initial)
        XCTAssertTrue(try engine.ensureDailyPlanItems(at: date("2026-11-06T03:00:00Z")).isEmpty)
        XCTAssertTrue(engine.snapshot.dailyTaskPresentation(at: date("2026-11-06T03:00:00Z")).isEmpty)
        _ = try engine.setRecurringRulePaused(id: rule.id, paused: false, at: date("2026-11-06T03:00:00Z"))
        XCTAssertNil(engine.dailyPlanItem(taskID: rule.taskID, at: date("2026-11-06T03:00:00Z")))
        let tomorrow = try engine.ensureDailyPlanItems(at: date("2026-11-07T03:00:00Z"))
        XCTAssertEqual(tomorrow.first?.title, "每日运动")
        XCTAssertEqual(tomorrow.first?.note, "任选一项")
        _ = try engine.endRecurringRule(id: rule.id, at: date("2026-11-07T03:00:00Z"))
        XCTAssertThrowsError(try engine.setRecurringRulePaused(id: rule.id, paused: false))
        XCTAssertTrue(try engine.ensureDailyPlanItems(at: date("2026-11-08T03:00:00Z")).isEmpty)
        XCTAssertEqual(engine.snapshot.planItems.first { $0.id == initial.id }, initial)
    }

    func testTwoDevicesGenerateIdenticalInitialPayloadAndGregorianCalendar() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "补剂", at: now, ruleID: "supplements")
        let first = V2Engine(snapshot: engine.snapshot), second = V2Engine(snapshot: engine.snapshot)
        let lhs = try first.ensureDailyPlanItems(at: date("2026-11-06T00:01:00Z"))
        let rhs = try second.ensureDailyPlanItems(at: date("2026-11-06T15:59:59Z"))
        XCTAssertEqual(lhs, rhs)
        XCTAssertEqual(lhs.first?.note, .some(""))
        XCTAssertEqual(lhs.first, rule.generatedPlanItem(at: date("2026-11-06T11:00:00Z")))
        XCTAssertEqual(rule.calendar.identifier, .gregorian)
    }

    func testCompletionAndUndoOnlyAffectOccurrenceAndKeepClosedTimeFinal() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "读书", note: "三页", at: now)
        let plan = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: now))
        let segment = try engine.startExecution(taskID: rule.taskID, title: "读书", source: .zen, at: now)
        XCTAssertEqual(segment.createdFromPlanItemID, plan.id)
        let receipt = try engine.setTaskCompletion(taskID: rule.taskID, completed: true, at: now.addingTimeInterval(60))
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: now)?.status, .completed)
        XCTAssertEqual(engine.snapshot.tasks.first?.status, .notStarted)
        let finalized = engine.snapshot.executionSegments
        XCTAssertEqual(finalized.first?.endAt, now.addingTimeInterval(60))
        _ = try engine.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(65))
        XCTAssertEqual(engine.snapshot.executionSegments, finalized)
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: now)?.status, .planned)
        let skipped = try engine.setDailyPlanStatus(planItemID: plan.id, status: .notCompleted, at: now.addingTimeInterval(70))
        XCTAssertEqual(engine.snapshot.dailyTaskPresentation(at: now).first?.status, .done)
        _ = try engine.undoScheduleReceipt(id: skipped.id, at: now.addingTimeInterval(75))
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: now)?.status, .planned)
        _ = try engine.setTaskCompletion(taskID: rule.taskID, completed: true, at: now.addingTimeInterval(80))
        let tomorrow = date("2026-11-06T03:00:00Z")
        _ = try engine.ensureDailyPlanItems(at: tomorrow)
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: tomorrow)?.status, .planned)
        XCTAssertEqual(engine.snapshot.dailyTaskPresentation(at: tomorrow).first?.status, .notStarted)
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: now)?.status, .completed)
    }

    func testTaskResumeStartsTodayButExplicitHistoricalSessionKeepsItsPlan() throws {
        let engine = V2Engine()
        let yesterday = date("2026-11-05T03:00:00Z"), today = date("2026-11-06T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "运动", at: yesterday)
        let old = try engine.startExecution(taskID: rule.taskID, title: "运动", source: .normal, at: yesterday)
        let paused = try engine.pauseExecution(segmentID: old.id, at: yesterday.addingTimeInterval(50))
        let current = try engine.resumeTaskExecution(taskID: rule.taskID, at: today)
        XCTAssertNotEqual(current.logicalSessionID, old.logicalSessionID)
        XCTAssertEqual(current.createdFromPlanItemID, engine.dailyPlanItem(taskID: rule.taskID, at: today)?.id)
        _ = try engine.pauseExecution(segmentID: current.id, at: today.addingTimeInterval(20))
        let historical = try engine.resumeExecutionSession(sessionID: old.logicalSessionID, at: today.addingTimeInterval(30))
        XCTAssertEqual(historical.createdFromPlanItemID, old.createdFromPlanItemID)
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == paused.id }, paused)
        let newCurrent = try engine.startExecution(taskID: rule.taskID, title: "", source: .zen, at: today.addingTimeInterval(40))
        XCTAssertEqual(newCurrent.createdFromPlanItemID, current.createdFromPlanItemID)
        XCTAssertEqual(engine.openExecutionSegments().map(\.id), [newCurrent.id])
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == historical.id }?.endReason, .paused)
    }

    func testCompletingPausedTodayAddsTerminalMarkerWithoutRewritingYesterday() throws {
        let engine = V2Engine()
        let yesterday = date("2026-11-05T03:00:00Z"), today = date("2026-11-06T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "读书", at: yesterday)
        let old = try engine.startExecution(taskID: rule.taskID, title: "", source: .normal, at: yesterday)
        let oldPaused = try engine.pauseExecution(segmentID: old.id, at: yesterday.addingTimeInterval(10))
        let current = try engine.resumeTaskExecution(taskID: rule.taskID, at: today)
        let currentPaused = try engine.pauseExecution(segmentID: current.id, at: today.addingTimeInterval(15))
        let receipt = try engine.setTaskCompletion(taskID: rule.taskID, completed: true, at: today.addingTimeInterval(20))
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == old.id }, oldPaused)
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == current.id }, currentPaused)
        let terminal = try XCTUnwrap(engine.snapshot.executionSegments.last)
        XCTAssertEqual(terminal.logicalSessionID, current.logicalSessionID)
        XCTAssertEqual(terminal.endReason, .stopped)
        XCTAssertEqual(terminal.startAt, terminal.endAt)
        _ = try engine.undoScheduleReceipt(id: receipt.id, at: today.addingTimeInterval(25))
        XCTAssertEqual(engine.snapshot.executionSegments.last, terminal)
        XCTAssertFalse(engine.todaySnapshot(date: today, now: today.addingTimeInterval(25)).sessions.contains { $0.id == current.logicalSessionID })
    }

    func testAssistantAndAICompletionProduceUndoReceiptWithoutCompletingTemplate() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "早餐", at: now)
        let checkbox = try engine.toggleAssistantTaskCompletion(taskID: rule.taskID, planItemID: nil, at: now)
        XCTAssertEqual(checkbox.changes.first?.entityKind, .planItem)
        XCTAssertEqual(engine.snapshot.tasks.first?.status, .notStarted)
        _ = try engine.undoScheduleReceipt(id: checkbox.id, at: now)
        let segment = try engine.startExecution(taskID: rule.taskID, title: "", source: .normal, at: now)
        let receipt = try engine.applyScheduleProposal(.init(summary: "早餐完成", operations: [.init(kind: .completeTask, targetID: rule.taskID)]), requestID: "ai-breakfast", at: now.addingTimeInterval(5))
        XCTAssertEqual(receipt.changes.first?.entityKind, .planItem)
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == segment.id }?.endReason, .stopped)
        XCTAssertEqual(engine.snapshot.tasks.first?.status, .notStarted)
        _ = try engine.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(10))
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: now)?.status, .planned)
        _ = try engine.setGrowthTaskCompletion(engine.snapshot.dailyTaskPresentation(at: now)[0], completed: true, at: now.addingTimeInterval(15))
        XCTAssertEqual(engine.dailyPlanItem(taskID: rule.taskID, at: now)?.status, .completed)
    }

    func testTodayUsesOccurrenceTimeZoneAndPlanStatusRatherThanTemplate() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T16:01:00Z")
        let rule = try engine.createRecurringRule(title: "补剂", at: now)
        var utc = Calendar(identifier: .buddhist); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var state = engine.snapshot
        state.tasks[0].status = .done
        let imported = V2Engine(snapshot: state)
        XCTAssertEqual(imported.todaySnapshot(date: now, now: now, calendar: utc).items.count, 1)
        XCTAssertEqual(imported.todaySnapshot(date: now, now: now, calendar: utc).items.first?.isDone, false)
        let plan = try XCTUnwrap(imported.dailyPlanItem(taskID: rule.taskID, at: now))
        _ = try imported.setDailyPlanStatus(planItemID: plan.id, status: .completed, at: now)
        XCTAssertEqual(imported.todaySnapshot(date: now, now: now, calendar: utc).items.first?.isDone, true)
    }

    func testRestoreDoesNotStopRunningAndRepeatedCompletionDoesNotWriteOrTouchOtherDay() throws {
        let engine = V2Engine()
        let yesterday = date("2026-11-05T03:00:00Z"), today = date("2026-11-06T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "读书", at: yesterday)
        let old = try engine.startExecution(taskID: rule.taskID, title: "", source: .normal, at: yesterday)
        _ = try engine.pauseExecution(segmentID: old.id, at: yesterday.addingTimeInterval(10))
        let current = try engine.resumeTaskExecution(taskID: rule.taskID, at: today)
        let plan = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: today))
        let beforeReceipts = engine.snapshot.scheduleReceipts.count
        let noChange = try engine.setDailyPlanStatus(planItemID: plan.id, status: .planned, at: today.addingTimeInterval(5))
        XCTAssertTrue(noChange.changes.isEmpty)
        XCTAssertEqual(engine.snapshot.scheduleReceipts.count, beforeReceipts)
        XCTAssertEqual(engine.openExecutionSegments().map(\.id), [current.id])
        let receipt = try engine.setDailyPlanStatus(planItemID: plan.id, status: .completed, at: today.addingTimeInterval(10))
        let historic = try engine.resumeExecutionSession(sessionID: old.logicalSessionID, at: today.addingTimeInterval(15))
        var commits = 0
        engine.onCommandCommitted = { _ in commits += 1 }
        let repeated = try engine.setDailyPlanStatus(planItemID: plan.id, status: .completed, at: today.addingTimeInterval(20))
        XCTAssertEqual(repeated, receipt)
        XCTAssertEqual(commits, 0)
        XCTAssertEqual(engine.snapshot.scheduleReceipts.count, beforeReceipts + 1)
        XCTAssertEqual(engine.openExecutionSegments().map(\.id), [historic.id])
        let restore = try engine.setDailyPlanStatus(planItemID: plan.id, status: .planned, at: today.addingTimeInterval(25))
        XCTAssertFalse(restore.changes.isEmpty)
        XCTAssertEqual(engine.openExecutionSegments().map(\.id), [historic.id])
    }

    func testStoppingDailyPausedSessionKeepsFactAndCompletedInstanceCannotResume() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "读书", at: now)
        let segment = try engine.startExecution(taskID: rule.taskID, title: "", source: .zen, at: now)
        let paused = try engine.pauseExecution(segmentID: segment.id, at: now.addingTimeInterval(10))
        try engine.stopExecutionSession(sessionID: segment.logicalSessionID, at: now.addingTimeInterval(15))
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == segment.id }, paused)
        XCTAssertEqual(engine.snapshot.executionSegments.last?.endReason, .stopped)
        _ = try engine.setTaskCompletion(taskID: rule.taskID, completed: true, at: now.addingTimeInterval(20))
        XCTAssertThrowsError(try engine.resumeExecution(after: segment.id, at: now.addingTimeInterval(25)))
        XCTAssertThrowsError(try engine.startExecution(taskID: rule.taskID, title: "", source: .normal, at: now.addingTimeInterval(25)))
    }

    func testArchivedTemplateCannotCompleteRestoreOrStartAnExistingOccurrence() throws {
        for status: V2PlanItem.Status in [.planned, .completed] {
            let engine = V2Engine()
            let now = date("2026-11-05T03:00:00Z")
            let rule = try engine.createRecurringRule(title: "读书", at: now)
            let plan = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: now))
            if status == .completed { _ = try engine.setDailyPlanStatus(planItemID: plan.id, status: status, at: now) }
            try engine.archiveTask(id: rule.taskID, at: now.addingTimeInterval(1))
            let before = engine.snapshot
            XCTAssertThrowsError(try engine.completeTask(id: rule.taskID, at: now.addingTimeInterval(2)))
            XCTAssertThrowsError(try engine.restoreTask(id: rule.taskID, at: now.addingTimeInterval(2)))
            XCTAssertThrowsError(try engine.setDailyPlanStatus(planItemID: plan.id, status: .planned, at: now.addingTimeInterval(2)))
            XCTAssertThrowsError(try engine.setDailyPlanStatus(planItemID: plan.id, status: .completed, at: now.addingTimeInterval(2)))
            XCTAssertThrowsError(try engine.startExecution(taskID: rule.taskID, title: "", source: .zen, at: now.addingTimeInterval(2)))
            XCTAssertThrowsError(try engine.resumeTaskExecution(taskID: rule.taskID, at: now.addingTimeInterval(2)))
            XCTAssertEqual(engine.snapshot, before)
        }
    }

    func testGenericTitleAndBodyChangesExplainRuleManagementPath() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T03:00:00Z")
        let rule = try engine.createRecurringRule(title: "读书", note: "三页", at: now)
        let task = try XCTUnwrap(engine.snapshot.tasks.first)
        XCTAssertThrowsError(try engine.updateTask(id: task.id, title: "新标题", note: task.note, parentID: nil, contextID: nil, kind: task.kind, at: now))
        XCTAssertThrowsError(try engine.updateTaskClassification(id: task.id, title: task.title, note: "新正文", kind: task.kind, at: now))
        XCTAssertThrowsError(try engine.applyScheduleProposal(.init(summary: "修改", operations: [.init(kind: .updateTask, targetID: rule.taskID, title: "新标题")]), requestID: "edit-daily", at: now))
        _ = try engine.updateTaskClassification(id: task.id, title: task.title, note: task.note, kind: .commitment, at: now)
        XCTAssertEqual(engine.snapshot.tasks[0].kind, .commitment)
        XCTAssertEqual(engine.snapshot.recurringRules[0], rule)
    }
    func testGenericSchedulingCannotDuplicateOrMoveDailyOccurrence() throws {
        let engine = V2Engine()
        let now = date("2026-11-05T16:10:00Z") // HK Nov 6, UTC Nov 5.
        let rule = try engine.createRecurringRule(title: "读书", at: now, ruleID: "scheduling")
        let plan = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: now))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        for day in ["2026-11-06", "2026-11-07"] {
            let before = engine.snapshot
            XCTAssertThrowsError(try engine.applyScheduleProposal(.init(summary: "排期", operations: [.init(kind: .scheduleTask, targetID: rule.taskID, day: day)]), requestID: "duplicate-" + day, at: now, calendar: utc))
            XCTAssertEqual(engine.snapshot, before)
        }
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.applyScheduleProposal(.init(summary: "改日期", operations: [.init(kind: .reschedulePlanItem, targetID: plan.id, day: "2026-11-07")]), requestID: "move-daily", at: now, calendar: utc))
        XCTAssertEqual(engine.snapshot, before)
        _ = try engine.applyScheduleProposal(.init(summary: "今天晚些读", operations: [.init(kind: .reschedulePlanItem, targetID: plan.id, title: "今晚读三页", startMinute: 20 * 60)]), requestID: "edit-daily-time", at: now, calendar: utc)
        let edited = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: now))
        XCTAssertEqual(edited.id, plan.id)
        XCTAssertEqual(edited.date, plan.date)
        XCTAssertEqual(edited.dailyOccurrence, plan.dailyOccurrence)
        XCTAssertEqual(edited.startAt, date("2026-11-06T12:00:00Z"))
        XCTAssertEqual(edited.title, "今晚读三页")
        XCTAssertNoThrow(try V2ScheduleMarkdown.validate(engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")))
        _ = try engine.applyScheduleProposal(.init(summary: "取消今天", operations: [.init(kind: .cancelPlanItem, targetID: plan.id)]), requestID: "cancel-daily", at: now, calendar: utc)
        XCTAssertTrue(try engine.ensureDailyPlanItems(at: now).isEmpty)
        XCTAssertEqual(engine.snapshot.planItems.count, 1)
        XCTAssertEqual(engine.snapshot.planItems.first?.status, .canceled)
    }

}
