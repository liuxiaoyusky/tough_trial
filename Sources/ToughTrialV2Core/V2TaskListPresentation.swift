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
    /// A row with children must keep its branch indicator even when those children are filtered out.
    public static func childCounts(in tasks: [V2Task]) -> [String: Int] {
        var counts: [String: Int] = [:]
        tasks.withUnsafeBufferPointer { rows in
            for i in rows.indices {
                if let parent = rows[i].parentID, rows[i].status != .archived { counts[parent, default: 0] += 1 }
            }
        }
        return counts
    }

    public static func sections(tasks: [V2Task], sort: V2TaskListSort = .created,
                                filter: V2TaskListFilter = .current, startedTaskIDs: Set<String> = [],
                                heldUpdate: [String: Date] = [:], now: Date = Date(),
                                calendar: Calendar = .current) -> [V2TaskTimeSection] {
        // Sort positions and timestamps. Copy complete tasks only into their final sections.
        let includeHistory = filter == .inProgress || filter == .notStarted
        var visible: [(index: Int, date: Date)] = []
        tasks.withUnsafeBufferPointer { rows in
            for i in rows.indices {
                let started = includeHistory && startedTaskIDs.contains(rows[i].id)
                guard filter.includes(rows[i].status.listGroup(hasExecution: started)) else { continue }
                let stamp = sort == .created ? rows[i].createdAt : heldUpdate[rows[i].id] ?? rows[i].updatedAt
                visible.append((i, stamp))
            }
            visible.sort { a, b in
                a.date == b.date ? rows[a.index].id < rows[b.index].id : a.date > b.date
            }
        }
        let today = calendar.startOfDay(for: now)
        // Local midnight does not exist on some daylight-saving transition days.
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today).map(calendar.startOfDay(for:))
        let week = calendar.date(byAdding: .day, value: -6, to: today).map(calendar.startOfDay(for:))
        let month = calendar.date(byAdding: .day, value: -29, to: today).map(calendar.startOfDay(for:))
        let groups = Dictionary(grouping: visible) { row -> V2TaskTimeGroup in
            let stamp = row.date
            if stamp >= today { return .today }
            if let yesterday, stamp >= yesterday { return .yesterday }
            if let week, stamp >= week { return .lastWeek }
            if let month, stamp >= month { return .lastMonth }
            return .older
        }
        return V2TaskTimeGroup.allCases.compactMap { group in
            groups[group].map { V2TaskTimeSection(id: group, tasks: $0.map { tasks[$0.index] }) }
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
        let today = calendar.startOfDay(for: now)
        if calendar.isDate(date, inSameDayAs: now)
            || (date < today && calendar.date(byAdding: .day, value: -1, to: today).map { date >= calendar.startOfDay(for: $0) } == true) {
            let day: V2TaskTimeGroup = date < today ? .yesterday : .today
            return day.title + " " + formatter(calendar: calendar, format: "HH:mm").string(from: date)
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatter(calendar: calendar, format: sameYear ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm").string(from: date)
    }

    // Shared formatters are configured once and never mutated. A calendar or
    // time-zone change must never show values from the previous configuration.
    private static let displayCalendar = Calendar.current
    private static let displayFormats = Dictionary(uniqueKeysWithValues:
        ["HH:mm", "M月d日 HH:mm", "yyyy年M月d日 HH:mm", "yyyy年M月d日 HH:mm:ss"].map {
            ($0, makeFormatter(calendar: displayCalendar, format: $0))
        }
    )

    private static func formatter(calendar: Calendar, format: String) -> DateFormatter {
        if calendar == displayCalendar, let cached = displayFormats[format] { return cached }
        return makeFormatter(calendar: calendar, format: format)
    }

    private static func makeFormatter(calendar: Calendar, format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }
}

/// The task list follows each template's first rule, including a canceled
/// occurrence. This can differ from the visible plans on the Today screen.
struct V2DailyTaskPlans {
    struct Key: Equatable {
        let ruleID: String
        let day: String
    }
    let keys: [String: Key]
    let rowsByTask: [String: Int]
}

public extension V2AppSnapshot {
    /// Display copies only. Mutation entry points must resolve the stored task by ID.
    func dailyTaskPresentation(at date: Date = Date()) -> [V2Task] {
        var selection: V2DailyTaskPlans?
        return dailyTaskPresentation(at: date, segmentsByPlan: nil, selection: &selection)
    }

    internal func dailyTaskPresentation(at date: Date, segmentsByPlan: [String: [V2ExecutionSegment]]?,
                                        positions: V2SchedulePositions? = nil, selection: inout V2DailyTaskPlans?) -> [V2Task] {
        guard !recurringRules.isEmpty else { return tasks }
        let ruleByTaskID = Dictionary(recurringRules.map { ($0.taskID, $0) }, uniquingKeysWith: { first, _ in first })
        let keys = ruleByTaskID.mapValues { V2DailyTaskPlans.Key(ruleID: $0.id, day: $0.localDay(at: date)) }
        var rows: [String: Int] = [:]
        if let cached = selection, cached.keys == keys {
            rows = cached.rowsByTask
        } else {
            planItems.withUnsafeBufferPointer { items in
                for i in items.indices {
                    guard let occurrence = items[i].dailyOccurrence, let id = items[i].taskID, rows[id] == nil,
                          let key = keys[id], occurrence.localDay == key.day, occurrence.ruleID == key.ruleID else { continue }
                    rows[id] = i
                    if rows.count == keys.count { break }
                }
            }
            selection = .init(keys: keys, rowsByTask: rows)
        }
        let plans = rows.mapValues { planItems[$0] }
        let current = Set(plans.values.filter { $0.status != .canceled && $0.status != .completed && $0.status != .notCompleted }.map(\.id))
        var latestByPlan: [String: [String: V2ExecutionSegment]] = [:]
        func collect(_ segment: V2ExecutionSegment, for plan: String) {
            let session = segment.logicalSessionID
            if let latest = latestByPlan[plan]?[session], !V2ExecutionSegment.precedes(latest, segment) { return }
            latestByPlan[plan, default: [:]][session] = segment
        }
        if let segmentsByPlan {
            for plan in current {
                for segment in segmentsByPlan[plan] ?? [] { collect(segment, for: plan) }
            }
        } else if !current.isEmpty {
            for i in executionSegments.indices {
                guard let plan = executionSegments[i].createdFromPlanItemID, current.contains(plan) else { continue }
                collect(executionSegments[i], for: plan)
            }
        }
        let duplicatePlans = latestByPlan.isEmpty ? [] :
            (positions?.duplicatePlans ?? planItems.duplicateIDs(first: planItems.firstIndicesByID))
        // Keep ordinary tasks in contiguous runs instead of copying each record through compactMap.
        var result: [V2Task] = []
        var start = tasks.startIndex
        let affected: [Int]
        if let indices = positions?.tasks, indices.count == tasks.count {
            affected = ruleByTaskID.keys.compactMap { indices[$0] }.sorted()
        } else {
            affected = tasks.indices.filter { ruleByTaskID[tasks[$0].id] != nil }
        }
        for i in affected where tasks[i].status != .archived {
            if start == tasks.startIndex { result.reserveCapacity(tasks.count) }
            result.append(contentsOf: tasks[start..<i])
            start = i + 1
            guard let plan = plans[tasks[i].id], plan.status != .canceled else { continue }
            var display = tasks[i]
            display.title = plan.title
            display.note = plan.note ?? plan.dailyOccurrence?.originalNote ?? ""
            display.completedAt = nil
            if plan.status == .completed {
                display.status = .done
            } else if plan.status == .notCompleted {
                display.status = .done
            } else {
                let ambiguous = duplicatePlans.contains(plan.id)
                let latest = latestByPlan[plan.id, default: [:]].values.lazy.filter {
                    !ambiguous || $0.taskID == plan.taskID
                }
                if latest.contains(where: { $0.endAt == nil }) { display.status = .active }
                else if latest.contains(where: { $0.endReason == .paused }) { display.status = .paused }
                else { display.status = .notStarted }
            }
            result.append(display)
        }
        guard start > tasks.startIndex else { return tasks }
        result.append(contentsOf: tasks[start...])
        return result
    }
}
