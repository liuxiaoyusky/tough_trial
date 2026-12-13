#if DEBUG
import Foundation
import ToughTrialV2Core

/// Opt-in synthetic UI data. Production launches never create recurring rules.
@MainActor
enum V2RecurringRulesUITestFixture {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1"
            && ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_DAILY_RULES"] != nil
    }
    static let initialDate = ISO8601DateFormatter().date(from: "2026-11-05T04:00:00Z")!
    private static var blockedStoreURLs: [ObjectIdentifier: URL] = [:]

    static func makeStore() -> V2AppStore {
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_DAILY_RULES"] == "generationFailure" {
            do {
                let seed = V2Engine()
                _ = try seed.createRecurringRule(title: "每日练习", note: "练习正文", timeZoneIdentifier: "Asia/Hong_Kong",
                    at: initialDate.addingTimeInterval(-86400), ruleID: "daily-ui-rule")
                let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("daily-generation-failure-" + UUID().uuidString)
                    .appendingPathComponent("snapshot.json")
                // An owned directory at the file path makes the actual atomic save fail.
                try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
                var snapshot = seed.snapshot
                snapshot.outbox = []
                let engine = V2Engine(snapshot: snapshot, store: V2JSONSnapshotStore(fileURL: fileURL))
                let store = V2AppStore(engine: engine, memoryEngine: V2MemoryEngine())
                blockedStoreURLs[ObjectIdentifier(store)] = fileURL
                try prepare(store)
                return store
            } catch {
                let store = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine())
                store.dailyRulesError = error.localizedDescription
                return store
            }
        }
        let store = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine())
        do { try prepare(store) } catch { store.dailyRulesError = error.localizedDescription }
        return store
    }

    static func hasBlockedStore(_ store: V2AppStore) -> Bool { blockedStoreURLs[ObjectIdentifier(store)] != nil }

    static func repairBlockedStore(_ store: V2AppStore) throws {
        guard let url = blockedStoreURLs[ObjectIdentifier(store)] else { return }
        try FileManager.default.removeItem(at: url)
        blockedStoreURLs[ObjectIdentifier(store)] = nil
        store.errorMessage = nil
    }

    static func prepare(_ store: V2AppStore) throws {
        guard isEnabled else { return }
        store.dailyRulesTestDate = initialDate
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_DAILY_RULES"] == "seed",
           store.engine.snapshot.recurringRules.isEmpty {
            _ = try store.engine.createRecurringRule(title: "每日练习", note: "练习正文", timeZoneIdentifier: "Asia/Hong_Kong", at: initialDate, ruleID: "daily-ui-rule")
        }
        store.refreshDailyPlans(force: true)
    }

    static func advanceDay(_ store: V2AppStore) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
        store.dailyRulesTestDate = calendar.date(byAdding: .day, value: 1, to: store.dailyRulesNow())!
        store.refreshDailyPlans(force: true)
    }

    static func stateSummary(_ store: V2AppStore) -> String {
        let snapshot = store.engine.snapshot
        let plans = snapshot.planItems.filter { $0.dailyOccurrence != nil }
        let today = snapshot.recurringRules.compactMap { store.engine.dailyPlanItem(taskID: $0.taskID, at: store.dailyRulesNow()) }
        let todayIDs = Set(today.map(\.id))
        let dailyTaskIDs = Set(snapshot.recurringRules.map(\.taskID))
        let dailySegments = snapshot.executionSegments.filter { dailyTaskIDs.contains($0.taskID ?? "") }
        let wrongDaySegments = dailySegments.filter { !todayIDs.contains($0.createdFromPlanItemID ?? "") }.count
        let history = plans.sorted { $0.id < $1.id }.map { "\($0.dailyOccurrence!.localDay):\($0.title):\($0.note ?? ""):\($0.status.rawValue)" }.joined(separator: " | ")
        return "rules=\(snapshot.recurringRules.count); occurrences=\(plans.count); today=\(today.count); planned=\(today.filter { $0.status == .planned }.count); completed=\(today.filter { $0.status == .completed }.count); skipped=\(today.filter { $0.status == .notCompleted }.count); rawDone=\(snapshot.tasks.filter { $0.status == .done }.count); todayExecutions=\(dailySegments.count - wrongDaySegments); otherDayExecutions=\(wrongDaySegments); \(history)"
    }
}
#endif
