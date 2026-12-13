import Foundation

/// The optional classification fields edited from an existing task.
///
/// This is deliberately a payload over the existing task fields. It does not
/// introduce a second task taxonomy or share ledger categories.
public struct V2TaskClassification: Codable, Equatable, Sendable {
    public var kind: V2Task.Kind?

    public init(kind: V2Task.Kind? = nil) {
        self.kind = kind
    }
}

public extension V2Engine {
    /// Compatibility entry point for callers using the classification editor.
    @discardableResult
    func updateTaskClassification(
        id: String,
        title: String,
        note: String,
        classification: V2TaskClassification,
        expectedTask: V2Task? = nil,
        at date: Date = Date()
    ) throws -> V2ScheduleReceipt {
        try updateTaskDocument(id: id, title: title, note: note, classification: classification,
                               expectedTask: expectedTask, at: date)
    }

    /// Convenience overload for callers that already have the individual
    /// classification fields.
    @discardableResult
    func updateTaskClassification(
        id: String,
        title: String,
        note: String,
        kind: V2Task.Kind?,
        expectedTask: V2Task? = nil,
        at date: Date = Date()
    ) throws -> V2ScheduleReceipt {
        try updateTaskClassification(
            id: id,
            title: title,
            note: note,
            classification: V2TaskClassification(kind: kind),
            expectedTask: expectedTask,
            at: date
        )
    }
}
