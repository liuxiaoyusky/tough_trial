import XCTest
import ToughTrialV2Core

final class V2TreeDestinationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_460_000)
    private func task(_ id: String, parent: String? = nil, growth: Bool = false) -> V2Task {
        .init(id: id, parentID: parent, title: id, createdAt: now, updatedAt: now,
              growth: growth ? .init(colorKey: id) : nil)
    }

    func testPickerShowsOnlyRootsThenDirectChildrenAndExcludesMovingBranch() {
        let tasks = [task("root", growth: true), task("branch", parent: "root"),
                     task("leaf", parent: "branch"), task("loose"), task("other", growth: true)]
        XCTAssertEqual(Set(V2GrowthTree.destinations(in: tasks, moving: "branch", under: nil).map(\.id)), ["root", "other"])
        XCTAssertTrue(V2GrowthTree.destinations(in: tasks, moving: "branch", under: "root").isEmpty)
        XCTAssertTrue(V2GrowthTree.destinations(in: tasks, moving: "branch", under: "branch").isEmpty)
        XCTAssertEqual(V2GrowthTree.destinations(in: tasks, moving: "loose", under: "root").map(\.id), ["branch"])
        XCTAssertEqual(V2GrowthTree.destinations(in: tasks, moving: "loose", under: "branch").map(\.id), ["leaf"])
    }

    func testCollectLooseTasksPreservesHistoryAndExistingTreesAndCanUndo() throws {
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = [task("loose"), task("done"), task("root", growth: true),
                          task("child", parent: "root"), task("archived"), task("goal")]
        snapshot.tasks[1].status = .done; snapshot.tasks[1].completedAt = now
        snapshot.tasks[4].status = .archived; snapshot.tasks[5].kind = .goal
        let engine = V2Engine(snapshot: snapshot)
        _ = try engine.planTask(snapshot.tasks[0], on: now, at: now)
        _ = try engine.startExecution(taskID: "loose", title: "loose", source: .normal, at: now)
        let before = engine.snapshot
        let receipt = try engine.collectLooseGrowthTasks(at: now.addingTimeInterval(1))
        XCTAssertEqual(engine.snapshot.tasks.filter { $0.parentID == V2GrowthTree.unclassifiedID }.map(\.id), ["loose", "done"])
        XCTAssertEqual(engine.snapshot.tasks[0].status, before.tasks[0].status)
        XCTAssertEqual(engine.snapshot.tasks[1].completedAt, now)
        XCTAssertEqual(Array(engine.snapshot.tasks[2...5]), Array(before.tasks[2...5]))
        XCTAssertEqual(engine.snapshot.planItems, before.planItems)
        XCTAssertEqual(engine.snapshot.executionSegments, before.executionSegments)
        let again = try engine.collectLooseGrowthTasks(at: now.addingTimeInterval(2))
        XCTAssertTrue(again.changes.isEmpty)
        XCTAssertEqual(engine.snapshot.tasks.filter { $0.id == V2GrowthTree.unclassifiedID }.count, 1)
        try engine.undoScheduleReceipt(id: receipt.id, at: now.addingTimeInterval(3))
        XCTAssertEqual(engine.snapshot.tasks.filter { $0.status != .archived }, before.tasks.filter { $0.status != .archived })
    }

    func testNewRootAndMoveAreAtomicUndoableAndRejectStaleSource() throws {
        var snapshot = V2AppSnapshot.empty
        snapshot.tasks = [task("branch", growth: true), task("leaf", parent: "branch")]
        let engine = V2Engine(snapshot: snapshot)
        XCTAssertThrowsError(try engine.moveGrowthTask(snapshot.tasks[0], toNewRoot: "   ", at: now))
        XCTAssertEqual(engine.snapshot, snapshot)
        let receipt = try engine.moveGrowthTask(snapshot.tasks[0], toNewRoot: "课程", at: now)
        let root = try XCTUnwrap(engine.snapshot.tasks.first { $0.title == "课程" })
        XCTAssertEqual(engine.snapshot.tasks[0].parentID, root.id)
        XCTAssertEqual(engine.snapshot.tasks[1], snapshot.tasks[1])
        let beforeStale = engine.snapshot
        XCTAssertThrowsError(try engine.moveGrowthTask(snapshot.tasks[0], toNewRoot: "重复", at: now))
        XCTAssertEqual(engine.snapshot, beforeStale)
        try engine.undoScheduleReceipt(id: receipt.id)
        XCTAssertNil(engine.snapshot.tasks[0].parentID)
    }
}
