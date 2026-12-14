import Foundation

/// A receipt for array edits within a single transaction. Retain both endpoints
/// so an untracked write before, between or after edits forces a full comparison.
struct V2SnapshotEdits {
    let tasks = Rows<V2Task>()
    let plans = Rows<V2PlanItem>()
    let executions = Rows<V2ExecutionSegment>()

    final class Rows<Row> {
        private var original: [Row]?
        private var result: [Row]?
        private var changed = IndexSet()

        private func begin(_ rows: [Row], at index: Int) {
            if result?.sharesStorage(with: rows) != true {
                original = rows
                changed.removeAll()
            }
            // Let Swift keep the same buffer for consecutive edits.
            result = nil
            changed.insert(index)
        }

        func update(_ rows: inout [Row], at index: Int, _ edit: (inout Row) -> Void) {
            var row = rows[index]
            edit(&row)
            begin(rows, at: index)
            rows[index] = row
            result = rows
        }

        func append(_ row: Row, to rows: inout [Row]) {
            begin(rows, at: rows.count)
            rows.append(row)
            result = rows
        }

        func removeLast(from rows: inout [Row]) {
            begin(rows, at: rows.count - 1)
            rows.removeLast()
            result = rows
        }

        func changedIndices(from prior: [Row]?, to rows: [Row]) -> IndexSet? {
            guard let prior, original?.sharesStorage(with: prior) == true,
                  result?.sharesStorage(with: rows) == true else { return nil }
            return changed
        }
    }
}

/// An immutable, complete JSON file. Retaining blocks across commits lets the writer
/// clone a common prefix without ever changing the file readers are using.
struct V2SnapshotImage: Sendable {
    private static let pageSize = 32
    private enum Key: Hashable {
        case schedule, loadedSchedule, capture, captureSync
        case executions(Int), plans(Int), receipts(Int), tasks(Int)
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
        if let paged = try? readPages(data, decoder: decoder) { return paged }
        return try readWhole(data, decoder: decoder)
    }

    /// Prepare missing pages off the main actor when opening an older file.
    /// Keep the original blocks for file comparisons and never re-encode schedule history here.
    mutating func prepareForFirstEdit() {
        guard !blocks.isEmpty else { return }
        let editable = V2AppSnapshot(tasks: snapshot.tasks, planItems: snapshot.planItems,
                                     executionSegments: snapshot.executionSegments,
                                     scheduleReceipts: snapshot.scheduleReceipts,
                                     capture: snapshot.capture, captureSyncState: snapshot.captureSyncState)
        guard let prepared = try? Self(editable, reusing: self) else { return }
        fields.merge(prepared.fields) { stored, _ in stored }
    }

    // Line breaks are ordinary JSON whitespace. Never assume that an arbitrary
    // file uses our layout: verify the root keys and decode every bounded page.
    private static func readPages(_ data: Data, decoder: JSONDecoder) throws -> Self? {
        let names = ["executionSegments", "planItems", "tasks", "scheduleReceipts"]
        guard let start = data.range(of: Data("\n\"executionSegments\":[".utf8)),
              let end = data.range(of: Data("],\n\n".utf8), in: start.upperBound..<data.endIndex) else { return nil }
        func remainder(_ value: String) -> Data {
            var bytes = Data(data[..<start.lowerBound])
            for name in names { bytes.append(contentsOf: "\"\(name)\":\(value),".utf8) }
            bytes.append(data[end.upperBound...])
            return bytes
        }
        struct Probe: Decodable { let executionSegments, planItems, tasks, scheduleReceipts: Bool }
        _ = try decoder.decode(Probe.self, from: remainder("true"))
        let base = try readWhole(remainder("[]"), decoder: decoder)
        var snapshot = base.snapshot
        var fields = base.fields
        var cursor = start.upperBound
        let separator = Data(",\n".utf8)
        func take<T: Decodable>(_ key: (Int) -> Key, until boundary: String) throws -> [T]? {
            guard let stop = data.range(of: Data(boundary.utf8), in: cursor..<end.upperBound) else { return nil }
            var values: [T] = []
            while cursor < stop.lowerBound {
                let split = data.range(of: separator, in: cursor..<stop.lowerBound)
                let limit = split?.lowerBound ?? stop.lowerBound
                guard cursor < limit, data[cursor] == 123, data[limit - 1] == 125 else { return nil }
                let page = data[cursor..<limit]
                var array = Data([91])
                array.append(page)
                array.append(93)
                let rows = try decoder.decode([T].self, from: array)
                guard !rows.isEmpty, rows.count <= pageSize, split == nil || rows.count == pageSize else { return nil }
                fields[key(values.count)] = Block(page)
                values.append(contentsOf: rows)
                cursor = split?.upperBound ?? limit
                if split != nil && cursor == stop.lowerBound { return nil }
            }
            cursor = stop.upperBound
            return values
        }
        guard let segments: [V2ExecutionSegment] = try take(Key.executions, until: "],\n\"planItems\":["),
              let plans: [V2PlanItem] = try take(Key.plans, until: "],\n\"tasks\":["),
              let tasks: [V2Task] = try take(Key.tasks, until: "],\n\"scheduleReceipts\":["),
              let receipts: [V2ScheduleReceipt] = try take(Key.receipts, until: "],\n\n"),
              cursor == end.upperBound else { return nil }
        snapshot.executionSegments = segments
        snapshot.planItems = plans
        snapshot.tasks = tasks
        snapshot.scheduleReceipts = receipts
        var result = Self(snapshot: snapshot, original: nil)
        result.fields = fields
        // Keep the original bytes, including the schedule prefix, for conflict detection.
        result.blocks = Array(base.blocks.dropLast())
        guard result.size <= start.lowerBound - data.startIndex else { return nil }
        result.blocks.append(Block(data.dropFirst(result.size)))
        return result
    }

    private static func readWhole(_ data: Data, decoder: JSONDecoder) throws -> Self {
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

    init(_ value: V2AppSnapshot, reusing previous: Self?, edits: V2SnapshotEdits? = nil) throws {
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
            _ name: String, _ values: [T], _ prior: [T]?, key: (Int) -> Key, edits: V2SnapshotEdits.Rows<T>? = nil,
            matches: (ArraySlice<T>, ArraySlice<T>) -> Bool = { $0.elementsEqual($1) }
        ) throws {
            literal("\n\"\(name)\":[")
            let width = Self.pageSize
            let shared = prior?.sharesStorage(with: values) ?? false
            let changed = edits?.changedIndices(from: prior, to: values)
            for start in stride(from: 0, to: values.count, by: width) {
                let range = start..<min(start + width, values.count)
                if start > 0 { literal(",\n") }
                try field(key(start), unchanged: shared || (prior.map {
                    min(start + width, $0.count) == range.upperBound
                        && (changed.map { !$0.intersects(integersIn: range) } ?? matches($0[range], values[range]))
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
        try array("executionSegments", value.executionSegments, old?.executionSegments, key: Key.executions, edits: edits?.executions)
        try array("planItems", value.planItems, old?.planItems, key: Key.plans, edits: edits?.plans) {
            $0.elementsEqual($1, by: V2PlanItem.sameStoredValue)
        }
        try array("tasks", value.tasks, old?.tasks, key: Key.tasks, edits: edits?.tasks)
        try array("scheduleReceipts", value.scheduleReceipts, old?.scheduleReceipts, key: Key.receipts)
        literal("\n\n")
        blocks.append(Block(Data(try encoder.encode(V2AppSnapshot.RemainingFields(snapshot: value)).dropFirst())))
    }

    /// Each entry proves equality at one offset, for one immutable saved page and
    /// one unchanged remote baseline. A rewritten page always needs a new comparison.
    struct ScheduleComparison {
        private var equalPages: [Key: Block] = [:]

        mutating func baselineChanged(from old: V2ScheduleDocument?, to new: V2ScheduleDocument?) {
            guard !equalPages.isEmpty else { return }
            guard let old, let new, old.tasks.sharesStorage(with: new.tasks),
                  old.planItems.sharesStorage(with: new.planItems),
                  old.executionSegments.sharesStorage(with: new.executionSegments) else {
                equalPages.removeAll()
                return
            }
        }

        mutating func matches(_ current: V2ScheduleDocument, baseline: V2ScheduleDocument, image: V2SnapshotImage?) -> Bool {
            guard let image, current.tasks.sharesStorage(with: image.snapshot.tasks),
                  current.planItems.sharesStorage(with: image.snapshot.planItems),
                  current.executionSegments.sharesStorage(with: image.snapshot.executionSegments) else {
                return current == baseline
            }
            guard matches(current.tasks, baseline.tasks, image, Key.tasks),
                  matches(current.planItems, baseline.planItems, image, Key.plans),
                  matches(current.executionSegments, baseline.executionSegments, image, Key.executions) else { return false }
            // Use the normal document comparison for all other fields, including future additions.
            var checked = baseline
            checked.tasks = current.tasks
            checked.planItems = current.planItems
            checked.executionSegments = current.executionSegments
            return current == checked
        }

        private mutating func matches<Row: Equatable>(
            _ rows: [Row], _ baseline: [Row], _ image: V2SnapshotImage, _ key: (Int) -> Key
        ) -> Bool {
            guard rows.count == baseline.count else { return false }
            if rows.sharesStorage(with: baseline) { return true }
            for start in stride(from: 0, to: rows.count, by: pageSize) {
                let index = key(start)
                guard let page = image.fields[index] else { return rows == baseline }
                if equalPages[index] === page { continue }
                let range = start..<min(start + pageSize, rows.count)
                guard rows[range].elementsEqual(baseline[range]) else { return false }
                equalPages[index] = page
            }
            return true
        }
    }

    func hasSameTaskIDs(as previous: Self) -> Bool {
        let rows = snapshot.tasks, old = previous.snapshot.tasks
        guard rows.count == old.count else { return false }
        if rows.sharesStorage(with: old) { return true }
        for start in stride(from: 0, to: rows.count, by: Self.pageSize) {
            if let page = fields[.tasks(start)], page === previous.fields[.tasks(start)] { continue }
            for i in start..<min(start + Self.pageSize, rows.count) where rows[i].id != old[i].id {
                return false
            }
        }
        return true
    }

    /// Reused pages have already been checked against the old rows. For any
    /// rewritten page, prove that every index still selects the same plan.
    func hasSamePlanSelection(as previous: Self) -> Bool {
        let rows = snapshot.planItems, old = previous.snapshot.planItems
        guard rows.count == old.count else { return false }
        for start in stride(from: 0, to: rows.count, by: Self.pageSize) {
            guard let page = fields[.plans(start)], let prior = previous.fields[.plans(start)] else { return false }
            if page === prior { continue }
            for i in start..<min(start + Self.pageSize, rows.count) {
                let a = rows[i], b = old[i]
                guard a.id == b.id, a.taskID == b.taskID, a.date == b.date,
                      a.dailyOccurrence == b.dailyOccurrence, (a.status == .canceled) == (b.status == .canceled)
                else { return false }
            }
        }
        return true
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
