import Foundation
import ToughTrialV2Core

extension V2AppStore {
    func planReminderItems(at date: Date = Date()) -> [V2PlanItem] {
        let snapshot = engine.snapshot
        let today = calendar.startOfDay(for: date)
        let runningPlans = Set(snapshot.executionSegments.filter { $0.endAt == nil }.compactMap(\.createdFromPlanItemID))
        let unavailable = Set(snapshot.tasks.filter { $0.status == .done || $0.status == .archived }.map(\.id))
        return snapshot.planItems.filter { item in
            item.status == .planned && item.date >= today && !runningPlans.contains(item.id)
                && item.taskID.map { !unavailable.contains($0) } != false
        }.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            return ($0.startAt ?? .distantFuture) < ($1.startAt ?? .distantFuture)
        }
    }

    @discardableResult
    func setPlanReminder(_ original: V2PlanItem, startAt: Date?, at date: Date = Date()) -> V2ScheduleReceipt? {
        setPlanTime(original, startAt: startAt, requiresFutureTime: true, at: date)
    }

    func planCalendar(for item: V2PlanItem) -> Calendar {
        guard let occurrence = item.dailyOccurrence else { return calendar }
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: occurrence.timeZoneIdentifier) ?? calendar.timeZone
        return result
    }

    @discardableResult
    func setPlanTime(_ original: V2PlanItem, startAt: Date?, requiresFutureTime: Bool = false,
                     at date: Date = Date()) -> V2ScheduleReceipt? {
        taskChange(at: date) {
            guard planReminderItems(at: date).contains(where: { $0.id == original.id }),
                  let current = engine.snapshot.planItems.first(where: { $0.id == original.id }) else {
                throw V2TaskEditingError.planUnavailable
            }
            guard current == original else { throw V2TaskEditingError.changed }
            let calendar = planCalendar(for: original)
            let normalized = startAt.map { calendar.dateInterval(of: .minute, for: $0)!.start }
            if requiresFutureTime, let normalized, normalized <= date { throw V2TaskEditingError.pastReminder }
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            let components = normalized.map { calendar.dateComponents([.hour, .minute], from: $0) }
            let operation = V2ScheduleOperation(kind: .reschedulePlanItem, targetID: original.id,
                day: normalized.map(formatter.string(from:)),
                startMinute: components.map { ($0.hour ?? 0) * 60 + ($0.minute ?? 0) },
                clearTime: normalized == nil)
            return try engine.applyScheduleProposal(.init(summary: normalized == nil ? "清除计划时间" : "设置计划时间",
                operations: [operation]), requestID: "plan-reminder:" + UUID().uuidString,
                at: date, calendar: calendar, expectedSnapshot: engine.snapshot)
        }
    }

    @discardableResult
    func editTask(
        _ original: V2Task,
        title: String,
        note: String,
        classification: V2TaskClassification? = nil,
        at date: Date = Date()
    ) -> V2ScheduleReceipt? {
        taskChange(at: date) {
            guard let current = engine.snapshot.tasks.first(where: { $0.id == original.id }),
                  current.status != .archived else {
                throw V2TaskEditingError.unavailable
            }
            guard current == original else { throw V2TaskEditingError.changed }

            return try engine.updateTaskDocument(
                id: original.id,
                title: title,
                note: note,
                classification: classification,
                expectedTask: original,
                at: date
            )
        }
    }

    @discardableResult
    func setTaskCompletion(taskID: String, completed: Bool, at date: Date = Date()) -> V2ScheduleReceipt? {
        if engine.snapshot.recurringRules.contains(where: { $0.taskID == taskID }),
           let plan = engine.dailyPlanItem(taskID: taskID, at: dailyRulesNow(date)) {
            return setDailyPlanStatus(plan.id, status: completed ? .completed : .planned, at: date)
        }
        let ending = state.activeSessions.filter { $0.taskID == taskID }
        let receipt = taskChange(at: date) {
            try engine.setTaskCompletion(taskID: taskID, completed: completed, at: date, calendar: calendar)
        }
        if receipt != nil && completed {
            endCompletedTaskActivities(ending)
        }
        if let receipt, !receipt.changes.isEmpty {
            completionUndoExpiry?.cancel()
            completionUndoNotice = nil
            if completed {
                let title = engine.snapshot.tasks.first { $0.id == taskID }?.title ?? "任务"
                completionUndoNotice = .init(id: receipt.id, title: title, expiresAt: Date().addingTimeInterval(5))
                completionUndoExpiry = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard self?.completionUndoNotice?.id == receipt.id else { return }
                    self?.completionUndoNotice = nil
                }
            }
        }
        return receipt
    }

    @discardableResult
    func undoTaskChange(receiptID: String, at date: Date = Date()) -> Bool {
        let succeeded = taskChange(at: date) { try engine.undoScheduleReceipt(id: receiptID, at: date) } != nil
        if succeeded && completionUndoNotice?.id == receiptID {
            completionUndoExpiry?.cancel()
            completionUndoNotice = nil
        }
        return succeeded
    }

    private func taskChange(at date: Date, _ action: () throws -> V2ScheduleReceipt) -> V2ScheduleReceipt? {
        guard canWrite else { errorMessage = "本地数据当前不可写，请恢复后重试。"; return nil }
        do {
            let receipt = try action()
            errorMessage = nil
            highlightedScheduleIDs = Set(receipt.changes.map(\.entityID))
            V2UsageTrace.shared.record(.init(kind: .manualEdit, source: .manual, at: date))
            refreshProjection(at: date)
            refreshScheduleReminders(receipt, at: date)
            return receipt
        } catch {
            errorMessage = (error as? V2TaskEditingError)?.errorDescription
                ?? V2ScheduleUIError(underlying: error).localizedDescription
            return nil
        }
    }
}

private enum V2TaskEditingError: LocalizedError {
    case unavailable, changed, planUnavailable, pastReminder
    var errorDescription: String? {
        switch self {
        case .unavailable: "此任务已删除或归档，请关闭后重新查看。"
        case .changed: "此任务已在其他地方修改。请保留需要的文字，取消后重新打开再编辑。"
        case .planUnavailable: "此规划已完成、正在执行或不在今日及未来，请重新查看。"
        case .pastReminder: "提醒时间已过去，请选择稍后的时间。"
        }
    }
}
