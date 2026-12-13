import XCTest
import ToughTrialV2Core
@testable import ToughTrial

@MainActor
final class V2ExplorationQuestionTests: XCTestCase {
    private var tasksWereEnabled = true

    override func setUp() {
        super.setUp()
        tasksWereEnabled = V2PluginStore.shared.enabled("tasks")
        V2PluginStore.shared.setEnabled("tasks", true)
    }

    override func tearDown() {
        V2PluginStore.shared.setEnabled("tasks", tasksWereEnabled)
        super.tearDown()
    }

    private func temporaryStoreURL() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("exploration.json")
    }

    func testSaveQuestionAndConvertToTheSameTreeOnlyOnce() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = V2AppStore(engine: V2Engine(), explorationStoreURL: url)
        let questionID = try store.saveExplorationQuestion(document: "ETF 的净值每天怎么算？\n\n我想从估值表开始。")
        let saved = try XCTUnwrap(store.explorationQuestions.first { $0.id == questionID })
        XCTAssertEqual(saved.title, "ETF 的净值每天怎么算？")
        XCTAssertEqual(saved.note, "我想从估值表开始。")
        XCTAssertNil(saved.treeRootID)

        let seeds = (1...6).map { "第\($0)步" }
        let rootID = try store.growExplorationQuestion(id: questionID, treeTitle: "独立核对一次 ETF 净值", seeds: seeds)
        let taskCountAfterFirstCreate = store.engine.snapshot.tasks.count
        let repeatedRootID = try store.growExplorationQuestion(id: questionID, treeTitle: "忽略的新名称", seeds: seeds)

        XCTAssertEqual(repeatedRootID, rootID)
        XCTAssertEqual(store.engine.snapshot.tasks.count, taskCountAfterFirstCreate)
        XCTAssertEqual(store.engine.snapshot.tasks.filter { $0.parentID == rootID }.count, 6)
        XCTAssertEqual(store.explorationQuestions.first?.treeRootID, rootID)

        let reloaded = V2AppStore(engine: store.engine, explorationStoreURL: url)
        XCTAssertEqual(reloaded.explorationQuestions.first?.treeRootID, rootID)
    }

    func testLegacyQuestionsMigrateToEngineAndPendingIntentRemainsLocal() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let question = V2ExplorationQuestion(id: "legacy-question", title: "ETF 净值怎么算？", note: "先看估值表")
        let pending = V2ExplorationPendingConversion(questionID: question.id, rootID: "legacy-root",
            seedIDs: (1...6).map { "legacy-seed-\($0)" }, treeTitle: "核对一次 ETF 净值",
            seeds: (1...6).map { "第\($0)步" })
        let legacyStore = V2ExplorationJSONStore(fileURL: url)
        try legacyStore.save(.init(questions: [question], pendingConversions: [pending]))
        let originalBytes = try Data(contentsOf: url)
        let engine = V2Engine()

        let app = V2AppStore(engine: engine, explorationStoreURL: url)

        XCTAssertEqual(engine.snapshot.explorationQuestions, [question])
        XCTAssertTrue(engine.snapshot.explorationLegacyMigrationCompleted)
        XCTAssertEqual(app.explorationSnapshot.pendingConversions, [pending])
        let legacyFile = try legacyStore.loadOrCreateEmpty()
        XCTAssertTrue(legacyFile.questions.isEmpty)
        XCTAssertEqual(legacyFile.pendingConversions, [pending])
        XCTAssertEqual(try Data(contentsOf: url.appendingPathExtension("pre-sync.backup")), originalBytes)

        let bytesAfterMigration = try Data(contentsOf: url)
        _ = V2AppStore(engine: engine, explorationStoreURL: url)
        XCTAssertEqual(try Data(contentsOf: url), bytesAfterMigration)
    }

    func testLegacyMigrationMarkerPreventsStaleQuestionFromReturning() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let stale = V2ExplorationQuestion(id: "deleted-remotely", title: "旧问题")
        try V2ExplorationJSONStore(fileURL: url).save(.init(questions: [stale]))
        let engine = V2Engine(snapshot: .init(explorationLegacyMigrationCompleted: true))

        let app = V2AppStore(engine: engine, explorationStoreURL: url)

        XCTAssertTrue(engine.snapshot.explorationQuestions.isEmpty)
        XCTAssertTrue(app.explorationQuestions.isEmpty)
        XCTAssertTrue(try V2ExplorationJSONStore(fileURL: url).loadOrCreateEmpty().questions.isEmpty)
    }

    func testFailedMigrationLeavesLegacyQuestionsAndBlocksOverwritingSaves() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let question = V2ExplorationQuestion(id: "must-survive", title: "旧问题", note: "旧想法")
        let localStore = V2ExplorationJSONStore(fileURL: url)
        try localStore.save(.init(questions: [question]))
        let unwritableSnapshotURL = url.deletingLastPathComponent().appendingPathComponent("snapshot-is-a-directory")
        try FileManager.default.createDirectory(at: unwritableSnapshotURL, withIntermediateDirectories: true)
        let engine = V2Engine(snapshot: .init(), store: V2JSONSnapshotStore(fileURL: unwritableSnapshotURL))
        let app = V2AppStore(engine: engine, explorationStoreURL: url)

        XCTAssertThrowsError(try app.saveExplorationQuestion(id: question.id, document: "被覆盖的内容"))
        XCTAssertThrowsError(try app.growExplorationQuestion(id: question.id,
            treeTitle: "学习目标", seeds: (1...6).map { "第\($0)步" }))

        XCTAssertFalse(engine.snapshot.explorationLegacyMigrationCompleted)
        XCTAssertTrue(engine.snapshot.explorationQuestions.isEmpty)
        XCTAssertEqual(try localStore.loadOrCreateEmpty().questions, [question])
        XCTAssertTrue(try localStore.loadOrCreateEmpty().pendingConversions.isEmpty)
        XCTAssertEqual(app.explorationQuestions, [question])
    }

    func testBothDevicesCreateSameQuestionTreeAtomicallyWithStableIDs() throws {
        let question = V2ExplorationQuestion(id: "shared-question", title: "如何核对 ETF 净值？")
        let seeds = (1...6).map { V2GrowthTaskDraft(title: "第\($0)步") }
        let ids = V2ExplorationQuestion.stableTreeIDs(for: question.id)
        let first = V2Engine(snapshot: .init(explorationQuestions: [question]))
        let second = V2Engine(snapshot: .init(explorationQuestions: [question]))

        let firstRoot = try first.createGrowthTreeFromExploration(questionID: question.id,
            goal: .init(title: "独立核对 ETF 净值"), seeds: seeds,
            rootID: ids.rootID, seedIDs: ids.seedIDs, at: Date(timeIntervalSince1970: 1_760_000_000))
        let secondRoot = try second.createGrowthTreeFromExploration(questionID: question.id,
            goal: .init(title: "独立核对 ETF 净值"), seeds: seeds,
            rootID: ids.rootID, seedIDs: ids.seedIDs, at: Date(timeIntervalSince1970: 1_760_000_000))

        XCTAssertEqual(firstRoot, secondRoot)
        XCTAssertEqual(first.snapshot.tasks, second.snapshot.tasks)
        XCTAssertEqual(first.snapshot.explorationQuestions.first?.treeRootID, firstRoot)
        XCTAssertEqual(first.snapshot.tasks.count, 7)
        XCTAssertEqual(first.snapshot.tasks.filter { $0.parentID == firstRoot }.count, 6)
        XCTAssertEqual(try first.createGrowthTreeFromExploration(questionID: question.id,
            goal: .init(title: "重复创建"), seeds: seeds, rootID: ids.rootID, seedIDs: ids.seedIDs), firstRoot)
        XCTAssertEqual(first.snapshot.tasks.count, 7)
    }

    func testInvalidExplorationTreeDoesNotPartiallyCommit() throws {
        let question = V2ExplorationQuestion(id: "invalid-tree", title: "如何学？")
        let engine = V2Engine(snapshot: .init(explorationQuestions: [question]))
        let ids = V2ExplorationQuestion.stableTreeIDs(for: question.id)

        XCTAssertThrowsError(try engine.createGrowthTreeFromExploration(questionID: question.id,
            goal: .init(title: "学习"), seeds: [.init(title: "只有一步")],
            rootID: ids.rootID, seedIDs: ids.seedIDs))

        XCTAssertTrue(engine.snapshot.tasks.isEmpty)
        XCTAssertNil(engine.snapshot.explorationQuestions.first?.treeRootID)
    }

    func testQuestionTimestampSurvivesSnapshotSecondsSince1970EncodingExactly() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let timestamp = Date(timeIntervalSinceReferenceDate: 781_234_567.1234567)
        let question = V2ExplorationQuestion(id: "exact-time", title: "保持更新时间精度", updatedAt: timestamp)
        let store = V2JSONSnapshotStore(fileURL: url)

        try store.save(.init(explorationQuestions: [question]))

        XCTAssertEqual(try store.load().explorationQuestions.first?.updatedAt, timestamp)
    }

    func testPendingConversionCompletesLinkAfterTreeWasAlreadySaved() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = V2ExplorationJSONStore(fileURL: url)
        let question = V2ExplorationQuestion(id: "question-crash", title: "怎么核对 NAV？", note: "从持仓开始")
        let rootID = "root-after-crash"
        let seedIDs = (1...6).map { "seed-after-crash-\($0)" }
        let seeds = (1...6).map { "恢复步骤\($0)" }
        try store.save(.init(questions: [question], pendingConversions: [
            .init(questionID: question.id, rootID: rootID, seedIDs: seedIDs,
                  treeTitle: "核对一次 NAV", seeds: seeds)
        ]))
        let engine = V2Engine()
        _ = try engine.createGrowthTree(goal: .init(title: "核对一次 NAV"),
            seeds: seeds.map { .init(title: $0) }, rootID: rootID, seedIDs: seedIDs)

        let app = V2AppStore(engine: engine, explorationStoreURL: url)
        XCTAssertEqual(try app.growExplorationQuestion(id: question.id,
            treeTitle: "重试时可缺少原始确认内容", seeds: []), rootID)
        XCTAssertEqual(engine.snapshot.tasks.count, 7)
        let root = try XCTUnwrap(engine.snapshot.tasks.first { $0.id == rootID })
        XCTAssertEqual(root.title, "核对一次 NAV")
        XCTAssertEqual(root.note, "")
        XCTAssertEqual(app.explorationQuestions.first?.treeRootID, rootID)
        XCTAssertTrue(try store.loadOrCreateEmpty().pendingConversions.isEmpty)
    }

    func testMissingLinkedTreeKeepsQuestionAndDoesNotCreateAnotherTree() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = V2ExplorationJSONStore(fileURL: url)
        let question = V2ExplorationQuestion(id: "question-missing", title: "如何拆分问题？", treeRootID: "missing-root")
        try store.save(.init(questions: [question]))
        let engine = V2Engine()
        let app = V2AppStore(engine: engine, explorationStoreURL: url)

        XCTAssertThrowsError(try app.growExplorationQuestion(id: question.id,
            treeTitle: "替代树", seeds: (1...6).map { "第\($0)步" }))
        XCTAssertEqual(engine.snapshot.tasks.count, 0)
        XCTAssertEqual(app.explorationQuestions.first?.treeRootID, "missing-root")
    }

    func testEditingRequiresExistingQuestionAndNonblankTitle() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let app = V2AppStore(engine: V2Engine(), explorationStoreURL: url)

        XCTAssertThrowsError(try app.saveExplorationQuestion(document: "\n\n只写了补充"))
        XCTAssertThrowsError(try app.saveExplorationQuestion(id: "unknown", document: "有效问题"))
    }

    func testStaleEditorCannotOverwriteQuestionUpdatedBySync() throws {
        let app = V2AppStore(engine: V2Engine())
        let questionID = try app.saveExplorationQuestion(document: "NAV 怎么核对？\n\n先看持仓。")
        let original = try XCTUnwrap(app.explorationQuestions.first)
        let newer = V2ExplorationQuestion(id: questionID, title: original.title, note: "补充了应收应付。",
            updatedAt: original.updatedAt.addingTimeInterval(1))
        try app.engine.saveExplorationQuestion(newer)
        app.refreshProjection(at: Date())

        XCTAssertThrowsError(try app.saveExplorationQuestion(id: questionID,
            document: "NAV 怎么核对？\n\n旧编辑器内容。", expectedUpdatedAt: original.updatedAt))
        XCTAssertEqual(app.explorationQuestions.first?.note, "补充了应收应付。")
    }

    func testCorruptedQuestionFileIsPreservedAndCannotBeOverwritten() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let original = Data("{broken json".utf8)
        try original.write(to: url)

        let app = V2AppStore(engine: V2Engine(), explorationStoreURL: url)

        XCTAssertNotNil(app.explorationIssueMessage)
        XCTAssertThrowsError(try app.saveExplorationQuestion(document: "新的问题"))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
}
