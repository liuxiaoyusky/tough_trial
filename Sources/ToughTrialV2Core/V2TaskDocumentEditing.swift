import Foundation

extension V2AppSnapshot {
    /// A missing field keeps its stored value. An explicit classification can clear the kind.
    mutating func editTaskDocument(at index: Int, title: String?, note: String?,
                                   classification: V2TaskClassification? = nil, date: Date,
                                   edits: V2SnapshotEdits? = nil) throws {
        let original = tasks[index]
        var edited = original
        if let title {
            edited.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !edited.title.isEmpty else { throw V2EngineError.blankTitle }
        }
        if let note { edited.note = note }
        if let classification { edited.kind = classification.kind }
        guard edited != original else { return }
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
    /// Saves one editor document and its undo receipt in the same transaction.
    @discardableResult
    func updateTaskDocument(id: String, title: String, note: String,
                            classification: V2TaskClassification? = nil,
                            expectedTask: V2Task? = nil, at date: Date = Date()) throws -> V2ScheduleReceipt {
        try commitEdits(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot, edits in
            try self.requireUnambiguousTaskID(id)
            guard let index = self.schedulePositions.tasks[id] else {
                throw V2EngineError.taskNotFound(id)
            }
            let original = snapshot.tasks[index]
            guard original.status != .archived else { throw V2EngineError.taskArchived(id) }
            if let expectedTask, original != expectedTask { throw V2EngineError.staleScheduleProposal(id) }
            try snapshot.editTaskDocument(at: index, title: title, note: note, classification: classification, date: date, edits: edits)
            let edited = snapshot.tasks[index]
            let changes: [V2ScheduleChange] = edited == original ? [] : [.init(taskID: id, before: original, after: edited)]
            let receipt = V2ScheduleReceipt(id: UUID().uuidString, requestID: "task-editor:" + UUID().uuidString,
                summary: "修改任务", changes: changes, createdAt: date)
            snapshot.scheduleReceipts.append(receipt)
            return receipt
        }
    }
}
