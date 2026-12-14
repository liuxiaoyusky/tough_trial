import Foundation

public extension V2RecurringRule {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? TimeZone(identifier: "Asia/Hong_Kong")!
        return calendar
    }

    func localDay(at date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
    }

    /// The initial occurrence is independent of the device and the wake-up time.
    func generatedPlanItem(at date: Date) -> V2PlanItem? {
        let day = localDay(at: date)
        guard let version = version(on: day), !version.isPaused, !version.isEnded else { return nil }
        let occurrence = V2DailyOccurrence(ruleID: id, localDay: day, templateVersionID: version.id,
            timeZoneIdentifier: timeZoneIdentifier, originalTitle: version.title, originalNote: version.note)
        return V2PlanItem(id: occurrence.planID, date: calendar.startOfDay(for: date), taskID: taskID,
            title: version.title, note: version.note, dailyOccurrence: occurrence)
    }
}

public extension V2Engine {
    @discardableResult
    func createRecurringRule(title: String, note: String = "", timeZoneIdentifier: String = "Asia/Hong_Kong",
                             at date: Date = Date(), ruleID: String? = nil) throws -> V2RecurringRule {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw V2EngineError.blankTitle }
        guard TimeZone(identifier: timeZoneIdentifier) != nil else {
            throw V2EngineError.invalidScheduleOperation("invalid recurring rule time zone")
        }
        let id = ruleID ?? UUID().uuidString
        guard !id.isEmpty, id == id.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw V2EngineError.invalidScheduleOperation("invalid recurring rule ID")
        }
        if let existing = snapshot.recurringRules.first(where: { $0.id == id }) {
            guard existing.timeZoneIdentifier == timeZoneIdentifier,
                  existing.versions.first?.title == title, existing.versions.first?.note == note else {
                throw V2EngineError.invalidScheduleOperation("recurring rule ID already exists")
            }
            return existing
        }
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next in
            let taskID = "daily-task:" + id
            guard !next.tasks.contains(where: { $0.id == taskID }) else {
                throw V2EngineError.invalidScheduleOperation("recurring template ID already exists")
            }
            var rule = V2RecurringRule(id: id, taskID: taskID, timeZoneIdentifier: timeZoneIdentifier,
                createdAt: date, versions: [])
            let day = rule.localDay(at: date)
            rule.versions = [.init(id: "daily-version:\(id):\(day):0", effectiveDay: day, title: title, note: note)]
            next.tasks.append(.init(id: taskID, title: title, note: note, kind: .maintenance,
                createdAt: date, updatedAt: date))
            next.recurringRules.append(rule)
            _ = Self.appendDailyPlanItems(in: &next, at: date)
            return rule
        }
    }

    @discardableResult
    func editRecurringRule(id: String, title: String, note: String, at date: Date = Date()) throws -> V2RecurringRule {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw V2EngineError.blankTitle }
        return try changeRecurringRule(id: id, at: date) { version in
            version.title = title; version.note = note
        }
    }

    @discardableResult
    func setRecurringRulePaused(id: String, paused: Bool, at date: Date = Date()) throws -> V2RecurringRule {
        try changeRecurringRule(id: id, at: date) { $0.isPaused = paused }
    }

    @discardableResult
    func endRecurringRule(id: String, at date: Date = Date()) throws -> V2RecurringRule {
        try changeRecurringRule(id: id, at: date) { $0.isEnded = true }
    }

    /// Returns only new occurrences. Existing rows, including canceled rows, are tombstones.
    @discardableResult
    func ensureDailyPlanItems(at date: Date = Date()) throws -> [V2PlanItem] {
        var candidate = snapshot
        guard !Self.appendDailyPlanItems(in: &candidate, at: date).isEmpty else { return [] }
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next in
            Self.appendDailyPlanItems(in: &next, at: date)
        }
    }

    func dailyPlanItem(taskID: String, at date: Date = Date()) -> V2PlanItem? {
        Self.dailyPlanItem(in: snapshot, taskID: taskID, at: date)
    }

    @discardableResult
    func setDailyPlanStatus(planItemID: String, status: V2PlanItem.Status,
                            at date: Date = Date(), expected: V2PlanItem? = nil) throws -> V2ScheduleReceipt {
        guard [.planned, .completed, .notCompleted].contains(status) else {
            throw V2EngineError.invalidScheduleOperation("unsupported daily occurrence status")
        }
        let target = try planItemForAction(id: planItemID)
        if let id = target.taskID { try requireUnambiguousTaskID(id) }
        if let expected, expected.taskID != target.taskID || expected.dailyOccurrence != target.dailyOccurrence || expected.id != target.id {
            throw V2EngineError.planExecutionMismatch(planItemID)
        }
        guard target.dailyOccurrence != nil, target.status != .canceled else {
            throw V2EngineError.planItemNotFound(planItemID)
        }
        guard hasUniqueExecutionIDs() else {
            throw V2EngineError.invalidScheduleOperation("计时记录编号重复，未更改每日计划。")
        }
        guard let task = snapshot.tasks.first(where: { $0.id == target.taskID }) else {
            throw V2EngineError.taskNotFound(target.taskID ?? planItemID)
        }
        guard task.status != .archived else { throw V2EngineError.taskArchived(task.id) }
        if target.status == status {
            let plan = target
            let sessions = Dictionary(grouping: snapshot.executionSegments.filter { $0.createdFromPlanItemID == planItemID }, by: \.logicalSessionID)
            let needsClosure = status != .planned && sessions.values.contains {
                guard let latest = $0.max(by: V2ExecutionSegment.precedes) else { return false }
                return latest.endAt == nil || latest.endReason == .paused
            }
            if !needsClosure {
                if let receipt = snapshot.scheduleReceipts.last(where: {
                    $0.requestID.hasPrefix("daily-status:") && $0.undoneAt == nil && $0.changes.contains { $0.afterPlanItem == plan }
                }) { return receipt }
                let id = "daily-noop:" + planItemID + ":" + status.rawValue
                return .init(id: id, requestID: id, summary: "状态未变化", changes: [], createdAt: date)
            }
        }
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next in
            let before = next
            let index = try Self.applyDailyPlanStatus(in: &next, planItemID: planItemID, status: status, at: date)
            let old = before.planItems[index]
            guard old == target else { throw V2EngineError.planExecutionMismatch(planItemID) }
            let after = next.planItems[index]
            let changes: [V2ScheduleChange] = old == after ? [] : [.init(planItemID: planItemID, before: old, after: after)]
            let executions = Self.executionChanges(from: before.executionSegments, to: next.executionSegments)
            let id = UUID().uuidString
            let summary = status == .completed ? "完成今天" : (status == .notCompleted ? "今天没做" : "恢复今天")
            let receipt = V2ScheduleReceipt(id: id, requestID: "daily-status:" + id, summary: summary,
                changes: changes, createdAt: date, executionChanges: executions.isEmpty ? nil : executions)
            next.scheduleReceipts.append(receipt)
            return receipt
        }
    }
}

extension V2Engine {
    static func appendDailyPlanItems(in snapshot: inout V2AppSnapshot, at date: Date) -> [V2PlanItem] {
        var ids = Set(snapshot.planItems.map(\.id))
        var added: [V2PlanItem] = []
        for rule in snapshot.recurringRules.sorted(by: { $0.id < $1.id }) {
            guard snapshot.tasks.contains(where: { $0.id == rule.taskID && $0.status != .archived }),
                  let item = rule.generatedPlanItem(at: date), ids.insert(item.id).inserted else { continue }
            snapshot.planItems.append(item); added.append(item)
        }
        return added
    }

    static func dailyPlanItem(in snapshot: V2AppSnapshot, taskID: String, at date: Date) -> V2PlanItem? {
        guard let rule = snapshot.recurringRules.first(where: { $0.taskID == taskID }) else { return nil }
        let day = rule.localDay(at: date)
        return snapshot.planItems.first { $0.taskID == taskID && $0.dailyOccurrence?.ruleID == rule.id && $0.dailyOccurrence?.localDay == day }
    }

    @discardableResult
    static func applyDailyPlanStatus(in snapshot: inout V2AppSnapshot, planItemID: String,
                                    status: V2PlanItem.Status, at date: Date) throws -> Int {
        guard [.planned, .completed, .notCompleted].contains(status) else {
            throw V2EngineError.invalidScheduleOperation("unsupported daily occurrence status")
        }
        let index = try uniquePlanIndex(in: snapshot.planItems, id: planItemID)
        guard snapshot.planItems[index].dailyOccurrence != nil, snapshot.planItems[index].status != .canceled else {
            throw V2EngineError.planItemNotFound(planItemID)
        }
        let item = snapshot.planItems[index]
        guard let task = snapshot.tasks.first(where: { $0.id == item.taskID }) else {
            throw V2EngineError.taskNotFound(item.taskID ?? planItemID)
        }
        guard task.status != .archived else { throw V2EngineError.taskArchived(task.id) }
        snapshot.planItems[index].status = status
        guard status != .planned else { return index }
        let sessions = Dictionary(grouping: snapshot.executionSegments.filter { $0.createdFromPlanItemID == item.id }, by: \.logicalSessionID)
        for (sessionID, segments) in sessions {
            guard let latest = segments.max(by: V2ExecutionSegment.precedes) else { continue }
            if latest.endAt == nil || latest.endReason == .paused {
                guard latest.taskID == item.taskID else { throw V2EngineError.planExecutionMismatch(item.id) }
            }
            if latest.endAt == nil {
                guard date >= latest.startAt else { throw V2EngineError.invalidSegmentEnd }
                let segmentIndex = snapshot.executionSegments.firstIndex { $0.id == latest.id }!
                snapshot.executionSegments[segmentIndex].endAt = date
                snapshot.executionSegments[segmentIndex].endReason = .stopped
            } else if latest.endReason == .paused {
                guard date >= latest.endAt! else { throw V2EngineError.invalidSegmentEnd }
                snapshot.executionSegments.append(.init(id: UUID().uuidString, sessionID: sessionID,
                    taskID: latest.taskID, titleSnapshot: latest.titleSnapshot, startAt: date, endAt: date,
                    endReason: .stopped, source: latest.source, createdFromPlanItemID: item.id))
            }
        }
        return index
    }

    /// Resolves only current-day task actions; explicit historical session resume keeps its old plan.
    func resolvedDailyPlan(taskID: String, suppliedPlanID: String? = nil, at date: Date) throws -> V2PlanItem? {
        try requireUnambiguousTaskID(taskID)
        guard snapshot.recurringRules.contains(where: { $0.taskID == taskID }) else { return nil }
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }) else { throw V2EngineError.taskNotFound(taskID) }
        guard task.status != .archived else { throw V2EngineError.taskArchived(taskID) }
        _ = try ensureDailyPlanItems(at: date)
        guard let plan = dailyPlanItem(taskID: taskID, at: date), plan.status != .canceled else {
            throw V2EngineError.planItemNotFound(suppliedPlanID ?? taskID)
        }
        if let suppliedPlanID, suppliedPlanID != plan.id { throw V2EngineError.planExecutionMismatch(suppliedPlanID) }
        return plan
    }

    private func changeRecurringRule(id: String, at date: Date,
                                     change: (inout V2RecurringRuleVersion) -> Void) throws -> V2RecurringRule {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next in
            guard let index = next.recurringRules.firstIndex(where: { $0.id == id }) else {
                throw V2EngineError.invalidScheduleOperation("recurring rule not found: " + id)
            }
            let rule = next.recurringRules[index]
            guard !rule.versions.contains(where: \.isEnded) else {
                throw V2EngineError.invalidScheduleOperation("ended recurring rules cannot be changed")
            }
            let tomorrow = rule.calendar.date(byAdding: .day, value: 1, to: rule.calendar.startOfDay(for: date))!
            let effectiveDay = rule.localDay(at: tomorrow)
            guard var version = rule.version(on: effectiveDay) else {
                throw V2EngineError.invalidScheduleOperation("recurring rule has no effective version")
            }
            let previousID = rule.versions.filter { $0.effectiveDay == effectiveDay }.map(\.id).max()
            version.id = (previousID ?? "daily-version:\(id):\(effectiveDay)") + ":v:" + UUID().uuidString
            version.effectiveDay = effectiveDay
            change(&version)
            next.recurringRules[index].versions.append(version)
            if let taskIndex = next.tasks.firstIndex(where: { $0.id == rule.taskID }) {
                next.tasks[taskIndex].title = version.title
                next.tasks[taskIndex].note = version.note
                next.tasks[taskIndex].updatedAt = date
            }
            _ = Self.appendDailyPlanItems(in: &next, at: date)
            return next.recurringRules[index]
        }
    }
}
