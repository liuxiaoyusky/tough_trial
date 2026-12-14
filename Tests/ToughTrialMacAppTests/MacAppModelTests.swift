import XCTest
import Combine
import AppKit
import ToughTrialV2Core
@testable import ToughTrialMac

@MainActor
final class MacAppModelTests: XCTestCase {
    func testTaskSearchMatchesOriginalRowsAndRejectsCancelledWork() async throws {
        let date = Date()
        var task = V2Task(id: "a", title: "École", note: "第二段\n正文", createdAt: date, updatedAt: date)
        var other = task
        other.title = "另一个任务"
        other.note = "ÉCOLE"
        other.status = .done
        var archived = task
        archived.status = .archived
        let rows = [task, archived, other]
        let query = MacTaskSearch(text: "e\u{301}cole", revision: 1)
        let matches = await query.matches(in: rows)
        XCTAssertEqual(matches, [task, other])
        let history = (0..<2051).map { i in
            V2Task(id: "duplicate", title: "任务 \(i)", note: i.isMultiple(of: 3) ? "École" : "",
                   status: i.isMultiple(of: 7) ? .archived : .notStarted, createdAt: date, updatedAt: date)
        }
        let found = await query.matches(in: history)
        XCTAssertEqual(found, history.filter { $0.status != .archived && !$0.note.isEmpty })
        let spanning = await MacTaskSearch(text: "le\n第二段", revision: 1).matches(in: rows)
        XCTAssertEqual(spanning, [task])
        let cancelled = Task { await query.matches(in: rows) }
        cancelled.cancel()
        let noResult = await cancelled.value
        XCTAssertNil(noResult)
        task.title = "已修改"
        let newer = MacTaskSearch(text: query.text, revision: 2)
        XCTAssertNotEqual(query, newer)
        let fresh = await newer.matches(in: [task, archived, other])
        XCTAssertEqual(fresh, [other])
    }

    func testWorkspaceStartsAtThePostMigrationRevision() throws {
        let dir = try directory()
        var history = V2AppSnapshot.empty
        history.explorationLegacyMigrationCompleted = false
        history.tasks = [V2Task(id: "existing", title: "原有任务", createdAt: .now, updatedAt: .now)]
        try V2JSONSnapshotStore(fileURL: dir.appendingPathComponent("v2-snapshot.json")).save(history)
        let model = try MacAppModel(directory: dir)
        defer { model.store.activityClassifier.cancel() }
        XCTAssertTrue(model.workspace.engine.snapshot.explorationLegacyMigrationCompleted)
        XCTAssertEqual(model.workspace.displayedTask(id: "existing")?.title, "原有任务")
        var publications = 0
        let observer = model.workspace.$tasks.dropFirst().sink { _ in publications += 1 }
        defer { observer.cancel() }
        model.workspace.refresh()
        XCTAssertEqual(publications, 0, "Opening completed the migration before the first list appeared")
    }

    func testAsyncOpeningSharesTheLoadedEngineAndRestoresTheEditorDraft() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = try MacAppModel(directory: dir)
        XCTAssertTrue(old.workspace.beginNew())
        old.workspace.updateText("已保存标题\n记录")
        XCTAssertTrue(old.workspace.save())
        old.workspace.updateText("未保存标题\n下一行")
        let closed = await old.shutdown()
        XCTAssertTrue(closed)

        let model = try await MacAppModel(opening: dir)
        XCTAssertTrue(model.workspace.engine === model.store.engine)
        XCTAssertEqual(model.store.engine.snapshot.tasks.first?.title, "已保存标题")
        XCTAssertEqual(model.workspace.draft?.text, "未保存标题\n下一行")
        XCTAssertTrue(model.workspace.save())
        let saved = await model.shutdown()
        XCTAssertTrue(saved)
        let reopened = try await MacAppModel(opening: dir)
        XCTAssertEqual(reopened.store.engine.snapshot.tasks.first?.title, "未保存标题")
        let finished = await reopened.shutdown()
        XCTAssertTrue(finished)
    }

    func testSameDayPlansWithOneIDHaveDistinctRowsAndKeepTheirOwnDailyDetails() throws {
        let now = Date()
        let day = String(ISO8601DateFormatter().string(from: now).prefix(10))
        let occurrence = V2DailyOccurrence(ruleID: "r", localDay: day, templateVersionID: "v",
                                           timeZoneIdentifier: "UTC", originalTitle: "每日 A", originalNote: "")
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: now, updatedAt: now) }
        snapshot.planItems = [
            .init(id: occurrence.planID, date: now, taskID: "a", title: "每日 A", dailyOccurrence: occurrence),
            .init(id: occurrence.planID, date: now, taskID: "b", title: "普通 B")
        ]
        let store = V2AppStore(engine: V2Engine(snapshot: snapshot))
        defer { store.activityClassifier.cancel() }
        store.refreshProjection(at: now)
        let rows = store.todayTimelineItems
        XCTAssertEqual(Set(rows.map(\.id)).count, 2)
        XCTAssertEqual(Set(rows.compactMap(\.planItemID)), [occurrence.planID])
        let daily = try XCTUnwrap(rows.first { $0.taskID == "a" })
        let ordinary = try XCTUnwrap(rows.first { $0.taskID == "b" })
        XCTAssertEqual(daily.dailyOccurrence, occurrence)
        XCTAssertEqual(daily.title, "每日 A")
        XCTAssertNil(ordinary.dailyOccurrence)
        let before = store.engine.snapshot
        for row in [daily, ordinary] {
            store.selectTodayItem(row)
            XCTAssertEqual(store.state.selectedTimelineItemID, row.id)
            store.completeTodayItem(row, at: now)
            XCTAssertTrue(store.errorMessage?.contains("重复") == true)
            XCTAssertEqual(store.engine.snapshot, before)
        }
        store.refreshProjection(at: now)
        XCTAssertEqual(store.todayTimelineItems.map(\.id), rows.map(\.id))
    }

    func testRunningPlanNeverHidesOrChargesAnotherTaskWithTheSamePlanID() throws {
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        let yesterday = start.addingTimeInterval(-60)
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: yesterday, updatedAt: yesterday) }
        snapshot.planItems = [
            .init(id: "p", date: start, taskID: "b", title: "今天 B"),
            .init(id: "p", date: yesterday, taskID: "a", title: "昨天 A")
        ]
        snapshot.executionSegments = [.init(id: "run", taskID: "a", titleSnapshot: "昨天 A",
                                             startAt: yesterday, source: .normal, createdFromPlanItemID: "p")]
        let store = V2AppStore(engine: V2Engine(snapshot: snapshot))
        defer { store.activityClassifier.cancel() }
        let date = start.addingTimeInterval(90)
        store.refreshProjection(at: date)
        let session = try XCTUnwrap(store.todayRunningSessions.first)
        XCTAssertEqual(session.taskID, "a")
        XCTAssertEqual(store.todayTimelineItems.map(\.taskID), ["b"])
        let rows = store.engine.todaySnapshot(date: date, now: date).items
        XCTAssertEqual(rows.first { $0.taskID == "b" }?.spentDuration, 0)
        XCTAssertEqual(rows.first { $0.taskID == "a" }?.spentDuration, 90)
        let before = store.engine.snapshot
        store.completeTodaySession(session, at: date)
        XCTAssertTrue(store.errorMessage?.contains("重复") == true)
        XCTAssertEqual(store.engine.snapshot, before)
    }

    func testRunningDailyCompletionFollowsBoundOccurrenceAcrossRuleMidnightAndUndo() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var device = utc
        device.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Hong_Kong"))
        let midnight = utc.startOfDay(for: Date())
        let start = midnight.addingTimeInterval(-30)
        let finish = midnight.addingTimeInterval(90)
        XCTAssertTrue(device.isDate(start, inSameDayAs: finish))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = V2JSONSnapshotStore(fileURL: folder.appendingPathComponent("snapshot.json"))
        let engine = try V2Engine.load(from: disk)
        let rule = try engine.createRecurringRule(title: "阅读", timeZoneIdentifier: "UTC", at: start)
        let prior = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: start))
        let segment = try engine.startExecution(taskID: rule.taskID, title: prior.title, source: .normal,
                                                at: start, createdFromPlanItemID: prior.id)
        _ = try engine.ensureDailyPlanItems(at: finish)
        let next = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: finish))
        XCTAssertNotEqual(prior.id, next.id)
        let store = V2AppStore(engine: engine, calendar: device)
        defer { store.activityClassifier.cancel() }
        store.refreshProjection(at: finish)
        let active = try XCTUnwrap(store.todayRunningSessions.first)
        XCTAssertEqual(active.planItemID, prior.id)
        XCTAssertEqual(store.todayTimelineItems.map(\.planItemID), [next.id])
        let bytes = try Data(contentsOf: disk.fileURL)
        store.completeTodaySession(active, at: start.addingTimeInterval(-1))
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(try Data(contentsOf: disk.fileURL), bytes)
        store.completeTodaySession(active, at: finish)
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.todayRunningSessions.isEmpty)
        XCTAssertEqual(engine.dailyPlanItem(id: prior.id)?.status, .completed)
        XCTAssertEqual(engine.dailyPlanItem(id: next.id), next)
        XCTAssertEqual(engine.snapshot.executionSegments.first?.id, segment.id)
        XCTAssertEqual(engine.snapshot.executionSegments.first?.endAt, finish)
        let receipt = try XCTUnwrap(store.completionUndoNotice)
        XCTAssertEqual(try V2Engine.load(from: disk).dailyPlanItem(id: prior.id)?.status, .completed)
        XCTAssertTrue(store.undoTaskChange(receiptID: receipt.id, at: finish.addingTimeInterval(1)))
        let reopened = try V2Engine.load(from: disk)
        XCTAssertEqual(reopened.dailyPlanItem(id: prior.id), prior)
        XCTAssertEqual(reopened.dailyPlanItem(id: next.id), next)
        XCTAssertEqual(reopened.snapshot.executionSegments.map(\.endAt), [finish])
    }

    func testTodayRefusesDuplicatePlanEvenWhenOnlyOneRowIsVisible() throws {
        let now = Date()
        let yesterday = now.addingTimeInterval(-86_400)
        let occurrence = V2DailyOccurrence(ruleID: "r", localDay: String(ISO8601DateFormatter().string(from: yesterday).prefix(10)), templateVersionID: "v",
                                           timeZoneIdentifier: "UTC", originalTitle: "A", originalNote: "")
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = ["a", "b"].map { .init(id: $0, title: $0, createdAt: yesterday, updatedAt: yesterday) }
        snapshot.planItems = [
            .init(id: occurrence.planID, date: now, taskID: "b", title: "今天 B"),
            .init(id: occurrence.planID, date: yesterday, taskID: "a", title: "以前 A", dailyOccurrence: occurrence)
        ]
        let store = V2AppStore(engine: V2Engine(snapshot: snapshot))
        defer { store.activityClassifier.cancel() }
        let item = try XCTUnwrap(store.todayTimelineItems.first)
        XCTAssertEqual(store.todayTimelineItems.map(\.taskID), ["b"])
        XCTAssertNil(store.dailyPlan(for: item))
        let before = store.engine.snapshot
        store.completeTodayItem(item, at: now)
        XCTAssertTrue(store.errorMessage?.contains("重复") == true)
        XCTAssertEqual(store.engine.snapshot, before)
        store.errorMessage = nil
        store.restoreTodayItem(item, at: now)
        XCTAssertTrue(store.errorMessage?.contains("重复") == true)
        XCTAssertEqual(store.engine.snapshot, before)
        store.errorMessage = nil
        store.startTodayItem(item, at: now)
        XCTAssertTrue(store.errorMessage?.contains("重复") == true)
        XCTAssertEqual(store.engine.snapshot, before)
    }

    func testDeepTaskDetailsAndTreeAgreeOnAncestorsOrderAndTime() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = (0..<10_000).map { index in
            V2Task(id: "d\(index)", parentID: index == 0 ? nil : "d\(index - 1)",
                   title: "第 \(index) 层", createdAt: date, updatedAt: date)
        }
        let leaf = try XCTUnwrap(snapshot.tasks.last)
        snapshot.executionSegments = [
            V2ExecutionSegment(id: "s", taskID: leaf.id, titleSnapshot: leaf.title,
                               startAt: date, endAt: date.addingTimeInterval(125), endReason: .stopped, source: .normal)
        ]
        let store = V2AppStore(engine: V2Engine(snapshot: snapshot))
        defer { store.activityClassifier.cancel() }
        let titles = try XCTUnwrap(store.ancestorTitles(of: leaf.id))
        XCTAssertEqual(titles, snapshot.tasks.dropLast().map(\.title))
        XCTAssertEqual(store.displayTask(id: leaf.id), leaf)
        XCTAssertEqual(store.presentationTotals[leaf.id], 125)
        let nodes = store.state.flattenTasks()
        XCTAssertEqual(nodes.map(\.id), snapshot.tasks.map(\.id))
        XCTAssertEqual(nodes.last?.spentMinutes, 2)
    }

    func testTaskDetailsStopAtMissingOrArchivedParentsAndRejectCycles() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func task(_ id: String, parent: String? = nil, status: V2Task.Status = .notStarted) -> V2Task {
            V2Task(id: id, parentID: parent, title: id, status: status, createdAt: date, updatedAt: date)
        }
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = [task("archived", status: .archived), task("child", parent: "archived"),
                          task("orphan", parent: "missing"), task("a", parent: "b"), task("b", parent: "a")]
        let store = V2AppStore(engine: V2Engine(snapshot: snapshot))
        defer { store.activityClassifier.cancel() }
        XCTAssertNil(store.displayTask(id: "archived"))
        XCTAssertNil(store.ancestorTitles(of: "missing"))
        XCTAssertNil(store.ancestorTitles(of: "a"))
        XCTAssertEqual(store.ancestorTitles(of: "child"), [])
        XCTAssertEqual(store.ancestorTitles(of: "orphan"), [])
        XCTAssertEqual(store.state.flattenTasks().map(\.id), ["child", "orphan"])
    }

    func testMetadataOnlyCommitsDoNotRebuildListsButTaskChangesStillAppear() throws {
        let now = Date()
        let engine = V2Engine()
        let task = try engine.quickInsertTodayTask(title: "待办", at: now).task
        let store = V2AppStore(engine: engine)
        var updates = 0
        let subscription = store.$state.dropFirst().sink { _ in updates += 1 }
        var counts: [Int] = []
        let pending = store.outboxCount.sink { counts.append($0) }
        defer { subscription.cancel(); pending.cancel() }

        let revision = engine.revision
        try engine.requestSideEffect(.taskReminders, at: now)
        let job = try XCTUnwrap(engine.snapshot.outbox.first { $0.kind == .taskReminders })
        try engine.finishOutboxJob(id: job.id, at: now)
        store.refreshCommittedChanges()
        store.updateClock(at: now)
        XCTAssertGreaterThan(engine.revision, revision)
        XCTAssertFalse(engine.snapshot.outbox.contains { $0.id == job.id })
        XCTAssertEqual(counts, [1, 0])
        XCTAssertEqual(updates, 0)

        let receipt = try engine.updateTaskDocument(id: task.id, title: "同步修改", note: "", expectedTask: task, at: now)
        store.refreshCommittedChanges()
        store.updateClock(at: now)
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(store.state.timelineItems.first { $0.taskID == task.id }?.title, "同步修改")
        try engine.undoScheduleReceipt(id: receipt.id, at: now)
        store.refreshCommittedChanges()
        XCTAssertEqual(store.state.timelineItems.first { $0.taskID == task.id }?.title, task.title)
        XCTAssertEqual(updates, 2)
    }

    func testClockDoesNotRepublishAnUnchangedWorkspace() async throws {
        let store = V2AppStore(engine: V2Engine())
        var updates = 0
        let subscription = store.$state.dropFirst().sink { _ in updates += 1 }
        let clock = Task { await store.runClock() }
        defer { clock.cancel(); subscription.cancel() }
        try await Task.sleep(for: .milliseconds(1250))
        XCTAssertEqual(updates, 0)
    }

    func testStartPublishesOnceAndClockOnlyRefreshesAtMidnightOrCommit() throws {
        let engine = V2Engine()
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let task = try engine.quickInsertTodayTask(title: "计时", at: now).task
        let store = V2AppStore(engine: engine)
        var updates = 0
        let subscription = store.$state.dropFirst().sink { _ in updates += 1 }
        defer { subscription.cancel() }
        store.startTodayItem(try XCTUnwrap(store.todayTimelineItems.first), at: now)
        store.refreshCommittedChanges()
        let session = try XCTUnwrap(store.todayRunningSessions.first)
        XCTAssertEqual(store.state.selectedTaskID, task.id)
        for offset in 1...60 { store.updateClock(at: now.addingTimeInterval(Double(offset))) }
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(session.elapsedSinceSample(at: now.addingTimeInterval(60)), 60)
        let nextDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        store.updateClock(at: nextDay)
        XCTAssertEqual(updates, 2)
        XCTAssertEqual(store.todayRunningSessions.first?.totalElapsedSeconds, 3600)
        try engine.pauseExecutionSession(sessionID: session.id, at: nextDay.addingTimeInterval(1))
        store.updateClock(at: nextDay.addingTimeInterval(2))
        XCTAssertEqual(updates, 3)
        let paused = try XCTUnwrap(store.state.activeSessions.first)
        XCTAssertEqual(paused.elapsedSinceSample(at: nextDay.addingTimeInterval(99)), 0)
        store.startZen(planItemID: session.planItemID, taskID: task.id, title: task.title, at: nextDay.addingTimeInterval(100))
        XCTAssertEqual(store.zenSession?.status, .running)
    }

    func testScheduleWindowUsesLocalDaysAndKeepsDisplayAndOverlapOrder() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let start = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 11, day: 1)))
        let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        XCTAssertEqual(end.timeIntervalSince(start), 25 * 3600)
        func item(_ id: String, _ date: Date, _ minute: Int? = nil) -> V2ScheduledTask {
            .init(id: id, title: id, detail: "", taskID: nil, date: date,
                  placement: minute.map { .timed(startMinute: $0, durationMinutes: 30) } ?? .allDay, isDone: false)
        }
        let items = [item("next", end, 50), item("b", start, 60), item("y", end.addingTimeInterval(-1)),
                     item("a", start.addingTimeInterval(3600), 60), item("z", start, 90), item("c", start),
                     item("previous", start.addingTimeInterval(-1)), item("earlier", start, 45)]
        let noon = start.addingTimeInterval(13 * 3600)
        let day = V2ScheduleWindow(items, dates: [noon], calendar: calendar)
        XCTAssertEqual(day.tasks(on: start).map(\.id), ["c", "y", "earlier", "a", "b", "z"])
        XCTAssertEqual(day.tasks(on: noon), day.tasks(on: start))
        XCTAssertTrue(day.tasks(on: end).isEmpty)
        XCTAssertEqual(day.timedTasks.map(\.id), ["b", "a", "z", "earlier"])
        XCTAssertEqual(day.overlapMetrics(for: items[1]).index, 2)
        XCTAssertEqual(day.overlapMetrics(for: items[1]).count, 3)
        XCTAssertEqual(day.overlapMetrics(for: items[4]).count, 1)
        let all = V2ScheduleWindow(items, calendar: calendar)
        XCTAssertEqual(all.tasks(on: end).map(\.id), ["next"])
        XCTAssertEqual(all.tasks(on: start), day.tasks(on: noon))
        XCTAssertEqual(all.overlapMetrics(for: items[1]).count, 3)
    }

    func testGrowthPresentationTracksRootOrderingEditsUndoAndArchive() throws {
        let now = Date()
        var input = V2AppSnapshot.empty
        input.tasks = [
            .init(id: "root", title: "起点", createdAt: now, updatedAt: now),
            .init(id: "b", parentID: "root", title: "后", createdAt: now, updatedAt: now),
            .init(id: "a", parentID: "root", title: "前", createdAt: now, updatedAt: now),
            .init(id: "leaf", parentID: "a", title: "叶子", createdAt: now, updatedAt: now),
            .init(id: "other", title: "另一棵树", createdAt: now, updatedAt: now, growth: .init(colorKey: "other"))
        ]
        let engine = V2Engine(snapshot: input)
        let tree = V2GrowthTreePresentation()
        func select(_ id: String) throws -> V2GrowthTreeLayout.Node {
            tree.update(engine, rootID: id)
            return tree.node(try XCTUnwrap(tree.root))
        }
        let first = try select("root")
        XCTAssertEqual(first.children.map(\.id), ["a", "b"])
        XCTAssertEqual(first.children.first?.children.first?.title, "叶子")
        XCTAssertEqual(try select("other").id, "other")
        XCTAssertEqual(try select("root"), first)
        let changed = try engine.updateTaskDocument(id: "a", title: "新标题", note: "", expectedTask: input.tasks[2])
        XCTAssertEqual(try select("root").children.first?.title, "新标题")
        try engine.undoScheduleReceipt(id: changed.id)
        XCTAssertEqual(try select("root"), first)
        try engine.archiveTask(id: "a")
        XCTAssertEqual(try select("root").children.map(\.id), ["b"])
    }

    func testRowAndReminderIndexFollowsTimersCompletionUndoAndDayChanges() throws {
        let now = Date()
        let engine = V2Engine()
        let pair = try engine.quickInsertTodayTask(title: "提醒", at: now)
        let store = V2AppStore(engine: engine)
        func eligible() -> [String] { store.planReminderItems(at: now).map(\.id) }
        XCTAssertEqual(eligible(), [pair.planItem.id])
        XCTAssertTrue(store.taskRows(at: now).planned.contains(pair.task.id))
        let otherDay = try XCTUnwrap(store.calendar.date(byAdding: .day, value: 1, to: now))
        XCTAssertTrue(store.planReminderItems(at: otherDay).isEmpty)
        XCTAssertFalse(store.taskRows(at: otherDay).planned.contains(pair.task.id))
        XCTAssertEqual(eligible(), [pair.planItem.id])
        let timer = try engine.startExecution(taskID: pair.task.id, title: pair.task.title, source: .normal,
                                              at: now, createdFromPlanItemID: pair.planItem.id)
        XCTAssertTrue(eligible().isEmpty)
        _ = try engine.endExecution(segmentID: timer.id, at: now)
        XCTAssertEqual(eligible(), [pair.planItem.id])
        let receipt = try engine.setTaskCompletion(taskID: pair.task.id, completed: true, at: now)
        XCTAssertTrue(eligible().isEmpty)
        XCTAssertTrue(store.taskRows(at: now).done.contains(pair.task.id))
        try engine.undoScheduleReceipt(id: receipt.id, at: now)
        XCTAssertEqual(eligible(), [pair.planItem.id])
        try engine.archiveTask(id: pair.task.id, at: now)
        XCTAssertTrue(eligible().isEmpty)
    }

    func testUnopenedTaskAndTimeViewsKeepTheirOwnCommittedSnapshot() throws {
        let now = Date()
        let engine = V2Engine()
        let pair = try engine.quickInsertTodayTask(title: "编辑前", note: "原文", at: now)
        let store = V2AppStore(engine: engine)
        let first = store.state
        let receipt = try XCTUnwrap(store.editTask(pair.task, title: "编辑后", note: "新正文", at: now))
        let edited = store.state
        XCTAssertTrue(store.undoTaskChange(receiptID: receipt.id, at: now))
        XCTAssertEqual(first.flattenTasks().first?.title, "编辑前")
        XCTAssertEqual(first.scheduledTasks.first?.title, "编辑前")
        XCTAssertEqual(edited.flattenTasks().first?.subtitle, "新正文")
        XCTAssertEqual(edited.scheduledTasks.first?.title, "编辑后")
        XCTAssertEqual(store.state.tasks, first.tasks)
        XCTAssertEqual(store.state.scheduledTasks, first.scheduledTasks)

        var copy = edited
        copy.tasks.removeAll()
        copy.scheduledTasks.removeAll()
        XCTAssertEqual(edited.tasks.count, 1)
        XCTAssertEqual(edited.scheduledTasks.count, 1)
        XCTAssertNotEqual(copy, edited)
    }

    func testClockGeneratesDailyPlanAtRuleMidnight() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = utc.startOfDay(for: Date()).addingTimeInterval(15 * 3600)
        let engine = V2Engine()
        let store = V2AppStore(engine: engine, calendar: utc)
        _ = try engine.createRecurringRule(title: "每天", note: "", timeZoneIdentifier: "Asia/Hong_Kong", at: now)
        store.updateClock(at: now)
        XCTAssertEqual(engine.snapshot.planItems.count, 1)
        store.updateClock(at: now.addingTimeInterval(3600))
        store.updateClock(at: now.addingTimeInterval(3601))
        XCTAssertEqual(engine.snapshot.planItems.count, 2)
        XCTAssertEqual(store.state.timelineItems.count, 1)
        XCTAssertEqual(store.state.timelineItems.first?.id, engine.snapshot.planItems.last?.id)
    }

    func testLargeWorkspaceProjectionAndIdleTicks() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43200)
        for n in [100, 300, 600, 1000] {
            var snapshot = V2AppSnapshot()
            for i in 0..<n {
                let date = now.addingTimeInterval(Double(i-n)-4000000)
                snapshot.tasks.append(.init(id: "task-\(i)", parentID: i % 5 == 0 ? nil : "task-\(i-i%5)",
                    title: "Task \(i)", createdAt: date, updatedAt: date))
            }
            for i in 0..<(3*n) {
                let t = now.addingTimeInterval(-86400-Double(i)*1200)
                snapshot.executionSegments.append(.init(id: "s-\(i)", taskID: snapshot.tasks[i%n].id,
                    titleSnapshot: "sample", startAt: t, endAt: t.addingTimeInterval(300), endReason: .stopped, source: .normal))
            }
            for i in 0..<(n == 100 ? 12 : 20) {
                snapshot.planItems.append(.init(id: "p-\(i)", date: now, taskID: snapshot.tasks[i].id, title: "example"))
            }
            let store = V2AppStore(engine: V2Engine(snapshot: snapshot))
            let times = (1...9).map { _ -> Double in
                let start = ProcessInfo.processInfo.systemUptime
                store.refreshProjection(at: now)
                return (ProcessInfo.processInfo.systemUptime - start) * 1000
            }
            let flat = store.state.flattenTasks()
            XCTAssertEqual(flat.map(\.id), snapshot.tasks.map(\.id))
            XCTAssertTrue(flat.allSatisfy { $0.spentMinutes == 15 })
            var updates = 0
            let subscription = store.$state.dropFirst().sink { _ in updates += 1 }
            let begin = ProcessInfo.processInfo.systemUptime
            for i in 1...1000 { store.updateClock(at: now.addingTimeInterval(Double(i))) }
            let elapsed = ProcessInfo.processInfo.systemUptime - begin
            subscription.cancel()
            XCTAssertEqual(updates, 0)
            print("Projection tasks=\(n) medianMS=\(times.sorted()[4]) idle1000MS=\(elapsed * 1000) updates=\(updates)")
        }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mac-app-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testTaskSurfacesShareOneEngineAndPersist() async throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        XCTAssertTrue(model.store.engine === model.workspace.engine)
        model.workspace.beginNew()
        model.workspace.updateText("跨页面任务\n正文不丢失", isComposing: false)
        XCTAssertTrue(model.workspace.save())
        await Task.yield()
        model.store.refreshProjection(at: Date())
        let task = try XCTUnwrap(model.store.engine.snapshot.tasks.first)
        XCTAssertEqual(model.store.state.flattenTasks().first?.title, "跨页面任务")
        XCTAssertNotNil(model.store.setTaskCompletion(taskID: task.id, completed: true))
        await Task.yield()
        model.workspace.refresh()
        XCTAssertEqual(model.workspace.tasks.first?.status, .done)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.workspace.tasks.first?.note, "正文不丢失")
        XCTAssertEqual(restored.workspace.tasks.first?.status, .done)
    }

    func testCaptureAndRecallSurviveNavigationAndRestart() throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        model.capture.draft = "本机记录：下午完成了验收"
        model.select(.recall)
        XCTAssertEqual(model.page, .recall)
        model.store.updateRecallText("今天完成了桌面验证。")
        model.select(.tasks)
        XCTAssertFalse(model.store.isRecallDirty)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.capture.state.latestEntries.first?.blocks.first?.text, "本机记录：下午完成了验收")
        XCTAssertEqual(restored.store.recallText, "今天完成了桌面验证。")
    }

    func testPendingNewTaskPreservedWithoutImplicitCreation() throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        model.workspace.beginNew()
        model.workspace.updateText("还没决定的草稿", isComposing: false)
        model.select(.assistant)
        XCTAssertTrue(model.store.engine.snapshot.tasks.isEmpty)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.workspace.draft?.text, "还没决定的草稿")
        XCTAssertTrue(restored.workspace.tasks.isEmpty)
    }

    func testFileAttachmentPersistsWithMacDirectory() throws {
        let url = try directory()
        let model = try MacAppModel(directory: url)
        let bytes = Data("Synthetic attachment".utf8)
        model.capture.attachFiles([V2PickedFile(data: bytes, fileName: "verification.txt", kind: .document)])
        XCTAssertNil(model.capture.issue)
        let asset = try XCTUnwrap(model.capture.state.assets.first)
        XCTAssertEqual(try model.capture.assets.data(for: asset), bytes)
        let restored = try MacAppModel(directory: url)
        XCTAssertEqual(restored.capture.state.latestEntries.first?.blocks.last?.assetID, asset.id)
        XCTAssertEqual(try restored.capture.assets.data(for: asset), bytes)
    }

    func testCorruptSnapshotRefusesToReplaceExistingFile() throws {
        let url = try directory()
        let original = Data("not-json".utf8)
        let file = url.appendingPathComponent("v2-snapshot.json")
        try original.write(to: file)
        XCTAssertThrowsError(try MacAppModel(directory: url))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
    func testShutdownFlushesComposerAndKeepsWindowOnFailure() async throws {
        let model = try MacAppModel(directory: directory())
        var flushed = 0
        model.assistant.flushVisibleDraft = { flushed += 1; return false }
        let rejected = await model.shutdown()
        XCTAssertFalse(rejected)
        XCTAssertEqual(flushed, 1)
        XCTAssertFalse(model.isShuttingDown)
        XCTAssertNotNil(model.closeIssue)
        model.assistant.flushVisibleDraft = { flushed += 1; return true }
        let accepted = await model.shutdown()
        XCTAssertTrue(accepted)
        XCTAssertEqual(flushed, 3)
    }

    func testPlanUsesSavedTextAndSourceNavigationPreservesNewDraft() throws {
        let model = try MacAppModel(directory: directory())
        model.workspace.beginNew()
        model.workspace.updateText("原始标题", isComposing: false)
        XCTAssertTrue(model.workspace.save())
        let id = try XCTUnwrap(model.workspace.selectedID)
        model.workspace.updateText("新标题\n新正文", isComposing: false)
        model.openTaskPlan(id)
        XCTAssertEqual(model.store.planningSourceTask?.title, "新标题")
        XCTAssertEqual(model.store.planningSourceTask?.subtitle, "新正文")
        model.workspace.beginNew()
        model.workspace.updateText("不能覆盖这个草稿", isComposing: false)
        model.select(.assistant)
        model.openSourceTask(id)
        XCTAssertEqual(model.page, .assistant)
        XCTAssertNotNil(model.closeIssue)
        XCTAssertEqual(model.workspace.draft?.text, "不能覆盖这个草稿")
    }

    func testSystemPanelsKeepTheirDelegate() {
        let appDelegate = MacAppDelegate()
        let panel = NSPanel()
        // NSWindowDelegate has no required methods.
        let panelDelegate = PanelDelegate()
        panel.identifier = NSUserInterfaceItemIdentifier("workspace")
        panel.delegate = panelDelegate
        appDelegate.observeMainWindow(panel)
        XCTAssertTrue(panel.delegate === panelDelegate)
        let window = NSWindow()
        window.identifier = NSUserInterfaceItemIdentifier("workspace")
        appDelegate.observeMainWindow(window)
        XCTAssertTrue(window.delegate === appDelegate)
    }

    private final class PanelDelegate: NSObject, NSWindowDelegate {}

}
