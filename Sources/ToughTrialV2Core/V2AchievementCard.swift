import Foundation

/// A read-only view of saved work. There is no separate unlock ledger to migrate or sync.
public struct V2AchievementCard: Identifiable, Equatable, Sendable {
    public enum ID: String, Sendable {
        case firstTask, focus, firstRecall, sevenDays, hundredTasks, thirtyRecalls
    }

    public let id: ID
    public let progress: Int
    public let goal: Int
    public var isUnlocked: Bool { progress == goal }

    private init(_ id: ID, _ value: Int, _ goal: Int) {
        self.id = id
        self.progress = min(value, goal)
        self.goal = goal
    }

    public static func cards(in snapshot: V2AppSnapshot, now: Date = Date(), calendar: Calendar = .current) -> [Self] {
        var completed = Set<String>()
        for task in snapshot.tasks where task.status == .done {
            completed.insert(task.id)
            if completed.count == 100 { break }
        }

        // A daily completion belongs to that day's plan. Its reusable task stays open.
        var daily = Set<String>()
        if completed.count < 100 {
            for plan in snapshot.planItems where plan.status == .completed && plan.date <= now {
                guard let occurrence = plan.dailyOccurrence, plan.id == occurrence.planID else { continue }
                daily.insert(plan.id)
                if completed.count + daily.count == 100 { break }
            }
        }
        let finished = completed.count + daily.count

        var longest: TimeInterval = 0
        var days = Set<Date>()
        var segments = Set<String>()
        var day: DateInterval?
        snapshot.executionSegments.withUnsafeBufferPointer { rows in
            for i in rows.indices {
                let start = rows[i].startAt
                guard let end = rows[i].endAt, end <= now, end > start else { continue }
                longest = max(longest, end.timeIntervalSince(start))
                if days.count < 7 && segments.insert(rows[i].id).inserted {
                    if let day, day.start <= start && start < day.end { continue }
                    day = calendar.dateInterval(of: .day, for: start)
                    days.insert(day?.start ?? calendar.startOfDay(for: start))
                }
                if days.count == 7 && longest >= 15 * 60 { break }
            }
        }

        var pages = Set<Date>()
        for entry in snapshot.recallEntries {
            guard entry.hasHandwriting || entry.text.contains(where: { !$0.isWhitespace }) else { continue }
            pages.insert(calendar.startOfDay(for: entry.date))
            if pages.count == 30 { break }
        }

        return [
            Self(.firstTask, finished, 1),
            Self(.focus, Int(min(longest / 60, 15)), 15),
            Self(.firstRecall, pages.count, 1),
            Self(.sevenDays, days.count, 7),
            Self(.hundredTasks, finished, 100),
            Self(.thirtyRecalls, pages.count, 30)
        ]
    }
}
