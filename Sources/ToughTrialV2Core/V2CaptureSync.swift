import CryptoKit
import Foundation

public enum V2CaptureSyncError: Error, Equatable, LocalizedError, Sendable {
    case disabled, staleLocation, invalidDocument, unsupportedSchema(Int), missingParent
    case revisionCollision, assetCollision, importCollision, unresolvedConflict, invalidResolution
    public var errorDescription: String? {
        switch self {
        case .disabled: "请先开启随手记原文同步。"
        case .staleLocation: "同步位置已变化，旧结果没有写入本机。"
        case .invalidDocument: "随手记同步文件格式或内容不完整，本机记录已保留。"
        case .unsupportedSchema: "随手记同步协议版本较新，请先更新 App。"
        case .missingParent: "随手记历史修订不完整，无法安全合并。"
        case .revisionCollision: "同一随手记修订存在不同内容，双方版本已保留。"
        case .assetCollision: "附件信息存在冲突，未应用这批随手记。"
        case .importCollision: "导入来源对应了不同记录，未自动覆盖。"
        case .unresolvedConflict: "这篇随手记仍有并发版本，请先选择一版。"
        case .invalidResolution: "冲突版本已经变化，请刷新后重新选择。"
        }
    }
}

/// An immutable network revision. The source's local integer revision remains payload, not identity.
public struct V2CaptureSyncNode: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let entry: V2CaptureEntry
    public let parents: [String]

    public init(entry: V2CaptureEntry, parents: [String]) throws {
        let normalizedParents = Array(Set(parents)).sorted()
        guard normalizedParents.count == parents.count else { throw V2CaptureSyncError.invalidDocument }
        var networkEntry = entry
        // The v1 DAG, not a device-local integer, defines network revision order.
        networkEntry.revision = 1
        self.entry = networkEntry
        self.parents = normalizedParents
        self.id = try Self.digest(entry: networkEntry, parents: normalizedParents)
    }

    public func hasValidID() -> Bool { (try? Self.digest(entry: entry, parents: parents)) == id }

    fileprivate func hasSameWireContent(as other: Self) -> Bool {
        guard id == other.id,
              let left = try? Self.encodedBody(entry: entry, parents: parents),
              let right = try? Self.encodedBody(entry: other.entry, parents: other.parents) else { return false }
        return left == right
    }

    private static func digest(entry: V2CaptureEntry, parents: [String]) throws -> String {
        let bytes = try encodedBody(entry: entry, parents: parents)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func encodedBody(entry: V2CaptureEntry, parents: [String]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var networkEntry = entry
        networkEntry.revision = 1
        return try encoder.encode(Body(entry: networkEntry, parents: parents))
    }

    private struct Body: Encodable { let entry: V2CaptureEntry; let parents: [String] }
}

/// Versioned, append-only network representation of source entries and original import files.
public struct V2CaptureSyncDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maximumDocumentBytes = 8 * 1_024 * 1_024
    public static let maximumNodes = 100_000
    public var schemaVersion: Int
    public var datasetID: String
    public var nodes: [V2CaptureSyncNode]
    public var assets: [V2CaptureAsset]
    public var imports: [V2ExternalImportReceipt]

    public init(schemaVersion: Int = currentSchemaVersion, datasetID: String,
                nodes: [V2CaptureSyncNode] = [], assets: [V2CaptureAsset] = [],
                imports: [V2ExternalImportReceipt] = []) {
        self.schemaVersion = schemaVersion; self.datasetID = datasetID
        self.nodes = nodes; self.assets = assets; self.imports = imports
    }

    public static func datasetID(for location: V2GitHubScheduleLocation) -> String {
        let identity = [location.owner.lowercased(), location.repository.lowercased(), location.branch, location.path]
            .joined(separator: "\n")
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var canonical = self
        canonical.nodes.sort { $0.id < $1.id }
        canonical.assets.sort { $0.id < $1.id }
        canonical.imports.sort { $0.id < $1.id }
        let data = try encoder.encode(canonical)
        guard data.count <= Self.maximumDocumentBytes else { throw V2CaptureSyncError.invalidDocument }
        return data
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumDocumentBytes else { throw V2CaptureSyncError.invalidDocument }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let value = try decoder.decode(Self.self, from: data)
        try value.validate()
        return value
    }

    public var digest: String? { try? Self.sha256(encoded()) }

    public func heads(recordID: String) -> [V2CaptureSyncNode] {
        let recordNodes = nodes.filter { $0.entry.id == recordID }
        let parentIDs = Set(recordNodes.flatMap(\.parents))
        return recordNodes.filter { !parentIDs.contains($0.id) }.sorted { $0.id < $1.id }
    }

    public var conflictedRecordIDs: Set<String> {
        Set(nodes.map(\.entry.id).filter { recordID in
            let values = heads(recordID: recordID)
            return values.count > 1 && Set(values.map(Self.contentFingerprint)).count > 1
        })
    }

    public var conflicts: [(recordID: String, heads: [V2CaptureSyncNode])] {
        conflictedRecordIDs.sorted().map { ($0, heads(recordID: $0)) }
    }

    public func merged(with other: Self) throws -> Self {
        try validate()
        try other.validate()
        guard schemaVersion == Self.currentSchemaVersion, other.schemaVersion == schemaVersion else {
            throw V2CaptureSyncError.unsupportedSchema(max(schemaVersion, other.schemaVersion))
        }
        guard datasetID == other.datasetID else { throw V2CaptureSyncError.invalidDocument }
        var mergedNodes = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for node in other.nodes {
            if let prior = mergedNodes[node.id], !prior.hasSameWireContent(as: node) { throw V2CaptureSyncError.revisionCollision }
            mergedNodes[node.id] = node
        }
        var mergedAssets = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        for asset in other.assets {
            if let prior = mergedAssets[asset.id], prior != asset { throw V2CaptureSyncError.assetCollision }
            mergedAssets[asset.id] = asset
        }
        var mergedImports = Dictionary(uniqueKeysWithValues: imports.map { ($0.id, $0) })
        for receipt in other.imports {
            if let prior = mergedImports[receipt.id] { mergedImports[receipt.id] = try Self.merge(prior, receipt) }
            else { mergedImports[receipt.id] = receipt }
        }
        var result = Self(datasetID: datasetID,
            nodes: mergedNodes.values.sorted { $0.id < $1.id },
            assets: mergedAssets.values.sorted { $0.id < $1.id },
            imports: mergedImports.values.sorted { $0.id < $1.id })
        try result.addContentEquivalentMergeNodes()
        try result.validate()
        return result
    }

    public func resolving(recordID: String, choosing headID: String, expectedHeads: [String]) throws -> Self {
        let current = heads(recordID: recordID).map(\.id).sorted()
        guard current == expectedHeads.sorted(), current.contains(headID) else { throw V2CaptureSyncError.invalidResolution }
        guard conflictedRecordIDs.contains(recordID), let selected = nodes.first(where: { $0.id == headID }) else {
            throw V2CaptureSyncError.invalidResolution
        }
        var result = self
        let resolution = try V2CaptureSyncNode(entry: selected.entry, parents: current)
        if !result.nodes.contains(where: { $0.id == resolution.id }) { result.nodes.append(resolution) }
        try result.validate()
        return result
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else { throw V2CaptureSyncError.unsupportedSchema(schemaVersion) }
        guard datasetID.count == 64, Self.isHex(datasetID), nodes.count <= Self.maximumNodes,
              Set(nodes.map(\.id)).count == nodes.count, Set(assets.map(\.id)).count == assets.count,
              Set(imports.map(\.id)).count == imports.count else { throw V2CaptureSyncError.invalidDocument }
        let nodeMap = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for node in nodes {
            guard node.hasValidID(), Self.isHex(node.id), node.entry.revision == 1, Self.valid(entry: node.entry),
                  node.parents.count <= Self.maximumNodes, Set(node.parents).count == node.parents.count,
                  node.parents == node.parents.sorted() else {
                throw V2CaptureSyncError.invalidDocument
            }
            for parent in node.parents {
                guard let parentNode = nodeMap[parent], parentNode.entry.id == node.entry.id else {
                    throw V2CaptureSyncError.missingParent
                }
            }
        }
        try Self.validateAcyclic(nodeMap)
        let assetMap = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        guard assets.allSatisfy(Self.valid(asset:)) else { throw V2CaptureSyncError.invalidDocument }
        var referencedAssets = Set<String>()
        for node in nodes {
            for block in node.entry.blocks where block.kind != .text {
                guard let id = block.assetID, let asset = assetMap[id], asset.kind.rawValue == block.kind.rawValue else {
                    throw V2CaptureSyncError.invalidDocument
                }
                referencedAssets.insert(id)
            }
            for block in node.entry.blocks where block.assetID != nil {
                guard let id = block.assetID, assetMap[id] != nil else { throw V2CaptureSyncError.invalidDocument }
                referencedAssets.insert(id)
            }
        }
        for receipt in imports {
            guard !receipt.id.isEmpty, receipt.id.count <= 512, !receipt.fingerprint.isEmpty,
                  receipt.fingerprint.count <= 256 else {
                throw V2CaptureSyncError.invalidDocument
            }
            guard assetMap[receipt.fileAssetID] != nil,
                  receipt.recordCaptureIDs.values.allSatisfy({ id in nodes.contains(where: { $0.entry.id == id }) }),
                  (receipt.reviewOnlyCaptureIDs ?? []).allSatisfy({ receipt.recordCaptureIDs.values.contains($0) }) else {
                throw V2CaptureSyncError.invalidDocument
            }
            referencedAssets.insert(receipt.fileAssetID)
        }
        guard Set(assetMap.keys) == referencedAssets else { throw V2CaptureSyncError.invalidDocument }
    }

    fileprivate mutating func addContentEquivalentMergeNodes() throws {
        for recordID in Set(nodes.map(\.entry.id)) {
            let heads = self.heads(recordID: recordID)
            guard heads.count > 1, Set(heads.map(Self.contentFingerprint)).count == 1 else { continue }
            let merge = try V2CaptureSyncNode(entry: heads[0].entry, parents: heads.map(\.id))
            if !nodes.contains(where: { $0.id == merge.id }) { nodes.append(merge) }
        }
    }

    fileprivate static func merge(_ lhs: V2ExternalImportReceipt, _ rhs: V2ExternalImportReceipt) throws -> V2ExternalImportReceipt {
        guard lhs.fingerprint == rhs.fingerprint, lhs.fileName == rhs.fileName, lhs.format == rhs.format,
              lhs.fileAssetID == rhs.fileAssetID else { throw V2CaptureSyncError.importCollision }
        var result = lhs
        for (sourceID, captureID) in rhs.recordCaptureIDs {
            if let prior = result.recordCaptureIDs[sourceID], prior != captureID { throw V2CaptureSyncError.importCollision }
            result.recordCaptureIDs[sourceID] = captureID
        }
        result.reviewOnlyCaptureIDs = Array(Set((lhs.reviewOnlyCaptureIDs ?? []) + (rhs.reviewOnlyCaptureIDs ?? []))).sorted()
        result.importedAt = min(lhs.importedAt, rhs.importedAt)
        return result
    }

    fileprivate static func contentFingerprint(_ node: V2CaptureSyncNode) -> String {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = EntryContent(id: node.entry.id, recordedAt: node.entry.recordedAt,
            timeZoneIdentifier: node.entry.timeZoneIdentifier, blocks: node.entry.blocks)
        return ((try? encoder.encode(payload)).map(sha256) ?? node.id)
    }
    private struct EntryContent: Encodable { let id: String; let recordedAt: Date; let timeZoneIdentifier: String; let blocks: [V2CaptureBlock] }

    private static func valid(entry: V2CaptureEntry) -> Bool {
        guard !entry.id.isEmpty, entry.id.count <= 512, entry.revision > 0,
              entry.blocks.count <= 20, entry.text.count <= 50_000,
              TimeZone(identifier: entry.timeZoneIdentifier) != nil,
              !entry.blocks.isEmpty, Set(entry.blocks.map(\.id)).count == entry.blocks.count,
              entry.blocks.allSatisfy({ block in
                  !block.id.isEmpty && block.id.count <= 512 && (block.kind == .text ? block.assetID == nil : block.assetID != nil)
              }) else { return false }
        return true
    }

    private static func valid(asset: V2CaptureAsset) -> Bool {
        guard let id = UUID(uuidString: asset.id), asset.byteCount > 0, asset.byteCount <= 30 * 1_024 * 1_024,
              asset.sha256.count == 64, isHex(asset.sha256), asset.fileName.utf8.count <= 256 else { return false }
        let parts = asset.fileName.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0]))?.uuidString.lowercased() == id.uuidString.lowercased(),
              String(parts[1]) == String(parts[1]).lowercased(), !parts[1].isEmpty,
              parts[1].unicodeScalars.allSatisfy({ (48...57).contains($0.value) || (97...122).contains($0.value) || [45,95].contains($0.value) }) else {
            return false
        }
        return true
    }

    private static func validateAcyclic(_ nodes: [String: V2CaptureSyncNode]) throws {
        var visiting = Set<String>(), visited = Set<String>()
        func visit(_ id: String) throws {
            if visited.contains(id) { return }
            guard visiting.insert(id).inserted else { throw V2CaptureSyncError.invalidDocument }
            for parent in nodes[id]?.parents ?? [] { try visit(parent) }
            visiting.remove(id); visited.insert(id)
        }
        for id in nodes.keys { try visit(id) }
    }

    private static func isHex(_ value: String) -> Bool { value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }
    fileprivate static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

public struct V2CaptureSyncState: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var location: V2GitHubScheduleLocation
    public var document: V2CaptureSyncDocument
    public var exportedRevisions: [String: Int]
    public var materializedHeads: [String: String]
    public var lastSyncedDocumentDigest: String?
    public var lastSyncedAt: Date?
    public var lastError: String?
    public init(enabled: Bool, location: V2GitHubScheduleLocation, document: V2CaptureSyncDocument) {
        self.enabled = enabled; self.location = location; self.document = document
        exportedRevisions = [:]; materializedHeads = [:]; lastSyncedDocumentDigest = nil
        lastSyncedAt = nil; lastError = nil
    }
}

public extension V2Engine {
    var hasPendingCaptureChanges: Bool {
        guard let state = snapshot.captureSyncState, state.enabled else { return false }
        if state.document.digest != state.lastSyncedDocumentDigest { return true }
        if snapshot.capture.entries.contains(where: { $0.revision > (state.exportedRevisions[$0.id] ?? 0) }) { return true }
        let referenced = Set(state.document.nodes.flatMap { $0.entry.blocks.compactMap(\.assetID) })
            .union(state.document.imports.map(\.fileAssetID))
            .union((snapshot.capture.imports ?? []).map(\.fileAssetID))
        if referenced != Set(state.document.assets.map(\.id)) { return true }
        for local in snapshot.capture.imports ?? [] {
            guard let synced = state.document.imports.first(where: { $0.id == local.id }),
                  let merged = try? V2CaptureSyncDocument.merge(local, synced), merged == synced else { return true }
        }
        return false
    }

    func setCaptureSyncEnabled(_ enabled: Bool, location: V2GitHubScheduleLocation) throws {
        let datasetID = V2CaptureSyncDocument.datasetID(for: location)
        try commitHost { snapshot in
            if let previous = snapshot.captureSyncState, previous.location != location {
                guard previous.document.nodes.isEmpty else { throw V2CaptureSyncError.staleLocation }
            }
            var state = snapshot.captureSyncState ?? V2CaptureSyncState(enabled: enabled, location: location,
                document: V2CaptureSyncDocument(datasetID: datasetID))
            guard state.document.datasetID == datasetID else { throw V2CaptureSyncError.staleLocation }
            state.location = location; state.enabled = enabled; state.lastError = nil
            snapshot.captureSyncState = state
        }
    }

    /// Captures pending local revisions before each request, so edits made during a previous transfer remain queued.
    func prepareCaptureSync() throws -> V2CaptureSyncDocument {
        var result: V2CaptureSyncDocument?
        try commitHost { snapshot in
            guard var state = snapshot.captureSyncState, state.enabled else { throw V2CaptureSyncError.disabled }
            var document = state.document
            let grouped = Dictionary(grouping: snapshot.capture.entries, by: \.id)
            for recordID in grouped.keys.sorted() {
                let entries = grouped[recordID]!.sorted { $0.revision < $1.revision }
                var exported = state.exportedRevisions[recordID] ?? 0
                var parent = state.materializedHeads[recordID]
                for entry in entries where entry.revision > exported {
                    let node = try V2CaptureSyncNode(entry: entry, parents: parent.map { [$0] } ?? [])
                    if !document.nodes.contains(where: { $0.id == node.id }) { document.nodes.append(node) }
                    parent = node.id; exported = entry.revision
                }
                state.exportedRevisions[recordID] = exported
                if let parent { state.materializedHeads[recordID] = parent }
            }
            let entryIDs = Set(document.nodes.map { $0.entry.id })
            let referenced = Set(document.nodes.flatMap { $0.entry.blocks.compactMap(\.assetID) })
                .union((snapshot.capture.imports ?? []).map(\.fileAssetID))
            for asset in snapshot.capture.assets where referenced.contains(asset.id) {
                if let existing = document.assets.first(where: { $0.id == asset.id }), existing != asset {
                    throw V2CaptureSyncError.assetCollision
                }
                if !document.assets.contains(where: { $0.id == asset.id }) { document.assets.append(asset) }
            }
            var localImports = snapshot.capture.imports ?? []
            for receipt in localImports {
                guard receipt.recordCaptureIDs.values.allSatisfy(entryIDs.contains) else { throw V2CaptureSyncError.invalidDocument }
                if let existing = document.imports.first(where: { $0.id == receipt.id }) {
                    document.imports[document.imports.firstIndex(where: { $0.id == receipt.id })!] = try V2CaptureSyncDocument.merge(existing, receipt)
                } else { document.imports.append(receipt) }
            }
            // Pull remote-only import mappings into the local receipt without changing their source IDs.
            for index in localImports.indices {
                guard let remote = document.imports.first(where: { $0.id == localImports[index].id }) else { continue }
                localImports[index] = try V2CaptureSyncDocument.merge(localImports[index], remote)
            }
            if !localImports.isEmpty { snapshot.capture.imports = localImports }
            try document.addContentEquivalentMergeNodes()
            try document.validate()
            state.document = document; snapshot.captureSyncState = state; result = document
        }
        guard let result else { throw V2CaptureSyncError.invalidDocument }
        return result
    }

    @discardableResult
    func acceptCaptureSync(_ incoming: V2CaptureSyncDocument, location: V2GitHubScheduleLocation, at date: Date = Date()) throws -> V2CaptureSyncDocument {
        try incoming.validate()
        var result: V2CaptureSyncDocument?
        try commitHost { snapshot in
            guard var state = snapshot.captureSyncState, state.enabled, state.location == location,
                  incoming.datasetID == V2CaptureSyncDocument.datasetID(for: location) else { throw V2CaptureSyncError.staleLocation }
            var local = state.document
            // Include edits committed while network bytes were in flight.
            let grouped = Dictionary(grouping: snapshot.capture.entries, by: \.id)
            for recordID in grouped.keys.sorted() {
                let entries = grouped[recordID]!.sorted { $0.revision < $1.revision }
                var exported = state.exportedRevisions[recordID] ?? 0
                var parent = state.materializedHeads[recordID]
                for entry in entries where entry.revision > exported {
                    let node = try V2CaptureSyncNode(entry: entry, parents: parent.map { [$0] } ?? [])
                    if !local.nodes.contains(where: { $0.id == node.id }) { local.nodes.append(node) }
                    parent = node.id; exported = entry.revision
                }
                state.exportedRevisions[recordID] = exported
                if let parent { state.materializedHeads[recordID] = parent }
            }
            let referencedAssets = Set(local.nodes.flatMap { $0.entry.blocks.compactMap(\.assetID) })
                .union(local.imports.map(\.fileAssetID))
                .union(incoming.nodes.flatMap { $0.entry.blocks.compactMap(\.assetID) })
                .union(incoming.imports.map(\.fileAssetID))
                .union((snapshot.capture.imports ?? []).map(\.fileAssetID))
            for asset in snapshot.capture.assets where referencedAssets.contains(asset.id) {
                if let prior = local.assets.first(where: { $0.id == asset.id }), prior != asset { throw V2CaptureSyncError.assetCollision }
                if !local.assets.contains(where: { $0.id == asset.id }) { local.assets.append(asset) }
            }
            for receipt in snapshot.capture.imports ?? [] {
                if let index = local.imports.firstIndex(where: { $0.id == receipt.id }) {
                    local.imports[index] = try V2CaptureSyncDocument.merge(local.imports[index], receipt)
                } else { local.imports.append(receipt) }
            }
            let merged = try local.merged(with: incoming)
            try Self.materialize(merged, into: &snapshot.capture, state: &state)
            state.document = merged; state.lastSyncedDocumentDigest = incoming.digest
            state.lastSyncedAt = date; state.lastError = nil
            snapshot.captureSyncState = state; result = merged
        }
        guard let result else { throw V2CaptureSyncError.invalidDocument }
        return result
    }

    func failCaptureSync(message: String, location: V2GitHubScheduleLocation) throws {
        try commitHost { snapshot in
            guard var state = snapshot.captureSyncState, state.location == location else { throw V2CaptureSyncError.staleLocation }
            state.lastError = String(message.prefix(500)); snapshot.captureSyncState = state
        }
    }

    func resolveCaptureSync(recordID: String, choosing headID: String, expectedHeads: [String]) throws -> V2CaptureSyncDocument {
        var result: V2CaptureSyncDocument?
        try commitHost { snapshot in
            guard var state = snapshot.captureSyncState, state.enabled else { throw V2CaptureSyncError.disabled }
            let exported = state.exportedRevisions[recordID] ?? 0
            guard !snapshot.capture.entries.contains(where: { $0.id == recordID && $0.revision > exported }) else {
                throw V2CaptureSyncError.invalidResolution
            }
            let resolved = try state.document.resolving(recordID: recordID, choosing: headID, expectedHeads: expectedHeads)
            try Self.materialize(resolved, into: &snapshot.capture, state: &state)
            state.document = resolved; state.lastError = nil; snapshot.captureSyncState = state; result = resolved
        }
        guard let result else { throw V2CaptureSyncError.invalidDocument }
        return result
    }

    private static func materialize(_ document: V2CaptureSyncDocument, into capture: inout V2CaptureState,
                                    state: inout V2CaptureSyncState) throws {
        try document.validate()
        var localEntries = Dictionary(grouping: capture.entries, by: \.id)
        var assets = Dictionary(uniqueKeysWithValues: capture.assets.map { ($0.id, $0) })
        for asset in document.assets {
            if let prior = assets[asset.id], prior != asset { throw V2CaptureSyncError.assetCollision }
            assets[asset.id] = asset
        }
        capture.assets = assets.values.sorted { $0.id < $1.id }
        var imports = Dictionary(uniqueKeysWithValues: (capture.imports ?? []).map { ($0.id, $0) })
        let materializedIDs = Set(document.nodes.map { $0.entry.id }.filter { document.heads(recordID: $0).count == 1 })
        for receipt in document.imports {
            guard receipt.recordCaptureIDs.values.allSatisfy(materializedIDs.contains) else { continue }
            if let prior = imports[receipt.id] { imports[receipt.id] = try V2CaptureSyncDocument.merge(prior, receipt) }
            else { imports[receipt.id] = receipt }
        }
        capture.imports = imports.values.sorted { $0.id < $1.id }
        for recordID in Set(document.nodes.map { $0.entry.id }).sorted() {
            let heads = document.heads(recordID: recordID)
            guard !heads.isEmpty else { continue }
            guard Set(heads.map { Self.entryContent($0.entry) }).count == 1 || heads.count == 1 else {
                // Keep all immutable network branches; do not rewrite the local record until explicit resolution.
                continue
            }
            let selected = heads[0]
            var rows = localEntries[recordID] ?? []
            let localLatest = rows.max { $0.revision < $1.revision }
            if localLatest.map({ Self.entryContent($0) == Self.entryContent(selected.entry) }) == true {
                state.materializedHeads[recordID] = selected.id
                state.exportedRevisions[recordID] = max(state.exportedRevisions[recordID] ?? 0, localLatest?.revision ?? 0)
                continue
            }
            let chain = try Self.ancestry(to: selected, in: document)
            if rows.isEmpty {
                rows = chain.enumerated().map { index, node in
                    var projected = node.entry
                    projected.revision = index + 1
                    return projected
                }
            } else {
                // Network history stays intact in the immutable DAG. Locally, append just the chosen head;
                // re-appending its entire ancestry would duplicate prior local revisions.
                var projected = selected.entry
                projected.revision = (rows.map(\.revision).max() ?? 0) + 1
                rows.append(projected)
            }
            capture.entries.removeAll { $0.id == recordID }
            capture.entries.append(contentsOf: rows)
            localEntries[recordID] = rows
            state.materializedHeads[recordID] = selected.id
            state.exportedRevisions[recordID] = rows.map(\.revision).max() ?? 0
        }
    }

    private static func ancestry(to head: V2CaptureSyncNode, in document: V2CaptureSyncDocument) throws -> [V2CaptureSyncNode] {
        let nodes = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })
        var result: [V2CaptureSyncNode] = [], visiting = Set<String>()
        func walk(_ node: V2CaptureSyncNode) throws {
            guard visiting.insert(node.id).inserted else { throw V2CaptureSyncError.invalidDocument }
            if let parent = node.parents.first {
                guard let ancestor = nodes[parent] else { throw V2CaptureSyncError.missingParent }
                try walk(ancestor)
            }
            visiting.remove(node.id); result.append(node)
        }
        try walk(head)
        return result
    }

    private static func entryContent(_ entry: V2CaptureEntry) -> String {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970; encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(EntryBody(id: entry.id, recordedAt: entry.recordedAt,
            timeZoneIdentifier: entry.timeZoneIdentifier, blocks: entry.blocks)).base64EncodedString()) ?? ""
    }
    private struct EntryBody: Encodable { let id: String; let recordedAt: Date; let timeZoneIdentifier: String; let blocks: [V2CaptureBlock] }
}
