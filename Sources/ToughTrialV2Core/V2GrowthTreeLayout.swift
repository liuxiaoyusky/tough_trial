import Foundation

/// Geometry for the upward-growing crown used by the growth-tree workspace.
///
/// Coordinates are measured from the complete tree before visibility is
/// filtered, so folding a branch never changes the relative positions of its
/// visible neighbors.
public enum V2GrowthTreeLayout {
    public struct Node: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let completed: Bool
        public let countsTowardProgress: Bool
        public let executable: Bool
        public let colorKey: String
        public let children: [Node]
        fileprivate let progress: (completed: Int, total: Int)

        public init(
            id: String,
            title: String,
            completed: Bool = false,
            executable: Bool = true,
            countsTowardProgress: Bool = true,
            colorKey: String? = nil,
            children: [Node] = []
        ) {
            self.id = id
            self.title = title
            self.completed = completed
            self.executable = executable
            self.countsTowardProgress = countsTowardProgress
            self.colorKey = colorKey ?? id
            self.children = children
            // A redraw asks for every branch. Sum each immutable subtree once.
            if !countsTowardProgress {
                progress = (0, 0)
            } else if children.isEmpty {
                progress = (completed && executable ? 1 : 0, executable ? 1 : 0)
            } else {
                progress = children.reduce((0, 0)) { sum, child in
                    (saturatedAdd(sum.0, child.progress.completed), saturatedAdd(sum.1, child.progress.total))
                }
            }
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            // SwiftUI compares the root on refresh, including deeply nested branches.
            var pending = [(lhs, rhs)]
            while let (a, b) = pending.popLast() {
                guard a.id == b.id, a.title == b.title, a.completed == b.completed,
                      a.countsTowardProgress == b.countsTowardProgress, a.executable == b.executable,
                      a.colorKey == b.colorKey, a.children.count == b.children.count else { return false }
                if a.children.isEmpty || a.children.sharesStorage(with: b.children) { continue }
                for i in a.children.indices { pending.append((a.children[i], b.children[i])) }
            }
            return true
        }
    }

    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: String
        public let node: Node
        public let depth: Int
        public let parentID: String?
        public let isExpanded: Bool
        public let x: Double
        public let y: Double
        public let angle: Double
        public let leaves: Int
        public let labelX: Double
        public let labelY: Double
        public let labelWidth: Double
        public let labelHeight: Double
    }

    public struct Result: Equatable, Sendable {
        public let entries: [Entry]
        public let width: Double
        public let height: Double
        public let depth: Int
        fileprivate let indexByID: [String: Int]
        fileprivate let batches: [Batch]

        /// Preorder keeps nearby branches together. Skip a batch only if its
        /// labels, anchors and incoming curves all miss the viewport.
        public func forEachCandidate(
            x: ClosedRange<Double>, y: ClosedRange<Double>, _ visit: (Int, Entry) -> Void
        ) {
            for batch in batches where x.overlaps(batch.x) && y.overlaps(batch.y) {
                for i in batch.indices { visit(i, entries[i]) }
            }
        }

        public func entry(id: String) -> Entry? {
            indexByID[id].map { entries[$0] }
        }
    }

    fileprivate struct Batch: Equatable, Sendable {
        let indices: Range<Int>
        let x: ClosedRange<Double>
        let y: ClosedRange<Double>

        init(_ indices: Range<Int>, entries: [Entry], indexByID: [String: Int]) {
            self.indices = indices
            var left = Double.infinity, top = Double.infinity
            var right = -Double.infinity, bottom = -Double.infinity
            for i in indices {
                let entry = entries[i]
                let parent = entries[entry.parentID.flatMap { indexByID[$0] } ?? i]
                left = min(min(left, entry.labelX), min(entry.x, parent.x))
                top = min(min(top, entry.labelY), min(entry.y, parent.y))
                right = max(max(right, entry.labelX + entry.labelWidth), max(entry.x, parent.x))
                bottom = max(max(bottom, entry.labelY + entry.labelHeight), max(entry.y, parent.y))
            }
            x = left...right
            y = top...bottom
        }
    }

    private struct FlatNode {
        let node: Node
        let parentIndex: Int?
        let depth: Int
        var childIndices: [Int] = []
        var leaves: Int = 0
    }

    private struct PositionedNode {
        let node: Node
        let depth: Int
        let parentID: String?
        let leaves: Int
        let angle: Double
        var x: Double
        var y: Double
        var labelX: Double = 0
        var labelY: Double = 0
        var labelWidth: Double = 0
        var labelHeight: Double = 0
    }

    private struct Placement {
        let index: Int
        let start: Double
        let end: Double
        let radius: Double
        let parentY: Double
    }

    private struct LabelRect {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    /// Lays out the complete crown, then returns only nodes visible through
    /// the requested expanded branches.
    public static func layout(root: Node, expanded: Set<String>) -> Result {
        var flat = flatten(root)
        for index in flat.indices.reversed() {
            if flat[index].childIndices.isEmpty {
                flat[index].leaves = 1
            } else {
                let childIndices = flat[index].childIndices
                let leaves = childIndices.reduce(into: 0) { total, childIndex in
                    total = saturatedAdd(total, flat[childIndex].leaves)
                }
                flat[index].leaves = leaves
            }
        }

        let totalLeaves = max(1, flat[0].leaves)
        let spread = max(1.3, sqrt(Double(totalLeaves) / 4))
        var positioned = Array<PositionedNode?>(repeating: nil, count: flat.count)
        var placements = [Placement(index: 0, start: -1.1, end: 1.1, radius: 0, parentY: 0)]

        while let placement = placements.popLast() {
            let measured = flat[placement.index]
            let angle = (placement.start + placement.end) / 2
            let x = sin(angle) * placement.radius * spread
            let y = placement.index == 0
                ? 0
                : min(-cos(angle) * placement.radius, placement.parentY - 85)
            positioned[placement.index] = PositionedNode(
                node: measured.node,
                depth: measured.depth,
                parentID: measured.parentIndex.map { flat[$0].node.id },
                leaves: measured.leaves,
                angle: angle,
                x: x,
                y: y
            )

            guard !measured.childIndices.isEmpty else { continue }
            let weights = measured.childIndices.map { sqrt(Double(max(1, flat[$0].leaves))) }
            let weightTotal = weights.reduce(0, +)
            var from = placement.start
            let parentY = y
            let childPlacements = measured.childIndices.enumerated().map { offset, childIndex in
                let to = from + (placement.end - placement.start) * weights[offset] / weightTotal
                let length = max(112, 192 - Double(measured.depth) * 22) + (offset.isMultiple(of: 2) ? -8 : 12)
                let next = Placement(
                    index: childIndex,
                    start: from,
                    end: to,
                    radius: placement.radius + length,
                    parentY: parentY
                )
                from = to
                return next
            }
            placements.append(contentsOf: childPlacements.reversed())
        }

        var preorder = [Int]()
        var pendingIndices = [0]
        while let index = pendingIndices.popLast() {
            preorder.append(index)
            pendingIndices.append(contentsOf: flat[index].childIndices.reversed())
        }
        let all = preorder.compactMap { positioned[$0] }
        var visibleIDs: Set<String> = [root.id]
        for entry in all where entry.parentID.map(visibleIDs.contains) == true {
            if let parentID = entry.parentID, expanded.contains(parentID) {
                visibleIDs.insert(entry.node.id)
            }
        }
        var entries = all.filter { visibleIDs.contains($0.node.id) }
        positionLabels(&entries)

        let left = entries.map { min($0.x - 30, $0.labelX) }.min()! - 40
        let top = entries.map { min($0.y - 30, $0.labelY) }.min()! - 45
        let right = entries.map { max($0.x + 30, $0.labelX + $0.labelWidth) }.max()! + 40
        let bottom = entries.map { max($0.y + 120, $0.labelY + $0.labelHeight) }.max()! + 30
        let output = entries.map { entry in
            Entry(
                id: entry.node.id,
                node: entry.node,
                depth: entry.depth,
                parentID: entry.parentID,
                isExpanded: !entry.node.children.isEmpty && expanded.contains(entry.node.id),
                x: entry.x - left,
                y: entry.y - top,
                angle: entry.angle,
                leaves: entry.leaves,
                labelX: entry.labelX - left,
                labelY: entry.labelY - top,
                labelWidth: entry.labelWidth,
                labelHeight: entry.labelHeight
            )
        }
        let indexByID = Dictionary(output.indices.lazy.map { (output[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        let batchSize = 16
        let batches = stride(from: 0, to: output.count, by: batchSize).map { start in
            Batch(start..<min(start + batchSize, output.count), entries: output, indexByID: indexByID)
        }
        return Result(
            entries: output,
            width: right - left,
            height: bottom - top,
            depth: (entries.map(\.depth).max() ?? -1) + 1,
            indexByID: indexByID, batches: batches
        )
    }

    /// Counts completed executable leaves. A node's own completion state is
    /// independent from its descendants and therefore is ignored when it has
    /// children.
    public static func terminalProgress(_ node: Node) -> (completed: Int, total: Int) {
        node.progress
    }

    private static func flatten(_ root: Node) -> [FlatNode] {
        var result = [FlatNode(node: root, parentIndex: nil, depth: 0)]
        var pending = [0]
        while let parentIndex = pending.popLast() {
            let children = result[parentIndex].node.children
            guard !children.isEmpty else { continue }
            var childIndices: [Int] = []
            childIndices.reserveCapacity(children.count)
            for child in children {
                let childIndex = result.count
                result.append(FlatNode(node: child, parentIndex: parentIndex, depth: result[parentIndex].depth + 1))
                childIndices.append(childIndex)
            }
            result[parentIndex].childIndices = childIndices
            pending.append(contentsOf: childIndices.reversed())
        }
        return result
    }

    private static func positionLabels(_ entries: inout [PositionedNode]) {
        // Include the spacing in each label's grid coverage. Buckets only narrow
        // the candidates; the original overlap test still decides every move.
        struct Cell: Hashable { let x: Int, y: Int }
        var cells: [Cell: [LabelRect]] = [:]
        func columns(_ x: Double, _ width: Double) -> ClosedRange<Int> {
            Int(floor(x / 256))...Int(floor((x + width + 12) / 256))
        }
        func rows(_ y: Double, _ height: Double) -> ClosedRange<Int> {
            Int(floor(y / 64))...Int(floor((y + height + 10) / 64))
        }

        for index in entries.indices {
            let entry = entries[index]
            let titleLength = entry.node.title.utf16.count
            let isLeaf = entry.node.children.isEmpty
            let side = entry.angle < -0.08 ? -1.0 : 1.0
            let width = max(112, Double(min(8, titleLength)) * (entry.depth == 0 ? 30 : isLeaf ? 20 : 24))
            let height = titleLength > 8 ? 50.0 : 30.0
            let x = entry.depth == 0 || isLeaf
                ? entry.x - width / 2
                : entry.x + side * (width / 2 + 23) - width / 2
            var y = entry.depth == 0 ? entry.y + 130 : isLeaf ? entry.y - height - 21 : entry.y + 14
            let step = height + 16

            let span = columns(x, width)
            func occupied(_ y: Double) -> Bool {
                for row in rows(y, height) {
                    for col in span {
                        if let nearby = cells[Cell(x: col, y: row)],
                           nearby.contains(where: { overlaps(x: x, y: y, width: width, height: height, $0) }) {
                            return true
                        }
                    }
                }
                return false
            }
            while occupied(y) { y -= step }
            entries[index].labelX = x
            entries[index].labelY = y
            entries[index].labelWidth = width
            entries[index].labelHeight = height
            let label = LabelRect(x: x, y: y, width: width, height: height)
            for row in rows(y, height) {
                for col in span { cells[Cell(x: col, y: row), default: []].append(label) }
            }
        }
    }

    private static func overlaps(x: Double, y: Double, width: Double, height: Double, _ other: LabelRect) -> Bool {
        x < other.x + other.width + 12
            && x + width + 12 > other.x
            && y < other.y + other.height + 10
            && y + height + 10 > other.y
    }

    private static func saturatedAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : sum
    }
}
