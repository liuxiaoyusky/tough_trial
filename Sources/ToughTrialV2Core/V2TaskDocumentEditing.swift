import Foundation

/// Supplying this value replaces both fields. Each nil explicitly clears its field.
public struct V2TaskFocusDetails: Codable, Equatable, Sendable {
    public let energyLevel: V2TaskEnergyLevel?
    public let firstStep: String?

    public init(energyLevel: V2TaskEnergyLevel?, firstStep: String?) {
        self.energyLevel = energyLevel
        self.firstStep = firstStep?.trimmedIfNotEmpty
    }
}

extension V2AppSnapshot {
    /// A missing field keeps its stored value. An explicit classification can clear the kind.
    mutating func editTaskDocument(at index: Int, title: String?, note: String?,
                                   classification: V2TaskClassification? = nil,
                                   focusDetails: V2TaskFocusDetails? = nil, date: Date,
                                   edits: V2SnapshotEdits? = nil) throws {
        let original = tasks[index]
        var edited = original
        if let title {
            edited.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !edited.title.isEmpty else { throw V2EngineError.blankTitle }
        }
        if let note { edited.note = note }
        if let classification { edited.kind = classification.kind }
        if let focusDetails {
            edited.energyLevel = focusDetails.energyLevel
            edited.firstStep = focusDetails.firstStep?.trimmedIfNotEmpty
        }
        guard edited != original else { return }
        if focusDetails != nil, edited.hasFocusFields || original.hasFocusFields {
            try retainFocusScheduleVersion()
        }
        if (edited.title != original.title || edited.note != original.note),
           recurringRules.contains(where: { $0.taskID == original.id }) {
            throw V2EngineError.invalidScheduleOperation("请在每日规则中修改，下次生效")
        }
        edited.updatedAt = date
        if let edits { edits.tasks.update(&tasks, at: index) { $0 = edited } }
        else { tasks[index] = edited }
    }
}

public extension V2Engine {
    @discardableResult
    func updateTaskFocus(id: String, energyLevel: V2TaskEnergyLevel?, firstStep: String?,
                         expectedTask: V2Task? = nil, at date: Date = Date()) throws -> V2ScheduleReceipt {
        try saveTaskDocumentFields(id: id, title: nil, note: nil, classification: nil,
            focusDetails: .init(energyLevel: energyLevel, firstStep: firstStep), expectedTask: expectedTask, at: date)
    }

    /// Saves one editor document and its undo receipt in the same transaction.
    @discardableResult
    func updateTaskDocument(id: String, title: String, note: String,
                            classification: V2TaskClassification? = nil,
                            focusDetails: V2TaskFocusDetails? = nil,
                            expectedTask: V2Task? = nil, at date: Date = Date()) throws -> V2ScheduleReceipt {
        try saveTaskDocumentFields(id: id, title: title, note: note, classification: classification,
            focusDetails: focusDetails, expectedTask: expectedTask, at: date)
    }

    private func saveTaskDocumentFields(id: String, title: String?, note: String?, classification: V2TaskClassification?,
                                        focusDetails: V2TaskFocusDetails?, expectedTask: V2Task?,
                                        at date: Date) throws -> V2ScheduleReceipt {
        try commitEdits(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot, edits in
            try self.requireUnambiguousTaskID(id)
            guard let index = self.schedulePositions.tasks[id] else {
                throw V2EngineError.taskNotFound(id)
            }
            let original = snapshot.tasks[index]
            guard original.status != .archived else { throw V2EngineError.taskArchived(id) }
            if let expectedTask, original != expectedTask { throw V2EngineError.staleScheduleProposal(id) }
            try snapshot.editTaskDocument(at: index, title: title, note: note, classification: classification,
                                          focusDetails: focusDetails, date: date, edits: edits)
            let edited = snapshot.tasks[index]
            let changes: [V2ScheduleChange] = edited == original ? [] : [.init(taskID: id, before: original, after: edited)]
            let receipt = V2ScheduleReceipt(id: UUID().uuidString, requestID: "task-editor:" + UUID().uuidString,
                summary: "修改任务", changes: changes, createdAt: date)
            snapshot.scheduleReceipts.append(receipt)
            return receipt
        }
    }
}

extension V2Engine {
    /// Shared candidate write for the native editor and material conversion.
    static func appendDocumentTask(title: String, note: String, parentID: String?, contextID: String?,
                                   focusDetails: V2TaskFocusDetails? = nil,
                                   in snapshot: inout V2AppSnapshot, at date: Date, edits: V2SnapshotEdits) -> V2Task {
        let task = V2Task(id: UUID().uuidString, contextID: contextID, parentID: parentID,
            title: title, note: note, createdAt: date, updatedAt: date,
            energyLevel: focusDetails?.energyLevel, firstStep: focusDetails?.firstStep)
        edits.tasks.append(task, to: &snapshot.tasks)
        return task
    }
}
