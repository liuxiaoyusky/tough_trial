import Foundation
import ToughTrialV2Core

extension V2AppStore {
    func migrateLegacyExplorationIfNeeded() throws {
        guard canWrite, let explorationJSONStore else {
            throw V2ExplorationStoreError.persistenceUnavailable
        }
        let local = try explorationJSONStore.loadOrCreateEmpty()
        if !local.questions.isEmpty || !local.pendingConversions.isEmpty {
            try explorationJSONStore.backupLegacyFileIfNeeded()
        }
        if !engine.snapshot.explorationLegacyMigrationCompleted {
            try engine.migrateExplorationQuestionsFromLegacy(local.questions)
        }
        if !local.questions.isEmpty {
            try explorationJSONStore.save(.init(pendingConversions: local.pendingConversions))
        }
        explorationSnapshot = .init(questions: engine.snapshot.explorationQuestions,
            pendingConversions: local.pendingConversions)
    }

    var explorationQuestions: [V2ExplorationQuestion] {
        explorationSnapshot.questions.sorted { $0.updatedAt > $1.updatedAt }
    }

    func refreshExplorationSnapshot() {
        var questionsByID = Dictionary(uniqueKeysWithValues: engine.snapshot.explorationQuestions.map { ($0.id, $0) })
        if !engine.snapshot.explorationLegacyMigrationCompleted {
            for local in explorationSnapshot.questions {
                if let current = questionsByID[local.id], current.updatedAt >= local.updatedAt { continue }
                questionsByID[local.id] = local
            }
        }
        let questions = questionsByID.values.sorted { $0.id < $1.id }
        guard explorationSnapshot.questions != questions else { return }
        explorationSnapshot = .init(questions: questions,
            pendingConversions: explorationSnapshot.pendingConversions)
    }

    private func saveLocalExplorationState(_ snapshot: V2ExplorationSnapshot) throws {
        guard canWrite, engine.snapshot.explorationLegacyMigrationCompleted,
              let explorationJSONStore else { throw V2ExplorationStoreError.persistenceUnavailable }
        try explorationJSONStore.save(.init(pendingConversions: snapshot.pendingConversions))
        explorationSnapshot = .init(questions: engine.snapshot.explorationQuestions,
            pendingConversions: snapshot.pendingConversions)
    }

    @discardableResult
    func saveExplorationQuestion(id: String? = nil, document: String, expectedUpdatedAt: Date? = nil) throws -> String {
        guard canWrite, explorationJSONStore != nil else {
            throw V2ExplorationStoreError.persistenceUnavailable
        }
        try migrateLegacyExplorationIfNeeded()
        let fields = V2TaskDocumentContent.split(document)
        let title = fields.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw V2ExplorationStoreError.invalidDocument }

        let updatedAt = Date()
        let question: V2ExplorationQuestion
        if let id {
            guard let index = engine.snapshot.explorationQuestions.firstIndex(where: { $0.id == id }) else {
                throw V2ExplorationStoreError.questionNotFound(id)
            }
            let existing = engine.snapshot.explorationQuestions[index]
            if let expectedUpdatedAt, expectedUpdatedAt != existing.updatedAt {
                throw V2ExplorationStoreError.questionChanged
            }
            question = .init(id: id, title: title,
                note: fields.note.trimmingCharacters(in: .whitespacesAndNewlines),
                updatedAt: updatedAt, treeRootID: existing.treeRootID)
        } else {
            question = V2ExplorationQuestion(title: title,
                note: fields.note.trimmingCharacters(in: .whitespacesAndNewlines),
                updatedAt: updatedAt)
        }
        try engine.saveExplorationQuestion(question)
        explorationSnapshot = .init(questions: engine.snapshot.explorationQuestions,
            pendingConversions: explorationSnapshot.pendingConversions)
        explorationIssueMessage = nil
        return question.id
    }

    @discardableResult
    func growExplorationQuestion(id: String, treeTitle: String, seeds: [String]) throws -> String {
        guard canWrite, V2PluginStore.shared.enabled("tasks") else {
            throw V2ExplorationStoreError.persistenceUnavailable
        }
        guard let explorationJSONStore else {
            throw V2ExplorationStoreError.persistenceUnavailable
        }
        try migrateLegacyExplorationIfNeeded()
        guard let question = engine.snapshot.explorationQuestions.first(where: { $0.id == id }) else {
            throw V2ExplorationStoreError.questionNotFound(id)
        }
        if let rootID = question.treeRootID {
            guard let root = engine.snapshot.tasks.first(where: { $0.id == rootID && $0.status != .archived }) else {
                throw V2ExplorationStoreError.linkedTreeUnavailable(rootID)
            }
            return root.id
        }

        let normalizedTitle = treeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSeeds = seeds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var next = explorationSnapshot
        let pendingIndex = next.pendingConversions.firstIndex { $0.questionID == id }
        var pending: V2ExplorationPendingConversion
        if let pendingIndex {
            // The user's confirmation is durable. A retry must finish that
            // same tree instead of silently changing its title or seed tasks.
            pending = next.pendingConversions[pendingIndex]
            if !engine.snapshot.tasks.contains(where: { $0.id == pending.rootID }) {
                let ids = V2ExplorationQuestion.stableTreeIDs(for: id)
                pending.rootID = ids.rootID
                pending.seedIDs = ids.seedIDs
                next.pendingConversions[pendingIndex] = pending
            }
        } else {
            guard !normalizedTitle.isEmpty, normalizedSeeds.count == 6,
                  normalizedSeeds.allSatisfy({ !$0.isEmpty }) else {
                throw V2GrowthError.sixRequired
            }
            let ids = V2ExplorationQuestion.stableTreeIDs(for: id)
            pending = .init(questionID: id, rootID: ids.rootID,
                seedIDs: ids.seedIDs,
                treeTitle: normalizedTitle, seeds: normalizedSeeds)
            next.pendingConversions.append(pending)
        }

        // Save the user's confirmed intent first. If the app closes after the
        // task snapshot commits, the same IDs let the next tap finish the link.
        try saveLocalExplorationState(next)
        let rootID = try engine.createGrowthTreeFromExploration(questionID: id,
            goal: .init(title: pending.treeTitle), seeds: pending.seeds.map { .init(title: $0) },
            rootID: pending.rootID, seedIDs: pending.seedIDs)
        var completed = explorationSnapshot
        completed.pendingConversions.removeAll { $0.questionID == id }
        try saveLocalExplorationState(completed)
        explorationIssueMessage = nil
        refreshProjection(at: Date())
        return rootID
    }
}
