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
    func ids(_ engine: V2Engine) -> [String] {
        engine.todaySnapshot(date: day, now: at(23), calendar: calendar).items.map(\.id)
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
