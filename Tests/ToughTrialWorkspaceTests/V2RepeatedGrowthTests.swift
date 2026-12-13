import XCTest
import ToughTrialV2Core

final class V2RepeatedGrowthTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_792_460_000)
    func setupTree() throws -> (V2Engine, V2Task) {
        let engine = V2Engine(snapshot: .empty)
        try engine.createGrowthTree(goal: .init(title: "学琴"), seeds: (1...6).map { .init(title: "步骤\($0)") }, at: now)
        try engine.addGrowthTask(to: engine.snapshot.tasks[0], draft: .init(title: "慢弹一小节", note: "慢慢弹完一次就算"), repeatable: true, at: now)
        return (engine, engine.snapshot.tasks.last!)
    }
    func testRepeatedCompletionUndoAndRestartPreserveSeeds() throws {
        let (engine, branch) = try setupTree()
        let original = Array(engine.snapshot.tasks.prefix(7))
        for i in 0..<3 {
            try engine.setTaskCompletion(taskID: branch.id, completed: true, at: now.addingTimeInterval(Double(i)))
        }
        XCTAssertEqual(engine.snapshot.tasks.filter { $0.growth?.completedActionID == branch.id }.count, 3)
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == branch.id }?.status, .notStarted)
        XCTAssertEqual(Array(engine.snapshot.tasks.prefix(7)), original)
        let receipt = engine.snapshot.scheduleReceipts.last!
        try engine.undoScheduleReceipt(id: receipt.id)
        let leaves = engine.snapshot.tasks.filter { $0.growth?.completedActionID == branch.id }
        XCTAssertEqual(leaves.count, 2)
        XCTAssertEqual(Set(leaves.map(\.id)).count, 2)
        XCTAssertEqual(leaves.map(\.completedAt), [now, now.addingTimeInterval(1)])
        let bytes = try JSONEncoder().encode(engine.snapshot)
        let restored = try JSONDecoder().decode(V2AppSnapshot.self, from: bytes)
        XCTAssertEqual(restored, engine.snapshot)
        XCTAssertThrowsError(try engine.setTaskCompletion(taskID: leaves[0].id, completed: false))
    }
    func testTimerStopsAndUndoDoesNotEraseTime() throws {
        let (engine, branch) = try setupTree()
        let segment = try engine.startExecution(taskID: branch.id, title: branch.title, source: .normal, at: now)
        let receipt = try engine.setTaskCompletion(taskID: branch.id, completed: true, at: now.addingTimeInterval(20))
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == segment.id }?.endAt, now.addingTimeInterval(20))
        XCTAssertFalse(engine.todaySnapshot(date: now, now: now.addingTimeInterval(21)).sessions.contains { $0.taskID == branch.id })
        try engine.undoScheduleReceipt(id: receipt.id)
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == branch.id }?.status, .paused)
        XCTAssertEqual(engine.snapshot.executionSegments.first { $0.id == segment.id }?.endAt, now.addingTimeInterval(20))
        XCTAssertFalse(engine.snapshot.tasks.contains { $0.growth?.completedActionID == branch.id })
    }
    func testTodayPlanRemainsReusableAndLeafOrderIsStable() throws {
        let (engine, branch) = try setupTree()
        try engine.planTask(branch, on: now, at: now)
        let planID = engine.snapshot.planItems.last!.id
        for i in 1...2 {
            try engine.setTaskCompletion(taskID: branch.id, completed: true, at: now.addingTimeInterval(Double(i)))
            XCTAssertEqual(engine.snapshot.planItems.first { $0.id == planID }?.status, .planned)
        }
        let leaves = V2GrowthTree.children(of: branch.id, in: engine.snapshot.tasks)
        XCTAssertEqual(leaves.map { $0.growth?.order }, [0, 1])
        XCTAssertEqual(engine.snapshot.planItems.count, 1)
    }
    func testVersionedSyncRoundTripAndIndependentLeavesMerge() throws {
        let (engine, branch) = try setupTree()
        let base = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        let other = V2Engine(snapshot: engine.snapshot)
        try engine.setTaskCompletion(taskID: branch.id, completed: true, at: now)
        try other.setTaskCompletion(taskID: branch.id, completed: true, at: now)
        let local = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        let remote = try other.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        XCTAssertEqual(try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(local)), local)
        let merged = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        XCTAssertTrue(merged.conflicts.isEmpty)
        XCTAssertEqual(merged.document.tasks.filter { $0.growth?.completedActionID == branch.id }.count, 2)
        XCTAssertThrowsError(try V2TaskGrowth.decode(branch.growth!.json.replacingOccurrences(of: "\"version\":2", with: "\"version\":1")))
        XCTAssertEqual(try V2TaskGrowth.decode("{\"version\":1,\"colorKey\":\"old\",\"order\":0}")?.repeatable, false)
    }
    func testBatchAtomicIdempotentAndUndo() throws {
        let (engine, _) = try setupTree()
        let before = engine.snapshot.tasks, root = before[0]
        XCTAssertThrowsError(try engine.addRepeatableGrowthActions([(root, [.init(title: "new"), .init(title: " ")])], requestID: "bad", at: now))
        XCTAssertEqual(engine.snapshot.tasks, before)
        let receipt = try engine.addRepeatableGrowthActions([(root, [.init(title: "轻量行动")])], requestID: "one", at: now)
        XCTAssertEqual(try engine.addRepeatableGrowthActions([(root, [.init(title: "轻量行动")])], requestID: "one", at: now).id, receipt.id)
        XCTAssertEqual(engine.snapshot.tasks.count, before.count + 1)
        try engine.undoScheduleReceipt(id: receipt.id)
        XCTAssertEqual(engine.snapshot.tasks, before)
    }
    func testRepeatSubtreeDoesNotInflateFiniteProgress() {
        let tree = V2GrowthTreeLayout.Node(id: "root", title: "", children: [
            .init(id: "finite", title: "", completed: false),
            .init(id: "repeat", title: "", countsTowardProgress: false, children: [
                .init(id: "leaf", title: "", completed: true)
            ])
        ])
        let progress = V2GrowthTreeLayout.terminalProgress(tree)
        XCTAssertEqual(progress.total, 1); XCTAssertEqual(progress.completed, 0)
    }
}
