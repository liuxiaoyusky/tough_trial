import Foundation

/// An immutable, complete JSON file. Retaining blocks across commits lets the writer
/// clone a common prefix without ever changing the file readers are using.
struct V2SnapshotImage: Sendable {
    private enum Key: Hashable {
        case schedule, loadedSchedule, capture, captureSync
        case executions(Int), receipts(Int), tasks(Int)
    }

    final class Block: Sendable {
        let data: Data
        init(_ data: Data) { self.data = data }
    }

    let snapshot: V2AppSnapshot
    private(set) var blocks: [Block] = []
    private var fields: [Key: Block] = [:]
    private var versions: [String: (value: V2ScheduleDocumentVersion, block: Block)] = [:]
    var size: Int { blocks.reduce(0) { $0 + $1.data.count } }

    init(snapshot: V2AppSnapshot, original: Data?) {
        self.snapshot = snapshot
        if let original { blocks = [Block(original)] }
    }

    static func read(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let range = scheduleRange(in: data),
           let state = try? decoder.decode(V2ScheduleDocumentState.self, from: data[range]) {
            var remainder = Data(data[..<range.lowerBound])
            remainder.append(contentsOf: "null".utf8)
            remainder.append(data[range.upperBound...])
            var snapshot = try decoder.decode(V2AppSnapshot.self, from: remainder)
            snapshot.scheduleDocumentState = state
            let schedule = Block(data[range])
            var image = Self(snapshot: snapshot, original: nil)
            image.fields[.loadedSchedule] = schedule
            image.blocks = [Block(data[..<range.lowerBound]), schedule, Block(data[range.upperBound...])]
            return image
        }
        return try Self(snapshot: decoder.decode(V2AppSnapshot.self, from: data), original: data)
    }

    // Recognize only our two layouts. The probe verifies the path. Decoding the
    // bounded object separately verifies the range includes exactly one value.
    private static func scheduleRange(in data: Data) -> Range<Int>? {
        struct Probe: Decodable { let scheduleDocumentState: Bool }
        let current = data.starts(with: scheduleStart.utf8)
        let start = current ? scheduleStart : "\n  \"scheduleDocumentState\" : "
        let end = current ? scheduleEnd : ",\n  \"scheduleReceipts\" : "
        guard let a = data.range(of: Data(start.utf8))?.upperBound,
              let b = data.range(of: Data(end.utf8), options: .backwards)?.lowerBound,
              a < b, data[a] == 123, data[b - 1] == 125 else { return nil }
        var probe = Data(data[..<a])
        probe.append(contentsOf: "true".utf8)
        probe.append(data[b...])
        guard (try? JSONDecoder().decode(Probe.self, from: probe))?.scheduleDocumentState == true else { return nil }
        return a..<b
    }

    private static let scheduleStart = "{\"scheduleDocumentState\":"
    private static let scheduleEnd = ",\n\"capture\":"

    init(_ value: V2AppSnapshot, reusing previous: Self?) throws {
        guard value.schemaVersion == V2AppSnapshot.currentSchemaVersion else {
            throw V2SnapshotStoreError.unsupportedSchema(value.schemaVersion)
        }
        snapshot = value
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let old = previous?.snapshot

        func literal(_ text: String) {
            blocks.append(Block(Data(text.utf8)))
        }

        func field(_ key: Key, unchanged: @autoclosure () -> Bool, encode: () throws -> Data) rethrows {
            let block: Block
            if let cached = previous?.fields[key], unchanged() {
                block = cached
            } else {
                block = Block(try encode())
            }
            fields[key] = block
            blocks.append(block)
        }

        // Join slices of encoded arrays, keeping their order, including any repeated IDs.
        func array<T: Encodable & Equatable>(
            _ name: String, _ values: [T], _ prior: [T]?, key: (Int) -> Key
        ) throws {
            literal("\"\(name)\":[")
            let width = 32
            let unchanged = prior == values
            for start in stride(from: 0, to: values.count, by: width) {
                let range = start..<min(start + width, values.count)
                if start > 0 { literal(",") }
                try field(key(start), unchanged: unchanged || (prior.map {
                    min(start + width, $0.count) == range.upperBound && $0[range].elementsEqual(values[range])
                } ?? false)) {
                    let bytes = try encoder.encode(Array(values[range]))
                    return Data(bytes.dropFirst().dropLast())
                }
            }
            literal("],")
        }

        // Cold, large values precede ordinary edits. Only the external braces/brackets
        // are joined here. String escaping and all scalar values belong to JSONEncoder.
        if let state = value.scheduleDocumentState {
            literal(Self.scheduleStart)
            if let loaded = previous?.fields[.loadedSchedule], state == old?.scheduleDocumentState {
                fields[.loadedSchedule] = loaded
                blocks.append(loaded)
            } else {
                literal("{\"versions\":[")
                // Rolling history moves versions between slots. Never reuse across
                // ambiguous IDs: equal Swift strings can have different UTF-8 spellings.
                let counts = Dictionary(state.versions.map { ($0.id, 1) }, uniquingKeysWith: +)
                for (index, version) in state.versions.enumerated() {
                    if index > 0 { literal(",") }
                    let block: Block
                    let unique = counts[version.id] == 1
                    if unique, let cached = previous?.versions[version.id], cached.value == version {
                        block = cached.block
                    } else {
                        block = Block(try encoder.encode(version))
                    }
                    if unique { versions[version.id] = (version, block) }
                    blocks.append(block)
                }
                literal("],\n")
                try field(.schedule, unchanged: state == old?.scheduleDocumentState) {
                    Data(try encoder.encode(V2ScheduleDocumentState.CurrentFields(state: state)).dropFirst())
                }
            }
            literal(Self.scheduleEnd)
        } else {
            literal("{\"capture\":")
        }
        try field(.capture, unchanged: value.capture == old?.capture) { try encoder.encode(value.capture) }
        literal(",")
        if let sync = value.captureSyncState {
            literal("\"captureSyncState\":")
            try field(.captureSync, unchanged: sync == old?.captureSyncState) { try encoder.encode(sync) }
            literal(",")
        }
        try array("executionSegments", value.executionSegments, old?.executionSegments, key: Key.executions)
        try array("tasks", value.tasks, old?.tasks, key: Key.tasks)
        try array("scheduleReceipts", value.scheduleReceipts, old?.scheduleReceipts, key: Key.receipts)
        blocks.append(Block(Data(try encoder.encode(V2AppSnapshot.RemainingFields(snapshot: value)).dropFirst())))
    }

    func commonPrefix(with previous: Self) -> (blocks: Int, bytes: Int) {
        var count = 0, bytes = 0
        for (next, old) in zip(blocks, previous.blocks) {
            guard next === old || next.data == old.data else { break }
            count += 1
            bytes += next.data.count
        }
        return (count, bytes)
    }

    func matches(_ data: Data) -> Bool {
        guard size == data.count else { return false }
        var start = data.startIndex
        for block in blocks {
            let end = start + block.data.count
            guard data[start..<end] == block.data else { return false }
            start = end
        }
        return true
    }

    func data(dropping count: Int = 0) -> Data {
        var result = Data()
        let suffix = blocks.dropFirst(count)
        result.reserveCapacity(suffix.reduce(0) { $0 + $1.data.count })
        for block in suffix { result.append(block.data) }
        return result
    }
}
