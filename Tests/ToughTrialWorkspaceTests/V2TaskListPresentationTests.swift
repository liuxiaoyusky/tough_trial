import XCTest
import ToughTrialV2Core

final class V2TaskListPresentationTests: XCTestCase {
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        return calendar
    }
    private func task(_ id: String, _ created: String, updated: String? = nil,
                      status: V2Task.Status = .notStarted) -> V2Task {
        V2Task(id: id, title: id, status: status, createdAt: date(created), updatedAt: date(updated ?? created))
    }

    func testNaturalDayBoundariesHaveNoOverlapsOrGaps() {
        let dates = ["2026-10-21T09:00:00+08:00", "2026-10-20T23:59:59+08:00",
                     "2026-10-19T23:59:59+08:00", "2026-10-15T00:00:00+08:00",
                     "2026-10-14T23:59:59+08:00", "2026-09-22T00:00:00+08:00",
                     "2026-09-21T23:59:59+08:00"]
        let tasks = dates.enumerated().map { task(String($0.offset), $0.element) }
        let sections = V2TaskListPresentation.sections(tasks: tasks.reversed(), now: date("2026-10-21T10:00:00+08:00"), calendar: calendar)
        XCTAssertEqual(sections.map(\.id), [.today, .yesterday, .lastWeek, .lastMonth, .older])
        XCTAssertEqual(sections.map { $0.tasks.map(\.id) }, [["0"], ["1"], ["2", "3"], ["4", "5"], ["6"]])
    }

    func testSwitchingSortMovesOldEditedTaskWithoutChangingSourceDatesOrOrder() {
        let tasks = [task("old", "2025-01-01T12:00:00Z", updated: "2026-10-21T08:00:00Z"),
                     task("new", "2026-10-20T12:00:00Z"), task("done", "2026-10-21T07:00:00Z", status: .done)]
        let original = tasks
        let now = date("2026-10-21T10:00:00Z")
        XCTAssertEqual(V2TaskListPresentation.sections(tasks: tasks, now: now, calendar: calendar).flatMap(\.tasks).map(\.id), ["new", "old"])
        let recent = V2TaskListPresentation.sections(tasks: tasks, sort: .updated, now: now, calendar: calendar)
        XCTAssertEqual(recent.flatMap(\.tasks).map(\.id), ["old", "new"])
        XCTAssertEqual(recent.first?.tasks.map(\.id), ["old"])
        XCTAssertEqual(tasks, original)
    }

    func testStatusFilterIncludesExecutionHistoryAndExcludesArchived() {
        let tasks = [task("pending", "2026-10-21T01:00:00Z"), task("resumed", "2026-10-21T02:00:00Z"),
                     task("paused", "2026-10-21T03:00:00Z", status: .paused), task("done", "2026-10-21T04:00:00Z", status: .done),
                     task("archived", "2026-10-21T05:00:00Z", status: .archived)]
        let now = date("2026-10-21T10:00:00Z")
        func ids(_ filter: V2TaskListFilter) -> [String] {
            V2TaskListPresentation.sections(tasks: tasks, filter: filter, startedTaskIDs: ["resumed", "done"], now: now, calendar: calendar).flatMap(\.tasks).map(\.id)
        }
        XCTAssertEqual(ids(.current), ["paused", "resumed", "pending"])
        XCTAssertEqual(ids(.inProgress), ["paused", "resumed"])
        XCTAssertEqual(ids(.notStarted), ["pending"])
        XCTAssertEqual(ids(.completed), ["done"])
        XCTAssertTrue(V2TaskListPresentation.sections(tasks: [], now: now).isEmpty)
    }

    func testMidnightDSTAndTimezoneUseCalendarDaysInsteadOf24HourDurations() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let tasks = [task("yesterday", "2026-11-01T00:01:00-07:00"), task("today", "2026-11-02T00:00:00-08:00")]
        let now = date("2026-11-02T00:02:00-08:00")
        XCTAssertEqual(V2TaskListPresentation.sections(tasks: tasks, now: now, calendar: calendar).map(\.id), [.today, .yesterday])
        let justBeforeMidnight = task("boundary", "2026-10-20T15:59:59Z")
        XCTAssertEqual(V2TaskListPresentation.sections(tasks: [justBeforeMidnight], now: date("2026-10-20T16:00:00Z"), calendar: self.calendar).first?.id, .yesterday)
        XCTAssertEqual(V2TaskListPresentation.sections(tasks: [justBeforeMidnight], now: date("2026-10-20T15:59:59Z"), calendar: self.calendar).first?.id, .today)
    }

    func testStableTiesAndHeldEditDate() {
        let a = task("a", "2026-10-20T01:00:00Z", updated: "2026-10-21T01:00:00Z")
        let b = task("b", "2026-10-20T01:00:00Z")
        let now = date("2026-10-21T10:00:00Z")
        XCTAssertEqual(V2TaskListPresentation.sections(tasks: [b, a], now: now, calendar: calendar).flatMap(\.tasks).map(\.id), ["a", "b"])
        let held = V2TaskListPresentation.sections(tasks: [a, b], sort: .updated, heldUpdate: ["a": date("2025-01-01T01:00:00Z")], now: now, calendar: calendar)
        XCTAssertEqual(held.flatMap(\.tasks).map(\.id), ["b", "a"])
        XCTAssertEqual(held.last?.id, .older)
        XCTAssertEqual(held.last?.tasks.first?.updatedAt, a.updatedAt)
    }
}
