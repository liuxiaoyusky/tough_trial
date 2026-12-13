import Foundation
import CryptoKit

public struct V2ExplorationQuestion: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String
    public var note: String
    public var updatedAt: Date
    public var treeRootID: String?

    private enum CodingKeys: String, CodingKey {
        case id, title, note, updatedAt, updatedAtReferenceSeconds, treeRootID
    }

    public init(id: String = UUID().uuidString, title: String, note: String = "",
                updatedAt: Date = Date(), treeRootID: String? = nil) {
        self.id = id
        self.title = title
        self.note = note
        self.updatedAt = updatedAt
        self.treeRootID = treeRootID
    }

    public static func stableTreeIDs(for questionID: String) -> (rootID: String, seedIDs: [String]) {
        func stableID(_ component: String) -> String {
            var bytes = Array(SHA256.hash(data: Data("tough-trial-exploration-v1|\(questionID)|\(component)".utf8)).prefix(16))
            bytes[6] = (bytes[6] & 0x0f) | 0x50
            bytes[8] = (bytes[8] & 0x3f) | 0x80
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])).uuidString
        }
        return (stableID("root"), (0..<6).map { stableID("seed-\($0)") })
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        note = try container.decode(String.self, forKey: .note)
        if let referenceSeconds = try container.decodeIfPresent(Double.self, forKey: .updatedAtReferenceSeconds) {
            updatedAt = Date(timeIntervalSinceReferenceDate: referenceSeconds)
        } else {
            updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        }
        treeRootID = try container.decodeIfPresent(String.self, forKey: .treeRootID)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(note, forKey: .note)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(updatedAt.timeIntervalSinceReferenceDate, forKey: .updatedAtReferenceSeconds)
        try container.encodeIfPresent(treeRootID, forKey: .treeRootID)
    }
}

public struct V2ExplorationPendingConversion: Codable, Equatable, Sendable {
    public var questionID: String
    public var rootID: String
    public var seedIDs: [String]
    public var treeTitle: String
    public var seeds: [String]

    public init(questionID: String, rootID: String, seedIDs: [String],
                treeTitle: String, seeds: [String]) {
        self.questionID = questionID
        self.rootID = rootID
        self.seedIDs = seedIDs
        self.treeTitle = treeTitle
        self.seeds = seeds
    }
}

public struct V2ExplorationSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2
    public var schemaVersion: Int
    public var questions: [V2ExplorationQuestion]
    public var pendingConversions: [V2ExplorationPendingConversion]

    public init(schemaVersion: Int = Self.currentSchemaVersion,
                questions: [V2ExplorationQuestion] = [],
                pendingConversions: [V2ExplorationPendingConversion] = []) {
        self.schemaVersion = schemaVersion
        self.questions = questions
        self.pendingConversions = pendingConversions
    }

    public static let empty = V2ExplorationSnapshot()
}

public enum V2ExplorationStoreError: Error, Equatable, LocalizedError, Sendable {
    case applicationSupportUnavailable
    case unsupportedSchema(Int)
    case questionNotFound(String)
    case questionChanged
    case persistenceUnavailable
    case invalidDocument
    case linkedTreeUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable:
            "无法找到本机问题存储位置。"
        case .unsupportedSchema:
            "问题数据版本较新，请更新应用后重试。"
        case .questionNotFound:
            "这条探索问题已不存在，请刷新后重试。"
        case .questionChanged:
            "另一台设备刚修改了这条问题。当前编辑稿还在，请复制后取消，再打开最新内容重新补充。"
        case .persistenceUnavailable:
            "探索暂时无法保存。请确认本机数据可写，或重新启用任务功能。"
        case .invalidDocument:
            "请先写下问题。"
        case .linkedTreeUnavailable:
            "关联的成长树当前不可用。问题仍已保留，请先在任务页恢复这棵树。"
        }
    }
}

public struct V2ExplorationJSONStore: Sendable {
    public let fileURL: URL?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
    }

    public static func defaultFileURL(fileManager: FileManager = .default) throws -> URL {
        guard let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw V2ExplorationStoreError.applicationSupportUnavailable
        }

        return applicationSupport
            .appendingPathComponent("ToughTrial", isDirectory: true)
            .appendingPathComponent("exploration-questions.json", isDirectory: false)
    }

    public func loadOrCreateEmpty(fileManager: FileManager = .default) throws -> V2ExplorationSnapshot {
        guard let fileURL, fileManager.fileExists(atPath: fileURL.path) else {
            return .empty
        }

        let data = try Data(contentsOf: fileURL)
        struct Header: Decodable { var schemaVersion: Int }
        let version = try JSONDecoder().decode(Header.self, from: data).schemaVersion
        let decoder = JSONDecoder()
        if version == 1 {
            // Version 1 stored Unix seconds; retain a read path for files written
            // before reference-date encoding was introduced.
            decoder.dateDecodingStrategy = .secondsSince1970
        } else if version == V2ExplorationSnapshot.currentSchemaVersion {
            decoder.dateDecodingStrategy = .deferredToDate
        } else {
            throw V2ExplorationStoreError.unsupportedSchema(version)
        }
        var snapshot = try decoder.decode(V2ExplorationSnapshot.self, from: data)
        snapshot.schemaVersion = V2ExplorationSnapshot.currentSchemaVersion
        return snapshot
    }

    public func save(_ snapshot: V2ExplorationSnapshot, fileManager: FileManager = .default) throws {
        guard snapshot.schemaVersion == V2ExplorationSnapshot.currentSchemaVersion else {
            throw V2ExplorationStoreError.unsupportedSchema(snapshot.schemaVersion)
        }
        guard let fileURL else { return }

        try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        // Codable's reference-date representation round-trips Date's stored
        // Double exactly; adding/subtracting the Unix epoch loses low bits.
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshot).write(to: fileURL, options: .atomic)
    }

    public func backupLegacyFileIfNeeded(fileManager: FileManager = .default) throws {
        guard let fileURL, fileManager.fileExists(atPath: fileURL.path) else { return }
        let backupURL = fileURL.appendingPathExtension("pre-sync.backup")
        guard !fileManager.fileExists(atPath: backupURL.path) else { return }
        try Data(contentsOf: fileURL).write(to: backupURL, options: .withoutOverwriting)
    }
}
