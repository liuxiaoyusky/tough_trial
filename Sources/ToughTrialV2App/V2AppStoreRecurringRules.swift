import Foundation
import ToughTrialV2Core

extension V2AppStore {
    func dailyRulesNow(_ date: Date = Date()) -> Date {
        #if DEBUG
        if let dailyRulesTestDate { return dailyRulesTestDate }
        #endif
        return date
    }

    static func dailyRuleDay(at date: Date, timeZoneIdentifier: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// The one-second display clock only compares this cache. Core is called after a
    /// day, rule, or occurrence-set change, and never commits an unchanged snapshot.
    func ensureDailyPlansIfNeeded(at date: Date = Date(), force: Bool = false) {
        guard canWrite, !isEnsuringDailyPlans else { return }
        let now = dailyRulesNow(date)
        let rules = engine.snapshot.recurringRules
        let days = rules.map { Self.dailyRuleDay(at: now, timeZoneIdentifier: $0.timeZoneIdentifier) }
        let sameDay = dailyGenerationRules == rules && dailyGenerationDays == days
        // Timer switches and title edits normally share the same immutable plan array.
        if !force, sameDay, dailyGenerationPlans == engine.snapshot.planItems { return }
        dailyGenerationPlans = engine.snapshot.planItems
        let planIDs = Set(dailyGenerationPlans.lazy.filter { $0.dailyOccurrence != nil }.map(\.id))
        guard force || !sameDay || dailyGenerationPlanIDs != planIDs else { return }
        dailyGenerationRules = rules
        dailyGenerationDays = days
        dailyGenerationPlanIDs = planIDs
        isEnsuringDailyPlans = true
        defer { isEnsuringDailyPlans = false }
        do {
            _ = try engine.ensureDailyPlanItems(at: now)
            if dailyGenerationPlans != engine.snapshot.planItems {
                dailyGenerationPlans = engine.snapshot.planItems
                dailyGenerationPlanIDs = Set(dailyGenerationPlans.lazy.filter { $0.dailyOccurrence != nil }.map(\.id))
            }
            dailyRulesError = nil
        } catch {
            dailyRulesError = "今天的每日任务未能生成：" + error.localizedDescription
        }
    }

    func refreshDailyPlans(at date: Date = Date(), force: Bool = false) {
        ensureDailyPlansIfNeeded(at: date, force: force)
        refreshProjection(at: date)
    }

    func dailyPlan(for item: V2TimelineItem) -> V2PlanItem? {
        guard let id = item.planItemID, let occurrence = item.dailyOccurrence,
              let plan = engine.dailyPlanItem(id: id), plan.taskID == item.taskID,
              plan.dailyOccurrence == occurrence else { return nil }
        return plan
    }

    // A stale or ambiguous daily row must never fall through to ordinary task completion.
    func validateTodayPlan(_ item: V2TimelineItem) -> Bool {
        guard let id = item.planItemID else { return true }
        do {
            let plan = try engine.planItemForAction(id: id)
            guard plan.taskID == item.taskID, plan.dailyOccurrence == item.dailyOccurrence, plan.status != .canceled else {
                throw V2EngineError.planExecutionMismatch(id)
            }
            return true
        } catch V2EngineError.invalidScheduleOperation(let message) {
            errorMessage = message
        } catch {
            errorMessage = "计划已变化，请重新选择。"
        }
        return false
    }

    @discardableResult
    func saveRecurringRule(id: String?, title: String, note: String) -> Bool {
        guard canWrite else { dailyRulesError = "本地数据当前不可写，请恢复后重试。"; return false }
        do {
            let now = dailyRulesNow()
            if let id { _ = try engine.editRecurringRule(id: id, title: title, note: note, at: now) }
            else { _ = try engine.createRecurringRule(title: title, note: note, timeZoneIdentifier: "Asia/Hong_Kong", at: now) }
            dailyRulesError = nil
            refreshDailyPlans(at: now)
            return true
        } catch { dailyRulesError = error.localizedDescription; return false }
    }

    @discardableResult
    func changeRecurringRule(_ rule: V2RecurringRule, paused: Bool? = nil, end: Bool = false) -> Bool {
        guard canWrite else { dailyRulesError = "本地数据当前不可写，请恢复后重试。"; return false }
        do {
            let now = dailyRulesNow()
            if end { _ = try engine.endRecurringRule(id: rule.id, at: now) }
            else if let paused { _ = try engine.setRecurringRulePaused(id: rule.id, paused: paused, at: now) }
            dailyRulesError = nil
            refreshDailyPlans(at: now)
            return true
        } catch { dailyRulesError = error.localizedDescription; return false }
    }

    @discardableResult
    func setDailyPlanStatus(_ plan: V2PlanItem, status: V2PlanItem.Status, at date: Date = Date()) -> V2ScheduleReceipt? {
        guard canWrite else { errorMessage = "本地数据当前不可写，请恢复后重试。"; return nil }
        do {
            let now = dailyRulesNow(date)
            let ending = state.activeSessions.filter { $0.planItemID == plan.id }
            let receipt = try engine.setDailyPlanStatus(planItemID: plan.id, status: status, at: now, expected: plan)
            errorMessage = nil
            refreshProjection(at: now)
            highlightedScheduleIDs = Set(receipt.changes.map(\.entityID))
            if status != .planned { endCompletedTaskActivities(ending) }
            if !receipt.changes.isEmpty {
                let action = status == .completed ? "已完成" : status == .notCompleted ? "今天没做" : "已恢复"
                showDailyReceipt(receipt, message: action + "：" + plan.title)
            }
            return receipt
        } catch V2EngineError.invalidScheduleOperation(let message) {
            errorMessage = message
        } catch V2EngineError.invalidSegmentEnd {
            errorMessage = "完成时间早于这次计时，请检查设备时间后重试。"
        } catch V2EngineError.planExecutionMismatch, V2EngineError.planItemNotFound {
            errorMessage = "计划已变化，请重新选择。"
        } catch { errorMessage = error.localizedDescription }
        return nil
    }

    private func showDailyReceipt(_ receipt: V2ScheduleReceipt, message: String) {
        completionUndoExpiry?.cancel()
        completionUndoNotice = .init(id: receipt.id, title: "每日任务", expiresAt: Date().addingTimeInterval(5), message: message)
        completionUndoExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard self?.completionUndoNotice?.id == receipt.id else { return }
            self?.completionUndoNotice = nil
        }
    }
}
