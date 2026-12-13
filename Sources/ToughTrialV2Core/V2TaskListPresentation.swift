import Foundation

public enum V2TaskListSort: String, CaseIterable, Sendable {
    case created, updated
    public var title: String { self == .created ? "最近添加" : "最近更新" }
}

public enum V2TaskListFilter: String, CaseIterable, Sendable {
    case current, inProgress, notStarted, completed
    public var title: String {
        switch self {
        case .current: "当前"
        case .inProgress: "进行中"
        case .notStarted: "未开始"
        case .completed: "已完成"
        }
    }
    fileprivate func includes(_ group: V2TaskListGroup?) -> Bool {
        guard let group else { return false }
        switch self {
        case .current: return group != .completed
        case .inProgress: return group == .inProgress
        case .notStarted: return group == .notStarted
        case .completed: return group == .completed
        }
    }
}

public enum V2TaskTimeGroup: String, CaseIterable, Sendable {
    case today, yesterday, lastWeek, lastMonth, older
    public var title: String {
        switch self {
        case .today: "今天"
        case .yesterday: "昨天"
        case .lastWeek: "近7天"
        case .lastMonth: "近30天"
        case .older: "30天以前"
        }
    }
}

public struct V2TaskTimeSection: Identifiable, Equatable, Sendable {
    public let id: V2TaskTimeGroup
    public let tasks: [V2Task]
}

/// A read-only projection. Display order never changes the snapshot or sync timestamps.
public enum V2TaskListPresentation {
    public static func sections(tasks: [V2Task], sort: V2TaskListSort = .created,
                                filter: V2TaskListFilter = .current, startedTaskIDs: Set<String> = [],
                                heldUpdate: [String: Date] = [:], now: Date = Date(),
                                calendar: Calendar = .current) -> [V2TaskTimeSection] {
        func date(_ task: V2Task) -> Date {
            sort == .created ? task.createdAt : heldUpdate[task.id] ?? task.updatedAt
        }
        let sorted = tasks.filter {
            filter.includes($0.status.listGroup(hasExecution: startedTaskIDs.contains($0.id)))
        }.sorted {
            let lhs = date($0), rhs = date($1)
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
        let groups = Dictionary(grouping: sorted) { group(for: date($0), now: now, calendar: calendar) }
        return V2TaskTimeGroup.allCases.compactMap { group in
            groups[group].map { V2TaskTimeSection(id: group, tasks: $0) }
        }
    }

    private static func group(for date: Date, now: Date, calendar: Calendar) -> V2TaskTimeGroup {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                            to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return .today
        case 1: return .yesterday
        case 2...6: return .lastWeek
        case 7...29: return .lastMonth
        default: return .older
        }
    }

    public static func timestampSummary(_ task: V2Task, now: Date = Date(), calendar: Calendar = .current) -> String {
        let created = "添加：" + timestamp(task.createdAt, now: now, calendar: calendar)
        guard task.updatedAt > task.createdAt else { return created }
        return created + " · 更新：" + timestamp(task.updatedAt, now: now, calendar: calendar)
    }

    public static func fullTimestamp(_ date: Date, calendar: Calendar = .current) -> String {
        formatter(calendar: calendar, format: "yyyy年M月d日 HH:mm:ss").string(from: date)
    }

    private static func timestamp(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day = group(for: date, now: now, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) || day == .yesterday {
            return day.title + " " + formatter(calendar: calendar, format: "HH:mm").string(from: date)
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatter(calendar: calendar, format: sameYear ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm").string(from: date)
    }

    private static func formatter(calendar: Calendar, format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }
}

public extension V2AppSnapshot {
    /// Display copies only. Mutation entry points must resolve the stored task by ID.
    func dailyTaskPresentation(at date: Date = Date()) -> [V2Task] {
        let ruleByTaskID = Dictionary(recurringRules.map { ($0.taskID, $0) }, uniquingKeysWith: { first, _ in first })
        return tasks.compactMap { task in
            guard let rule = ruleByTaskID[task.id] else { return task }
            guard task.status != .archived else { return task }
            let day = rule.localDay(at: date)
            guard let plan = planItems.first(where: { $0.taskID == task.id && $0.dailyOccurrence?.ruleID == rule.id && $0.dailyOccurrence?.localDay == day }),
                  plan.status != .canceled else { return nil }
            var display = task
            display.title = plan.title
            display.note = plan.note ?? plan.dailyOccurrence?.originalNote ?? ""
            display.completedAt = nil
            if plan.status == .completed {
                display.status = .done
            } else if plan.status == .notCompleted {
                display.status = .done
            } else {
                let sessions = Dictionary(grouping: executionSegments.filter { $0.createdFromPlanItemID == plan.id }, by: \.logicalSessionID)
                let latest = sessions.values.compactMap { $0.max(by: V2ExecutionSegment.precedes) }
                if latest.contains(where: { $0.endAt == nil }) { display.status = .active }
                else if latest.contains(where: { $0.endReason == .paused }) { display.status = .paused }
                else { display.status = .notStarted }
            }
            return display
        }
    }
}
