import Foundation

public struct V2ActivityTag: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var group: String
    public var description: String
    public var archived: Bool

    public init(id: String? = nil, name: String, group: String, description: String = "", archived: Bool = false) {
        self.id = id ?? Self.stableID(for: name)
        self.name = name
        self.group = group
        self.description = description
        self.archived = archived
    }

    public static let health = V2ActivityTag(name: "健康", group: "健康", description: "走动、散步、跑步、健身、力量训练、心肺锻炼及身体健康维护。")

    public static var initial: [V2ActivityTag] {
        [
            .init(name: "工作-日常", group: "工作", description: "工作中的日常执行事项。"),
            .init(name: "工作-系统设计", group: "工作", description: "工作中的系统与方案设计。"),
            .init(name: "工作-HITL", group: "工作", description: "审阅、判断、验收或纠偏工作中的 AI 与自动化产物。"),
            .init(name: "个人-系统设计", group: "个人", description: "个人项目中的系统与方案设计。"),
            .init(name: "个人-日常", group: "个人", description: "个人生活中的日常事项。"),
            .init(name: "个人-代码开发", group: "个人", description: "个人项目中的代码开发。"),
            .init(name: "个人-HITL", group: "个人", description: "审阅、判断、验收或纠偏个人项目中的 AI 与自动化产物。"),
            .init(name: "自媒体-素材", group: "自媒体", description: "收集、整理和准备创作素材。"),
            .init(name: "自媒体-学习", group: "自媒体", description: "学习自媒体创作相关知识。"),
            .init(name: "自媒体-剪辑", group: "自媒体", description: "剪辑和制作自媒体内容。"),
            .init(name: "自媒体-发布", group: "自媒体", description: "发布和分发自媒体内容。"),
            .init(name: "自媒体-复盘", group: "自媒体", description: "回顾和分析自媒体内容表现。"),
            .init(name: "游戏", group: "游戏", description: "游戏与复古体验。"),
            .init(name: "基金-学习", group: "基金", description: "学习基金、投资和相关工具。"),
            health
        ]
    }

    public static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A stable name-based identity makes same-name candidates converge across devices.
    public static func stableID(for name: String) -> String {
        "activity-tag-" + stableHash(normalizedName(name))
    }

    public static func catalogRevision(_ tags: [V2ActivityTag]) -> String {
        let rows = tags.sorted { $0.id < $1.id }.map {
            [$0.id, $0.name, $0.group, $0.description, $0.archived ? "1" : "0"].joined(separator: "\u{0}")
        }
        return "activity-tags-v1-" + stableHash(rows.joined(separator: "\n"))
    }

    fileprivate static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

public struct V2ActivityTagAssignment: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Equatable, Sendable {
        case ai
        case manual
    }

    public var tagID: String
    public var source: Source

    public init(tagID: String, source: Source) {
        self.tagID = tagID
        self.source = source
    }
}

struct V2ActivityTagTaskState: Codable, Equatable, Sendable {
    var assignment: V2ActivityTagAssignment?
    var revision: String?

    init(assignment: V2ActivityTagAssignment?, revision: String?) {
        self.assignment = assignment
        self.revision = revision
    }
}

public struct V2ActivityTagSuggestion: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable { case pending, ignored }

    public var name: String
    public var group: String
    public var reason: String
    public var taskFingerprint: String
    public var catalogRevision: String
    public var status: Status

    public init(name: String, group: String, reason: String, taskFingerprint: String,
                catalogRevision: String, status: Status = .pending) {
        self.name = name
        self.group = group
        self.reason = reason
        self.taskFingerprint = taskFingerprint
        self.catalogRevision = catalogRevision
        self.status = status
    }
}

public struct V2ActivityTagBatchItem: Equatable, Sendable {
    public var taskID: String
    public var tagID: String
    public var expectedInputFingerprint: String

    public init(taskID: String, tagID: String, expectedInputFingerprint: String) {
        self.taskID = taskID
        self.tagID = tagID
        self.expectedInputFingerprint = expectedInputFingerprint
    }
}

public struct V2ActivityTagBatchChange: Codable, Equatable, Sendable {
    public var taskID: String
    public var before: V2ActivityTagAssignment?
    public var beforeRevision: String?
    public var after: V2ActivityTagAssignment?
    public var afterRevision: String?

    public init(taskID: String, before: V2ActivityTagAssignment?, beforeRevision: String? = nil,
                after: V2ActivityTagAssignment?, afterRevision: String? = nil) {
        self.taskID = taskID
        self.before = before
        self.beforeRevision = beforeRevision
        self.after = after
        self.afterRevision = afterRevision
    }
}

public struct V2ActivityTagBatchReceipt: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var changes: [V2ActivityTagBatchChange]
    public var undoneTaskIDs: [String]

    public init(id: String = UUID().uuidString, createdAt: Date, changes: [V2ActivityTagBatchChange],
                undoneTaskIDs: [String] = []) {
        self.id = id
        self.createdAt = createdAt
        self.changes = changes
        self.undoneTaskIDs = undoneTaskIDs
    }
}

public struct V2ActivityTagBatchUndoResult: Equatable, Sendable {
    public var restoredTaskIDs: [String]
    public var skippedTaskIDs: [String]

    public init(restoredTaskIDs: [String], skippedTaskIDs: [String]) {
        self.restoredTaskIDs = restoredTaskIDs
        self.skippedTaskIDs = skippedTaskIDs
    }
}

public enum V2ActivityTagError: Error, Equatable, LocalizedError, Sendable {
    case taskNotFound(String)
    case tagNotFound(String)
    case archivedTag(String)
    case invalidName
    case invalidAssignment
    case staleTask
    case staleCatalog
    case suggestionNotFound
    case batchNotFound

    public var errorDescription: String? {
        switch self {
        case let .taskNotFound(id): "找不到任务：\(id)"
        case let .tagNotFound(id): "找不到活动标签：\(id)"
        case let .archivedTag(id): "活动标签已归档：\(id)"
        case .invalidName: "活动标签名称和分组不能为空。"
        case .invalidAssignment: "活动标签引用无效。"
        case .staleTask: "任务内容已有变化，旧的标签结果没有应用。"
        case .staleCatalog: "活动标签目录已有变化，旧的标签结果没有应用。"
        case .suggestionNotFound: "这条活动标签建议已变化或不存在。"
        case .batchNotFound: "这批活动标签修改已不存在。"
        }
    }
}

public extension V2ActivityTag {
    static func inputFingerprint(taskID: String, in snapshot: V2AppSnapshot) -> String? {
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }) else { return nil }
        var values = [
            "task", task.id, task.title, task.note, task.contextID ?? "", task.parentID ?? "",
            task.kind?.rawValue ?? "", "activity-tag", task.activityTag?.tagID ?? "",
            task.activityTag?.source.rawValue ?? "", task.activityTagRevision ?? ""
        ]
        if let contextID = task.contextID, let context = snapshot.taskContexts.first(where: { $0.id == contextID }) {
            values += ["context", context.id, context.title, context.note]
        }
        var parentID = task.parentID
        var seen = Set<String>()
        while let id = parentID, seen.insert(id).inserted,
              let parent = snapshot.tasks.first(where: { $0.id == id }) {
            values += ["parent", parent.id, parent.title, parent.note, parent.contextID ?? ""]
            parentID = parent.parentID
        }
        return "activity-input-v1-" + stableHash(values.joined(separator: "\u{0}"))
    }
}

public extension V2AppSnapshot {
    var activityTagCatalogRevision: String { V2ActivityTag.catalogRevision(activityTags) }
}

public extension V2Engine {
    @discardableResult
    func createActivityTag(name: String, group: String, description: String = "",
                          expectedCatalogRevision: String? = nil, at date: Date = Date()) throws -> V2ActivityTag {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try Self.requireActivityTagCatalogRevision(expectedCatalogRevision, snapshot: snapshot)
            let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedName.isEmpty, !normalizedGroup.isEmpty else { throw V2ActivityTagError.invalidName }
            if let existing = snapshot.activityTags.first(where: {
                V2ActivityTag.normalizedName($0.name) == V2ActivityTag.normalizedName(normalizedName)
            }) { return existing }
            let tag = V2ActivityTag(name: normalizedName, group: normalizedGroup,
                                    description: description.trimmingCharacters(in: .whitespacesAndNewlines))
            snapshot.activityTags.append(tag)
            return tag
        }
    }

    @discardableResult
    func updateActivityTag(id: String, name: String, group: String, description: String,
                           archived: Bool? = nil,
                           expectedCatalogRevision: String? = nil) throws -> V2ActivityTag {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try Self.requireActivityTagCatalogRevision(expectedCatalogRevision, snapshot: snapshot)
            guard let index = snapshot.activityTags.firstIndex(where: { $0.id == id }) else {
                throw V2ActivityTagError.tagNotFound(id)
            }
            let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedName.isEmpty, !normalizedGroup.isEmpty else { throw V2ActivityTagError.invalidName }
            if snapshot.activityTags.contains(where: {
                $0.id != id && V2ActivityTag.normalizedName($0.name) == V2ActivityTag.normalizedName(normalizedName)
            }) { throw V2ActivityTagError.invalidName }
            snapshot.activityTags[index].name = normalizedName
            snapshot.activityTags[index].group = normalizedGroup
            snapshot.activityTags[index].description = description.trimmingCharacters(in: .whitespacesAndNewlines)
            if let archived { snapshot.activityTags[index].archived = archived }
            return snapshot.activityTags[index]
        }
    }

    @discardableResult
    func setActivityTagArchived(id: String, archived: Bool,
                                expectedCatalogRevision: String? = nil) throws -> V2ActivityTag {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try Self.requireActivityTagCatalogRevision(expectedCatalogRevision, snapshot: snapshot)
            guard let index = snapshot.activityTags.firstIndex(where: { $0.id == id }) else {
                throw V2ActivityTagError.tagNotFound(id)
            }
            snapshot.activityTags[index].archived = archived
            return snapshot.activityTags[index]
        }
    }

    @discardableResult
    func setTaskActivityTag(taskID: String, tagID: String?, expectedTask: V2Task? = nil,
                            at date: Date = Date()) throws -> V2Task {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            guard let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw V2ActivityTagError.taskNotFound(taskID)
            }
            if let expectedTask, snapshot.tasks[taskIndex] != expectedTask { throw V2ActivityTagError.staleTask }
            let tag: V2ActivityTag?
            if let tagID {
                guard let found = snapshot.activityTags.first(where: { $0.id == tagID }) else {
                    throw V2ActivityTagError.tagNotFound(tagID)
                }
                guard !found.archived else { throw V2ActivityTagError.archivedTag(tagID) }
                tag = found
            } else { tag = nil }
            let assignment = tag.map { V2ActivityTagAssignment(tagID: $0.id, source: .manual) }
            snapshot.tasks[taskIndex].activityTag = assignment
            snapshot.tasks[taskIndex].activityTagRevision = UUID().uuidString
            snapshot.tasks[taskIndex].activityTagSuggestion = nil
            if snapshot.tasks[taskIndex].updatedAt < date { snapshot.tasks[taskIndex].updatedAt = date }
            return snapshot.tasks[taskIndex]
        }
    }

    @discardableResult
    func applyAIActivityTag(taskID: String, tagID: String, expectedInputFingerprint: String,
                            expectedCatalogRevision: String, at date: Date = Date()) throws -> V2Task {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try Self.requireActivityTagCatalogRevision(expectedCatalogRevision, snapshot: snapshot)
            guard let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw V2ActivityTagError.taskNotFound(taskID)
            }
            guard V2ActivityTag.inputFingerprint(taskID: taskID, in: snapshot) == expectedInputFingerprint,
                  snapshot.tasks[taskIndex].activityTag?.source != .manual else { throw V2ActivityTagError.staleTask }
            guard let tag = snapshot.activityTags.first(where: { $0.id == tagID }) else {
                throw V2ActivityTagError.tagNotFound(tagID)
            }
            guard !tag.archived else { throw V2ActivityTagError.archivedTag(tagID) }
            let assignment = V2ActivityTagAssignment(tagID: tagID, source: .ai)
            if snapshot.tasks[taskIndex].activityTag != assignment {
                snapshot.tasks[taskIndex].activityTag = assignment
                snapshot.tasks[taskIndex].activityTagRevision = UUID().uuidString
            }
            snapshot.tasks[taskIndex].activityTagSuggestion = nil
            if snapshot.tasks[taskIndex].updatedAt < date { snapshot.tasks[taskIndex].updatedAt = date }
            return snapshot.tasks[taskIndex]
        }
    }

    @discardableResult
    func recordActivityTagSuggestion(taskID: String, name: String, group: String, reason: String,
                                     expectedInputFingerprint: String, expectedCatalogRevision: String) throws -> V2Task {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try Self.requireActivityTagCatalogRevision(expectedCatalogRevision, snapshot: snapshot)
            guard let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw V2ActivityTagError.taskNotFound(taskID)
            }
            guard V2ActivityTag.inputFingerprint(taskID: taskID, in: snapshot) == expectedInputFingerprint,
                  snapshot.tasks[taskIndex].activityTag?.source != .manual else { throw V2ActivityTagError.staleTask }
            let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedName.isEmpty, !normalizedGroup.isEmpty else { throw V2ActivityTagError.invalidName }
            if let prior = snapshot.tasks[taskIndex].activityTagSuggestion,
               prior.status == .ignored,
               prior.taskFingerprint == expectedInputFingerprint,
               V2ActivityTag.normalizedName(prior.name) == V2ActivityTag.normalizedName(normalizedName) {
                return snapshot.tasks[taskIndex]
            }
            snapshot.tasks[taskIndex].activityTagSuggestion = .init(name: normalizedName, group: normalizedGroup,
                reason: reason, taskFingerprint: expectedInputFingerprint, catalogRevision: expectedCatalogRevision)
            return snapshot.tasks[taskIndex]
        }
    }

    @discardableResult
    func ignoreActivityTagSuggestion(taskID: String, expectedInputFingerprint: String,
                                     expectedSuggestion: V2ActivityTagSuggestion) throws -> V2Task {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            guard let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw V2ActivityTagError.taskNotFound(taskID)
            }
            guard V2ActivityTag.inputFingerprint(taskID: taskID, in: snapshot) == expectedInputFingerprint,
                  var suggestion = snapshot.tasks[taskIndex].activityTagSuggestion,
                  suggestion.name == expectedSuggestion.name,
                  suggestion.group == expectedSuggestion.group,
                  suggestion.reason == expectedSuggestion.reason,
                  suggestion.taskFingerprint == expectedSuggestion.taskFingerprint,
                  suggestion.catalogRevision == expectedSuggestion.catalogRevision,
                  suggestion.status == .pending else { throw V2ActivityTagError.suggestionNotFound }
            suggestion.status = .ignored
            snapshot.tasks[taskIndex].activityTagSuggestion = suggestion
            return snapshot.tasks[taskIndex]
        }
    }

    @discardableResult
    func acceptActivityTagSuggestion(taskID: String, expectedInputFingerprint: String,
                                     expectedCatalogRevision: String, name: String? = nil,
                                     group: String? = nil, description: String? = nil,
                                     at date: Date = Date()) throws -> (task: V2Task, tag: V2ActivityTag) {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try Self.requireActivityTagCatalogRevision(expectedCatalogRevision, snapshot: snapshot)
            guard let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw V2ActivityTagError.taskNotFound(taskID)
            }
            guard V2ActivityTag.inputFingerprint(taskID: taskID, in: snapshot) == expectedInputFingerprint,
                  let suggestion = snapshot.tasks[taskIndex].activityTagSuggestion,
                  suggestion.status == .pending,
                  suggestion.taskFingerprint == expectedInputFingerprint else { throw V2ActivityTagError.suggestionNotFound }
            let tagName = (name ?? suggestion.name).trimmingCharacters(in: .whitespacesAndNewlines)
            let tagGroup = (group ?? suggestion.group).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tagName.isEmpty, !tagGroup.isEmpty else { throw V2ActivityTagError.invalidName }
            let tag: V2ActivityTag
            if let existingIndex = snapshot.activityTags.firstIndex(where: {
                V2ActivityTag.normalizedName($0.name) == V2ActivityTag.normalizedName(tagName)
            }) {
                tag = snapshot.activityTags[existingIndex]
                guard !tag.archived else { throw V2ActivityTagError.archivedTag(tag.id) }
            } else {
                tag = .init(name: tagName, group: tagGroup,
                    description: (description ?? suggestion.reason).trimmingCharacters(in: .whitespacesAndNewlines))
                snapshot.activityTags.append(tag)
            }
            let assignment = V2ActivityTagAssignment(tagID: tag.id, source: .manual)
            if snapshot.tasks[taskIndex].activityTag != assignment {
                snapshot.tasks[taskIndex].activityTag = assignment
                snapshot.tasks[taskIndex].activityTagRevision = UUID().uuidString
            }
            snapshot.tasks[taskIndex].activityTagSuggestion = nil
            if snapshot.tasks[taskIndex].updatedAt < date { snapshot.tasks[taskIndex].updatedAt = date }
            return (snapshot.tasks[taskIndex], tag)
        }
    }

    func applyActivityTagBatch(_ items: [V2ActivityTagBatchItem], expectedCatalogRevision: String,
                               allowReplacingManual: Bool = false, batchID: String? = nil,
                               at date: Date = Date()) throws -> V2ActivityTagBatchReceipt {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try Self.requireActivityTagCatalogRevision(expectedCatalogRevision, snapshot: snapshot)
            guard Set(items.map(\.taskID)).count == items.count else { throw V2ActivityTagError.invalidAssignment }
            let receiptIndex = batchID.flatMap { batchID in
                snapshot.activityTagBatchReceipts.firstIndex { $0.id == batchID }
            }
            var changes: [V2ActivityTagBatchChange] = []
            for item in items {
                guard let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == item.taskID }) else {
                    throw V2ActivityTagError.taskNotFound(item.taskID)
                }
                guard V2ActivityTag.inputFingerprint(taskID: item.taskID, in: snapshot) == item.expectedInputFingerprint else {
                    throw V2ActivityTagError.staleTask
                }
                if !allowReplacingManual, snapshot.tasks[taskIndex].activityTag?.source == .manual {
                    throw V2ActivityTagError.staleTask
                }
                guard let tag = snapshot.activityTags.first(where: { $0.id == item.tagID }) else {
                    throw V2ActivityTagError.tagNotFound(item.tagID)
                }
                guard !tag.archived else { throw V2ActivityTagError.archivedTag(item.tagID) }
                let assignment = V2ActivityTagAssignment(tagID: tag.id, source: .ai)
                let before = snapshot.tasks[taskIndex].activityTag
                guard before != assignment else { continue }
                let beforeRevision = snapshot.tasks[taskIndex].activityTagRevision
                let afterRevision = UUID().uuidString
                snapshot.tasks[taskIndex].activityTag = assignment
                snapshot.tasks[taskIndex].activityTagRevision = afterRevision
                snapshot.tasks[taskIndex].activityTagSuggestion = nil
                if snapshot.tasks[taskIndex].updatedAt < date { snapshot.tasks[taskIndex].updatedAt = date }
                changes.append(.init(taskID: item.taskID, before: before, beforeRevision: beforeRevision,
                                     after: assignment, afterRevision: afterRevision))
            }
            if let receiptIndex {
                var receipt = snapshot.activityTagBatchReceipts[receiptIndex]
                let undone = Set(receipt.undoneTaskIDs)
                for change in changes {
                    guard !undone.contains(change.taskID) else { throw V2ActivityTagError.batchNotFound }
                    if let existingIndex = receipt.changes.firstIndex(where: { $0.taskID == change.taskID }) {
                        receipt.changes[existingIndex].after = change.after
                        receipt.changes[existingIndex].afterRevision = change.afterRevision
                    } else {
                        receipt.changes.append(change)
                    }
                }
                snapshot.activityTagBatchReceipts[receiptIndex] = receipt
                return receipt
            }

            let receipt = V2ActivityTagBatchReceipt(id: batchID ?? UUID().uuidString, createdAt: date, changes: changes)
            if !changes.isEmpty { snapshot.activityTagBatchReceipts.append(receipt) }
            return receipt
        }
    }

    func undoActivityTagBatch(id: String, at date: Date = Date()) throws -> V2ActivityTagBatchUndoResult {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            guard let receiptIndex = snapshot.activityTagBatchReceipts.firstIndex(where: { $0.id == id }) else {
                throw V2ActivityTagError.batchNotFound
            }
            var receipt = snapshot.activityTagBatchReceipts[receiptIndex]
            let alreadyUndone = Set(receipt.undoneTaskIDs)
            var restored: [String] = []
            var skipped: [String] = []
            for change in receipt.changes {
                guard !alreadyUndone.contains(change.taskID),
                      let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == change.taskID }),
                      snapshot.tasks[taskIndex].activityTag == change.after,
                      snapshot.tasks[taskIndex].activityTagRevision == change.afterRevision else {
                    skipped.append(change.taskID)
                    continue
                }
                snapshot.tasks[taskIndex].activityTag = change.before
                snapshot.tasks[taskIndex].activityTagRevision = UUID().uuidString
                if snapshot.tasks[taskIndex].updatedAt < date { snapshot.tasks[taskIndex].updatedAt = date }
                restored.append(change.taskID)
            }
            receipt.undoneTaskIDs = Array(Set(receipt.undoneTaskIDs).union(restored)).sorted()
            snapshot.activityTagBatchReceipts[receiptIndex] = receipt
            return .init(restoredTaskIDs: restored, skippedTaskIDs: skipped)
        }
    }

    private static func requireActivityTagCatalogRevision(_ expected: String?, snapshot: V2AppSnapshot) throws {
        if let expected, expected != snapshot.activityTagCatalogRevision { throw V2ActivityTagError.staleCatalog }
    }
}
