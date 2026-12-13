import Foundation

public enum V2SnapshotStoreError: Error, Equatable, Sendable {
    case fileNotFound(URL)
    case applicationSupportUnavailable
    case unsupportedSchema(Int)
}

public struct V2JSONSnapshotStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultFileURL(fileManager: FileManager = .default) throws -> URL {
        guard let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw V2SnapshotStoreError.applicationSupportUnavailable
        }

        return applicationSupport
            .appendingPathComponent("ToughTrial", isDirectory: true)
            .appendingPathComponent("v2-snapshot.json", isDirectory: false)
    }

    public func load(fileManager: FileManager = .default) throws -> V2AppSnapshot {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw V2SnapshotStoreError.fileNotFound(fileURL)
        }

        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var snapshot = try decoder.decode(V2AppSnapshot.self, from: data)
        if (1..<V2AppSnapshot.currentSchemaVersion).contains(snapshot.schemaVersion) {
            // Keep the exact pre-migration bytes. A failed backup/save leaves
            // the old file authoritative and stops startup instead of resetting it.
            let backup = fileURL.appendingPathExtension("schema-\(snapshot.schemaVersion).backup")
            if !fileManager.fileExists(atPath: backup.path) {
                try data.write(to: backup, options: .withoutOverwriting)
            }
            snapshot.schemaVersion = V2AppSnapshot.currentSchemaVersion
            try save(snapshot, fileManager: fileManager)
        }
        guard snapshot.schemaVersion == V2AppSnapshot.currentSchemaVersion else {
            throw V2SnapshotStoreError.unsupportedSchema(snapshot.schemaVersion)
        }
        return snapshot
    }

    public func loadOrCreateEmpty(fileManager: FileManager = .default) throws -> V2AppSnapshot {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return .empty
        }
        return try load(fileManager: fileManager)
    }

    public func save(_ snapshot: V2AppSnapshot, fileManager: FileManager = .default) throws {
        try writeEncodedSnapshot(encodeSnapshot(snapshot), fileManager: fileManager)
    }

    func encodeSnapshot(_ snapshot: V2AppSnapshot) throws -> Data {
        guard snapshot.schemaVersion == V2AppSnapshot.currentSchemaVersion else {
            throw V2SnapshotStoreError.unsupportedSchema(snapshot.schemaVersion)
        }
        return try Self.encodeForStorage(snapshot)
    }

    static func encodeForStorage(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    func writeEncodedSnapshot(_ data: Data, fileManager: FileManager = .default) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}
