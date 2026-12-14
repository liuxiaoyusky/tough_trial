import Foundation

/// Changes in the shared revision since this device's previous sync baseline.
/// These are neither upload/download counters nor acknowledgement by another device.
public struct V2ScheduleSyncReport: Codable, Equatable, Sendable {
    public struct Changes: Codable, Equatable, Sendable {
        public var added: Int
        public var updated: Int
        public var removed: Int
        public var isEmpty: Bool { added == 0 && updated == 0 && removed == 0 }

        init<T: Identifiable & Equatable>(before: [T], after: [T]) where T.ID == String {
            let old = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
            let new = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
            added = new.keys.filter { old[$0] == nil }.count
            removed = old.keys.filter { new[$0] == nil }.count
            updated = new.keys.filter { old[$0] != nil && old[$0] != new[$0] }.count
        }
    }

    public var completedAt: Date
    public var tasks: Changes
    public var plans: Changes
    public var execution: Changes
    public var recurringRules: Changes?
    public var explorationQuestions: Changes?
    public var contexts: Changes
    public var documentChanged: Bool

    public init(previous: V2ScheduleDocument?, document: V2ScheduleDocument, at date: Date) {
        completedAt = date
        tasks = .init(before: previous?.tasks ?? [], after: document.tasks)
        plans = .init(before: previous?.planItems ?? [], after: document.planItems)
        execution = .init(before: previous?.executionSegments ?? [], after: document.executionSegments)
        recurringRules = .init(before: previous?.recurringRules ?? [], after: document.recurringRules)
        explorationQuestions = .init(before: previous?.explorationQuestions ?? [], after: document.explorationQuestions)
        contexts = .init(before: previous?.taskContexts ?? [], after: document.taskContexts)
        documentChanged = previous != document
    }
}

public enum V2ScheduleSyncStatus: Equatable, Sendable {
    case disabled, notConnected, syncing, awaitingFirstSync, awaitingMerge, conflict(Int), failed, pending, synced

    public static func resolve(github: V2ScheduleGitHubState?, document: V2ScheduleDocument?,
                               enabled: Bool, busy: Bool, hasError: Bool) -> Self {
        resolve(github: github, hasLocalChanges: github?.baseline != document, enabled: enabled, busy: busy, hasError: hasError)
    }

    public static func resolve(github: V2ScheduleGitHubState?, hasLocalChanges: @autoclosure () -> Bool,
                               enabled: Bool, busy: Bool, hasError: Bool) -> Self {
        guard enabled else { return .disabled }
        if busy { return .syncing }
        guard let github else { return .notConnected }
        if github.initialMerge != nil { return .awaitingMerge }
        if let conflict = github.conflict { return .conflict(conflict.conflicts.count) }
        if hasError || github.lastFailure != nil { return .failed }
        guard github.lastSyncedAt != nil else { return .awaitingFirstSync }
        if github.requiresRetry || hasLocalChanges() { return .pending }
        return .synced
    }
}
