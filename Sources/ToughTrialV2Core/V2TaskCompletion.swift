import Foundation

public extension V2Engine {
    /// All task completion entry points share the tree's atomic task/plan/time transaction.
    /// Undo restores task state while finalized execution remains an immutable fact.
    @discardableResult
    func setTaskCompletion(taskID: String, completed: Bool, at date: Date = Date(),
                           calendar: Calendar = .current) throws -> V2ScheduleReceipt {
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }) else {
            throw V2EngineError.taskNotFound(taskID)
        }
        guard task.status != .archived else { throw V2EngineError.taskArchived(taskID) }
        if let plan = try resolvedDailyPlan(taskID: taskID, at: date) {
            return try setDailyPlanStatus(planItemID: plan.id, status: completed ? .completed : .planned, at: date)
        }
        return try setGrowthTaskCompletion(task, completed: completed, at: date, calendar: calendar)
    }
}
