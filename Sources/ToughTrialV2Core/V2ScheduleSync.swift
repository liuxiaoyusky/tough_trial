import Foundation

public struct V2ScheduleSyncConflict: Codable, Equatable, Identifiable, Sendable {
    public var id: String = UUID().uuidString
    public var base: V2ScheduleDocument
    public var local: V2ScheduleDocument
    public var remote: V2ScheduleDocument
    public var remoteSHA: String
    public var conflicts: [V2ScheduleConflict]

    public init(id: String = UUID().uuidString, base: V2ScheduleDocument, local: V2ScheduleDocument,
                remote: V2ScheduleDocument, remoteSHA: String, conflicts: [V2ScheduleConflict]) {
        self.id = id; self.base = base; self.local = local; self.remote = remote
        self.remoteSHA = remoteSHA; self.conflicts = conflicts
    }
}

public struct V2ScheduleGitHubState: Codable, Equatable, Sendable {
    public enum Failure: String, Codable, Sendable { case network, authorization, invalidDocument, concurrentChange, other }
    public var location: V2GitHubScheduleLocation
    public var baseline: V2ScheduleDocument?
    public var sha: String?
    public var lastSyncedAt: Date?
    public var lastReport: V2ScheduleSyncReport?
    public var lastSuccessfulDocument: V2ScheduleDocument?
    public var requiresRetry = true
    public var lastFailure: Failure?
    public var conflict: V2ScheduleSyncConflict?
    public var initialMerge: V2ScheduleInitialMerge?
    public var initialMergeBackup: V2ScheduleDocument?
    public var activeAttemptID: String?
    public var automaticSyncEnabled: Bool?
    public init(location: V2GitHubScheduleLocation) { self.location = location }
}

public struct V2ScheduleSyncAttempt: Sendable {
    public let id: String
    public let location: V2GitHubScheduleLocation
    public let local: V2ScheduleDocument
    public let baseline: V2ScheduleDocument?
}

public enum V2ScheduleSyncResult: Sendable {
    case synced(document: V2ScheduleDocument, sha: String)
    case conflict(V2ScheduleSyncConflict)
    case initialMerge(V2ScheduleInitialMerge)
}

public enum V2ScheduleSyncError: Error, LocalizedError, Sendable {
    case notConfigured, staleAttempt, unresolvedConflict, differentDocument, awaitingInitialMerge
    public var errorDescription: String? {
        switch self {
        case .notConfigured: "请先配置 GitHub 日程文件。"
        case .staleAttempt: "同步配置已有变化，旧结果没有覆盖当前日程。"
        case .unresolvedConflict: "还有需要处理的日程冲突，双方版本均已保留。"
        case .awaitingInitialMerge: "请先确认或取消首次合并预览。"
        case .differentDocument: "远端文件属于另一份日程，请先导入该文件，或选择新的远端文件路径。"
        }
    }
}

/// The owner must distinguish a completed remote write from a cancellable read.
public struct V2ScheduleSyncTransfer: Sendable {
    let attempt: V2ScheduleSyncAttempt
    let result: V2ScheduleSyncResult
    let uploaded: Bool
}

public enum V2ScheduleSynchronizer {
    public static func synchronize<Transport: V2PlanningHTTPTransport>(
        _ attempt: V2ScheduleSyncAttempt, using github: V2GitHubScheduleClient<Transport>,
        preflight: @Sendable () async throws -> Void = {}
    ) async throws -> V2ScheduleSyncResult {
        try await transfer(attempt, using: github, preflight: preflight).result
    }

    #if compiler(>=6.2)
    @concurrent
    #endif
    public static func transfer<Transport: V2PlanningHTTPTransport>(
        _ attempt: V2ScheduleSyncAttempt, using github: V2GitHubScheduleClient<Transport>,
        preflight: @Sendable () async throws -> Void = {}
    ) async throws -> V2ScheduleSyncTransfer {
        func received(_ result: V2ScheduleSyncResult) -> V2ScheduleSyncTransfer {
            .init(attempt: attempt, result: result, uploaded: false)
        }
        guard github.location == attempt.location else { throw V2ScheduleSyncError.staleAttempt }
        for retry in 0...3 {
            try Task.checkCancellation()
            try await preflight()
            var revision: V2GitHubScheduleRevision?
            do { revision = try await github.read() }
            catch V2GitHubScheduleError.notFound {
                guard attempt.baseline == nil else { throw V2GitHubScheduleError.notFound }
            }
            try await preflight()
            try Task.checkCancellation()
            let candidate: V2ScheduleDocument
            if let revision {
                let remote = try V2ScheduleMarkdown.decode(revision.content)
                var local = attempt.local
                if local.id != remote.id {
                    guard attempt.baseline == nil else { throw V2ScheduleSyncError.differentDocument }
                    if !local.tasks.isEmpty || !local.taskContexts.isEmpty || !local.planItems.isEmpty
                        || !local.executionSegments.isEmpty || !local.remoteRequests.isEmpty
                        || !local.recurringRules.isEmpty || !local.explorationQuestions.isEmpty || local.activityTags != V2ActivityTag.initial {
                        return received(.initialMerge(try .init(local: local, remote: remote, sha: revision.sha)))
                    }
                    local = remote
                }
                let base = attempt.baseline ?? local.emptyScheduleBaseline()
                let result = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
                guard result.conflicts.isEmpty else {
                    return received(.conflict(.init(base: base, local: local, remote: remote, remoteSHA: revision.sha, conflicts: result.conflicts)))
                }
                let protected = try V2ScheduleMerge.merge(base: local, local: local, remote: result.document)
                guard protected.conflicts.isEmpty else {
                    return received(.conflict(.init(base: local, local: local, remote: remote, remoteSHA: revision.sha, conflicts: protected.conflicts)))
                }
                candidate = protected.document
                if candidate == remote { return received(.synced(document: remote, sha: revision.sha)) }
            } else { candidate = attempt.local }
            do { try V2Engine.validateDocumentPlacement(candidate) }
            catch { throw V2ScheduleMergeError.invalidDocument("invalid merged task placement") }
            try Task.checkCancellation()
            try await preflight()
            do {
                let written = try await github.write(content: V2ScheduleMarkdown.encode(candidate), expectedSHA: revision?.sha)
                return .init(attempt: attempt, result: .synced(document: candidate, sha: written.sha), uploaded: true)
            } catch V2GitHubScheduleError.conflict {
                guard retry < 3 else { throw V2GitHubScheduleError.conflict }
            } catch V2GitHubScheduleError.requestFailed(422) where revision == nil && retry < 3 {
                // Another device may have created the file since the 404. Re-read before deciding.
                continue
            }
        }
        throw V2GitHubScheduleError.conflict
    }
}

extension V2ScheduleDocument {
    func emptyScheduleBaseline() -> V2ScheduleDocument {
        .init(version: version, id: id, timeZoneIdentifier: timeZoneIdentifier, taskContexts: [], tasks: [], planItems: [],
              executionSegments: [], activityTags: V2ActivityTag.initial)
    }
}

public extension V2Engine {
    func setScheduleAutomaticSync(_ enabled: Bool) throws {
        try commit(modules: ["core.sync"], commandID: "core.sync.configure") { next in
            guard next.scheduleDocumentState?.github != nil else { throw V2ScheduleSyncError.notConfigured }
            next.scheduleDocumentState?.github?.automaticSyncEnabled = enabled
        }
    }

    func configureScheduleGitHub(_ location: V2GitHubScheduleLocation) throws {
        try commit(modules: ["core.sync"], commandID: "core.sync.configure") { next in
            guard var state = next.scheduleDocumentState else { throw V2ScheduleDocumentError.notPrepared }
            if state.github?.location != location { state.github = .init(location: location) }
            next.scheduleDocumentState = state
        }
    }

    func beginScheduleSync() throws -> V2ScheduleSyncAttempt {
        try commit(modules: ["core.sync"], commandID: "core.sync.begin", Self.startScheduleSync)
    }

    @MainActor
    func beginScheduleSync(validate: @MainActor () throws -> Void) async throws -> V2ScheduleSyncAttempt {
        guard let github = snapshot.scheduleDocumentState?.github else { throw V2ScheduleSyncError.notConfigured }
        let location = github.location, previousID = github.activeAttemptID
        return try await commitScheduleSync(commandID: "core.sync.begin", validate: validate) { next in
            guard let current = next.scheduleDocumentState?.github,
                  current.location == location, current.activeAttemptID == previousID else {
                throw V2ScheduleSyncError.staleAttempt
            }
            return try Self.startScheduleSync(&next)
        }
    }

    private static func startScheduleSync(_ next: inout V2AppSnapshot) throws -> V2ScheduleSyncAttempt {
        guard var state = next.scheduleDocumentState, var github = state.github else { throw V2ScheduleSyncError.notConfigured }
        guard github.initialMerge == nil else { throw V2ScheduleSyncError.awaitingInitialMerge }
        guard github.conflict == nil else { throw V2ScheduleSyncError.unresolvedConflict }
        if github.lastSuccessfulDocument == nil, github.lastSyncedAt != nil {
            github.lastSuccessfulDocument = github.baseline
        }
        let attempt = V2ScheduleSyncAttempt(id: UUID().uuidString, location: github.location,
            local: next.scheduleDocument(using: state.document), baseline: github.baseline)
        github.activeAttemptID = attempt.id
        github.requiresRetry = true
        github.lastFailure = nil
        state.github = github
        next.scheduleDocumentState = state
        return attempt
    }

    func failScheduleSync(_ attempt: V2ScheduleSyncAttempt, failure: V2ScheduleGitHubState.Failure) throws {
        try failScheduleSyncPreparation(location: attempt.location, expectedAttemptID: attempt.id, failure: failure)
    }

    func failScheduleSyncPreparation(location: V2GitHubScheduleLocation, expectedAttemptID: String? = nil,
                                     failure: V2ScheduleGitHubState.Failure) throws {
        do {
            try commit(modules: ["core.sync"], commandID: "core.sync.fail") { next in
                try Self.markSyncFailure(failure, location: location, attemptID: expectedAttemptID, in: &next)
            }
        } catch V2ScheduleSyncError.staleAttempt { return }
    }

    @MainActor
    func recordScheduleSyncFailure(location: V2GitHubScheduleLocation, expectedAttemptID: String?,
                                   failure: V2ScheduleGitHubState.Failure, validate: @MainActor () throws -> Void) async throws {
        do {
            try await commitScheduleSync(commandID: "core.sync.fail", finishIfCancelled: true, validate: validate) { next in
                try Self.markSyncFailure(failure, location: location, attemptID: expectedAttemptID, in: &next)
            }
        } catch V2ScheduleSyncError.staleAttempt { return }
    }

    private static func markSyncFailure(_ failure: V2ScheduleGitHubState.Failure, location: V2GitHubScheduleLocation,
                                        attemptID: String?, in next: inout V2AppSnapshot) throws {
        guard var state = next.scheduleDocumentState, var github = state.github,
              github.location == location, github.activeAttemptID == attemptID else { throw V2ScheduleSyncError.staleAttempt }
        github.activeAttemptID = nil
        github.lastFailure = failure
        github.requiresRetry = true
        state.github = github
        next.scheduleDocumentState = state
    }

    /// Rebase the network result onto edits made while the request was in flight.
    func acceptScheduleSync(_ result: V2ScheduleSyncResult, attempt: V2ScheduleSyncAttempt, at date: Date = Date()) throws {
        try commit(modules: ["core.sync"], commandID: "core.sync.accept") { next in
            try Self.applyScheduleSync(result, attempt: attempt, at: date, to: &next)
        }
    }

    @MainActor
    func acceptScheduleSync(_ transfer: V2ScheduleSyncTransfer, at date: Date = Date(),
                            validate: @MainActor () throws -> Void) async throws {
        try await commitScheduleSync(commandID: "core.sync.accept", finishIfCancelled: transfer.uploaded, validate: validate) { next in
            try Self.applyScheduleSync(transfer.result, attempt: transfer.attempt, at: date, to: &next)
        }
    }

    private static func applyScheduleSync(_ result: V2ScheduleSyncResult, attempt: V2ScheduleSyncAttempt, at date: Date,
                                          to next: inout V2AppSnapshot) throws {
        guard var state = next.scheduleDocumentState, var github = state.github,
              github.activeAttemptID == attempt.id, github.location == attempt.location else { throw V2ScheduleSyncError.staleAttempt }
        var current = next.scheduleDocument(using: state.document)
        var localAtStart = attempt.local
        switch result {
        case let .synced(remote, sha):
            if current.id != remote.id {
                guard current == attempt.local, attempt.baseline == nil, current.tasks.isEmpty,
                      current.planItems.isEmpty, current.executionSegments.isEmpty,
                      current.recurringRules.isEmpty, current.explorationQuestions.isEmpty, current.activityTags == V2ActivityTag.initial,
                      state.bookmark == nil else {
                    throw V2ScheduleSyncError.differentDocument
                }
                current = remote.emptyScheduleBaseline()
                localAtStart = current
            }
            let merged = try V2ScheduleMerge.merge(base: localAtStart, local: current, remote: remote)
            github.baseline = remote
            github.sha = sha
            github.lastFailure = nil
            if merged.conflicts.isEmpty {
                let protected = try V2ScheduleMerge.merge(base: current, local: current, remote: merged.document)
                guard protected.conflicts.isEmpty else { throw V2ScheduleDocumentError.conflicts(protected.conflicts) }
                try Self.validateDocumentPlacement(protected.document)
                var previous = github.lastSuccessfulDocument ?? attempt.baseline
                if current != protected.document {
                    // Unix seconds can lose one Date precision bit after a restart. Identical
                    // stored bytes cannot provide a distinct recovery point. Keep wire precision.
                    if try V2JSONSnapshotStore.encodeForStorage(current) == V2JSONSnapshotStore.encodeForStorage(protected.document) {
                        if previous == current, protected.document == remote { previous = remote }
                    } else {
                        state.versions.append(.init(id: attempt.id, createdAt: date, source: .sync, before: current, after: protected.document))
                        state.versions = Array(state.versions.suffix(20))
                    }
                }
                state.document = protected.document
                next.taskContexts = protected.document.taskContexts
                next.tasks = protected.document.tasks
                next.activityTags = protected.document.activityTags
                next.recurringRules = protected.document.recurringRules
                next.explorationQuestions = protected.document.explorationQuestions
                next.planItems = protected.document.planItems
                next.executionSegments = protected.document.executionSegments
                github.conflict = nil
                github.requiresRetry = protected.document != remote
                github.lastReport = .init(previous: previous, document: remote, at: date)
                github.lastSuccessfulDocument = remote
                github.lastSyncedAt = date
            } else {
                github.conflict = .init(base: localAtStart, local: current, remote: remote, remoteSHA: sha, conflicts: merged.conflicts)
                github.requiresRetry = true
            }
        case let .initialMerge(proposal):
            guard github.baseline == nil, current.id == proposal.original.id else { throw V2ScheduleSyncError.staleAttempt }
            github.initialMerge = try .init(local: current, remote: proposal.conflict.remote, sha: proposal.conflict.remoteSHA)
            github.requiresRetry = true
            github.lastFailure = nil
        case let .conflict(conflict):
            let merged = try V2ScheduleMerge.merge(base: conflict.base, local: current, remote: conflict.remote)
            github.conflict = merged.conflicts.isEmpty ? nil : .init(base: conflict.base, local: current,
                remote: conflict.remote, remoteSHA: conflict.remoteSHA, conflicts: merged.conflicts)
            github.requiresRetry = true
        }
        github.activeAttemptID = nil
        state.github = github
        next.scheduleDocumentState = state
    }
}
