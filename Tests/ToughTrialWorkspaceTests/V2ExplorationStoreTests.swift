import XCTest
@testable import ToughTrialV2Core

final class V2ExplorationStoreTests: XCTestCase {
    func testIndependentStoreStartsEmptyAndRoundTripsQuestionsAndPendingConversions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2ExplorationJSONStore(fileURL: directory.appendingPathComponent("exploration.json"))

        XCTAssertEqual(try store.loadOrCreateEmpty(), .empty)

        let question = V2ExplorationQuestion(id: "question-1", title: "想弄明白 NAV", note: "从估值表开始")
        let pending = V2ExplorationPendingConversion(questionID: question.id, rootID: "root-1",
            seedIDs: (1...6).map { "seed-\($0)" }, treeTitle: "核对一次 NAV",
            seeds: (1...6).map { "第\($0)步" })
        let snapshot = V2ExplorationSnapshot(questions: [question], pendingConversions: [pending])
        try store.save(snapshot)

        XCTAssertEqual(try store.loadOrCreateEmpty(), snapshot)
    }

    func testGrowthTreeAcceptsStableIDsForRecoverableConversion() throws {
        let engine = V2Engine()
        let rootID = "exploration-root"
        let seedIDs = (1...6).map { "exploration-seed-\($0)" }
        let seeds = (1...6).map { V2GrowthTaskDraft(title: "第\($0)步") }

        let receipt = try engine.createGrowthTree(goal: .init(title: "核对一次 NAV"),
            seeds: seeds, rootID: rootID, seedIDs: seedIDs)

        XCTAssertTrue(receipt.changes.contains { $0.entityID == rootID })
        XCTAssertEqual(engine.snapshot.tasks.filter { seedIDs.contains($0.id) }.count, 6)
        XCTAssertEqual(engine.snapshot.tasks.first { $0.id == rootID }?.growth?.initialTaskIDs, seedIDs)
        XCTAssertTrue(engine.snapshot.tasks.filter { seedIDs.contains($0.id) }.allSatisfy { $0.parentID == rootID })
        XCTAssertThrowsError(try engine.createGrowthTree(goal: .init(title: "重复"),
            seeds: seeds, rootID: rootID, seedIDs: seedIDs))
    }

    func testVersionOneUnixDatesRemainReadableAndUpgradeOnWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("exploration.json")
        let legacy = Data(#"{"schemaVersion":1,"questions":[{"id":"legacy","title":"旧问题","note":"","updatedAt":1760000000,"treeRootID":null}],"pendingConversions":[]}"#.utf8)
        try legacy.write(to: fileURL)
        let store = V2ExplorationJSONStore(fileURL: fileURL)

        let loaded = try store.loadOrCreateEmpty()
        XCTAssertEqual(loaded.schemaVersion, V2ExplorationSnapshot.currentSchemaVersion)
        let legacyQuestion = try XCTUnwrap(loaded.questions.first)
        XCTAssertEqual(legacyQuestion.updatedAt, Date(timeIntervalSince1970: 1_760_000_000))

        try store.save(loaded)
        XCTAssertEqual(try store.loadOrCreateEmpty(), loaded)
    }
}
