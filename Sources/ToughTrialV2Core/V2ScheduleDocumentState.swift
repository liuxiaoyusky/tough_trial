import Foundation

public struct V2ScheduleDocumentVersion: Codable, Equatable, Identifiable, Sendable {
    public enum Source: String, Codable, Sendable { case fileImport, restore, sync, conflictResolution }
    public var id: String
    public var createdAt: Date
    public var source: Source
    public var before: V2ScheduleDocument
    public var after: V2ScheduleDocument
    public var restoredVersionID: String?
}

public struct V2ScheduleDocumentState: Codable, Equatable, Sendable {
    public var document: V2ScheduleDocument
    public var fileBaseline: V2ScheduleDocument?
    public var bookmark: Data?
    public var fileName: String?
    public var lastFileReadAt: Date?
    public var lastFileWriteAt: Date?
    public var versions: [V2ScheduleDocumentVersion] = []
    public var github: V2ScheduleGitHubState?

    public init(document: V2ScheduleDocument) { self.document = document }

    private enum CodingKeys: String, CodingKey {
        case document, fileBaseline, bookmark, fileName, lastFileReadAt, lastFileWriteAt, versions, github
    }

    struct CurrentFields: Encodable {
        let state: V2ScheduleDocumentState

        func encode(to encoder: Encoder) throws {
            try state.encode(to: encoder, includeVersions: false)
        }
    }

    public func encode(to encoder: Encoder) throws {
        try encode(to: encoder, includeVersions: true)
    }

    private func encode(to encoder: Encoder, includeVersions: Bool) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(document, forKey: .document)
        try fields.encodeIfPresent(fileBaseline, forKey: .fileBaseline)
        try fields.encodeIfPresent(bookmark, forKey: .bookmark)
        try fields.encodeIfPresent(fileName, forKey: .fileName)
        try fields.encodeIfPresent(lastFileReadAt, forKey: .lastFileReadAt)
        try fields.encodeIfPresent(lastFileWriteAt, forKey: .lastFileWriteAt)
        if includeVersions { try fields.encode(versions, forKey: .versions) }
        try fields.encodeIfPresent(github, forKey: .github)
    }
}

public enum V2ScheduleDocumentError: Error, Equatable, LocalizedError, Sendable {
    case notPrepared, stale, differentDocument, conflicts([V2ScheduleConflict]), versionNotFound, laterChanges
    public var errorDescription: String? {
        switch self {
        case .notPrepared: "请先创建或选择日程文件。"
        case .stale: "读取期间日程有了新变化，请重试。"
        case .differentDocument: "文件的日程身份已改变，请重新选择要绑定的文件。"
        case let .conflicts(items): "发现 \(items.count) 处内容冲突，已保留当前日程与文件。"
        case .versionNotFound: "这个恢复版本已不存在。"
        case .laterChanges: "相关内容后来有了修改或执行记录，不能直接恢复覆盖。"
        }
    }
}

extension V2AppSnapshot {
    mutating func retainFocusScheduleVersion() throws {
        guard let version = scheduleDocumentState?.document.version else { return }
        guard version <= V2ScheduleDocument.currentVersion else {
            throw V2ScheduleMarkdownError.unsupportedVersion(version)
        }
        if version < 7 { scheduleDocumentState?.document.version = 7 }
    }
}

public extension V2AppSnapshot {
    func scheduleDocument(using template: V2ScheduleDocument) -> V2ScheduleDocument {
        var document = template
        document.taskContexts = taskContexts
        document.tasks = tasks
        if document.version < 7, tasks.contains(where: \.hasFocusFields) { document.version = 7 }
        document.activityTags = activityTags
        if document.version < 2, tasks.contains(where: { $0.growth != nil }) { document.version = 2 }
        if document.version < 3, !activityTags.isEmpty || tasks.contains(where: { $0.activityTag != nil }) {
            document.version = 3
        }
        document.explorationQuestions = explorationQuestions
        if !explorationQuestions.isEmpty { document.version = max(document.version, 6) }
        document.recurringRules = recurringRules
        document.planItems = planItems
        if document.version < 5, !recurringRules.isEmpty || planItems.contains(where: { $0.dailyOccurrence != nil || $0.note != nil || $0.status == .notCompleted }) { document.version = 5 }
        document.executionSegments = executionSegments
        if document.version < 4, executionSegments.contains(where: { $0.timeCorrections != nil }) { document.version = 4 }
        return document
    }
}

public extension V2Engine {
    @discardableResult
    func prepareScheduleDocument(timeZoneIdentifier: String) throws -> V2ScheduleDocument {
        if let state = snapshot.scheduleDocumentState {
            return snapshot.scheduleDocument(using: state.document)
        }
        return try commit(modules: ["core.sync"], commandID: "core.sync.prepare") {
            try Self.prepareFile(in: &$0, timeZoneIdentifier: timeZoneIdentifier)
        }
    }

    @MainActor
    func prepareScheduleDocument(timeZoneIdentifier: String, validate: @MainActor () throws -> Void) async throws -> V2ScheduleDocument {
        if let state = snapshot.scheduleDocumentState {
            try validate()
            return snapshot.scheduleDocument(using: state.document)
        }
        return try await commitScheduleSync(commandID: "core.sync.prepare", validate: validate) { next in
            if let state = next.scheduleDocumentState { return next.scheduleDocument(using: state.document) }
            return try Self.prepareFile(in: &next, timeZoneIdentifier: timeZoneIdentifier)
        }
    }

    private static func prepareFile(in next: inout V2AppSnapshot, timeZoneIdentifier: String) throws -> V2ScheduleDocument {
        let document = next.scheduleDocument(using: .init(id: UUID().uuidString,
            timeZoneIdentifier: timeZoneIdentifier, taskContexts: [], tasks: [], planItems: [], executionSegments: [],
            preamble: "# 我的日程"))
        try V2ScheduleMarkdown.validate(document)
        next.scheduleDocumentState = .init(document: document)
        return document
    }

    /// Import and its recovery version are saved in the same snapshot transaction.
    @discardableResult
    func importScheduleDocument(_ incoming: V2ScheduleDocument, expectedSnapshot: V2AppSnapshot,
                                requestID: String, bookmark: Data? = nil, fileName: String? = nil,
                                replacingBinding: Bool = false, at date: Date = Date()) throws -> V2ScheduleDocument {
        if let version = snapshot.scheduleDocumentState?.versions.first(where: { $0.id == requestID }) {
            return snapshot.scheduleDocument(using: version.after)
        }
        guard snapshot == expectedSnapshot, !snapshot.tasksOrPlansDiffer(from: expectedSnapshot) else {
            throw V2ScheduleDocumentError.stale
        }
        return try commit(modules: ["core.sync"], commandID: "core.sync.import") { next in
            try Self.applyFile(incoming, to: &next, requestID: requestID, bookmark: bookmark, fileName: fileName,
                               replacingBinding: replacingBinding, at: date)
        }
    }

    @MainActor
    @discardableResult
    func importScheduleDocument(_ incoming: V2ScheduleDocument, expectedRevision: UInt64,
                                requestID: String, bookmark: Data? = nil, fileName: String? = nil,
                                replacingBinding: Bool = false, at date: Date = Date(),
                                validate: @MainActor () throws -> Void) async throws -> V2ScheduleDocument {
        if let version = snapshot.scheduleDocumentState?.versions.first(where: { $0.id == requestID }) {
            try validate()
            return snapshot.scheduleDocument(using: version.after)
        }
        guard revision == expectedRevision else { throw V2ScheduleDocumentError.stale }
        // A file read refers to a particular local state. Never replay it against a newer edit.
        return try await commitScheduleSync(commandID: "core.sync.import", validate: {
            try validate()
            guard revision == expectedRevision else { throw V2ScheduleDocumentError.stale }
        }) { next in
            try Self.applyFile(incoming, to: &next, requestID: requestID, bookmark: bookmark, fileName: fileName,
                               replacingBinding: replacingBinding, at: date)
        }
    }

    private static func applyFile(_ incoming: V2ScheduleDocument, to next: inout V2AppSnapshot,
                                  requestID: String, bookmark: Data?, fileName: String?,
                                  replacingBinding: Bool, at date: Date) throws -> V2ScheduleDocument {
        try V2ScheduleMarkdown.validate(incoming)
        var state = next.scheduleDocumentState ?? .init(document: incoming)
        guard state.document.version <= V2ScheduleDocument.currentVersion else {
            throw V2ScheduleMarkdownError.unsupportedVersion(state.document.version)
        }
        let newBinding = replacingBinding && state.document.id != incoming.id
        if state.document.id != incoming.id && !replacingBinding { throw V2ScheduleDocumentError.differentDocument }
        var template = state.document
        if replacingBinding || next.scheduleDocumentState == nil { template = incoming }
        let before = next.scheduleDocument(using: template)
        var empty = template
        empty.taskContexts = []; empty.tasks = []; empty.planItems = []; empty.executionSegments = []
        empty.remoteRequests = []; empty.preamble = ""; empty.postamble = ""
        empty.recurringRules = []
        empty.explorationQuestions = []
        empty.activityTags = V2ActivityTag.initial
        empty.version = max(5, before.version, incoming.version)
        let baseline = newBinding ? empty : (state.fileBaseline ?? empty)
        let merged = try V2ScheduleMerge.merge(base: baseline, local: before, remote: incoming)
        guard merged.conflicts.isEmpty else { throw V2ScheduleDocumentError.conflicts(merged.conflicts) }
        // Protect known local execution facts even when the file baseline predates them.
        let protected = try V2ScheduleMerge.merge(base: before, local: before, remote: merged.document)
        guard protected.conflicts.isEmpty else { throw V2ScheduleDocumentError.conflicts(protected.conflicts) }
        let after = protected.document
        try Self.validateDocumentPlacement(after)
        if newBinding { state = .init(document: after) }
        if before != after {
            state.versions.append(.init(id: requestID, createdAt: date, source: .fileImport, before: before, after: after))
            state.versions = Array(state.versions.suffix(20))
        }
        state.document = after
        state.fileBaseline = incoming
        state.lastFileReadAt = date
        if let bookmark { state.bookmark = bookmark }
        if let fileName { state.fileName = fileName }
        next.taskContexts = after.taskContexts
        next.tasks = after.tasks
        next.activityTags = after.activityTags
        next.recurringRules = after.recurringRules
        next.explorationQuestions = after.explorationQuestions
        next.planItems = after.planItems
        next.executionSegments = after.executionSegments
        next.scheduleDocumentState = state
        return after
    }

    func recordScheduleFileWrite(_ document: V2ScheduleDocument, bookmark: Data? = nil,
                                 fileName: String? = nil, at date: Date = Date()) throws {
        try commit(modules: ["core.sync"], commandID: "core.sync.write") { next in
            try Self.recordWrite(document, in: &next, bookmark: bookmark, fileName: fileName, at: date)
        }
    }

    @MainActor
    func recordScheduleFileWrite(_ document: V2ScheduleDocument, bookmark: Data? = nil, fileName: String? = nil,
                                 at date: Date = Date(), validate: @MainActor () throws -> Void) async throws {
        let binding = snapshot.scheduleDocumentState
        try await commitScheduleSync(commandID: "core.sync.write", finishIfCancelled: true, validate: validate) { next in
            guard binding?.bookmark == next.scheduleDocumentState?.bookmark,
                  binding?.lastFileReadAt == next.scheduleDocumentState?.lastFileReadAt,
                  binding?.lastFileWriteAt == next.scheduleDocumentState?.lastFileWriteAt else {
                throw V2ScheduleDocumentError.stale
            }
            try Self.recordWrite(document, in: &next, bookmark: bookmark, fileName: fileName, at: date)
        }
    }

    private static func recordWrite(_ document: V2ScheduleDocument, in next: inout V2AppSnapshot,
                                    bookmark: Data?, fileName: String?, at date: Date) throws {
        guard var state = next.scheduleDocumentState else { throw V2ScheduleDocumentError.notPrepared }
        guard state.document.id == document.id else { throw V2ScheduleDocumentError.differentDocument }
        guard state.document.version <= V2ScheduleDocument.currentVersion else {
            throw V2ScheduleMarkdownError.unsupportedVersion(state.document.version)
        }
        try V2ScheduleMarkdown.validate(document)
        state.document.version = max(state.document.version, document.version)
        state.fileBaseline = document
        state.lastFileWriteAt = date
        if let bookmark { state.bookmark = bookmark }
        if let fileName { state.fileName = fileName }
        next.scheduleDocumentState = state
    }

    @discardableResult
    func restoreScheduleDocumentVersion(id: String, at date: Date = Date()) throws -> V2ScheduleDocument {
        try commit(modules: ["core.sync"], commandID: "core.sync.import") { next in
            try Self.restoreVersion(id: id, at: date, in: &next)
        }
    }

    @MainActor
    @discardableResult
    func restoreScheduleDocumentVersion(id: String, at date: Date = Date(),
                                        validate: @MainActor () throws -> Void) async throws -> V2ScheduleDocument {
        let expected = revision
        return try await commitScheduleSync(commandID: "core.sync.import", validate: {
            try validate()
            guard revision == expected else { throw V2ScheduleDocumentError.stale }
        }) { next in
            try Self.restoreVersion(id: id, at: date, in: &next)
        }
    }

    private static func restoreVersion(id: String, at date: Date, in next: inout V2AppSnapshot) throws -> V2ScheduleDocument {
        guard var state = next.scheduleDocumentState,
              let version = state.versions.first(where: { $0.id == id }) else { throw V2ScheduleDocumentError.versionNotFound }
        guard state.versions.lazy.filter({ $0.id == id }).count == 1 else { throw V2ScheduleDocumentError.laterChanges }
        let current = next.scheduleDocument(using: state.document)
        var restored = current
        restored.tasks = try Self.restoreDocumentRows(before: version.before.tasks, after: version.after.tasks, current: current.tasks)
        restored.taskContexts = try Self.restoreDocumentRows(before: version.before.taskContexts, after: version.after.taskContexts, current: current.taskContexts)
        restored.activityTags = try Self.restoreDocumentRows(before: version.before.activityTags, after: version.after.activityTags, current: current.activityTags)
        restored.recurringRules = try Self.restoreDocumentRows(before: version.before.recurringRules, after: version.after.recurringRules, current: current.recurringRules)
        restored.explorationQuestions = try Self.restoreDocumentRows(before: version.before.explorationQuestions, after: version.after.explorationQuestions, current: current.explorationQuestions)
        restored.planItems = try Self.restoreDocumentRows(before: version.before.planItems, after: version.after.planItems,
            current: current.planItems, same: V2PlanItem.sameStoredValue)
        for keyPath in [\V2ScheduleDocument.preamble, \.postamble, \.timeZoneIdentifier] {
            if version.before[keyPath: keyPath] != version.after[keyPath: keyPath] {
                guard current[keyPath: keyPath] == version.after[keyPath: keyPath] else { throw V2ScheduleDocumentError.laterChanges }
                restored[keyPath: keyPath] = version.before[keyPath: keyPath]
            }
        }
        // Execution facts and processed requests are never erased by version recovery.
        do { try Self.validateDocumentPlacement(restored) }
        catch { throw V2ScheduleDocumentError.laterChanges }
        guard restored != current || !restored.planItems.elementsEqual(current.planItems, by: V2PlanItem.sameStoredValue)
        else { return current }
        state.versions.append(.init(id: UUID().uuidString, createdAt: date, source: .restore, before: current, after: restored, restoredVersionID: id))
        state.versions = Array(state.versions.suffix(20))
        state.document = restored
        next.taskContexts = restored.taskContexts
        next.tasks = restored.tasks
        next.activityTags = restored.activityTags
        next.recurringRules = restored.recurringRules
        next.explorationQuestions = restored.explorationQuestions
        next.planItems = restored.planItems
        next.scheduleDocumentState = state
        return restored
    }

    private static func restoreDocumentRows<T: Identifiable & Equatable>(
        before: [T], after: [T], current: [T], same: (T, T) -> Bool = (==)
    ) throws -> [T] where T.ID == String {
        let previous = before.firstIndicesByID, applied = after.firstIndicesByID, positions = current.firstIndicesByID
        guard previous.count == before.count, applied.count == after.count, positions.count == current.count else {
            throw V2ScheduleDocumentError.laterChanges
        }
        var result = current
        var remove = Set<String>()
        for row in after {
            let prior = previous[row.id].map { before[$0] }
            if let prior, same(prior, row) { continue }
            guard let index = positions[row.id], same(current[index], row) else {
                throw V2ScheduleDocumentError.laterChanges
            }
            if let prior { result[index] = prior } else { remove.insert(row.id) }
        }
        if !remove.isEmpty { result.removeAll { remove.contains($0.id) } }

        // Reinsert missing rows in their original order, keeping independent edits in place.
        var ordered = [T](), cursor = 0
        for (offset, row) in before.enumerated() where applied[row.id] == nil {
            guard positions[row.id] == nil else { throw V2ScheduleDocumentError.laterChanges }
            while ordered.count < offset, cursor < result.count {
                ordered.append(result[cursor])
                cursor += 1
            }
            ordered.append(row)
        }
        guard !ordered.isEmpty else { return result }
        ordered.append(contentsOf: result[cursor...])
        return ordered
    }

    internal static func validateDocumentPlacement(_ document: V2ScheduleDocument) throws {
        try V2ScheduleMarkdown.validate(document)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: document.timeZoneIdentifier)!
        for item in document.planItems {
            if let start = item.startAt {
                guard calendar.isDate(start, inSameDayAs: item.date), item.endAt == nil || item.endAt! > start else {
                    throw V2EngineError.invalidPlanTimeRange(item.id)
                }
            } else if item.endAt != nil { throw V2EngineError.invalidPlanTimeRange(item.id) }
        }
        let tasksByID = document.tasks.firstValuesByID
        for task in document.tasks {
            if let parentID = task.parentID, tasksByID[parentID]?.contextID != task.contextID {
                throw V2EngineError.parentContextMismatch
            }
        }
    }
}
