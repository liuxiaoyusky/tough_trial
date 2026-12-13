import XCTest
import ToughTrialV2Core

final class V2GrowthTreeLayoutTests: XCTestCase {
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

    func testColorKeyDefaultsToStableNodeIdentityAndCanBeExplicit() {
        XCTAssertEqual(V2GrowthTreeLayout.Node(id: "stable-id", title: "Task").colorKey, "stable-id")
        XCTAssertEqual(V2GrowthTreeLayout.Node(id: "id", title: "Task", colorKey: "music").colorKey, "music")
    }
}
