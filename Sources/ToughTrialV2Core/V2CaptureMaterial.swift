import Foundation

public enum V2CaptureMaterialKind: String, Codable, CaseIterable, Sendable {
    case article, video, note, transcription
}

public enum V2CaptureDigestStatus: String, Codable, CaseIterable, Sendable {
    case unread, reading, converted
}

public struct V2CaptureMaterialAnchor: Codable, Equatable, Sendable {
    public let blockID: String
    public let scalarRange: Range<Int>?

    public init(blockID: String, scalarRange: Range<Int>? = nil) {
        self.blockID = blockID
        self.scalarRange = scalarRange
    }

    fileprivate func isValid(in entry: V2CaptureEntry) -> Bool {
        guard let block = entry.blocks.first(where: { $0.id == blockID }) else { return false }
        guard let scalarRange else { return true }
        guard let text = block.text else { return false }
        return scalarRange.lowerBound >= 0 && !scalarRange.isEmpty && scalarRange.upperBound <= text.unicodeScalars.count
    }
}

public struct V2CaptureMaterialThought: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let text: String
    public let sourceRevision: Int
    public let sourceHeadID: String?
    public let sourceMessageID: String?
    public let anchor: V2CaptureMaterialAnchor?
    public let createdAt: Date
}

public struct V2CaptureDerivedAction: Codable, Equatable, Identifiable, Sendable {
    public enum TargetKind: String, Codable, CaseIterable, Sendable {
        case deepTask, lightTask, explorationQuestion, growthTreeLink

        fileprivate var energyLevel: V2TaskEnergyLevel? {
            switch self {
            case .deepTask: .deep
            case .lightTask: .light
            case .explorationQuestion, .growthTreeLink: nil
            }
        }
    }

    public let id: String
    public let requestID: String
    public let sourceRevision: Int
    public let sourceHeadID: String?
    public let scheduleDocumentID: String?
    public let targetKind: TargetKind
    public let targetID: String
    public let title: String
    public let createdAt: Date
    public fileprivate(set) var undoneAt: Date?
    public let receiptID: String
    // Task conversions use a V2ScheduleReceipt. Questions carry their own after-value.
    fileprivate var createdQuestion: V2ExplorationQuestion?
}

public struct V2CaptureMaterialDetails: Codable, Equatable, Sendable {
    public var materialKind: V2CaptureMaterialKind
    public var sourceURL: String?
    public var transcriptionID: String?
    public var titleOverride: String?
    public var summary: String?
    public var focusThemeIDs: [String]

    public init(materialKind: V2CaptureMaterialKind, sourceURL: String? = nil, transcriptionID: String? = nil,
                titleOverride: String? = nil, summary: String? = nil, focusThemeIDs: [String] = []) {
        self.materialKind = materialKind
        self.sourceURL = sourceURL
        self.transcriptionID = transcriptionID
        self.titleOverride = titleOverride
        self.summary = summary
        self.focusThemeIDs = focusThemeIDs
    }
}

public struct V2CaptureMaterialMeta: Codable, Equatable, Identifiable, Sendable {
    public var id: String { captureID }
    public let captureID: String
    public fileprivate(set) var datasetID: String?
    public fileprivate(set) var sourceRevision: Int
    public fileprivate(set) var sourceHeadID: String?
    public fileprivate(set) var materialKind: V2CaptureMaterialKind
    public fileprivate(set) var sourceURL: String?
    public fileprivate(set) var transcriptionID: String?
    public fileprivate(set) var titleOverride: String?
    public fileprivate(set) var summary: String?
    public fileprivate(set) var focusThemeIDs: [String]
    public fileprivate(set) var openedAt: Date?
    public fileprivate(set) var openedSourceRevision: Int?
    public fileprivate(set) var openedSourceHeadID: String?
    public fileprivate(set) var readingProgress: Double?
    public fileprivate(set) var readingAnchor: V2CaptureMaterialAnchor?
    public fileprivate(set) var assistantSessionID: String?
    public fileprivate(set) var thoughts: [V2CaptureMaterialThought] = []
    public fileprivate(set) var derivedActions: [V2CaptureDerivedAction] = []

    public var digestStatus: V2CaptureDigestStatus { digestStatus(hasActions: derivedActions.contains { $0.undoneAt == nil }) }

    fileprivate func digestStatus(hasActions: Bool) -> V2CaptureDigestStatus {
        if hasActions { return .converted }
        return openedAt == nil ? .unread : .reading
    }

    fileprivate init(source: V2CaptureEntry, headID: String?, details: V2CaptureMaterialDetails) {
        self.captureID = source.id
        self.sourceRevision = source.revision
        self.sourceHeadID = headID
        self.materialKind = details.materialKind
        self.focusThemeIDs = []
        apply(details)
    }

    fileprivate mutating func apply(_ details: V2CaptureMaterialDetails) {
        materialKind = details.materialKind
        sourceURL = details.sourceURL
        transcriptionID = details.transcriptionID
        titleOverride = details.titleOverride
        summary = details.summary
        focusThemeIDs = details.focusThemeIDs
    }
}

public struct V2CaptureMaterialConversion: Codable, Equatable, Sendable {
    public let targetKind: V2CaptureDerivedAction.TargetKind
    public let document: String
    public let directionID: String?
    public let expectedDirection: V2Task?
    public let firstStep: String?

    public init(targetKind: V2CaptureDerivedAction.TargetKind, document: String = "", directionID: String? = nil,
                expectedDirection: V2Task? = nil, firstStep: String? = nil) {
        self.targetKind = targetKind
        self.document = document
        self.directionID = directionID
        self.expectedDirection = expectedDirection
        self.firstStep = firstStep
    }
}

public enum V2CaptureMaterialError: Error, Equatable, LocalizedError, Sendable {
    case missingMaterial, sourceConflict, sourceUnavailable, invalidLocation, invalidProgress
    case invalidDirection(String), sessionAlreadyBound, requestAlreadyUsed, actionNotFound, targetChanged, differentSchedule

    public var errorDescription: String? {
        switch self {
        case .missingMaterial: "这条资料已不存在，请返回列表。"
        case .sourceConflict: "原文有多个修订，请先解决原文冲突。"
        case .sourceUnavailable: "当前没有可读内容，请打开原页或补入正文或转录。"
        case .invalidLocation: "原文位置已失效，请重新定位。"
        case .invalidProgress: "阅读进度必须在 0 到 1 之间。"
        case let .invalidDirection(id): "方向「\(id)」已失效，请重新选择。"
        case .sessionAlreadyBound: "这个会话已经关联其他资料，请新建会话。"
        case .requestAlreadyUsed: "这个请求已用于另一条资料，请重新确认。"
        case .actionNotFound: "找不到这次转化记录。"
        case .targetChanged: "目标已有执行记录、后续修改或关联，已保留，无法直接撤销。"
        case .differentSchedule: "日程已切换，请回到原日程再操作。"
        }
    }
}

extension V2AppSnapshot {
    private var captureDatasetID: String? { captureSyncState?.document.datasetID }

    public var captureMaterials: [String: V2CaptureMaterialMeta] {
        (capture.materials ?? [:]).filter { _, meta in
            meta.datasetID == nil || meta.datasetID == captureDatasetID
        }
    }

    public func captureMaterialStatus(captureID: String) -> V2CaptureDigestStatus? {
        guard let material = captureMaterials[captureID] else { return nil }
        return material.digestStatus(hasActions: material.derivedActions.contains(where: isLiveMaterialAction))
    }

    /// The original revision remains available through capture.entries.
    public func captureMaterialSources(targetID: String) -> [V2CaptureMaterialMeta] {
        captureMaterials.values.filter { meta in
            meta.derivedActions.contains { $0.targetID == targetID && isLiveMaterialAction($0) }
        }.sorted { $0.captureID < $1.captureID }
    }

    func isLiveMaterialAction(_ action: V2CaptureDerivedAction) -> Bool {
        guard action.undoneAt == nil,
              action.scheduleDocumentID == nil || action.scheduleDocumentID == scheduleDocumentState?.document.id else {
            return false
        }
        switch action.targetKind {
        case .deepTask, .lightTask, .growthTreeLink:
            return tasks.contains { $0.id == action.targetID && $0.status != .archived }
        case .explorationQuestion:
            return explorationQuestions.contains { $0.id == action.targetID }
        }
    }

    fileprivate func material(captureID: String) throws -> V2CaptureMaterialMeta {
        guard let value = capture.materials?[captureID],
              value.datasetID == nil || value.datasetID == captureDatasetID else {
            throw V2CaptureMaterialError.missingMaterial
        }
        return value
    }

    fileprivate func materialSource(captureID: String, revision: Int, headID: String?) throws -> (V2CaptureEntry, String?) {
        let heads = captureSyncState?.document.heads(recordID: captureID) ?? []
        guard heads.count <= 1 else { throw V2CaptureMaterialError.sourceConflict }
        let source = capture.entries.lazy.filter { $0.id == captureID }.max { $0.revision < $1.revision }
        guard let source, source.revision == revision else { throw V2CaptureError.staleSource }
        let materialized = captureSyncState?.materializedHeads[captureID]
        let currentHeadID = captureSyncState?.exportedRevisions[captureID] == revision && materialized == heads.first?.id
            ? materialized : nil
        if let headID, headID != currentHeadID { throw V2CaptureError.staleSource }
        return (source, currentHeadID)
    }

    @discardableResult
    fileprivate mutating func putMaterial(_ value: V2CaptureMaterialMeta) -> V2CaptureMaterialMeta {
        var material = value
        material.datasetID = material.datasetID ?? captureDatasetID
        if capture.materials == nil { capture.materials = [:] }
        capture.materials?[material.captureID] = material
        return material
    }
}

public extension V2Engine {
    @discardableResult
    func saveCaptureMaterial(captureID: String, expectedRevision: Int, expectedHeadID: String? = nil,
                             details: V2CaptureMaterialDetails) throws -> V2CaptureMaterialMeta {
        try commit(modules: ["core.capture"], commandID: "core.capture.material.save") { next in
            let (source, head) = try next.materialSource(captureID: captureID, revision: expectedRevision, headID: expectedHeadID)
            let details = try Self.validatedMaterialDetails(details, tasks: next.tasks)
            if next.capture.materials?[captureID] != nil {
                var material = try next.material(captureID: captureID)
                material.apply(details)
                material.sourceRevision = source.revision
                material.sourceHeadID = head
                return next.putMaterial(material)
            }
            return next.putMaterial(.init(source: source, headID: head, details: details))
        }
    }

    @discardableResult
    func createCaptureMaterial(text: String = "", mediaBlocks: [V2CaptureBlock] = [], details: V2CaptureMaterialDetails,
                               at date: Date = Date(), timeZone: TimeZone = .current) throws -> V2CaptureMaterialMeta {
        try commit(modules: ["core.capture"], commandID: "core.capture.material.save") { next in
            let details = try Self.validatedMaterialDetails(details, tasks: next.tasks)
            var source = text
            if let url = details.sourceURL, !text.contains(url) {
                source = text.trimmedIfNotEmpty.map { _ in text + "\n\n" + url } ?? url
            }
            let entry = try Self.saveCaptureSource(in: &next.capture, text: source, mediaBlocks: mediaBlocks,
                allowsEmptyText: details.transcriptionID != nil, at: date, timeZone: timeZone)
            return next.putMaterial(.init(source: entry, headID: nil, details: details))
        }
    }

    /// Call after displaying source content, including a successfully opened original page.
    @discardableResult
    func markCaptureMaterialOpened(captureID: String, expectedRevision: Int, expectedHeadID: String? = nil,
                                   readingProgress: Double? = nil, anchor: V2CaptureMaterialAnchor? = nil,
                                   transcription: V2TranscriptionRecord? = nil, at date: Date = Date()) throws -> V2CaptureMaterialMeta {
        try commit(modules: ["core.capture"], commandID: "core.capture.material.save") { next in
            let (source, head) = try next.materialSource(captureID: captureID, revision: expectedRevision, headID: expectedHeadID)
            var material = try next.material(captureID: captureID)
            let hasTranscript = transcription?.status == .complete && transcription?.id.uuidString == material.transcriptionID
                && transcription?.transcript.trimmedIfNotEmpty != nil
            guard source.text.trimmedIfNotEmpty != nil || material.sourceURL != nil || hasTranscript
                    || source.blocks.contains(where: { block in next.capture.assets.contains { $0.id == block.assetID } }) else {
                throw V2CaptureMaterialError.sourceUnavailable
            }
            if let readingProgress, !readingProgress.isFinite || !(0...1).contains(readingProgress) {
                throw V2CaptureMaterialError.invalidProgress
            }
            if let anchor, !anchor.isValid(in: source) { throw V2CaptureMaterialError.invalidLocation }
            if material.openedSourceRevision != expectedRevision {
                material.readingProgress = nil
                material.readingAnchor = nil
            }
            material.openedAt = material.openedAt ?? date
            material.openedSourceRevision = expectedRevision
            material.openedSourceHeadID = head
            material.readingProgress = readingProgress ?? material.readingProgress
            material.readingAnchor = anchor ?? material.readingAnchor
            return next.putMaterial(material)
        }
    }

    @discardableResult
    func bindCaptureMaterialSession(captureID: String, sessionID: String) throws -> V2CaptureMaterialMeta {
        guard let sessionID = sessionID.trimmedIfNotEmpty else { throw V2CaptureError.missingRequiredField }
        return try commit(modules: ["core.capture"], commandID: "core.capture.material.save") { next in
            var material = try next.material(captureID: captureID)
            guard !next.captureMaterials.values.contains(where: { $0.captureID != captureID && $0.assistantSessionID == sessionID }),
                  material.assistantSessionID == nil || material.assistantSessionID == sessionID else {
                throw V2CaptureMaterialError.sessionAlreadyBound
            }
            material.assistantSessionID = sessionID
            return next.putMaterial(material)
        }
    }

    @discardableResult
    func saveCaptureMaterialThought(captureID: String, text: String, expectedRevision: Int, expectedHeadID: String? = nil,
                                    sourceMessageID: String? = nil, anchor: V2CaptureMaterialAnchor? = nil,
                                    at date: Date = Date()) throws -> V2CaptureMaterialThought {
        try commit(modules: ["core.capture"], commandID: "core.capture.material.save") { next in
            var material = try next.material(captureID: captureID)
            let sourceMessageID = sourceMessageID?.trimmedIfNotEmpty
            if let sourceMessageID, let saved = material.thoughts.first(where: { $0.sourceMessageID == sourceMessageID }) {
                return saved
            }
            let (source, head) = try next.materialSource(captureID: captureID, revision: expectedRevision, headID: expectedHeadID)
            guard let text = text.trimmedIfNotEmpty else { throw V2CaptureError.missingRequiredField }
            if let anchor, !anchor.isValid(in: source) { throw V2CaptureMaterialError.invalidLocation }
            let thought = V2CaptureMaterialThought(id: UUID().uuidString, text: text, sourceRevision: expectedRevision,
                sourceHeadID: head, sourceMessageID: sourceMessageID, anchor: anchor, createdAt: date)
            material.thoughts.append(thought)
            next.putMaterial(material)
            return thought
        }
    }

    /// Deleting a saved thought also serves as undo for a newly saved thought.
    @discardableResult
    func removeCaptureMaterialThought(captureID: String, thoughtID: String) throws -> V2CaptureMaterialThought? {
        try commit(modules: ["core.capture"], commandID: "core.capture.material.save") { next in
            var material = try next.material(captureID: captureID)
            guard let index = material.thoughts.firstIndex(where: { $0.id == thoughtID }) else { return nil }
            let removed = material.thoughts.remove(at: index)
            next.putMaterial(material)
            return removed
        }
    }

    @discardableResult
    func convertCaptureMaterial(captureID: String, expectedRevision: Int, expectedHeadID: String? = nil,
                                expectedScheduleDocumentID: String? = nil, requestID: String,
                                conversion: V2CaptureMaterialConversion, at date: Date = Date()) throws -> V2CaptureDerivedAction {
        guard requestID.trimmedIfNotEmpty == requestID else { throw V2EngineError.invalidScheduleRequestID }
        // Match the snapshot's Unix-seconds precision so a retry after relaunch
        // returns the same receipt, including its timestamp.
        let date = Date(timeIntervalSince1970: date.timeIntervalSince1970)
        return try commitEdits(modules: ["core.capture", "core.tasks"], commandID: "core.capture.material.convert") { next, edits in
            var material = try next.material(captureID: captureID)
            if let prior = material.derivedActions.first(where: { $0.requestID == requestID }) { return prior }
            guard !next.captureMaterials.values.contains(where: { $0.derivedActions.contains { $0.requestID == requestID } }) else {
                throw V2CaptureMaterialError.requestAlreadyUsed
            }
            let (_, head) = try next.materialSource(captureID: captureID, revision: expectedRevision, headID: expectedHeadID)
            let scheduleID = next.scheduleDocumentState?.document.id
            if let expectedScheduleDocumentID, expectedScheduleDocumentID != scheduleID {
                throw V2CaptureMaterialError.differentSchedule
            }
            if let version = next.scheduleDocumentState?.document.version, version > V2ScheduleDocument.currentVersion {
                throw V2ScheduleMarkdownError.unsupportedVersion(version)
            }

            let fields = V2TaskDocumentContent.split(conversion.document)
            let receiptID = UUID().uuidString
            let targetID: String
            let title: String
            var createdQuestion: V2ExplorationQuestion?
            switch conversion.targetKind {
            case .deepTask, .lightTask:
                let direction = try Self.materialDirection(conversion, in: next.tasks)
                guard !fields.title.isEmpty else { throw V2EngineError.blankTitle }
                let contextID = try Self.validatePlacement(parentID: direction.id, contextID: direction.contextID,
                                                           tasks: next.tasks, contexts: next.taskContexts)
                try next.retainFocusScheduleVersion()
                let task = Self.appendDocumentTask(title: fields.title, note: fields.note, parentID: direction.id,
                    contextID: contextID, focusDetails: .init(energyLevel: conversion.targetKind.energyLevel,
                    firstStep: conversion.targetKind == .deepTask ? conversion.firstStep : nil), in: &next, at: date, edits: edits)
                next.scheduleReceipts.append(.init(id: receiptID, requestID: "material:" + receiptID, summary: "资料转任务",
                    changes: [.init(taskID: task.id, before: nil, after: task)], createdAt: date))
                targetID = task.id
                title = task.title
            case .explorationQuestion:
                guard !fields.title.isEmpty else { throw V2EngineError.blankTitle }
                let question = V2ExplorationQuestion(title: fields.title, note: fields.note, updatedAt: date)
                next.explorationQuestions.append(question)
                next.explorationQuestions.sort { $0.id < $1.id }
                createdQuestion = question
                targetID = question.id
                title = question.title
            case .growthTreeLink:
                let direction = try Self.materialDirection(conversion, in: next.tasks)
                targetID = direction.id
                title = direction.title
            }
            let action = V2CaptureDerivedAction(id: UUID().uuidString, requestID: requestID, sourceRevision: expectedRevision,
                sourceHeadID: head, scheduleDocumentID: scheduleID, targetKind: conversion.targetKind, targetID: targetID,
                title: title, createdAt: date, receiptID: receiptID, createdQuestion: createdQuestion)
            material.derivedActions.append(action)
            next.putMaterial(material)
            return action
        }
    }

    @discardableResult
    func undoCaptureMaterialConversion(captureID: String, actionID: String, at date: Date = Date()) throws -> V2CaptureDerivedAction {
        try commitEdits(modules: ["core.capture", "core.tasks"], commandID: "core.capture.material.undo") { next, edits in
            try self.undoMaterialAction(captureID: captureID, actionID: actionID, in: &next, at: date, edits: edits)
        }
    }

    private static func validatedMaterialDetails(_ value: V2CaptureMaterialDetails, tasks: [V2Task]) throws -> V2CaptureMaterialDetails {
        var details = value
        details.sourceURL = value.sourceURL?.trimmedIfNotEmpty
        if let sourceURL = details.sourceURL {
            guard let url = URLComponents(string: sourceURL), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else {
                throw V2CaptureError.invalidReference
            }
        }
        details.transcriptionID = value.transcriptionID?.trimmedIfNotEmpty
        details.titleOverride = value.titleOverride?.trimmedIfNotEmpty
        details.summary = value.summary?.trimmedIfNotEmpty
        let eligible = Set(V2FocusCardEngine.eligibleThemeNodes(in: tasks).map(\.id))
        var seen = Set<String>()
        details.focusThemeIDs = try value.focusThemeIDs.filter { id in
            guard eligible.contains(id) else { throw V2CaptureMaterialError.invalidDirection(id) }
            return seen.insert(id).inserted
        }
        return details
    }

    private static func materialDirection(_ conversion: V2CaptureMaterialConversion, in tasks: [V2Task]) throws -> V2Task {
        guard let id = conversion.directionID,
              V2FocusCardEngine.eligibleThemeNodes(in: tasks).contains(where: { $0.id == id }),
              let direction = tasks.first(where: { $0.id == id }) else {
            throw V2CaptureMaterialError.invalidDirection(conversion.directionID ?? "未选择")
        }
        if let expected = conversion.expectedDirection, expected != direction { throw V2CaptureMaterialError.targetChanged }
        return direction
    }
}

extension V2Engine {
    func undoMaterialAction(captureID: String, actionID: String, in next: inout V2AppSnapshot,
                            at date: Date, edits: V2SnapshotEdits) throws -> V2CaptureDerivedAction {
        var material = try next.material(captureID: captureID)
        guard let index = material.derivedActions.firstIndex(where: { $0.id == actionID }) else {
            throw V2CaptureMaterialError.actionNotFound
        }
        let action = material.derivedActions[index]
        if action.undoneAt != nil { return action }
        let date = Date(timeIntervalSince1970: date.timeIntervalSince1970)
        guard action.scheduleDocumentID == nil || action.scheduleDocumentID == next.scheduleDocumentState?.document.id else {
            throw V2CaptureMaterialError.differentSchedule
        }
        if action.targetKind != .growthTreeLink {
            if let version = next.scheduleDocumentState?.document.version, version > V2ScheduleDocument.currentVersion {
                throw V2ScheduleMarkdownError.unsupportedVersion(version)
            }
            guard !next.captureMaterials.values.contains(where: { meta in
                meta.derivedActions.contains { $0.id != actionID && $0.targetID == action.targetID && next.isLiveMaterialAction($0) }
            }) else { throw V2CaptureMaterialError.targetChanged }
        }

        switch action.targetKind {
        case .deepTask, .lightTask:
            guard let receiptIndex = next.scheduleReceipts.firstIndex(where: { $0.id == action.receiptID }),
                  next.scheduleReceipts[receiptIndex].undoneAt == nil,
                  !next.scheduleReceipts.dropFirst(receiptIndex + 1).contains(where: { $0.id == action.receiptID }),
                  !next.executionSegments.contains(where: { $0.taskID == action.targetID }),
                  !next.recurringRules.contains(where: { $0.taskID == action.targetID }),
                  !next.explorationQuestions.contains(where: { $0.treeRootID == action.targetID }),
                  !next.scheduleReceipts.dropFirst(receiptIndex + 1).contains(where: { receipt in
                      receipt.changes.contains { $0.entityKind == .task && $0.entityID == action.targetID }
                  }) else { throw V2CaptureMaterialError.targetChanged }
            let schedule = next.scheduleDocumentState
            let mayExistOnAnotherDevice = schedule?.github?.activeAttemptID != nil
                || schedule?.github?.baseline?.tasks.contains(where: { $0.id == action.targetID }) == true
                || schedule?.fileBaseline?.tasks.contains(where: { $0.id == action.targetID }) == true
            let position = schedulePositions.tasks[action.targetID]
            do { next = try restoredSnapshot(for: next.scheduleReceipts[receiptIndex], edits: edits) }
            catch { throw V2CaptureMaterialError.targetChanged }
            if mayExistOnAnotherDevice, let position, var archived = next.scheduleReceipts[receiptIndex].changes.first?.afterTask {
                // An explicit archive also removes the card on peers that already know its ID.
                archived.status = .archived
                archived.archivedAt = date
                archived.updatedAt = date
                next.tasks.insert(archived, at: position)
            }
            next.scheduleReceipts[receiptIndex].undoneAt = date
        case .explorationQuestion:
            guard let question = action.createdQuestion,
                  let index = next.explorationQuestions.firstIndex(where: { $0.id == action.targetID }),
                  next.explorationQuestions[index] == question else { throw V2CaptureMaterialError.targetChanged }
            next.explorationQuestions.remove(at: index)
        case .growthTreeLink:
            break
        }
        material.derivedActions[index].undoneAt = date
        next.putMaterial(material)
        return material.derivedActions[index]
    }
}
