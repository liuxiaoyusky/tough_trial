import Foundation

public enum V2SchedulePrimitive: Codable, Equatable, Sendable {
    case null
    case string(String)
    case number(Double)
    case boolean(Bool)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .boolean(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.typeMismatch(
                V2SchedulePrimitive.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected a JSON primitive")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .string(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case let .boolean(value):
            try container.encode(value)
        }
    }
}

public struct V2ScheduleConflict: Codable, Equatable, Identifiable, Sendable {
    public enum ObjectType: String, Codable, Equatable, Sendable {
        case document
        case context
        case task
        case planItem
        case executionSegment
        case remoteRequest
        case activityTag
        case recurringRule
        case explorationQuestion
        case preamble
        case postamble
    }

    public let objectType: ObjectType
    public let objectID: String
    public let field: String
    public let base: V2SchedulePrimitive
    public let local: V2SchedulePrimitive
    public let remote: V2SchedulePrimitive

    public var id: String {
        "\(objectType.rawValue):\(objectID):\(field)"
    }

    public var focusFieldDisplayName: String? {
        guard objectType == .task else { return nil }
        switch field {
        case "energyLevel": return "精力档"
        case "firstStep": return "最小第一步"
        default: return nil
        }
    }

    public func focusFieldDisplayValue(_ value: V2SchedulePrimitive) -> String? {
        guard objectType == .task else { return nil }
        switch (field, value) {
        case ("energyLevel", .null): return "未指定"
        case let ("energyLevel", .string(raw)): return V2TaskEnergyLevel(rawValue: raw)?.displayName
        case ("firstStep", .null): return "未填写"
        case let ("firstStep", .string(text)): return text
        default: return nil
        }
    }

    public init(
        objectType: ObjectType,
        objectID: String,
        field: String,
        base: V2SchedulePrimitive,
        local: V2SchedulePrimitive,
        remote: V2SchedulePrimitive
    ) {
        self.objectType = objectType
        self.objectID = objectID
        self.field = field
        self.base = base
        self.local = local
        self.remote = remote
    }
}

public struct V2ScheduleMergeResult: Equatable, Sendable {
    public let document: V2ScheduleDocument
    public let conflicts: [V2ScheduleConflict]

    public init(document: V2ScheduleDocument, conflicts: [V2ScheduleConflict]) {
        self.document = document
        self.conflicts = conflicts
    }
}

public enum V2ScheduleMergeError: Error, Equatable, Sendable {
    case differentDocumentID(base: String, local: String, remote: String)
    case invalidDocument(String)
}

public enum V2ScheduleMerge {
    public static func merge(
        base rawBase: V2ScheduleDocument,
        local rawLocal: V2ScheduleDocument,
        remote rawRemote: V2ScheduleDocument
    ) throws -> V2ScheduleMergeResult {
        do {
            try V2ScheduleMarkdown.validate(rawBase)
            try V2ScheduleMarkdown.validate(rawLocal)
            try V2ScheduleMarkdown.validate(rawRemote)
        } catch {
            throw V2ScheduleMergeError.invalidDocument(String(describing: error))
        }
        guard rawBase.id == rawLocal.id, rawBase.id == rawRemote.id else {
            throw V2ScheduleMergeError.differentDocumentID(
                base: rawBase.id,
                local: rawLocal.id,
                remote: rawRemote.id
            )
        }

        if rawBase.version < 7, rawBase == rawLocal, rawBase == rawRemote {
            return .init(document: rawBase, conflicts: [])
        }

        // Versions 1 and 2 predate the activity-tag catalog. A missing section
        // means "not represented", so inherit the merge base catalog rather
        // than interpreting the missing rows as deletions. When the base is also
        // legacy, seed its missing catalog with the initial defaults.
        let base = mergeCompatibleDocument(rawBase, missingCatalog: V2ActivityTag.initial, missingRules: [], missingPlans: [], missingQuestions: [])
        var local = mergeCompatibleDocument(rawLocal, missingCatalog: base.activityTags, missingRules: base.recurringRules,
            missingPlans: base.planItems, missingQuestions: base.explorationQuestions)
        var remote = mergeCompatibleDocument(rawRemote, missingCatalog: base.activityTags, missingRules: base.recurringRules,
            missingPlans: base.planItems, missingQuestions: base.explorationQuestions)

        if base.version >= 7 && (rawLocal.version < 7 || rawRemote.version < 7) {
            let tasks = base.tasks.firstValuesByID
            if rawLocal.version < 7 { inheritFocusFields(in: &local, from: tasks) }
            if rawRemote.version < 7 { inheritFocusFields(in: &remote, from: tasks) }
        }

        var conflicts: [V2ScheduleConflict] = []
        let timeZone = mergedScalar(
            base: .string(base.timeZoneIdentifier),
            local: .string(local.timeZoneIdentifier),
            remote: .string(remote.timeZoneIdentifier),
            objectType: .document,
            objectID: base.id,
            field: "timeZoneIdentifier",
            conflicts: &conflicts
        )
        let preamble = mergedFreeText(
            base: base.preamble,
            local: local.preamble,
            remote: remote.preamble,
            objectType: .preamble,
            objectID: base.id,
            conflicts: &conflicts
        )
        let postamble = mergedFreeText(
            base: base.postamble,
            local: local.postamble,
            remote: remote.postamble,
            objectType: .postamble,
            objectID: base.id,
            conflicts: &conflicts
        )

        let mergedContexts = mergeContexts(
            base: base.taskContexts,
            local: local.taskContexts,
            remote: remote.taskContexts,
            conflicts: &conflicts
        )
        let mergedActivityTags = mergeActivityTags(
            base: base.activityTags,
            local: local.activityTags,
            remote: remote.activityTags,
            conflicts: &conflicts
        )
        let mergedExplorationQuestions = mergeExplorationQuestions(
            base: base.explorationQuestions,
            local: local.explorationQuestions,
            remote: remote.explorationQuestions,
            conflicts: &conflicts
        )
        let mergedTasks = try mergeTasks(
            base: base.tasks,
            local: local.tasks,
            remote: remote.tasks,
            conflicts: &conflicts
        )
        let mergedPlans = mergePlans(
            base: base.planItems,
            local: local.planItems,
            remote: remote.planItems,
            conflicts: &conflicts
        )
        let mergedExecutions = mergeExecutions(
            base: base.executionSegments,
            local: local.executionSegments,
            remote: remote.executionSegments,
            conflicts: &conflicts
        )

        var merged = V2ScheduleDocument(
            version: max(base.version, local.version, remote.version),
            id: base.id,
            timeZoneIdentifier: stringValue(timeZone) ?? local.timeZoneIdentifier,
            taskContexts: mergedContexts,
            tasks: mergedTasks,
            planItems: mergedPlans,
            executionSegments: mergedExecutions,
            remoteRequests: try mergeRequests(base: base.remoteRequests, local: local.remoteRequests, remote: remote.remoteRequests, conflicts: &conflicts),
            preamble: preamble,
            postamble: postamble,
            activityTags: mergedActivityTags,
            recurringRules: try mergeRules(base: base.recurringRules, local: local.recurringRules, remote: remote.recurringRules, conflicts: &conflicts),
            explorationQuestions: mergedExplorationQuestions
        )
        merged = preservingOccurrenceVersions(in: merged, from: [base, local, remote])
        do {
            try V2ScheduleMarkdown.validate(merged)
        } catch {
            throw V2ScheduleMergeError.invalidDocument(String(describing: error))
        }
        return V2ScheduleMergeResult(document: merged, conflicts: conflicts)
    }
}

extension V2ScheduleMerge {
    private static func inheritFocusFields(in document: inout V2ScheduleDocument, from baseline: [String: V2Task]) {
        for index in document.tasks.indices {
            guard let task = baseline[document.tasks[index].id] else { continue }
            document.tasks[index].energyLevel = task.energyLevel
            document.tasks[index].firstStep = task.firstStep
        }
    }

    /// Keep templates required by retained occurrence snapshots without changing the chosen future rule.
    static func preservingOccurrenceVersions(in document: V2ScheduleDocument,
                                              from sources: [V2ScheduleDocument]) -> V2ScheduleDocument {
        var result = document
        for index in result.recurringRules.indices {
            let rule = result.recurringRules[index]
            let activeIDs = Set(rule.versions.map(\.id))
            var history = (rule.historicalVersions ?? []).filter { !activeIDs.contains($0.id) }
            var knownIDs = activeIDs.union(history.map(\.id))
            for plan in result.planItems {
                guard let origin = plan.dailyOccurrence, origin.ruleID == rule.id,
                      !knownIDs.contains(origin.templateVersionID) else { continue }
                let candidates = sources.flatMap { source in
                    source.recurringRules.filter { $0.id == rule.id && $0.taskID == rule.taskID && $0.timeZoneIdentifier == rule.timeZoneIdentifier }
                        .flatMap { $0.versions + ($0.historicalVersions ?? []) }
                }
                if let version = candidates.first(where: {
                    $0.id == origin.templateVersionID && $0.title == origin.originalTitle && $0.note == origin.originalNote
                }) {
                    history.append(version)
                    knownIDs.insert(version.id)
                }
            }
            result.recurringRules[index].historicalVersions = history.isEmpty ? nil : history.sorted { $0.id < $1.id }
        }
        return result
    }
}

private extension V2ScheduleMerge {
    typealias PrimitiveMap = [String: V2SchedulePrimitive]

    /// Inputs have already passed document validation. Keep the common order and presence
    /// rules, but never reconstruct untouched records through the field/date codecs.
    static func mergeRows<Row: Identifiable & Equatable>(
        _ base: [Row], _ local: [Row], _ remote: [Row],
        resolve: (String, Row?, Row?, Row?) throws -> Row?
    ) rethrows -> [Row] where Row.ID == String {
        if base == local && base == remote { return base }
        let before = base.firstValuesByID
        let here = local.firstValuesByID
        let there = remote.firstValuesByID
        let ids = mergeIDs(base: base.map(\.id), local: local.map(\.id), remote: remote.map(\.id))
        return try ids.compactMap { id in
            let b = before[id], l = here[id], r = there[id]
            if let b, b == l && b == r { return b }
            return try resolve(id, b, l, r)
        }
    }

    static func mergeContexts(
        base: [V2TaskContext],
        local: [V2TaskContext],
        remote: [V2TaskContext],
        conflicts: inout [V2ScheduleConflict]
    ) -> [V2TaskContext] {
        mergeRows(base, local, remote) { id, b, l, r in
            guard let candidate = mergePresence(base: b, local: l, remote: r) else { return nil }
            guard let localCandidate = l, let remoteCandidate = r else { return candidate }
            return mergeContextFields(
                id: id,
                base: b,
                local: localCandidate,
                remote: remoteCandidate,
                conflicts: &conflicts
            )
        }
    }

    static func mergeActivityTags(
        base: [V2ActivityTag],
        local: [V2ActivityTag],
        remote: [V2ActivityTag],
        conflicts: inout [V2ScheduleConflict]
    ) -> [V2ActivityTag] {
        mergeRows(base, local, remote) { id, b, l, r in
            guard let b else {
                guard let l else { return r }
                guard let r else { return l }
                return mergeActivityTagFields(id: id, base: nil, local: l, remote: r, conflicts: &conflicts)
            }
            guard let l else {
                guard let r else { return nil }
                guard r != b else { return nil }
                conflicts.append(.init(objectType: .activityTag, objectID: id, field: "presence",
                    base: activityTagRecord(b), local: .null, remote: activityTagRecord(r)))
                return nil
            }
            guard let r else {
                guard l != b else { return nil }
                conflicts.append(.init(objectType: .activityTag, objectID: id, field: "presence",
                    base: activityTagRecord(b), local: activityTagRecord(l), remote: .null))
                return l
            }
            return mergeActivityTagFields(id: id, base: b, local: l, remote: r, conflicts: &conflicts)
        }
    }

    static func mergeExplorationQuestions(
        base: [V2ExplorationQuestion],
        local: [V2ExplorationQuestion],
        remote: [V2ExplorationQuestion],
        conflicts: inout [V2ScheduleConflict]
    ) -> [V2ExplorationQuestion] {
        mergeRows(base, local, remote) { id, b, l, r in
            guard let b else {
                guard let l else { return r }
                guard let r else { return l }
                return mergeExplorationQuestionFields(id: id, base: nil, local: l, remote: r, conflicts: &conflicts)
            }
            guard let l else {
                guard let r else { return nil }
                guard r != b else { return nil }
                conflicts.append(.init(objectType: .explorationQuestion, objectID: id, field: "presence",
                    base: explorationQuestionRecord(b), local: .null, remote: explorationQuestionRecord(r)))
                return nil
            }
            guard let r else {
                guard l != b else { return nil }
                conflicts.append(.init(objectType: .explorationQuestion, objectID: id, field: "presence",
                    base: explorationQuestionRecord(b), local: explorationQuestionRecord(l), remote: .null))
                return l
            }
            return mergeExplorationQuestionFields(id: id, base: b, local: l, remote: r, conflicts: &conflicts)
        }
    }

    static func mergeCompatibleDocument(
        _ document: V2ScheduleDocument,
        missingCatalog: [V2ActivityTag],
        missingRules: [V2RecurringRule],
        missingPlans: [V2PlanItem],
        missingQuestions: [V2ExplorationQuestion]
    ) -> V2ScheduleDocument {
        var compatible = document
        if document.version < 3 {
            compatible.version = 3
            compatible.activityTags = missingCatalog
        }
        if document.version < 5 {
            compatible.recurringRules = missingRules
            let plansByID = missingPlans.firstValuesByID
            for index in compatible.planItems.indices {
                guard let original = plansByID[compatible.planItems[index].id] else { continue }
                compatible.planItems[index].note = original.note
                compatible.planItems[index].dailyOccurrence = original.dailyOccurrence
            }
            if !missingRules.isEmpty || compatible.planItems.contains(where: { $0.note != nil || $0.dailyOccurrence != nil }) {
                compatible.version = 5
            }
        }
        if document.version < 6 && compatible.explorationQuestions.isEmpty {
            compatible.explorationQuestions = missingQuestions
        }
        return compatible
    }

    static func record<T: Encodable>(_ value: T?) throws -> V2SchedulePrimitive {
        guard let value else { return .null }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return .string(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    static func decodeRecord<T: Decodable>(_ value: V2SchedulePrimitive?, as type: T.Type) -> T? {
        guard case let .string(json) = value else { return nil }
        return try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    static func mergeRules(base: [V2RecurringRule], local: [V2RecurringRule], remote: [V2RecurringRule],
                           conflicts: inout [V2ScheduleConflict]) throws -> [V2RecurringRule] {
        try mergeRows(base, local, remote) { id, b, localRow, remoteRow in
            // Missing rows retain the base, as tasks and plans do. Ending is an explicit version,
            // so local recovery or an omitted row cannot orphan a preserved daily occurrence.
            let l = localRow ?? b
            let r = remoteRow ?? b
            let value = mergedScalar(base: try record(b), local: try record(l), remote: try record(r),
                objectType: .recurringRule, objectID: id, field: "rule", conflicts: &conflicts)
            return decodeRecord(value, as: V2RecurringRule.self)
        }
    }

    static func explorationQuestionRecord(_ question: V2ExplorationQuestion?) -> V2SchedulePrimitive {
        guard let question else { return .null }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(question) else { return .null }
        return .string(String(decoding: data, as: UTF8.self))
    }

    static func activityTagRecord(_ tag: V2ActivityTag?) -> V2SchedulePrimitive {
        guard let tag else { return .null }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(tag) else { return .null }
        return .string(String(decoding: data, as: UTF8.self))
    }

    static func mergeTasks(
        base: [V2Task],
        local: [V2Task],
        remote: [V2Task],
        conflicts: inout [V2ScheduleConflict]
    ) throws -> [V2Task] {
        try mergeRows(base, local, remote) { id, b, l, r in
            guard let candidate = mergePresence(base: b, local: l, remote: r) else { return nil }
            if let b, b.status != .archived {
                let localRemoved = l == nil || l?.status == .archived
                let remoteRemoved = r == nil || r?.status == .archived
                let edit = localRemoved ? r : l
                if localRemoved != remoteRemoved, let edit, (b.hasFocusFields || edit.hasFocusFields),
                   taskValues(b).filter({ $0.key != "updatedAt" }) != taskValues(edit).filter({ $0.key != "updatedAt" }) {
                    conflicts.append(.init(objectType: .task, objectID: id, field: "presence",
                        base: try record(b), local: try record(l), remote: try record(r)))
                    // Keep the editable row until the user chooses how to handle the deletion.
                    return edit
                }
            }
            guard let localCandidate = l, let remoteCandidate = r else { return candidate }
            if b == nil, let combined = mergeConcurrentGrowthCreation(localCandidate, remoteCandidate) { return combined }
            return mergeTaskFields(
                id: id,
                base: b,
                local: localCandidate,
                remote: remoteCandidate,
                conflicts: &conflicts
            )
        }
    }

    static func mergePlans(
        base: [V2PlanItem],
        local: [V2PlanItem],
        remote: [V2PlanItem],
        conflicts: inout [V2ScheduleConflict]
    ) -> [V2PlanItem] {
        mergeRows(base, local, remote) { id, b, l, r in
            guard let candidate = mergePresence(base: b, local: l, remote: r) else { return nil }
            guard let localCandidate = l, let remoteCandidate = r else { return candidate }
            var planBase = b
            if planBase == nil, let origin = localCandidate.dailyOccurrence,
               origin == remoteCandidate.dailyOccurrence,
               localCandidate.taskID == remoteCandidate.taskID,
               let zone = TimeZone(identifier: origin.timeZoneIdentifier) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = zone
                formatter.dateFormat = "yyyy-MM-dd"
                if let date = formatter.date(from: origin.localDay) {
                    planBase = V2PlanItem(id: origin.planID, date: date, taskID: localCandidate.taskID,
                        title: origin.originalTitle, note: origin.originalNote, dailyOccurrence: origin)
                }
            }
            return mergePlanFields(
                id: id,
                base: planBase,
                local: localCandidate,
                remote: remoteCandidate,
                conflicts: &conflicts
            )
        }
    }

    static func mergeExecutions(
        base: [V2ExecutionSegment],
        local: [V2ExecutionSegment],
        remote: [V2ExecutionSegment],
        conflicts: inout [V2ScheduleConflict]
    ) -> [V2ExecutionSegment] {
        mergeRows(base, local, remote) { id, b, l, r in
            guard let candidate = mergePresence(base: b, local: l, remote: r) else { return nil }
            guard let localCandidate = l ?? b, let remoteCandidate = r ?? b else { return candidate }
            return mergeExecutionFields(
                id: id,
                base: b,
                local: localCandidate,
                remote: remoteCandidate,
                conflicts: &conflicts
            )
        }
    }

    static func mergeRequests(
        base: [V2ScheduleRemoteRequest], local: [V2ScheduleRemoteRequest], remote: [V2ScheduleRemoteRequest],
        conflicts: inout [V2ScheduleConflict]
    ) throws -> [V2ScheduleRemoteRequest] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func value(_ request: V2ScheduleRemoteRequest?) throws -> V2SchedulePrimitive {
            guard let request else { return .null }
            return .string(String(decoding: try encoder.encode(request), as: UTF8.self))
        }
        return try mergeRows(base, local, remote) { id, b, localRow, remoteRow in
            let l = localRow ?? b
            let r = remoteRow ?? b
            if let b, b.status != .pending, l != b || r != b {
                conflicts.append(.init(objectType: .remoteRequest, objectID: id, field: "request",
                    base: try value(b), local: try value(l), remote: try value(r)))
                return b
            }
            if l == r { return l }
            if l == b { return r }
            if r == b { return l }
            // Prompt and processing result are one unit: a result cannot attach to a different prompt.
            conflicts.append(.init(objectType: .remoteRequest, objectID: id, field: "request",
                base: try value(b), local: try value(l), remote: try value(r)))
            return l ?? r
        }
    }

    static func mergePresence<T: Equatable>(base: T?, local: T?, remote: T?) -> T? {
        if let base {
            if local == nil && remote == nil { return base }
            return local ?? remote ?? base
        }
        return local ?? remote
    }

    static func mergeIDs(base: [String], local: [String], remote: [String]) -> [String] {
        let ordered: [String]
        if local == remote || remote == base {
            ordered = local + base
        } else if local == base {
            ordered = remote + base
        } else {
            // Concurrent additions need the same order regardless of which device merges.
            ordered = base + Set(local + remote).subtracting(base).sorted()
        }
        var seen = Set<String>()
        var result: [String] = []
        for id in ordered where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    static func mergeExplorationQuestionFields(
        id: String,
        base: V2ExplorationQuestion?,
        local: V2ExplorationQuestion,
        remote: V2ExplorationQuestion,
        conflicts: inout [V2ScheduleConflict]
    ) -> V2ExplorationQuestion {
        let values = mergeFields(
            base: base.map(explorationQuestionValues) ?? [:],
            local: explorationQuestionValues(local),
            remote: explorationQuestionValues(remote),
            objectType: .explorationQuestion,
            objectID: id,
            conflicts: &conflicts
        )
        return V2ExplorationQuestion(
            id: id,
            title: stringValue(values["title"]) ?? local.title,
            note: stringValue(values["note"]) ?? "",
            updatedAt: dateValue(values["updatedAt"], fallback: local.updatedAt),
            treeRootID: stringValue(values["treeRootID"])
        )
    }

    static func mergeContextFields(
        id: String,
        base: V2TaskContext?,
        local: V2TaskContext,
        remote: V2TaskContext,
        conflicts: inout [V2ScheduleConflict]
    ) -> V2TaskContext {
        let values = mergeFields(
            base: base.map(contextValues) ?? [:],
            local: contextValues(local),
            remote: contextValues(remote),
            objectType: .context,
            objectID: id,
            conflicts: &conflicts
        )
        return V2TaskContext(
            id: id,
            title: stringValue(values["title"]) ?? local.title,
            note: stringValue(values["note"]) ?? "",
            colorName: stringValue(values["colorName"]) ?? local.colorName,
            createdAt: dateValue(values["createdAt"], fallback: local.createdAt),
            updatedAt: dateValue(values["updatedAt"], fallback: local.updatedAt),
            archivedAt: optionalDateValue(values["archivedAt"])
        )
    }

    static func mergeConcurrentGrowthCreation(_ local: V2Task, _ remote: V2Task) -> V2Task? {
        guard let growth = local.growth, remote.growth == growth else { return nil }
        var comparableLocal = local
        comparableLocal.createdAt = remote.createdAt
        comparableLocal.updatedAt = remote.updatedAt
        guard comparableLocal == remote else { return nil }
        var merged = local
        merged.createdAt = min(local.createdAt, remote.createdAt)
        merged.updatedAt = max(local.updatedAt, remote.updatedAt)
        return merged
    }

    static func mergeTaskFields(
        id: String,
        base: V2Task?,
        local: V2Task,
        remote: V2Task,
        conflicts: inout [V2ScheduleConflict]
    ) -> V2Task {
        let values = mergeFields(
            base: base.map(taskValues) ?? [:],
            local: taskValues(local),
            remote: taskValues(remote),
            objectType: .task,
            objectID: id,
            conflicts: &conflicts
        )
        let sourceKind = stringValue(values["source.kind"])
        let sourceKey = stringValue(values["source.key"])
        let source: V2TaskSourceReference?
        if let sourceKind, let sourceKey, let kind = V2TaskSourceReference.Kind(rawValue: sourceKind) {
            source = V2TaskSourceReference(
                kind: kind,
                key: sourceKey,
                location: stringValue(values["source.location"]),
                updatedAt: optionalDateValue(values["source.updatedAt"])
            )
        } else {
            source = nil
        }
        let activityTagState = decodeActivityTagState(values["activityTag"])
        return V2Task(
            id: id,
            contextID: stringValue(values["contextID"]),
            parentID: stringValue(values["parentID"]),
            title: stringValue(values["title"]) ?? local.title,
            note: stringValue(values["note"]) ?? "",
            kind: enumValue(values["kind"], as: V2Task.Kind.self),
            status: enumValue(values["status"], as: V2Task.Status.self) ?? local.status,
            createdAt: dateValue(values["createdAt"], fallback: local.createdAt),
            updatedAt: dateValue(values["updatedAt"], fallback: local.updatedAt),
            completedAt: optionalDateValue(values["completedAt"]),
            archivedAt: optionalDateValue(values["archivedAt"]),
            sourceReference: source,
            growth: try? V2TaskGrowth.decode(stringValue(values["growth"])),
            activityTag: activityTagState?.assignment,
            activityTagRevision: activityTagState?.revision,
            activityTagSuggestion: local.activityTagSuggestion,
            energyLevel: enumValue(values["energyLevel"], as: V2TaskEnergyLevel.self),
            firstStep: stringValue(values["firstStep"])
        )
    }

    static func mergeActivityTagFields(
        id: String,
        base: V2ActivityTag?,
        local: V2ActivityTag,
        remote: V2ActivityTag,
        conflicts: inout [V2ScheduleConflict]
    ) -> V2ActivityTag {
        let values = mergeFields(
            base: base.map(activityTagValues) ?? [:],
            local: activityTagValues(local),
            remote: activityTagValues(remote),
            objectType: .activityTag,
            objectID: id,
            conflicts: &conflicts
        )
        return V2ActivityTag(
            id: id,
            name: stringValue(values["name"]) ?? local.name,
            group: stringValue(values["group"]) ?? local.group,
            description: stringValue(values["description"]) ?? local.description,
            archived: booleanValue(values["archived"]) ?? local.archived
        )
    }

    static func mergePlanFields(
        id: String,
        base: V2PlanItem?,
        local: V2PlanItem,
        remote: V2PlanItem,
        conflicts: inout [V2ScheduleConflict]
    ) -> V2PlanItem {
        let values = mergeFields(
            base: base.map(planValues) ?? [:],
            local: planValues(local),
            remote: planValues(remote),
            objectType: .planItem,
            objectID: id,
            conflicts: &conflicts
        )
        return V2PlanItem(
            id: id,
            date: dateValue(values["date"], fallback: local.date),
            startAt: optionalDateValue(values["startAt"]),
            endAt: optionalDateValue(values["endAt"]),
            taskID: stringValue(values["taskID"]),
            title: stringValue(values["title"]) ?? local.title,
            sourceDraftID: stringValue(values["sourceDraftID"]),
            status: enumValue(values["status"], as: V2PlanItem.Status.self) ?? local.status,
            note: stringValue(values["note"]),
            dailyOccurrence: decodeRecord(values["dailyOccurrence"], as: V2DailyOccurrence.self)
        )
    }

    static func mergeExecutionFields(
        id: String,
        base: V2ExecutionSegment?,
        local: V2ExecutionSegment,
        remote: V2ExecutionSegment,
        conflicts: inout [V2ScheduleConflict]
    ) -> V2ExecutionSegment {
        // User corrections travel with their audit chain. Merge the whole interval,
        // never combine a start from one device with an end from the other.
        if let base, V2ExecutionTimeCorrection.authorizes(local, from: base) || V2ExecutionTimeCorrection.authorizes(remote, from: base) {
            func sameTiming(_ a: V2ExecutionSegment, _ b: V2ExecutionSegment) -> Bool {
                V2ExecutionTimeCorrection.Timing(a).matches(.init(b)) && a.timeCorrections == b.timeCorrections
            }
            var chosen: V2ExecutionSegment
            if sameTiming(local, remote) { chosen = local }
            else if sameTiming(local, base), V2ExecutionTimeCorrection.authorizes(remote, from: base) { chosen = remote }
            else if sameTiming(remote, base), V2ExecutionTimeCorrection.authorizes(local, from: base) { chosen = local }
            else {
                chosen = base
                func description(_ s: V2ExecutionSegment) -> V2SchedulePrimitive {
                    .string(s.id + ": " + encodeISO(s.startAt) + " → " + (s.endAt.map(encodeISO) ?? "仍在计时")
                        + "；修正于 " + (s.timeCorrections?.last.map { encodeISO($0.correctedAt) } ?? "未修正"))
                }
                conflicts.append(.init(objectType: .executionSegment, objectID: id, field: "timeCorrections",
                    base: description(base), local: description(local), remote: description(remote)))
            }
            // A correction may not smuggle an identity change from the other side.
            for candidate in [local, remote] {
                if candidate.taskID != base.taskID || candidate.sessionID != base.sessionID || candidate.titleSnapshot != base.titleSnapshot
                    || candidate.source != base.source || candidate.createdFromPlanItemID != base.createdFromPlanItemID {
                    conflicts.append(.init(objectType: .executionSegment, objectID: id, field: "taskID",
                        base: base.taskID.map(V2SchedulePrimitive.string) ?? .null,
                        local: local.taskID.map(V2SchedulePrimitive.string) ?? .null,
                        remote: remote.taskID.map(V2SchedulePrimitive.string) ?? .null))
                    chosen = base
                }
            }
            chosen.note = stringValue(mergedScalar(base: .string(base.note), local: .string(local.note), remote: .string(remote.note),
                objectType: .executionSegment, objectID: id, field: "note", conflicts: &conflicts)) ?? base.note
            return chosen
        }
        var values = mergeFields(
            base: base.map(executionValues) ?? [:],
            local: executionValues(local),
            remote: executionValues(remote),
            objectType: .executionSegment,
            objectID: id,
            conflicts: &conflicts
        )
        if let base {
            let original = executionValues(base)
            let localValues = executionValues(local)
            let remoteValues = executionValues(remote)
            var immutableFields = ["sessionID", "taskID", "titleSnapshot", "startAt", "source", "createdFromPlanItemID", "timeCorrections"]
            if base.endAt != nil { immutableFields += ["endAt", "endReason"] }
            for field in immutableFields {
                let value = original[field] ?? .null
                let l = localValues[field] ?? .null
                let r = remoteValues[field] ?? .null
                if !equivalent(l, value, field: field) || !equivalent(r, value, field: field) {
                    conflicts.removeAll { $0.objectType == .executionSegment && $0.objectID == id && $0.field == field }
                    conflicts.append(.init(objectType: .executionSegment, objectID: id, field: field, base: value, local: l, remote: r))
                }
                values[field] = value
            }
        }
        return V2ExecutionSegment(
            id: id,
            sessionID: stringValue(values["sessionID"]),
            taskID: stringValue(values["taskID"]),
            titleSnapshot: stringValue(values["titleSnapshot"]) ?? local.titleSnapshot,
            startAt: dateValue(values["startAt"], fallback: local.startAt),
            endAt: optionalDateValue(values["endAt"]),
            endReason: enumValue(values["endReason"], as: V2ExecutionSegment.EndReason.self),
            source: enumValue(values["source"], as: V2ExecutionSegment.Source.self) ?? local.source,
            createdFromPlanItemID: stringValue(values["createdFromPlanItemID"]),
            note: stringValue(values["note"]) ?? "",
            timeCorrections: try? V2ExecutionTimeCorrection.decode(stringValue(values["timeCorrections"]))
        )
    }

    static func mergeFields(
        base: PrimitiveMap,
        local: PrimitiveMap,
        remote: PrimitiveMap,
        objectType: V2ScheduleConflict.ObjectType,
        objectID: String,
        conflicts: inout [V2ScheduleConflict]
    ) -> PrimitiveMap {
        let keys = Set(base.keys).union(local.keys).union(remote.keys).sorted()
        var result: PrimitiveMap = [:]
        for key in keys {
            let value = mergedScalar(
                base: base[key] ?? .null,
                local: local[key] ?? .null,
                remote: remote[key] ?? .null,
                objectType: objectType,
                objectID: objectID,
                field: key,
                conflicts: &conflicts
            )
            result[key] = value
        }
        return result
    }

    static func mergedScalar(
        base: V2SchedulePrimitive,
        local: V2SchedulePrimitive,
        remote: V2SchedulePrimitive,
        objectType: V2ScheduleConflict.ObjectType,
        objectID: String,
        field: String,
        conflicts: inout [V2ScheduleConflict]
    ) -> V2SchedulePrimitive {
        if ["updatedAt", "source.updatedAt"].contains(field),
           case let .string(l) = local, case let .string(r) = remote,
           let localDate = decodeISO(l), let remoteDate = decodeISO(r) {
            return localDate >= remoteDate ? local : remote
        }
        if equivalent(local, remote, field: field) { return local }
        if equivalent(local, base, field: field) { return remote }
        if equivalent(remote, base, field: field) { return local }
        conflicts.append(
            V2ScheduleConflict(
                objectType: objectType,
                objectID: objectID,
                field: field,
                base: base,
                local: local,
                remote: remote
            )
        )
        return local
    }

    static func equivalent(_ lhs: V2SchedulePrimitive, _ rhs: V2SchedulePrimitive, field: String) -> Bool {
        if lhs == rhs { return true }
        let dateFields: Set<String> = ["date", "startAt", "endAt", "createdAt", "updatedAt", "completedAt", "archivedAt", "source.updatedAt"]
        guard dateFields.contains(field), case let .string(a) = lhs, case let .string(b) = rhs,
              let first = decodeISO(a), let second = decodeISO(b) else { return false }
        // Legacy snapshots encode Unix Double seconds. Their unit of precision can be larger
        // than Date's reference-epoch precision; do not mistake that conversion for an edit.
        let precision = max(first.timeIntervalSince1970.ulp, second.timeIntervalSince1970.ulp)
        return abs(first.timeIntervalSince(second)) <= precision
    }

    static func mergedFreeText(
        base: String,
        local: String,
        remote: String,
        objectType: V2ScheduleConflict.ObjectType,
        objectID: String,
        conflicts: inout [V2ScheduleConflict]
    ) -> String {
        let value = mergedScalar(
            base: .string(base),
            local: .string(local),
            remote: .string(remote),
            objectType: objectType,
            objectID: objectID,
            field: "text",
            conflicts: &conflicts
        )
        guard case let .string(text) = value else { return local }
        if local != remote, local != base, remote != base {
            return "<<<<<<< local\n\(local)\n=======\n\(remote)\n>>>>>>> remote"
        }
        return text
    }

    static func contextValues(_ context: V2TaskContext) -> PrimitiveMap {
        [
            "title": .string(context.title),
            "note": .string(context.note),
            "colorName": .string(context.colorName),
            "createdAt": .string(encodeISO(context.createdAt)),
            "updatedAt": .string(encodeISO(context.updatedAt)),
            "archivedAt": context.archivedAt.map { .string(encodeISO($0)) } ?? .null
        ]
    }

    static func explorationQuestionValues(_ question: V2ExplorationQuestion) -> PrimitiveMap {
        [
            "title": .string(question.title),
            "note": .string(question.note),
            "updatedAt": .string(encodeISO(question.updatedAt)),
            "treeRootID": question.treeRootID.map(V2SchedulePrimitive.string) ?? .null
        ]
    }

    static func taskValues(_ task: V2Task) -> PrimitiveMap {
        [
            "contextID": task.contextID.map(V2SchedulePrimitive.string) ?? .null,
            "parentID": task.parentID.map(V2SchedulePrimitive.string) ?? .null,
            "title": .string(task.title),
            "note": .string(task.note),
            "kind": task.kind.map { .string($0.rawValue) } ?? .null,
            "status": .string(task.status.rawValue),
            "createdAt": .string(encodeISO(task.createdAt)),
            "updatedAt": .string(encodeISO(task.updatedAt)),
            "completedAt": task.completedAt.map { .string(encodeISO($0)) } ?? .null,
            "archivedAt": task.archivedAt.map { .string(encodeISO($0)) } ?? .null,
            "source.kind": task.sourceReference.map { .string($0.kind.rawValue) } ?? .null,
            "source.key": task.sourceReference.map { .string($0.key) } ?? .null,
            "source.location": task.sourceReference?.location.map(V2SchedulePrimitive.string) ?? .null,
            "source.updatedAt": task.sourceReference?.updatedAt.map { .string(encodeISO($0)) } ?? .null,
            "growth": task.growth.map { .string($0.json) } ?? .null,
            "activityTag": encodeActivityTagState(task.activityTag, revision: task.activityTagRevision),
            "energyLevel": task.energyLevel.map { .string($0.rawValue) } ?? .null,
            "firstStep": task.firstStep.map(V2SchedulePrimitive.string) ?? .null
        ]
    }

    static func activityTagValues(_ tag: V2ActivityTag) -> PrimitiveMap {
        [
            "name": .string(tag.name),
            "group": .string(tag.group),
            "description": .string(tag.description),
            "archived": .boolean(tag.archived)
        ]
    }

    static func encodeActivityTagState(_ assignment: V2ActivityTagAssignment?, revision: String?) -> V2SchedulePrimitive {
        let value = V2ActivityTagTaskState(assignment: assignment, revision: revision)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return .null }
        return .string(String(decoding: data, as: UTF8.self))
    }

    static func decodeActivityTagState(_ value: V2SchedulePrimitive?) -> V2ActivityTagTaskState? {
        guard let raw = stringValue(value) else { return nil }
        return try? JSONDecoder().decode(V2ActivityTagTaskState.self, from: Data(raw.utf8))
    }

    static func planValues(_ item: V2PlanItem) -> PrimitiveMap {
        [
            "date": .string(encodeISO(item.date)),
            "startAt": item.startAt.map { .string(encodeISO($0)) } ?? .null,
            "endAt": item.endAt.map { .string(encodeISO($0)) } ?? .null,
            "taskID": item.taskID.map(V2SchedulePrimitive.string) ?? .null,
            "title": .string(item.title),
            "sourceDraftID": item.sourceDraftID.map(V2SchedulePrimitive.string) ?? .null,
            "status": .string(item.status.rawValue),
            "note": item.note.map(V2SchedulePrimitive.string) ?? .null,
            "dailyOccurrence": (try? record(item.dailyOccurrence)) ?? .null
        ]
    }

    static func executionValues(_ segment: V2ExecutionSegment) -> PrimitiveMap {
        [
            "timeCorrections": V2ExecutionTimeCorrection.encode(segment.timeCorrections).map(V2SchedulePrimitive.string) ?? .null,
            "sessionID": segment.sessionID.map(V2SchedulePrimitive.string) ?? .null,
            "taskID": segment.taskID.map(V2SchedulePrimitive.string) ?? .null,
            "titleSnapshot": .string(segment.titleSnapshot),
            "startAt": .string(encodeISO(segment.startAt)),
            "endAt": segment.endAt.map { .string(encodeISO($0)) } ?? .null,
            "endReason": segment.endReason.map { .string($0.rawValue) } ?? .null,
            "source": .string(segment.source.rawValue),
            "createdFromPlanItemID": segment.createdFromPlanItemID.map(V2SchedulePrimitive.string) ?? .null,
            "note": .string(segment.note)
        ]
    }

    static func stringValue(_ value: V2SchedulePrimitive?) -> String? {
        guard case let .string(value) = value else { return nil }
        return value
    }

    static func booleanValue(_ value: V2SchedulePrimitive?) -> Bool? {
        guard case let .boolean(value) = value else { return nil }
        return value
    }

    static func dateValue(_ value: V2SchedulePrimitive?, fallback: Date) -> Date {
        guard let raw = stringValue(value), let date = decodeISO(raw) else { return fallback }
        return date
    }

    static func optionalDateValue(_ value: V2SchedulePrimitive?) -> Date? {
        guard let raw = stringValue(value) else { return nil }
        return decodeISO(raw)
    }

    static func enumValue<T: RawRepresentable>(
        _ value: V2SchedulePrimitive?,
        as type: T.Type
    ) -> T? where T.RawValue == String {
        guard let raw = stringValue(value) else { return nil }
        return T(rawValue: raw)
    }

    static func encodeISO(_ date: Date) -> String { V2ScheduleDateCoding.encode(date) }

    static func decodeISO(_ value: String) -> Date? { V2ScheduleDateCoding.decode(value) }
}

extension V2ScheduleMergeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .differentDocumentID: "这几份文件属于不同日程，无法直接合并。"
        case .invalidDocument: "日程内容暂时无法合并，请检查任务关系与时间；原数据已保留。"
        }
    }
}
