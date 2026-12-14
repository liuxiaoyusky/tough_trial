import XCTest
@testable import ToughTrialV2Core

final class V2AchievementCardTests: XCTestCase {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        return result
    }
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12))! }

    private func cards(_ snapshot: V2AppSnapshot) -> [V2AchievementCard] {
        V2AchievementCard.cards(in: snapshot, now: now, calendar: calendar)
    }

    func testEmptyArchiveShowsSixLockedCardsInOrder() {
        let result = cards(.empty)
        XCTAssertEqual(result.map(\.id), [.firstTask, .focus, .firstRecall, .sevenDays, .hundredTasks, .thirtyRecalls])
        XCTAssertEqual(result.map(\.goal), [1, 15, 1, 7, 100, 30])
        XCTAssertTrue(result.allSatisfy { !$0.isUnlocked && $0.progress == 0 })
    }

    func testCompletionAndUndoChangeOnlyTheDerivedCard() throws {
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = [.init(id: "a", title: "读书", createdAt: now, updatedAt: now)]
        let engine = V2Engine(snapshot: snapshot)
        let receipt = try engine.setTaskCompletion(taskID: "a", completed: true, at: now, calendar: calendar)
        let completed = engine.snapshot
        let revision = engine.workspaceRevision
        XCTAssertEqual(cards(completed).filter(\.isUnlocked).map(\.id), [.firstTask])
        XCTAssertEqual(engine.workspaceRevision, revision)
        XCTAssertEqual(engine.snapshot, completed)
        try engine.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(1))
        XCTAssertEqual(cards(engine.snapshot), cards(.empty))
    }

    func testHistoricalCompletionsDeduplicateAndCapAtTarget() {
        var snapshot = V2AppSnapshot.empty
        for i in 0..<99 {
            snapshot.tasks.append(.init(id: "t\(i)", title: "旧任务", status: .done, createdAt: now, updatedAt: now))
        }
        snapshot.tasks.append(snapshot.tasks[0])
        snapshot.tasks.append(.init(id: "archive", title: "已归档", status: .archived, createdAt: now, updatedAt: now))
        XCTAssertEqual(cards(snapshot).map(\.progress), [1, 0, 0, 0, 99, 0])
        for id in ["next", "last"] {
            snapshot.tasks.append(.init(id: id, title: "完成", status: .done, createdAt: now, updatedAt: now))
        }
        XCTAssertEqual(cards(snapshot).map(\.progress), [1, 0, 0, 0, 100, 0])
        XCTAssertEqual(cards(snapshot).filter(\.isUnlocked).map(\.id), [.firstTask, .hundredTasks])
    }

    func testDailyCompletionsCountOncePerOccurrenceAndFollowUndo() throws {
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        let engine = V2Engine(snapshot: .empty)
        let rule = try engine.createRecurringRule(title: "读书", at: yesterday)
        let first = try XCTUnwrap(engine.dailyPlanItem(taskID: rule.taskID, at: yesterday))
        try engine.setDailyPlanStatus(planItemID: first.id, status: .notCompleted, at: yesterday)
        XCTAssertEqual(cards(engine.snapshot), cards(.empty))
        try engine.setDailyPlanStatus(planItemID: first.id, status: .completed, at: yesterday)
        XCTAssertEqual(cards(engine.snapshot).filter(\.isUnlocked).map(\.id), [.firstTask])
        let next = try XCTUnwrap(engine.ensureDailyPlanItems(at: now).first)
        let receipt = try engine.setDailyPlanStatus(planItemID: next.id, status: .completed, at: now)
        try engine.setDailyPlanStatus(planItemID: next.id, status: .completed, at: now)
        XCTAssertEqual(cards(engine.snapshot).map(\.progress), [1, 0, 0, 0, 2, 0])
        var copy = engine.snapshot
        copy.planItems.append(copy.planItems[0])
        copy.planItems.append(.init(id: "ordinary", date: now, taskID: rule.taskID, title: "安排", status: .completed))
        XCTAssertEqual(cards(copy), cards(engine.snapshot))
        try engine.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(1))
        XCTAssertEqual(cards(engine.snapshot).map(\.progress), [1, 0, 0, 0, 1, 0])
    }

    func testOnlyOneValidClosedIntervalCanEarnTheFocusCard() {
        var snapshot = V2AppSnapshot.empty
        let start = now.addingTimeInterval(-7200)
        func segment(_ id: String, _ seconds: Double?) -> V2ExecutionSegment {
            .init(id: id, sessionID: "s", titleSnapshot: "专注", startAt: start,
                  endAt: seconds.map(start.addingTimeInterval), endReason: seconds == nil ? nil : .paused, source: .zen)
        }
        snapshot.executionSegments = [segment("open", nil), segment("future", 7201), segment("backwards", -1), segment("zero", 0)]
        XCTAssertEqual(cards(snapshot), cards(.empty))
        snapshot.executionSegments += [segment("a", 899), segment("b", 60)]
        XCTAssertEqual(cards(snapshot).map(\.progress), [0, 14, 0, 1, 0, 0])
        snapshot.executionSegments[4].endAt = start.addingTimeInterval(900)
        XCTAssertEqual(cards(snapshot).filter(\.isUnlocked).map(\.id), [.focus])
    }

    func testStartDaysUseLocalTimeAndNeedNotBeConsecutive() {
        var snapshot = V2AppSnapshot.empty
        let midnight = calendar.startOfDay(for: now)
        for (i, offset) in [-1, 0, -1_000, -3, -5, -7, -9, -11].enumerated() {
            let start = midnight.addingTimeInterval(Double(i < 3 ? offset : offset * 86_400))
            snapshot.executionSegments.append(.init(id: "s\(i)", titleSnapshot: "记录", startAt: start,
                endAt: start.addingTimeInterval(60), endReason: .stopped, source: .normal))
        }
        XCTAssertEqual(cards(snapshot).filter(\.isUnlocked).map(\.id), [.sevenDays])
        snapshot.executionSegments[7].id = "s6"
        XCTAssertEqual(cards(snapshot).map(\.progress), [0, 1, 0, 6, 0, 0])
    }

    func testHandwritingCountsButBlankAndRepeatedDaysDoNot() throws {
        var snapshot = V2AppSnapshot.empty
        func entry(_ id: String, _ days: Int, text: String = "", ink: Bool = false) -> V2RecallEntry {
            .init(id: id, date: now.addingTimeInterval(Double(-days * 86_400)), text: text,
                  hasHandwriting: ink, createdAt: now, updatedAt: now)
        }
        snapshot.recallEntries = [entry("blank", 50, text: " \n\t")]
        XCTAssertEqual(cards(snapshot), cards(.empty))
        snapshot.recallEntries += [entry("ink", 1, ink: true), entry("duplicate", 1, text: "同一天")]
        XCTAssertEqual(cards(snapshot).map(\.progress), [0, 0, 1, 0, 0, 1])
        for day in 2...30 { snapshot.recallEntries.append(entry("r\(day)", day * 2, text: "有收获")) }
        let data = try JSONEncoder().encode(snapshot)
        let reopened = try JSONDecoder().decode(V2AppSnapshot.self, from: data)
        XCTAssertEqual(cards(reopened).filter(\.isUnlocked).map(\.id), [.firstRecall, .thirtyRecalls])
        XCTAssertEqual(cards(reopened), cards(snapshot))
    }
}
