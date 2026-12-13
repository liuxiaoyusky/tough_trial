import Foundation

public struct V2TodayExecutionSnapshot: Equatable, Sendable {
    public var date: Date
    public var items: [V2TodayItemSnapshot]
    public var sessions: [V2ExecutionSessionSnapshot]

    public init(
        date: Date,
        items: [V2TodayItemSnapshot],
        sessions: [V2ExecutionSessionSnapshot]
    ) {
        self.date = date
        self.items = items
        self.sessions = sessions
    }
}

public struct V2TodayItemSnapshot: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case task
        case executionRecord
    }

    public var id: String
    public var kind: Kind
    public var planItemID: String?
    public var taskID: String?
    public var title: String
    public var plannedAt: Date?
    public var isDone: Bool
    public var spentDuration: TimeInterval

    public init(
        id: String,
        kind: Kind,
        planItemID: String? = nil,
        taskID: String?,
        title: String,
        plannedAt: Date?,
        isDone: Bool,
        spentDuration: TimeInterval
    ) {
        self.id = id
        self.kind = kind
        self.planItemID = planItemID
        self.taskID = taskID
        self.title = title
        self.plannedAt = plannedAt
        self.isDone = isDone
        self.spentDuration = spentDuration
    }
}

public struct V2ExecutionSessionSnapshot: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case running
        case paused
    }

    public var id: String
    public var latestSegmentID: String
    public var planItemID: String?
    public var taskID: String?
    public var title: String
    public var startedAt: Date
    public var currentDuration: TimeInterval
    public var totalDuration: TimeInterval
    public var status: Status
    public var source: V2ExecutionSegment.Source

    public init(
        id: String,
        latestSegmentID: String,
        planItemID: String? = nil,
        taskID: String?,
        title: String,
        startedAt: Date,
        currentDuration: TimeInterval,
        totalDuration: TimeInterval,
        status: Status,
        source: V2ExecutionSegment.Source
    ) {
        self.id = id
        self.latestSegmentID = latestSegmentID
        self.planItemID = planItemID
        self.taskID = taskID
        self.title = title
        self.startedAt = startedAt
        self.currentDuration = currentDuration
        self.totalDuration = totalDuration
        self.status = status
        self.source = source
    }
}

public extension V2Engine {
    func todaySnapshot(
        date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> V2TodayExecutionSnapshot {
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
            return V2TodayExecutionSnapshot(date: dayStart, items: [], sessions: [])
        }

        let taskByID = Dictionary(uniqueKeysWithValues: snapshot.tasks.map { ($0.id, $0) })
        let segmentsToday = snapshot.executionSegments.filter {
            Self.overlaps($0, dayStart: dayStart, dayEnd: dayEnd, now: now)
        }
        let plansByID = Dictionary(uniqueKeysWithValues: snapshot.planItems.map { ($0.id, $0) })
        let segmentsByPlan = Dictionary(grouping: snapshot.executionSegments.filter { $0.createdFromPlanItemID != nil },
                                        by: \.createdFromPlanItemID)
        let todayByTask = Dictionary(grouping: segmentsToday, by: \.taskID)
        let todayBySession = Dictionary(grouping: segmentsToday, by: \.logicalSessionID)
        var planCounts: [String: Int] = [:]
        for plan in snapshot.planItems where plan.status != .canceled {
            if let id = plan.taskID, calendar.isDate(plan.date, inSameDayAs: dayStart) {
                planCounts[id, default: 0] += 1
            }
        }
        var items = snapshot.planItems.compactMap { item -> V2TodayItemSnapshot? in
            let itemCalendar: Calendar
            let itemDayStart: Date
            let isToday: Bool
            if let occurrence = item.dailyOccurrence {
                var ruleCalendar = Calendar(identifier: .gregorian)
                ruleCalendar.timeZone = TimeZone(identifier: occurrence.timeZoneIdentifier) ?? calendar.timeZone
                itemCalendar = ruleCalendar
                itemDayStart = ruleCalendar.startOfDay(for: date)
                let components = ruleCalendar.dateComponents([.year, .month, .day], from: date)
                let day = String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
                isToday = occurrence.localDay == day
            } else {
                itemCalendar = calendar; itemDayStart = dayStart
                isToday = calendar.isDate(item.date, inSameDayAs: dayStart)
            }
            let itemDayEnd = itemCalendar.date(byAdding: .day, value: 1, to: itemDayStart)!
            guard item.status != .canceled, isToday else {
                return nil
            }
            let task = item.taskID.flatMap { taskByID[$0] }
            var itemSegments = (segmentsByPlan[item.id] ?? []).filter {
                Self.overlaps($0, dayStart: itemDayStart, dayEnd: itemDayEnd, now: now)
            }
            if item.dailyOccurrence == nil, itemSegments.isEmpty, let taskID = item.taskID {
                if planCounts[taskID] == 1 {
                    itemSegments = (todayByTask[taskID] ?? []).filter { $0.createdFromPlanItemID == nil }
                }
            }
            return V2TodayItemSnapshot(
                id: item.id,
                kind: .task,
                planItemID: item.id,
                taskID: item.taskID,
                title: item.title,
                plannedAt: item.startAt,
                isDone: item.dailyOccurrence != nil ? item.status == .completed : item.status == .completed || task?.status == .done,
                spentDuration: Self.duration(
                    of: itemSegments,
                    dayStart: itemDayStart,
                    dayEnd: itemDayEnd,
                    now: now
                )
            )
        }

        let plannedTaskIDs = Set(items.compactMap(\.taskID))
        for (id, segments) in todayByTask {
            guard let taskID = id, !plannedTaskIDs.contains(taskID) else { continue }
            guard let task = taskByID[taskID], task.status != .archived,
                  !snapshot.recurringRules.contains(where: { $0.taskID == taskID }) else { continue }
            items.append(
                V2TodayItemSnapshot(
                    id: "execution-task-\(taskID)-\(Int(dayStart.timeIntervalSince1970))",
                    kind: .task,
                    planItemID: nil,
                    taskID: taskID,
                    title: task.title,
                    plannedAt: segments.map(\.startAt).min(),
                    isDone: task.status == .done,
                    spentDuration: Self.duration(
                        of: segments,
                        dayStart: dayStart,
                        dayEnd: dayEnd,
                        now: now
                    )
                )
            )
        }

        let unlinkedGroups = Dictionary(
            grouping: segmentsToday.filter { $0.taskID == nil },
            by: \V2ExecutionSegment.logicalSessionID
        )
        for (sessionID, segments) in unlinkedGroups {
            guard let latest = segments.max(by: V2ExecutionSegment.precedes) else { continue }
            items.append(
                V2TodayItemSnapshot(
                    id: "execution-session-\(sessionID)-\(Int(dayStart.timeIntervalSince1970))",
                    kind: .executionRecord,
                    planItemID: latest.createdFromPlanItemID,
                    taskID: nil,
                    title: latest.titleSnapshot,
                    plannedAt: segments.map(\.startAt).min(),
                    isDone: latest.endReason == .stopped,
                    spentDuration: Self.duration(
                        of: segments,
                        dayStart: dayStart,
                        dayEnd: dayEnd,
                        now: now
                    )
                )
            )
        }

        let sessionGroups = Dictionary(
            grouping: snapshot.executionSegments,
            by: \V2ExecutionSegment.logicalSessionID
        )
        let sessions = sessionGroups.compactMap { sessionID, segments -> V2ExecutionSessionSnapshot? in
            guard let latest = segments.max(by: V2ExecutionSegment.precedes) else { return nil }
            let status: V2ExecutionSessionSnapshot.Status
            if latest.endAt == nil {
                status = .running
            } else if latest.endReason == .paused {
                status = .paused
            } else {
                return nil
            }

            let totalSegments: [V2ExecutionSegment]
            if let planID = latest.createdFromPlanItemID,
               let plan = plansByID[planID], let occurrence = plan.dailyOccurrence {
                var ruleCalendar = Calendar(identifier: .gregorian)
                ruleCalendar.timeZone = TimeZone(identifier: occurrence.timeZoneIdentifier) ?? calendar.timeZone
                let components = ruleCalendar.dateComponents([.year, .month, .day], from: date)
                let day = String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
                if occurrence.localDay != day && latest.endAt != nil { return nil }
                totalSegments = (segmentsByPlan[planID] ?? []).filter { Self.overlaps($0, dayStart: dayStart, dayEnd: dayEnd, now: now) }
            } else if let taskID = latest.taskID {
                totalSegments = todayByTask[taskID] ?? []
            } else {
                totalSegments = todayBySession[sessionID] ?? []
            }
            return V2ExecutionSessionSnapshot(
                id: sessionID,
                latestSegmentID: latest.id,
                planItemID: latest.createdFromPlanItemID,
                taskID: latest.taskID,
                title: latest.titleSnapshot,
                startedAt: latest.startAt,
                currentDuration: latest.duration(through: now),
                totalDuration: Self.duration(
                    of: totalSegments,
                    dayStart: dayStart,
                    dayEnd: dayEnd,
                    now: now
                ),
                status: status,
                source: latest.source
            )
        }
        .sorted { $0.startedAt > $1.startedAt }

        items.sort {
            // Untimed plans belong after the timeline, not at midnight.
            let lhs = $0.plannedAt ?? .distantFuture
            let rhs = $1.plannedAt ?? .distantFuture
            if lhs == rhs { return $0.id < $1.id }
            return lhs < rhs
        }
        return V2TodayExecutionSnapshot(date: dayStart, items: items, sessions: sessions)
    }

    private static func overlaps(
        _ segment: V2ExecutionSegment,
        dayStart: Date,
        dayEnd: Date,
        now: Date
    ) -> Bool {
        segment.startAt < dayEnd && min(segment.endAt ?? now, now) > dayStart
    }

    private static func duration(
        of segments: [V2ExecutionSegment],
        dayStart: Date,
        dayEnd: Date,
        now: Date
    ) -> TimeInterval {
        segments.reduce(0) { total, segment in
            let start = max(segment.startAt, dayStart)
            let end = min(segment.endAt ?? now, dayEnd, now)
            return total + max(0, end.timeIntervalSince(start))
        }
    }
}
