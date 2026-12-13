import Foundation

/// A persisted, read-only proposal. No task or remote data changes until confirmation.
public struct V2ScheduleInitialMerge: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var original: V2ScheduleDocument
    public var conflict: V2ScheduleSyncConflict
    public var addedTaskCount: Int {
        Set(conflict.remote.tasks.map(\.id)).subtracting(original.tasks.map(\.id)).count
    }

    public init(local: V2ScheduleDocument, remote: V2ScheduleDocument, sha: String) throws {
        id = "initial-merge-" + UUID().uuidString
        original = local
        var normalized = local
        normalized.id = remote.id
        let base = remote.emptyScheduleBaseline()
        let merged = try V2ScheduleMerge.merge(base: base, local: normalized, remote: remote)
        conflict = .init(base: base, local: normalized, remote: remote, remoteSHA: sha, conflicts: merged.conflicts)
    }
}

public extension V2Engine {
    func cancelInitialScheduleMerge(id: String) throws {
        try commit(modules: ["core.sync"], commandID: "core.sync.configure") { next in
            guard next.scheduleDocumentState?.github?.initialMerge?.id == id else { throw V2ScheduleSyncError.staleAttempt }
            next.scheduleDocumentState?.github?.initialMerge = nil
            next.scheduleDocumentState?.github?.automaticSyncEnabled = false
        }
    }

    /// Backup, identity adoption and merged rows are committed together before any upload.
    func confirmInitialScheduleMerge(id: String, resolutions: [V2ScheduleConflictResolution], at date: Date = Date()) throws {
        try commit(modules: ["core.sync"], commandID: "core.sync.accept") { next in
            guard var state = next.scheduleDocumentState, var github = state.github,
                  github.baseline == nil, let proposal = github.initialMerge, proposal.id == id,
                  next.scheduleDocument(using: state.document) == proposal.original else {
                throw V2ScheduleDocumentError.stale
            }
            let merged = try V2ScheduleConflictResolver.resolve(proposal.conflict, using: resolutions)
            try Self.validateDocumentPlacement(merged)
            github.initialMergeBackup = proposal.original
            state.versions.append(.init(id: proposal.id, createdAt: date, source: .sync,
                before: proposal.conflict.local, after: merged))
            state.versions = Array(state.versions.suffix(20))
            state.document = merged
            // A local file previously bound to the old identity must not be overwritten.
            state.bookmark = nil; state.fileName = nil; state.fileBaseline = nil
            github.baseline = proposal.conflict.remote
            github.sha = proposal.conflict.remoteSHA
            github.initialMerge = nil
            github.activeAttemptID = nil
            github.lastFailure = nil
            github.requiresRetry = true
            state.github = github
            next.taskContexts = merged.taskContexts
            next.tasks = merged.tasks
            next.activityTags = merged.activityTags
            next.recurringRules = merged.recurringRules
            next.planItems = merged.planItems
            next.executionSegments = merged.executionSegments
            next.explorationQuestions = merged.explorationQuestions
            next.scheduleDocumentState = state
        }
    }
}
