import Foundation

public struct V2ExecutionTimeCorrection: Codable, Equatable, Sendable {
    public struct Timing: Codable, Equatable, Sendable {
        public var start: Date
        public var end: Date?
        public var reason: V2ExecutionSegment.EndReason?
        public init(_ segment: V2ExecutionSegment) {
            start = segment.startAt; end = segment.endAt; reason = segment.endReason
        }
        func matches(_ other: Self) -> Bool {
            V2ScheduleDateCoding.encode(start) == V2ScheduleDateCoding.encode(other.start)
                && end.map(V2ScheduleDateCoding.encode) == other.end.map(V2ScheduleDateCoding.encode)
                && reason == other.reason
        }
        func canAdvance(to other: Self) -> Bool {
            matches(other) || (end == nil && other.end != nil && other.end! >= other.start
                && V2ScheduleDateCoding.encode(start) == V2ScheduleDateCoding.encode(other.start))
        }
    }
    public var id: String
    public var before: Timing
    public var after: Timing
    public var correctedAt: Date

    static func encode(_ items: [Self]?) -> String? {
        guard let items else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try? String(decoding: encoder.encode(items), as: UTF8.self)
    }
    static func decode(_ text: String?) throws -> [Self]? {
        guard let text else { return nil }
        return try JSONDecoder().decode([Self].self, from: Data(text.utf8))
    }
    /// A correction must extend the baseline history and preserve the segment's identity.
    static func authorizes(_ candidate: V2ExecutionSegment, from base: V2ExecutionSegment) -> Bool {
        guard candidate.id == base.id, candidate.taskID == base.taskID, candidate.sessionID == base.sessionID,
              candidate.titleSnapshot == base.titleSnapshot, candidate.source == base.source,
              candidate.createdFromPlanItemID == base.createdFromPlanItemID else { return false }
        let old = base.timeCorrections ?? [], history = candidate.timeCorrections ?? []
        guard history.count > old.count, Array(history.prefix(old.count)) == old else { return false }
        var timing = Timing(base)
        for change in history.dropFirst(old.count) {
            guard timing.canAdvance(to: change.before), change.after.end.map({ $0 >= change.after.start }) ?? true else { return false }
            timing = change.after
        }
        return timing.canAdvance(to: Timing(candidate))
    }
}

public enum V2ExecutionCorrectionError: Error, LocalizedError {
    case changed, invalidTime, overlap, runningConflict
    public var errorDescription: String? {
        switch self {
        case .changed: "这条记录已有变化，请重新打开后调整。"
        case .invalidTime: "结束时间需晚于开始时间，且不能晚于现在。"
        case .overlap: "调整会增加与其他计时记录的重叠，请核对起止时间。"
        case .runningConflict: "已有其他计时正在进行，无法撤销为继续计时。"
        }
    }
}

public extension V2Engine {
    @discardableResult
    func correctExecutionTime(_ original: V2ExecutionSegment, start: Date, end: Date,
                              at now: Date = Date()) throws -> V2ScheduleReceipt {
        guard start < end, end <= now else { throw V2ExecutionCorrectionError.invalidTime }
        var changed = original
        changed.startAt = start; changed.endAt = end
        changed.endReason = original.endReason ?? .paused
        return try commitExecutionCorrection(original, changed: changed, at: now)
    }

    @discardableResult
    func undoExecutionCorrection(receiptID: String, at now: Date = Date()) throws -> V2ScheduleReceipt {
        guard let receipt = snapshot.scheduleReceipts.first(where: { $0.id == receiptID }),
              receipt.requestID.hasPrefix("execution-correction:"), receipt.undoneAt == nil,
              let change = receipt.executionChanges?.first else { throw V2ExecutionCorrectionError.changed }
        var restored = change.after
        restored.startAt = change.before.startAt; restored.endAt = change.before.endAt; restored.endReason = change.before.endReason
        return try commitExecutionCorrection(change.after, changed: restored, undoing: receiptID, at: now)
    }

    private func commitExecutionCorrection(_ original: V2ExecutionSegment, changed: V2ExecutionSegment,
                                           undoing: String? = nil, at now: Date) throws -> V2ScheduleReceipt {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.correctExecutionTime") { snapshot in
            guard let index = snapshot.executionSegments.firstIndex(where: { $0.id == original.id }),
                  snapshot.executionSegments[index] == original else { throw V2ExecutionCorrectionError.changed }
            if changed.endAt == nil && (snapshot.executionSegments.contains(where: { $0.id != original.id && $0.endAt == nil })
                || snapshot.tasks.contains(where: { $0.id == original.taskID && ($0.status == .done || $0.status == .archived) })) {
                throw V2ExecutionCorrectionError.runningConflict
            }
            for other in snapshot.executionSegments where other.id != original.id {
                func overlap(_ segment: V2ExecutionSegment) -> Double {
                    max(0, min(segment.endAt ?? now, other.endAt ?? now).timeIntervalSince(max(segment.startAt, other.startAt)))
                }
                if overlap(changed) > overlap(original) + 0.001 {
                    let witness = undoing.flatMap { id in snapshot.scheduleReceipts.first { $0.id == id } }?
                        .executionChanges?.dropFirst().first { $0.before == other && $0.after == other }
                    guard witness != nil else { throw V2ExecutionCorrectionError.overlap }
                }
            }
            var updated = changed
            updated.timeCorrections = (original.timeCorrections ?? []) + [.init(id: UUID().uuidString,
                before: .init(original), after: .init(changed), correctedAt: now)]
            snapshot.executionSegments[index] = updated
            // Editing history never completes/reopens a completed task or touches a later live segment.
            if let i = snapshot.tasks.firstIndex(where: { $0.id == original.taskID }),
               ![V2Task.Status.done, .archived].contains(snapshot.tasks[i].status),
               original.endAt == nil || changed.endAt == nil {
                snapshot.tasks[i].status = snapshot.executionSegments.contains { $0.taskID == original.taskID && $0.endAt == nil } ? .active : .paused
                snapshot.tasks[i].updatedAt = now
            }
            if let undoing, let i = snapshot.scheduleReceipts.firstIndex(where: { $0.id == undoing }) {
                snapshot.scheduleReceipts[i].undoneAt = now
            }
            let id = UUID().uuidString
            let receipt = V2ScheduleReceipt(id: id, requestID: "execution-correction:" + id,
                summary: undoing == nil ? "已修正执行时间" : "已撤销时间修正", changes: [], createdAt: now,
                executionChanges: [.init(before: original, after: updated)] + snapshot.executionSegments.filter {
                    $0.id != original.id && min($0.endAt ?? now, original.endAt ?? now) > max($0.startAt, original.startAt)
                }.map { .init(before: $0, after: $0) })
            snapshot.scheduleReceipts.append(receipt)
            return receipt
        }
    }
}
