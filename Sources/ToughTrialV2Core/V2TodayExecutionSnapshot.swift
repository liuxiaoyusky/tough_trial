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

/// Facts that survive task edits, undo and clock ticks. Time on an open timer
/// and the visible slice of a day are sampled again on every read.
struct V2DayExecutions {
    let day: Range<Date>
    var candidates: [V2ExecutionSegment] = []
    var byPlan: [String: [V2ExecutionSegment]] = [:]
    var latest: [String: (index: Int, segment: V2ExecutionSegment)] = [:]
    var firstRow: [String: Int] = [:]
    var sessionRows: [String: [Int]] = [:]
    var rowsByTask: [String: [Int]] = [:]
    var open: [V2ExecutionSegment] = []
    var openRows: [Int] = []
    var closedTotals: [String: TimeInterval] = [:]

    init(day: Range<Date>, segments: [V2ExecutionSegment]) {
        self.day = day
        firstRow.reserveCapacity(segments.count)
        var unfinished = Set<String>()
        for index in segments.indices {
            let segment = segments[index]
            record(segment, at: index)
            if segment.endAt == nil || segment.endReason == .paused { unfinished.insert(segment.logicalSessionID) }
        }
        // Include stopped markers even if they arrived out of order, before a pause.
        if !unfinished.isEmpty {
            for index in segments.indices where unfinished.contains(segments[index].logicalSessionID) {
                indexRow(segments[index], at: index)
            }
            for id in unfinished { refreshSession(id, in: segments) }
        }
    }

    private mutating func record(_ segment: V2ExecutionSegment, at index: Int) {
        if firstRow[segment.id] == nil { firstRow[segment.id] = index }
        if segment.startAt < day.upperBound && (segment.endAt ?? .distantFuture) > day.lowerBound {
            candidates.append(segment)
        }
        if let id = segment.createdFromPlanItemID { byPlan[id, default: []].append(segment) }
        if let end = segment.endAt {
            if let id = segment.taskID { closedTotals[id, default: 0] += segment.duration(through: end) }
        } else {
            open.append(segment)
            openRows.append(index)
        }
    }

    private mutating func indexRow(_ segment: V2ExecutionSegment, at index: Int) {
        sessionRows[segment.logicalSessionID, default: []].append(index)
        if let task = segment.taskID { rowsByTask[task, default: []].append(index) }
    }

    // A past pause can be resumed by segment ID. Keep its history, but don't
    // revisit every stopped session when refreshing today's active timers.
    private mutating func refreshSession(_ id: String, in segments: [V2ExecutionSegment]) {
        guard let index = sessionRows[id]?.max(by: {
            V2ExecutionSegment.precedes(segments[$0], segments[$1])
        }) else { return }
        let last = segments[index]
        if last.endAt == nil || last.endReason == .paused {
            latest[id] = (index, last)
        } else {
            latest[id] = nil
        }
    }

    // Only a local timer command can close the final open row, append a new
    // one, or do both. Synced or reordered history uses the full initializer.
    mutating func recordTimerChange(_ segments: [V2ExecutionSegment], appended: Bool) {
        if let prior = open.first, let index = openRows.first {
            if prior.startAt < day.upperBound && Date.distantFuture > day.lowerBound { candidates.removeLast() }
            if let id = prior.createdFromPlanItemID { byPlan[id]?.removeLast() }
            open.removeAll()
            openRows.removeAll()
            record(segments[index], at: index)
            // Pausing changes the tie-break order of same-instant events.
            refreshSession(prior.logicalSessionID, in: segments)
        }
        guard appended else { return }
        let index = segments.count - 1
        record(segments[index], at: index)
        indexRow(segments[index], at: index)
        refreshSession(segments[index].logicalSessionID, in: segments)
    }
}

/// Only the selected plans survive the scan. A hidden occurrence can become
/// visible at its own midnight, even while the device is still on the same day.
struct V2DayPlans {
    struct LocalDay {
        let key: String
        let start: Date
        let end: Date
    }

    let day: Range<Date>
    let fallbackZone: TimeZone
    let sessionPlans: Set<String>
    var localDays: [String: LocalDay] = [:]
    var counts: [String: Int] = [:]
    var rowsByID: [String: Int] = [:]
    var visibleRows: [Int] = []

    init(day: Range<Date>, date: Date, fallbackZone: TimeZone, sessionPlans: Set<String>, plans: [V2PlanItem]) {
        self.day = day
        self.fallbackZone = fallbackZone
        self.sessionPlans = sessionPlans
        func localDay(_ identifier: String) -> LocalDay {
            if let day = localDays[identifier] { return day }
            var zone = Calendar(identifier: .gregorian)
            zone.timeZone = TimeZone(identifier: identifier) ?? fallbackZone
            let parts = zone.dateComponents([.year, .month, .day], from: date)
            let local = LocalDay(key: String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!),
                                 start: zone.startOfDay(for: date),
                                 end: zone.dateInterval(of: .day, for: date)?.end ?? day.upperBound)
            localDays[identifier] = local
            return local
        }
        plans.withUnsafeBufferPointer { rows in
            for i in rows.indices {
                let linked = !sessionPlans.isEmpty && sessionPlans.contains(rows[i].id)
                if linked, rowsByID[rows[i].id] == nil { rowsByID[rows[i].id] = i }
                if rows[i].status == .canceled {
                    if linked, let occurrence = rows[i].dailyOccurrence { _ = localDay(occurrence.timeZoneIdentifier) }
                    continue
                }
                let sameDay = rows[i].date >= day.lowerBound && rows[i].date < day.upperBound
                if sameDay, let id = rows[i].taskID { counts[id, default: 0] += 1 }
                if let occurrence = rows[i].dailyOccurrence {
                    guard occurrence.localDay == localDay(occurrence.timeZoneIdentifier).key else { continue }
                } else if !sameDay { continue }
                rowsByID[rows[i].id] = i
                visibleRows.append(i)
            }
        }
    }
}

public struct V2TodayPresentation: Sendable {
    public let snapshot: V2TodayExecutionSnapshot
    public let tasks: [String: V2Task]
    public let plans: [String: V2PlanItem]
    public let totals: [String: TimeInterval]
    public let todayTotals: [String: TimeInterval]
    public let openCount: Int
}

public extension V2Engine {
    func todaySnapshot(
        date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> V2TodayExecutionSnapshot {
        todayPresentation(date: date, now: now, calendar: calendar).snapshot
    }

    func todayPresentation(date: Date, now: Date, calendar: Calendar) -> V2TodayPresentation {
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.dateInterval(of: .day, for: date)?.end else {
            return .init(snapshot: .init(date: dayStart, items: [], sessions: []), tasks: [:], plans: [:],
                         totals: [:], todayTotals: [:], openCount: 0)
        }

        let history = executionsForDay(dayStart..<dayEnd)
        let segmentsByPlan = history.byPlan
        let latestBySession = history.latest
        let segmentsToday = history.candidates.filter {
            Self.overlaps($0, dayStart: dayStart, dayEnd: dayEnd, now: now)
        }
        var totals = history.closedTotals
        for segment in history.open {
            if let id = segment.taskID { totals[id, default: 0] += segment.duration(through: now) }
        }
        var todayTotals: [String: TimeInterval] = [:]
        for segment in segmentsToday {
            guard let id = segment.taskID else { continue }
            let end = min(segment.endAt ?? now, now, dayEnd)
            todayTotals[id, default: 0] += max(0, end.timeIntervalSince(max(segment.startAt, dayStart)))
        }
        let todayByTask = Dictionary(grouping: segmentsToday, by: \.taskID)
        let todayBySession = Dictionary(grouping: segmentsToday, by: \.logicalSessionID)
        let sessionPlans = Set(latestBySession.values.compactMap { $0.segment.createdFromPlanItemID })
        let plans = plansForDay(dayStart..<dayEnd, date: date, fallbackZone: calendar.timeZone, sessionPlans: sessionPlans)
        let visiblePlans = plans.visibleRows.map { snapshot.planItems[$0] }
        var plansByID = plans.rowsByID.mapValues { snapshot.planItems[$0] }
        let positions = schedulePositions
        let relevantTasks = Set(visiblePlans.compactMap(\.taskID)).union(segmentsToday.compactMap(\.taskID))
        var taskByID: [String: V2Task] = [:]
        for id in relevantTasks {
            if let index = positions.tasks[id] { taskByID[id] = snapshot.tasks[index] }
        }
        var items = visiblePlans.enumerated().map { offset, item -> V2TodayItemSnapshot in
            let bounds = item.dailyOccurrence.flatMap { plans.localDays[$0.timeZoneIdentifier] }
            let itemDayStart = bounds?.start ?? dayStart
            let itemDayEnd = bounds?.end ?? dayEnd
            let task = item.taskID.flatMap { taskByID[$0] }
            // Older timers can carry only a plan ID. Require a task match only
            // when that plan ID cannot identify a single occurrence.
            let ambiguous = positions.duplicatePlans.contains(item.id)
            var rowID = item.id
            if ambiguous {
                // Use a display identity only. Commands must still reject the ambiguous stored ID.
                rowID = "repeated-plan-\(offset)-\(item.id)"
                while positions.plans[rowID] != nil { rowID = "." + rowID }
                plansByID[rowID] = item
            }
            var itemSegments = (segmentsByPlan[item.id] ?? []).filter {
                (!ambiguous || $0.taskID == item.taskID) && Self.overlaps($0, dayStart: itemDayStart, dayEnd: itemDayEnd, now: now)
            }
            if item.dailyOccurrence == nil, itemSegments.isEmpty, let taskID = item.taskID {
                if plans.counts[taskID] == 1 {
                    itemSegments = (todayByTask[taskID] ?? []).filter { $0.createdFromPlanItemID == nil }
                }
            }
            return V2TodayItemSnapshot(
                id: rowID,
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

        let sessions = latestBySession.compactMap { sessionID, row -> V2ExecutionSessionSnapshot? in
            let latest = row.segment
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
               let plan = plansByID[planID], let occurrence = plan.dailyOccurrence,
               !positions.duplicatePlans.contains(planID) || plan.taskID == latest.taskID {
                let day = plans.localDays[occurrence.timeZoneIdentifier]?.key
                if occurrence.localDay != day && latest.endAt != nil { return nil }
                totalSegments = (segmentsByPlan[planID] ?? []).filter {
                    (!positions.duplicatePlans.contains(planID) || $0.taskID == latest.taskID)
                        && Self.overlaps($0, dayStart: dayStart, dayEnd: dayEnd, now: now)
                }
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
        .sorted { $0.startedAt == $1.startedAt ? $0.id < $1.id : $0.startedAt > $1.startedAt }

        items.sort {
            // Untimed plans belong after the timeline, not at midnight.
            let lhs = $0.plannedAt ?? .distantFuture
            let rhs = $1.plannedAt ?? .distantFuture
            if lhs == rhs { return $0.id < $1.id }
            return lhs < rhs
        }
        return .init(snapshot: .init(date: dayStart, items: items, sessions: sessions), tasks: taskByID,
                     plans: plansByID, totals: totals, todayTotals: todayTotals, openCount: history.open.count)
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
