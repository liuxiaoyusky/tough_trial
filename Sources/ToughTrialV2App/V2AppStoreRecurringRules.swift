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
        let planIDs = Set(engine.snapshot.planItems.filter { $0.dailyOccurrence != nil }.map(\.id))
        guard force || dailyGenerationRules != rules || dailyGenerationDays != days || dailyGenerationPlanIDs != planIDs else { return }
        dailyGenerationRules = rules
        dailyGenerationDays = days
        dailyGenerationPlanIDs = planIDs
        isEnsuringDailyPlans = true
        defer { isEnsuringDailyPlans = false }
        do {
            _ = try engine.ensureDailyPlanItems(at: now)
            dailyGenerationPlanIDs = Set(engine.snapshot.planItems.filter { $0.dailyOccurrence != nil }.map(\.id))
            dailyRulesError = nil
        } catch {
            dailyRulesError = "今天的每日任务未能生成：" + error.localizedDescription
        }
    }

    func refreshDailyPlans(at date: Date = Date(), force: Bool = false) {
        ensureDailyPlansIfNeeded(at: date, force: force)
        refreshProjection(at: date)
    }

    var dailyPresentationTasks: [V2Task] { engine.snapshot.dailyTaskPresentation(at: dailyRulesNow()) }

    var dailyPresentationStartedTaskIDs: Set<String> {
        let snapshot = engine.snapshot
        let dailyIDs = Set(snapshot.recurringRules.map(\.taskID))
        return Set(snapshot.executionSegments.compactMap { segment in
            guard let taskID = segment.taskID else { return nil }
            if dailyIDs.contains(taskID) { return nil }
            return taskID
        })
    }

    func dailyPlan(for item: V2TimelineItem) -> V2PlanItem? {
        guard let id = item.planItemID else { return nil }
        return engine.snapshot.planItems.first { $0.id == id && $0.dailyOccurrence != nil }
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
    func setDailyPlanStatus(_ planItemID: String, status: V2PlanItem.Status, at date: Date = Date()) -> V2ScheduleReceipt? {
        guard canWrite else { errorMessage = "本地数据当前不可写，请恢复后重试。"; return nil }
        do {
            let now = dailyRulesNow(date)
            let plan = engine.snapshot.planItems.first { $0.id == planItemID }
            let ending = state.activeSessions.filter { $0.planItemID == planItemID }
            let receipt = try engine.setDailyPlanStatus(planItemID: planItemID, status: status, at: now)
            errorMessage = nil
            refreshProjection(at: now)
            highlightedScheduleIDs = Set(receipt.changes.map(\.entityID))
            if status != .planned { endCompletedTaskActivities(ending) }
            if !receipt.changes.isEmpty {
                let action = status == .completed ? "已完成" : status == .notCompleted ? "今天没做" : "已恢复"
                showDailyReceipt(receipt, message: action + "：" + (plan?.title ?? "每日任务"))
            }
            return receipt
        } catch { errorMessage = error.localizedDescription; return nil }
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
