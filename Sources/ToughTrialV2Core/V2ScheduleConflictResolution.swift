import Foundation

public struct V2ScheduleConflictResolution: Codable, Equatable, Sendable {
    public enum Choice: String, Codable, Sendable { case local, remote, base, mergeText }
    public var id: String
    public var choice: Choice
    public var text: String?
    public init(id: String, choice: Choice, text: String? = nil) { self.id = id; self.choice = choice; self.text = text }
}

public extension V2ScheduleSyncConflict {
    /// Exploration questions and the growth-tree branch linked to them always
    /// require the user to choose each side explicitly. None of these fields
    /// should be sent to an AI conflict resolver.
    var requiresManualReview: Bool {
        let documents = [base, local, remote]
        let linkedRootIDs = Set(documents.flatMap(\.explorationQuestions).compactMap(\.treeRootID))
        var linkedTaskIDs = linkedRootIDs
        var linkedContextIDs = Set<String>()
        var linkedPlanIDs = Set<String>()

        for document in documents {
            for task in document.tasks where linkedRootIDs.contains(task.id) {
                linkedContextIDs.insert(task.contextID ?? "")
                linkedTaskIDs.formUnion(task.growth?.initialTaskIDs ?? [])
            }
        }
        linkedContextIDs.remove("")

        for document in documents {
            var changed = true
            while changed {
                changed = false
                for task in document.tasks where task.parentID.map(linkedTaskIDs.contains) == true {
                    if linkedTaskIDs.insert(task.id).inserted { changed = true }
                }
            }
            for plan in document.planItems where plan.taskID.map(linkedTaskIDs.contains) == true {
                linkedPlanIDs.insert(plan.id)
            }
        }

        let linkedExecutionIDs = Set(documents.flatMap(\.executionSegments).compactMap { segment in
            (segment.taskID.map(linkedTaskIDs.contains) == true
                || segment.createdFromPlanItemID.map(linkedPlanIDs.contains) == true) ? segment.id : nil
        })

        return conflicts.contains { item in
            switch item.objectType {
            case .explorationQuestion:
                true
            case .task:
                linkedTaskIDs.contains(item.objectID)
            case .context:
                linkedContextIDs.contains(item.objectID)
            case .planItem:
                linkedPlanIDs.contains(item.objectID)
            case .executionSegment:
                linkedExecutionIDs.contains(item.objectID)
            default:
                false
            }
        }
    }
}

public enum V2ScheduleConflictOutcome: Equatable, Sendable {
    case resolution([V2ScheduleConflictResolution])
    case clarification(String)
}

public enum V2ScheduleConflictResolutionError: Error, LocalizedError, Sendable {
    case stale, invalidChoice, invalidCandidate
    public var errorDescription: String? {
        switch self {
        case .stale: "冲突内容已有变化，请按最新日程重新处理。"
        case .invalidChoice: "AI 的处理结果不符合当前冲突，双方内容已保留。"
        case .invalidCandidate: "处理后的时间或任务关系仍不完整，尚未应用。"
        }
    }
}

public enum V2ScheduleConflictResolver {
    public static func allowedChoices(for item: V2ScheduleConflict, in conflict: V2ScheduleSyncConflict) -> [V2ScheduleConflictResolution.Choice] {
        if item.objectType == .executionSegment && item.field == "timeCorrections" { return [] }
        if item.objectType == .executionSegment,
           let original = conflict.base.executionSegments.first(where: { $0.id == item.objectID }),
           item.field != "note", (original.endAt != nil || !["endAt", "endReason"].contains(item.field)) {
            return [.base]
        }
        if item.objectType == .remoteRequest,
           conflict.base.remoteRequests.first(where: { $0.id == item.objectID })?.status != .pending,
           conflict.base.remoteRequests.contains(where: { $0.id == item.objectID }) { return [.base] }
        let textFields: Set<String> = ["title", "note", "text"]
        return textFields.contains(item.field) ? [.local, .remote, .base, .mergeText] : [.local, .remote, .base]
    }

    public static func resolve(_ conflict: V2ScheduleSyncConflict, using resolutions: [V2ScheduleConflictResolution]) throws -> V2ScheduleDocument {
        let fresh = try V2ScheduleMerge.merge(base: conflict.base, local: conflict.local, remote: conflict.remote)
        guard fresh.conflicts == conflict.conflicts else { throw V2ScheduleConflictResolutionError.stale }
        guard resolutions.count == conflict.conflicts.count,
              Set(resolutions.map(\.id)).count == resolutions.count,
              Set(resolutions.map(\.id)) == Set(conflict.conflicts.map(\.id)) else { throw V2ScheduleConflictResolutionError.invalidChoice }
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh.document)) as! [String: Any]
        for resolution in resolutions {
            let item = conflict.conflicts.first { $0.id == resolution.id }!
            guard allowedChoices(for: item, in: conflict).contains(resolution.choice) else { throw V2ScheduleConflictResolutionError.invalidChoice }
            let value: V2SchedulePrimitive
            switch resolution.choice {
            case .base: value = item.base
            case .local: value = item.local
            case .remote: value = item.remote
            case .mergeText:
                guard let text = resolution.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 16_000 else {
                    throw V2ScheduleConflictResolutionError.invalidChoice
                }
                value = .string(text)
            }
            if resolution.choice != .mergeText, resolution.text != nil { throw V2ScheduleConflictResolutionError.invalidChoice }
            try patch(item, value: value, document: &object)
        }
        do {
            let decoded = try JSONDecoder().decode(V2ScheduleDocument.self, from: JSONSerialization.data(withJSONObject: object))
            let document = V2ScheduleMerge.preservingOccurrenceVersions(in: decoded,
                from: [conflict.base, conflict.local, conflict.remote])
            try V2Engine.validateDocumentPlacement(document)
            let protected = try V2ScheduleMerge.merge(base: conflict.local, local: conflict.local, remote: document)
            guard protected.conflicts.isEmpty else { throw V2ScheduleConflictResolutionError.invalidCandidate }
            return protected.document
        } catch { throw V2ScheduleConflictResolutionError.invalidCandidate }
    }

    private static func patch(_ item: V2ScheduleConflict, value: V2SchedulePrimitive, document: inout [String: Any]) throws {
        if item.objectType == .preamble || item.objectType == .postamble {
            document[item.objectType == .preamble ? "preamble" : "postamble"] = try jsonValue(value, field: "text")
            return
        }
        if item.objectType == .document {
            guard item.field == "timeZoneIdentifier" else { throw V2ScheduleConflictResolutionError.invalidChoice }
            document[item.field] = try jsonValue(value, field: item.field)
            return
        }
        let collection: String
        switch item.objectType {
        case .context: collection = "taskContexts"
        case .task: collection = "tasks"
        case .activityTag: collection = "activityTags"
        case .recurringRule: collection = "recurringRules"
        case .explorationQuestion: collection = "explorationQuestions"
        case .planItem: collection = "planItems"
        case .executionSegment: collection = "executionSegments"
        case .remoteRequest: collection = "remoteRequests"
        default: throw V2ScheduleConflictResolutionError.invalidChoice
        }
        if item.objectType == .task, item.field == "presence", case .null = value {
            guard var rows = document[collection] as? [[String: Any]],
                  let index = rows.firstIndex(where: { $0["id"] as? String == item.objectID }) else {
                throw V2ScheduleConflictResolutionError.invalidChoice
            }
            // Schedule rows represent intentional removals as archives so other
            // devices can distinguish them from a truncated file.
            rows[index]["status"] = V2Task.Status.archived.rawValue
            rows[index]["archivedAt"] = rows[index]["updatedAt"]
            document[collection] = rows
            return
        }
        if (item.objectType == .task && item.field == "presence")
            || (item.objectType == .activityTag && item.field == "presence")
            || (item.objectType == .explorationQuestion && item.field == "presence")
            || item.objectType == .recurringRule {
            guard var rows = document[collection] as? [[String: Any]] else {
                throw V2ScheduleConflictResolutionError.invalidChoice
            }
            if case .null = value {
                rows.removeAll { $0["id"] as? String == item.objectID }
            } else if case let .string(json) = value,
                      let row = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                      row["id"] as? String == item.objectID {
                if let index = rows.firstIndex(where: { $0["id"] as? String == item.objectID }) {
                    rows[index] = row
                } else {
                    rows.append(row)
                }
            } else {
                throw V2ScheduleConflictResolutionError.invalidChoice
            }
            document[collection] = rows
            return
        }
        guard var rows = document[collection] as? [[String: Any]],
              let index = rows.firstIndex(where: { $0["id"] as? String == item.objectID }) else { throw V2ScheduleConflictResolutionError.invalidChoice }
        if item.objectType == .remoteRequest {
            guard case let .string(json) = value, let row = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  row["id"] as? String == item.objectID else { throw V2ScheduleConflictResolutionError.invalidChoice }
            rows[index] = row
        } else if item.objectType == .task, item.field == "growth" {
            if case .null = value { rows[index]["growth"] = NSNull() }
            else if case let .string(json) = value, let metadata = try V2TaskGrowth.decode(json) {
                rows[index]["growth"] = try JSONSerialization.jsonObject(with: Data(metadata.json.utf8))
            } else { throw V2ScheduleConflictResolutionError.invalidChoice }
        } else if item.objectType == .task, item.field == "activityTag" {
            if case .null = value {
                rows[index]["activityTag"] = NSNull()
                rows[index]["activityTagRevision"] = NSNull()
            } else if case let .string(json) = value,
                      let state = try? JSONDecoder().decode(V2ActivityTagTaskState.self, from: Data(json.utf8)) {
                if let assignment = state.assignment {
                    rows[index]["activityTag"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(assignment))
                } else {
                    rows[index]["activityTag"] = NSNull()
                }
                if let revision = state.revision { rows[index]["activityTagRevision"] = revision }
                else { rows[index]["activityTagRevision"] = NSNull() }
            } else { throw V2ScheduleConflictResolutionError.invalidChoice }
        } else if item.objectType == .planItem, item.field == "dailyOccurrence" {
            if case .null = value { rows[index]["dailyOccurrence"] = NSNull() }
            else if case let .string(json) = value,
                    let metadata = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
                rows[index]["dailyOccurrence"] = metadata
            } else { throw V2ScheduleConflictResolutionError.invalidChoice }
        } else if item.field.hasPrefix("source.") {
            let field = String(item.field.dropFirst("source.".count))
            var source = rows[index]["sourceReference"] as? [String: Any] ?? [:]
            source[field] = try jsonValue(value, field: field)
            rows[index]["sourceReference"] = source
        } else {
            rows[index][item.field] = try jsonValue(value, field: item.field)
        }
        document[collection] = rows
    }

    private static func jsonValue(_ value: V2SchedulePrimitive, field: String) throws -> Any {
        switch value {
        case .null: return NSNull()
        case let .boolean(value): return value
        case let .number(value): return value
        case let .string(value):
            if ["date", "startAt", "endAt", "createdAt", "updatedAt", "completedAt", "archivedAt"].contains(field) {
                guard let date = V2ScheduleDateCoding.decode(value) else { throw V2ScheduleConflictResolutionError.invalidChoice }
                return date.timeIntervalSinceReferenceDate
            }
            return value
        }
    }
}

public extension V2Engine {
    func refreshScheduleSyncConflict() throws -> V2ScheduleSyncConflict? {
        try commit(modules: ["core.sync"], commandID: "core.sync.refreshConflict") { next in
            guard var state = next.scheduleDocumentState, var github = state.github,
                  let old = github.conflict else { return nil }
            let current = next.scheduleDocument(using: state.document)
            guard current != old.local else { return old }
            let merged = try V2ScheduleMerge.merge(base: old.base, local: current, remote: old.remote)
            github.conflict = merged.conflicts.isEmpty ? nil : .init(base: old.base, local: current,
                remote: old.remote, remoteSHA: old.remoteSHA, conflicts: merged.conflicts)
            github.requiresRetry = true
            state.github = github
            next.scheduleDocumentState = state
            return github.conflict
        }
    }

    func applyScheduleConflictResolution(conflictID: String, resolutions: [V2ScheduleConflictResolution], at date: Date = Date()) throws {
        try commit(modules: ["core.sync"], commandID: "core.sync.resolveConflict") { next in
            guard var state = next.scheduleDocumentState, var github = state.github,
                  let conflict = github.conflict, conflict.id == conflictID,
                  next.scheduleDocument(using: state.document) == conflict.local else { throw V2ScheduleConflictResolutionError.stale }
            let resolved = try V2ScheduleConflictResolver.resolve(conflict, using: resolutions)
            state.versions.append(.init(id: conflict.id, createdAt: date, source: .conflictResolution, before: conflict.local, after: resolved))
            state.versions = Array(state.versions.suffix(20))
            state.document = resolved
            if github.lastSuccessfulDocument == nil, github.lastSyncedAt != nil {
                github.lastSuccessfulDocument = github.baseline
            }
            github.baseline = conflict.remote
            github.sha = conflict.remoteSHA
            github.conflict = nil
            github.requiresRetry = true
            github.activeAttemptID = nil
            state.github = github
            next.taskContexts = resolved.taskContexts
            next.tasks = resolved.tasks
            next.activityTags = resolved.activityTags
            next.recurringRules = resolved.recurringRules
            next.planItems = resolved.planItems
            next.executionSegments = resolved.executionSegments
            next.explorationQuestions = resolved.explorationQuestions
            next.scheduleDocumentState = state
        }
    }
}
