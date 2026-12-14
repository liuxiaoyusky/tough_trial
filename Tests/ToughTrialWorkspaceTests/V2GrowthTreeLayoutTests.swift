import XCTest
import ToughTrialV2Core

final class V2GrowthTreeLayoutTests: XCTestCase {
    func testDeepTreeEqualityTracksChangesToTheLastLeaf() {
        func tree(_ completed: Bool) -> V2GrowthTreeLayout.Node {
            var node = V2GrowthTreeLayout.Node(id: "leaf", title: "末级", completed: completed)
            for depth in 0..<10_000 {
                node = .init(id: String(depth), title: "上级", children: [node])
            }
            return node
        }
        let original = tree(false)
        XCTAssertTrue(original == tree(false))
        XCTAssertFalse(original == tree(true))
    }

    func testUpwardCrownKeepsRealMultiLevelBranches() throws {
        let root = V2GrowthTreeLayout.Node(id: "music", title: "玩音乐", children: [
            .init(id: "piano", title: "钢琴", children: [
                .init(id: "score", title: "学曲谱"),
                .init(id: "play", title: "完整弹下来")
            ]),
            .init(id: "ear", title: "音感", children: [
                .init(id: "interval", title: "听出音程")
            ])
        ])

        let result = V2GrowthTreeLayout.layout(root: root, expanded: ["music", "piano", "ear"])
        let entries = Dictionary(uniqueKeysWithValues: result.entries.map { ($0.id, $0) })
        let rootEntry = try XCTUnwrap(entries["music"])
        let piano = try XCTUnwrap(entries["piano"])
        let ear = try XCTUnwrap(entries["ear"])
        let score = try XCTUnwrap(entries["score"])

        XCTAssertEqual(result.depth, 3)
        XCTAssertLessThan(piano.y, rootEntry.y)
        XCTAssertLessThan(ear.y, rootEntry.y)
        XCTAssertLessThan(score.y, piano.y)
        XCTAssertNotEqual(piano.x, ear.x)
        XCTAssertEqual(piano.parentID, "music")
        XCTAssertEqual(score.parentID, "piano")
        XCTAssertGreaterThan(result.width, 300)
        XCTAssertGreaterThan(result.height, 300)
    }

    func testFoldingKeepsVisibleNeighborsAtTheSameRelativeCoordinates() throws {
        let root = V2GrowthTreeLayout.Node(id: "root", title: "目标", children: [
            .init(id: "left", title: "左方向", children: [.init(id: "left-1", title: "一"), .init(id: "left-2", title: "二")]),
            .init(id: "right", title: "右方向", children: [.init(id: "right-1", title: "三"), .init(id: "right-2", title: "四")])
        ])

        let open = V2GrowthTreeLayout.layout(root: root, expanded: ["root", "left", "right"])
        let folded = V2GrowthTreeLayout.layout(root: root, expanded: ["root", "right"])
        let openEntries = Dictionary(uniqueKeysWithValues: open.entries.map { ($0.id, $0) })
        let foldedEntries = Dictionary(uniqueKeysWithValues: folded.entries.map { ($0.id, $0) })
        let openRoot = try XCTUnwrap(openEntries["root"])
        let foldedRoot = try XCTUnwrap(foldedEntries["root"])

        for id in ["right", "left"] {
            let before = try XCTUnwrap(openEntries[id])
            let after = try XCTUnwrap(foldedEntries[id])
            XCTAssertEqual(before.x - openRoot.x, after.x - foldedRoot.x, accuracy: 0.0001)
            XCTAssertEqual(before.y - openRoot.y, after.y - foldedRoot.y, accuracy: 0.0001)
        }
        XCTAssertNil(foldedEntries["left-1"])
        XCTAssertNotNil(foldedEntries["right-1"])
        XCTAssertTrue(try XCTUnwrap(open.entry(id: "left")).isExpanded)
        XCTAssertFalse(try XCTUnwrap(folded.entry(id: "left")).isExpanded)
        XCTAssertNil(folded.entry(id: "left-1"))
        XCTAssertEqual(folded.entry(id: "right-1"), foldedEntries["right-1"])
        XCTAssertFalse(try XCTUnwrap(folded.entry(id: "right-1")).isExpanded)
    }

    func testLabelsDoNotOverlapAcrossDenseBranches() {
        let children = (0..<9).map { index in
            V2GrowthTreeLayout.Node(
                id: "branch-\(index)",
                title: "Direction \(index) long",
                children: [.init(id: "leaf-\(index)", title: "A detailed leaf task \(index)")]
            )
        }
        let result = V2GrowthTreeLayout.layout(
            root: .init(id: "root", title: "A broad learning goal", children: children),
            expanded: Set(["root"] + children.map(\.id))
        )

        for firstIndex in result.entries.indices {
            let first = result.entries[firstIndex]
            for second in result.entries.dropFirst(firstIndex + 1) {
                let overlaps = first.labelX < second.labelX + second.labelWidth + 12
                    && first.labelX + first.labelWidth + 12 > second.labelX
                    && first.labelY < second.labelY + second.labelHeight + 10
                    && first.labelY + first.labelHeight + 10 > second.labelY
                XCTAssertFalse(overlaps, "Labels for \(first.id) and \(second.id) overlap")
            }
        }
    }

    func testMixedWidthLabelsChooseSameFirstFreePositionAsFullScan() {
        typealias Node = V2GrowthTreeLayout.Node
        let branches = (0..<23).map { branch in
            Node(id: "b\(branch)", title: "分支\(branch)", children: (0..<9).map { i in
                Node(id: "b\(branch)-\(i)", title: String(repeating: "枝叶", count: (i + branch) % 9 + 1))
            })
        }
        let root = Node(id: "root", title: "目标", children: branches)
        let layout = V2GrowthTreeLayout.layout(root: root, expanded: Set(branches.map(\.id) + [root.id]))
        XCTAssertEqual(layout.entries.count, 231)
        for (index, entry) in layout.entries.enumerated() {
            var y = entry.depth == 0 ? entry.y + 130 : entry.node.children.isEmpty
                ? entry.y - entry.labelHeight - 21 : entry.y + 14
            while layout.entries.prefix(index).contains(where: { other in
                entry.labelX < other.labelX + other.labelWidth + 12
                    && entry.labelX + entry.labelWidth + 12 > other.labelX
                    && y < other.labelY + other.labelHeight + 10
                    && y + entry.labelHeight + 10 > other.labelY
            }) {
                y -= entry.labelHeight + 16
            }
            XCTAssertEqual(entry.labelY, y, accuracy: 0.00001, entry.id)
        }
    }

    func testViewportKeepsLabelsAndCrossingBranchesInDrawingOrder() {
        typealias Node = V2GrowthTreeLayout.Node
        let branches = (0..<9).map { i in
            Node(id: "b\(i)", title: "分支", children: (0..<19).map { j in
                Node(id: "\(i)-\(j)", title: String(repeating: "任务", count: j + 1))
            })
        }
        let root = Node(id: "root", title: "目标", children: branches)
        for expanded in [Set(branches.map(\.id) + [root.id]), [root.id, "b2", "b5"]] {
            let tree = V2GrowthTreeLayout.layout(root: root, expanded: expanded)
            func indices(x: Double, y: Double) -> [Int] {
                var result = [Int]()
                tree.forEachCandidate(x: x...x, y: y...y) { i, _ in result.append(i) }
                return result
            }
            XCTAssertTrue(indices(x: -1, y: -1).isEmpty)
            for (i, entry) in tree.entries.enumerated() {
                XCTAssertTrue(indices(x: entry.x, y: entry.y).contains(i))
                XCTAssertTrue(indices(x: entry.labelX, y: entry.labelY).contains(i))
                XCTAssertTrue(indices(x: entry.labelX + entry.labelWidth, y: entry.labelY + entry.labelHeight).contains(i))
                if let parentID = entry.parentID, let parent = tree.entry(id: parentID) {
                    XCTAssertTrue(indices(x: (entry.x + parent.x) / 2, y: (entry.y + parent.y) / 2).contains(i))
                }
            }
            var order = [Int]()
            tree.forEachCandidate(x: 0...tree.width, y: 0...tree.height) { i, _ in order.append(i) }
            XCTAssertEqual(order, Array(tree.entries.indices))
        }
    }

    func testVeryDeepTreeRemainsFiniteAndEachChildSitsAboveItsParent() throws {
        var root = V2GrowthTreeLayout.Node(id: "node-120", title: "深层任务")
        for depth in (0..<120).reversed() {
            root = .init(id: "node-\(depth)", title: "深层任务 \(depth)", children: [root])
        }
        let expanded = Set((0...120).map { "node-\($0)" })
        let result = V2GrowthTreeLayout.layout(root: root, expanded: expanded)
        let entries = Dictionary(uniqueKeysWithValues: result.entries.map { ($0.id, $0) })

        XCTAssertEqual(result.entries.count, 121)
        XCTAssertEqual(result.depth, 121)
        XCTAssertTrue(result.entries.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.labelY.isFinite })
        for depth in 1...120 {
            let child = try XCTUnwrap(entries["node-\(depth)"])
            let parent = try XCTUnwrap(entries["node-\(depth - 1)"])
            XCTAssertLessThan(child.y, parent.y)
        }
    }

    func testProgressCountsOnlyExecutableTerminalTasks() {
        let root = V2GrowthTreeLayout.Node(id: "goal", title: "Goal", completed: true, children: [
            .init(id: "branch", title: "Branch", completed: true, children: [
                .init(id: "done", title: "Done", completed: true),
                .init(id: "todo", title: "Todo")
            ]),
            .init(id: "another", title: "Another", children: [
                .init(id: "done-2", title: "Done 2", completed: true)
            ]),
            .init(id: "empty-goal", title: "Empty goal", completed: true, executable: false)
        ])

        let progress = V2GrowthTreeLayout.terminalProgress(root)
        XCTAssertEqual(progress.completed, 2)
        XCTAssertEqual(progress.total, 3)
    }

    func testProgressHonorsExcludedBranchesAndNonExecutableParentsAtEveryDepth() {
        typealias Node = V2GrowthTreeLayout.Node
        let leaf = Node(id: "done", title: "完成", completed: true)
        let excluded = Node(id: "hidden", title: "排除", countsTowardProgress: false, children: [leaf])
        XCTAssertEqual(V2GrowthTreeLayout.terminalProgress(excluded).total, 0)
        var branch = Node(id: "group", title: "分组", executable: false, children: [
            excluded, leaf, Node(id: "todo", title: "待办")
        ])
        for i in 0..<10_000 {
            branch = Node(id: String(i), title: "分支", executable: false, children: [branch])
        }
        let progress = V2GrowthTreeLayout.terminalProgress(branch)
        XCTAssertEqual(progress.completed, 1)
        XCTAssertEqual(progress.total, 2)
    }

    func testColorKeyDefaultsToStableNodeIdentityAndCanBeExplicit() {
        XCTAssertEqual(V2GrowthTreeLayout.Node(id: "stable-id", title: "Task").colorKey, "stable-id")
        XCTAssertEqual(V2GrowthTreeLayout.Node(id: "id", title: "Task", colorKey: "music").colorKey, "music")
    }
}
