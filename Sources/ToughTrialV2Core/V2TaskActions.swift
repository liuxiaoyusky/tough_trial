import Foundation

public extension V2Engine {
    /// Adding a day is idempotent; changing a chosen plan preserves its identity.
    @discardableResult
    func planTask(_ original: V2Task, on day: Date, replacing plan: V2PlanItem? = nil,
                  at date: Date = Date(), calendar: Calendar = .current) throws -> V2ScheduleReceipt {
        try requireUnambiguousTaskID(original.id)
        guard snapshot.tasks.first(where: { $0.id == original.id }) == original else { throw V2GrowthError.changed }
        guard original.status != .done && original.status != .archived else {
            throw V2EngineError.invalidScheduleOperation("请先恢复为未完成，再安排日期。")
        }
        if let plan {
            guard plan.taskID == original.id, plan.status == .planned,
                  snapshot.planItems.first(where: { $0.id == plan.id }) == plan else { throw V2GrowthError.changed }
        } else if snapshot.planItems.contains(where: {
            $0.taskID == original.id && $0.status != .canceled && calendar.isDate($0.date, inSameDayAs: day)
        }) {
            return .init(id: UUID().uuidString, requestID: "task-plan:existing", summary: "已在当天安排中", changes: [], createdAt: date)
        }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone; formatter.dateFormat = "yyyy-MM-dd"
        return try applyScheduleProposal(.init(summary: plan == nil ? "已加入安排" : "已修改计划日期", operations: [
            .init(kind: plan == nil ? .scheduleTask : .reschedulePlanItem, targetID: plan?.id ?? original.id,
                  day: formatter.string(from: day))
        ]), requestID: "task-plan:" + UUID().uuidString, at: date, calendar: calendar, expectedSnapshot: snapshot)
    }

    /// Reparent a selection in one transaction. Failed cycle checks write nothing.
    @discardableResult
    func attachTasks(_ originals: [V2Task], to parent: V2Task?, at date: Date = Date()) throws -> V2ScheduleReceipt {
        guard !originals.isEmpty, Set(originals.map(\.id)).count == originals.count,
              originals.allSatisfy({ original in snapshot.tasks.first { $0.id == original.id } == original }),
              parent == nil || snapshot.tasks.first(where: { $0.id == parent?.id }) == parent else { throw V2GrowthError.changed }
        let operations: [V2ScheduleOperation] = originals.map { task in
            let context = parent == nil ? task.contextID : parent?.contextID
            return .init(kind: .updateTask, targetID: task.id, parentID: parent?.id, contextID: context,
                         clearParent: parent == nil, clearContext: context == nil)
        }
        return try applyScheduleProposal(.init(summary: parent == nil ? "已移为独立任务" : "已调整任务归属", operations: operations),
            requestID: "task-parent:" + UUID().uuidString, at: date, expectedSnapshot: snapshot)
    }

    /// Completed tasks across all dates; execution is evidence, never synthesized from plans.
    func taskCompletionHistory(calendar: Calendar = .current) -> [V2TimelineItem] {
        let formatter = DateFormatter(); formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "zh_CN"); formatter.dateFormat = "yyyy/M/d HH:mm"
        var completedSeconds: [String: TimeInterval] = [:]
        for segment in snapshot.executionSegments {
            if let id = segment.taskID, let end = segment.endAt {
                completedSeconds[id, default: 0] += segment.duration(through: end)
            }
        }
        return snapshot.tasks.filter { $0.status == .done && $0.completedAt != nil }.sorted {
            if $0.completedAt != $1.completedAt { return $0.completedAt! < $1.completedAt! }
            return $0.id < $1.id
        }.map { task in
            let seconds = completedSeconds[task.id, default: 0]
            return .init(id: task.id, timeLabel: formatter.string(from: task.completedAt!), title: task.title,
                         detail: seconds > 0 ? "累计用时 \(Int(seconds) / 60) 分钟" : "未记录用时", taskID: task.id, isDone: true)
        }
    }
}
