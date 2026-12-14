import Darwin
import Foundation

public enum V2SnapshotStoreError: Error, Equatable, Sendable {
    case fileNotFound(URL)
    case applicationSupportUnavailable
    case unsupportedSchema(Int)
    case fileChanged
    case writerBusy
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
        let file = try openForEditing(fileManager: fileManager)
        guard file.stamp != nil else { throw V2SnapshotStoreError.fileNotFound(fileURL) }
        return file.image.snapshot
    }

    public func loadOrCreateEmpty(fileManager: FileManager = .default) throws -> V2AppSnapshot {
        try openForEditing(fileManager: fileManager).image.snapshot
    }

    /// Explicit exports replace the destination. Engine edits additionally require a matching baseline.
    public func save(_ snapshot: V2AppSnapshot, fileManager: FileManager = .default) throws {
        let data = try encodeSnapshot(snapshot)
        try withWriterLock(fileManager: fileManager) { try data.write(to: fileURL, options: .atomic) }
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
}

extension V2JSONSnapshotStore {
    struct SavedFile: Sendable {
        var image: V2SnapshotImage
        fileprivate let stamp: Stamp?
    }

    fileprivate struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int
        let changedSeconds: Int
        let changedNanos: Int
        let generation: Data?

        func matchesAfterRename(_ old: Stamp) -> Bool {
            // A rename can change ctime. Only trust an unchanged content generation
            // on the same file, otherwise compare the original bytes.
            generation != nil && generation == old.generation && device == old.device && inode == old.inode
                && size == old.size && seconds == old.seconds && nanos == old.nanos
        }

        static func read(_ url: URL) throws -> Stamp? {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileWriteInvalidFileName) }
            let generation = try? URL(fileURLWithPath: url.path)
                .resourceValues(forKeys: [.generationIdentifierKey]).generationIdentifier as? Data
            return Stamp(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                         seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec,
                         changedSeconds: info.st_ctimespec.tv_sec, changedNanos: info.st_ctimespec.tv_nsec,
                         generation: generation)
        }
    }

    // The directory survives atomic replacements. Two engines opened against the same
    // path must not both pass the check for the old file before either has published.
    private func withWriterLock<T>(fileManager: FileManager = .default, _ work: () throws -> T) throws -> T {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw V2SnapshotStoreError.writerBusy }
        return try work()
    }

    private var stagingPrefix: String { ".\(fileURL.lastPathComponent).toughtrial-stage-" }

    private func discardInterruptedWrites(fileManager: FileManager) {
        let directory = fileURL.deletingLastPathComponent()
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        let prefix = stagingPrefix
        let matches = names.filter { name in
            guard name.hasPrefix(prefix) else { return false }
            let suffix = String(name.dropFirst(prefix.count))
            return UUID(uuidString: suffix)?.uuidString == suffix
        }
        guard !matches.isEmpty else { return }
        // A live writer owns the lock. Its scratch file must survive concurrent reads.
        try? withWriterLock(fileManager: fileManager) {
            for name in matches {
                let url = directory.appendingPathComponent(name)
                guard (try? Stamp.read(url)) != nil else { continue }
                try? fileManager.removeItem(at: url)
            }
        }
    }

    func openForEditing(fileManager: FileManager = .default) throws -> SavedFile {
        discardInterruptedWrites(fileManager: fileManager)
        for _ in 0..<3 {
            guard let before = try Stamp.read(fileURL) else {
                return SavedFile(image: V2SnapshotImage(snapshot: .empty, original: nil), stamp: nil)
            }
            let data = try Data(contentsOf: fileURL)
            guard try Stamp.read(fileURL) == before else { continue }
            let image = try V2SnapshotImage.read(data)
            var snapshot = image.snapshot
            if snapshot.schemaVersion == V2AppSnapshot.currentSchemaVersion {
                return SavedFile(image: image, stamp: before)
            }

            // A concurrent opener may already have migrated or edited this file.
            let result: SavedFile? = try withWriterLock(fileManager: fileManager) {
                guard try Stamp.read(fileURL) == before else { return nil }
                let backup = fileURL.appendingPathExtension("schema-\(snapshot.schemaVersion).backup")
                if !fileManager.fileExists(atPath: backup.path) {
                    try data.write(to: backup, options: .withoutOverwriting)
                }
                snapshot.schemaVersion = V2AppSnapshot.currentSchemaVersion
                let migrated = try encodeSnapshot(snapshot)
                guard try Stamp.read(fileURL) == before else { return nil }
                let image = V2SnapshotImage(snapshot: snapshot, original: migrated)
                return try publish(image, replacing: nil, current: before)
            }
            if let result { return result }
        }
        throw V2SnapshotStoreError.fileChanged
    }

    func commit(_ image: V2SnapshotImage, replacing prior: SavedFile?, expected: V2AppSnapshot) throws -> SavedFile {
        try withWriterLock {
            let current = try Stamp.read(fileURL)
            if prior == nil, current != nil {
                // An explicitly injected snapshot has no disk receipt until its first write.
                let existing = try V2SnapshotImage.read(Data(contentsOf: fileURL))
                guard existing.snapshot == expected else { throw V2SnapshotStoreError.fileChanged }
            }
            if let prior, current != nil || prior.stamp != nil {
                // An exact restoration after an I/O failure is safe to retry.
                guard let old = prior.stamp, let current, current.size == prior.image.size,
                      try current.matchesAfterRename(old) || prior.image.matches(Data(contentsOf: fileURL)) else {
                    throw V2SnapshotStoreError.fileChanged
                }
            }
            return try publish(image, replacing: prior, current: current)
        }
    }

    private func publish(_ image: V2SnapshotImage, replacing prior: SavedFile?, current: Stamp?) throws -> SavedFile {
        let target = fileURL.deletingLastPathComponent().appendingPathComponent(stagingPrefix + UUID().uuidString)
        let prefix = prior.map { image.commonPrefix(with: $0.image) } ?? (blocks: 0, bytes: 0)
        let cloned = prefix.bytes >= 4096 && clonefile(fileURL.path, target.path, 0) == 0
        let flags = O_WRONLY | O_CLOEXEC | O_NOFOLLOW | (cloned ? 0 : O_CREAT | O_EXCL)
        let fd = open(target.path, flags, 0o600)
        guard fd >= 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            if cloned { try? FileManager.default.removeItem(at: target) }
            throw error
        }
        var installed = false
        defer { if !installed { try? FileManager.default.removeItem(at: target) } }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if cloned {
            try handle.seek(toOffset: UInt64(prefix.bytes))
            try handle.truncate(atOffset: UInt64(prefix.bytes))
        }
        try handle.write(contentsOf: image.data(dropping: cloned ? prefix.blocks : 0))
        try handle.synchronize()
        try handle.close()
        guard let stamp = try Stamp.read(target), stamp.size == image.size else {
            throw CocoaError(.fileWriteUnknown)
        }
        let observed = try Stamp.read(fileURL)
        if observed != current {
            // Metadata alone can change during a write. In that case verify both
            // the source and the clone, including every byte we skipped writing.
            guard let prior, prior.stamp != nil, try prior.image.matches(Data(contentsOf: fileURL)),
                  try image.matches(Data(contentsOf: target)), try Stamp.read(fileURL) == observed else {
                throw V2SnapshotStoreError.fileChanged
            }
        }
        guard rename(target.path, fileURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        installed = true
        // A third party may have already modified the published file. Keep
        // only the identity of the bytes we wrote to our private staging file.
        return SavedFile(image: image, stamp: stamp)
    }
}
