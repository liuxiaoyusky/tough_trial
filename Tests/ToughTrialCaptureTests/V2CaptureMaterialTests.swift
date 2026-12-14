import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2CaptureMaterialTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)
    private let location = V2GitHubScheduleLocation(owner: "sky", repository: "private-data", branch: "main", path: "personal/schedule.md")

    private func fixture(runtime: V2ModuleRuntime = .init()) throws -> (V2Engine, V2Task, V2CaptureEntry) {
        let context = V2TaskContext(id: "context", title: "项目", colorName: "blue", createdAt: date, updatedAt: date)
        let direction = V2Task(id: "direction", contextID: context.id, title: "创作", kind: .goal, createdAt: date,
                               updatedAt: date, growth: .init(order: 0, colorKey: "creative"))
        let engine = V2Engine(snapshot: .init(taskContexts: [context], tasks: [direction]), moduleRuntime: runtime)
        _ = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        let source = try engine.saveCapture(text: "资料标题\n正文 e\u{301} 🐈", at: date)
        return (engine, direction, source)
    }

    func testCollectionReadingSessionThoughtAndLocalWireIsolation() throws {
        let (engine, direction, source) = try fixture()
        try engine.setCaptureSyncEnabled(true, location: location)
        let before = try engine.prepareCaptureSync()
        let bytes = try before.encoded()
        let head = try XCTUnwrap(before.nodes.first?.id)
        let version = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC").version
        let meta = try engine.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, expectedHeadID: head,
            details: .init(materialKind: .article, titleOverride: "  指定标题 ", focusThemeIDs: [direction.id, direction.id]))
        XCTAssertEqual(meta.titleOverride, "指定标题")
        XCTAssertEqual(meta.focusThemeIDs, [direction.id])
        XCTAssertEqual(meta.digestStatus, .unread)
        XCTAssertEqual(meta.datasetID, before.datasetID)
        XCTAssertEqual(meta.sourceRevision, 1)
        XCTAssertEqual(meta.sourceHeadID, head)

        let opened = try engine.markCaptureMaterialOpened(captureID: source.id, expectedRevision: 1, expectedHeadID: head,
            readingProgress: 0.25, anchor: .init(blockID: source.blocks[0].id, scalarRange: 0..<4), at: date + 1)
        XCTAssertEqual(opened.digestStatus, .reading)
        XCTAssertEqual(opened.openedSourceRevision, 1)
        XCTAssertEqual(opened.openedSourceHeadID, head)
        XCTAssertEqual(opened.readingProgress, 0.25)
        XCTAssertThrowsError(try engine.markCaptureMaterialOpened(captureID: source.id, expectedRevision: 1, readingProgress: .nan))
        XCTAssertThrowsError(try engine.markCaptureMaterialOpened(captureID: source.id, expectedRevision: 1,
            anchor: .init(blockID: source.blocks[0].id, scalarRange: 0..<200)))
        XCTAssertEqual(try engine.bindCaptureMaterialSession(captureID: source.id, sessionID: "session").assistantSessionID, "session")
        XCTAssertThrowsError(try engine.bindCaptureMaterialSession(captureID: source.id, sessionID: "different"))
        let thought = try engine.saveCaptureMaterialThought(captureID: source.id, text: " 我的想法 ", expectedRevision: 1,
            sourceMessageID: "reply", anchor: opened.readingAnchor, at: date + 2)
        XCTAssertEqual(thought.text, "我的想法")
        XCTAssertEqual(thought.sourceHeadID, head)
        XCTAssertEqual(try engine.saveCaptureMaterialThought(captureID: source.id, text: "重复", expectedRevision: 1,
            sourceMessageID: "reply"), thought)
        XCTAssertEqual(try engine.removeCaptureMaterialThought(captureID: source.id, thoughtID: thought.id), thought)
        XCTAssertNil(try engine.removeCaptureMaterialThought(captureID: source.id, thoughtID: thought.id))
        XCTAssertEqual(engine.snapshot.capture.entries, [source])
        XCTAssertEqual(try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, version)
        let after = try engine.prepareCaptureSync()
        XCTAssertEqual(V2CaptureSyncDocument.currentSchemaVersion, 1)
        XCTAssertEqual(after.schemaVersion, 1)
        XCTAssertEqual(after.nodes.map(\.id), [head])
        XCTAssertEqual(after.digest, before.digest)
        XCTAssertEqual(try after.encoded(), bytes)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["schemaVersion", "datasetID", "nodes", "assets", "imports"])

        let peer = V2Engine()
        try peer.setCaptureSyncEnabled(true, location: location)
        _ = try peer.acceptCaptureSync(after, location: location)
        XCTAssertNil(peer.snapshot.capture.materials)
        XCTAssertEqual(peer.snapshot.capture.entries, [source])
    }

    func testCreateOriginalAndMetadataTogetherAndRestoreLocalSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("snapshot.json"))
        let engine = V2Engine(store: store)
        let meta = try engine.createCaptureMaterial(details: .init(materialKind: .video, sourceURL: "https://example.com/video"),
                                                    at: date, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(engine.snapshot.capture.entries.first?.text, "https://example.com/video")
        XCTAssertEqual(meta.digestStatus, .unread)
        let transcript = try engine.createCaptureMaterial(details: .init(materialKind: .transcription, transcriptionID: "local-transcript"))
        XCTAssertNotEqual(transcript.id, meta.id)
        XCTAssertEqual(engine.snapshot.capture.entries.first(where: { $0.id == transcript.id })?.text, "")
        XCTAssertThrowsError(try engine.createCaptureMaterial(details: .init(materialKind: .note)))
        XCTAssertThrowsError(try engine.createCaptureMaterial(details: .init(materialKind: .article, sourceURL: "file:///tmp/article")))
        XCTAssertEqual(engine.snapshot.capture.entries.count, 2)
        XCTAssertEqual(try V2Engine.load(from: store).snapshot.captureMaterials, engine.snapshot.captureMaterials)
    }

    func testAllFourConversionsRetryUndoAndKeepOriginalAndThoughts() throws {
        let (engine, direction, source) = try fixture()
        let schedule = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        _ = try engine.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, details: .init(materialKind: .note))
        _ = try engine.markCaptureMaterialOpened(captureID: source.id, expectedRevision: 1, at: date)
        let thought = try engine.saveCaptureMaterialThought(captureID: source.id, text: "保留", expectedRevision: 1)
        for kind in V2CaptureDerivedAction.TargetKind.allCases {
            let request = "request-" + kind.rawValue
            let draft = V2CaptureMaterialConversion(targetKind: kind, document: " 行动标题 \n行动正文", directionID: direction.id,
                                                    expectedDirection: direction, firstStep: " 画第一笔 ")
            let action = try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 1,
                expectedScheduleDocumentID: schedule.id, requestID: request, conversion: draft, at: date + 1)
            XCTAssertEqual(action.scheduleDocumentID, schedule.id)
            XCTAssertEqual(action.sourceRevision, 1)
            XCTAssertEqual(engine.snapshot.captureMaterialStatus(captureID: source.id), .converted)
            XCTAssertEqual(engine.snapshot.captureMaterialSources(targetID: action.targetID).map(\.id), [source.id])
            XCTAssertEqual(try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 1,
                requestID: request, conversion: draft), action)
            XCTAssertEqual(engine.snapshot.captureMaterials[source.id]?.derivedActions.filter { $0.undoneAt == nil }.count, 1)
            if kind == .deepTask || kind == .lightTask {
                let task = try XCTUnwrap(engine.task(id: action.targetID))
                XCTAssertEqual(task.parentID, direction.id)
                XCTAssertEqual(task.contextID, direction.contextID)
                XCTAssertEqual(task.title, "行动标题")
                XCTAssertEqual(task.note, "行动正文")
                XCTAssertEqual(task.energyLevel, kind == .deepTask ? .deep : .light)
                XCTAssertEqual(task.firstStep, kind == .deepTask ? "画第一笔" : nil)
                XCTAssertEqual(engine.snapshot.scheduleReceipts.last?.id, action.receiptID)
            } else if kind == .explorationQuestion {
                XCTAssertEqual(engine.snapshot.explorationQuestions.first?.title, "行动标题")
                XCTAssertNil(engine.snapshot.explorationQuestions.first?.treeRootID)
                XCTAssertEqual(engine.snapshot.tasks, [direction])
            } else {
                XCTAssertEqual(action.targetID, direction.id)
                XCTAssertEqual(engine.snapshot.tasks, [direction])
            }
            XCTAssertTrue(engine.snapshot.planItems.isEmpty)
            XCTAssertTrue(engine.snapshot.executionSegments.isEmpty)
            let undone = try engine.undoCaptureMaterialConversion(captureID: source.id, actionID: action.id, at: date + 2)
            XCTAssertEqual(undone.undoneAt, date + 2)
            XCTAssertEqual(try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 1,
                requestID: request, conversion: draft), undone)
            XCTAssertTrue(engine.snapshot.captureMaterialSources(targetID: action.targetID).isEmpty)
            XCTAssertEqual(engine.snapshot.captureMaterialStatus(captureID: source.id), .reading)
            XCTAssertEqual(engine.snapshot.tasks, [direction])
            XCTAssertTrue(engine.snapshot.explorationQuestions.isEmpty)
        }
        XCTAssertEqual(engine.snapshot.capture.entries, [source])
        XCTAssertEqual(engine.snapshot.captureMaterials[source.id]?.thoughts, [thought])
        XCTAssertEqual(try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, 7)
    }

    func testRejectsStaleSourceConflictPermissionAndTargetChangesAtomically() throws {
        let runtime = V2ModuleRuntime()
        let (engine, direction, source) = try fixture(runtime: runtime)
        _ = try engine.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, details: .init(materialKind: .note))
        let revision = try engine.saveCapture(text: "新正文", id: source.id, expectedRevision: 1)
        let valid = V2CaptureMaterialConversion(targetKind: .deepTask, document: "一步", directionID: direction.id)
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 1, requestID: "old", conversion: valid))
        XCTAssertThrowsError(try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 2, requestID: "bad",
            conversion: .init(targetKind: .deepTask, document: "行动", directionID: "missing")))
        XCTAssertThrowsError(try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 2, expectedScheduleDocumentID: "wrong",
            requestID: "wrong-doc", conversion: valid))
        runtime.update(preferences: .init(disabled: ["core.tasks"]))
        XCTAssertThrowsError(try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: revision.revision,
            requestID: "disabled", conversion: valid))
        runtime.update(preferences: .init())
        XCTAssertEqual(engine.snapshot, before)

        let executed = try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 2, requestID: "execution", conversion: valid)
        _ = try engine.startExecution(taskID: executed.targetID, title: executed.title, source: .normal, at: date + 3)
        let running = engine.snapshot
        XCTAssertThrowsError(try engine.undoCaptureMaterialConversion(captureID: source.id, actionID: executed.id)) {
            XCTAssertEqual($0 as? V2CaptureMaterialError, .targetChanged)
        }
        XCTAssertThrowsError(try engine.undoScheduleReceipt(id: executed.receiptID))
        XCTAssertEqual(engine.snapshot, running)

        let edited = try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 2, requestID: "edited", conversion: valid)
        _ = try engine.updateTaskDocument(id: edited.targetID, title: "后续修改", note: "")
        XCTAssertThrowsError(try engine.undoCaptureMaterialConversion(captureID: source.id, actionID: edited.id))
        XCTAssertEqual(engine.task(id: edited.targetID)?.title, "后续修改")

        let exploration = try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 2, requestID: "question",
            conversion: .init(targetKind: .explorationQuestion, document: "问题"))
        try engine.saveExplorationQuestion(.init(id: exploration.targetID, title: "新问题"))
        XCTAssertThrowsError(try engine.undoCaptureMaterialConversion(captureID: source.id, actionID: exploration.id))
    }

    func testGenericTaskUndoUpdatesMaterialAndNewRevisionsRetainReadingAnchor() throws {
        let (engine, direction, source) = try fixture()
        _ = try engine.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, details: .init(materialKind: .note))
        let anchor = V2CaptureMaterialAnchor(blockID: source.blocks[0].id, scalarRange: 0..<3)
        _ = try engine.markCaptureMaterialOpened(captureID: source.id, expectedRevision: 1, readingProgress: 0.5, anchor: anchor)
        _ = try engine.saveCapture(text: "新版", id: source.id, expectedRevision: 1)
        XCTAssertEqual(engine.snapshot.captureMaterials[source.id]?.readingAnchor, anchor)
        XCTAssertEqual(engine.snapshot.captureMaterials[source.id]?.openedSourceRevision, 1)
        let opened = try engine.markCaptureMaterialOpened(captureID: source.id, expectedRevision: 2)
        XCTAssertNil(opened.readingAnchor)
        XCTAssertNil(opened.readingProgress)
        let action = try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 2, requestID: "undo-via-schedule",
            conversion: .init(targetKind: .lightTask, document: "一步", directionID: direction.id))
        _ = try engine.undoScheduleReceipt(id: action.receiptID, at: date + 4)
        XCTAssertNil(engine.task(id: action.targetID))
        XCTAssertEqual(engine.snapshot.captureMaterialStatus(captureID: source.id), .reading)
    }
}

extension V2CaptureMaterialTests {
    func testConflictedSourceBlocksRevisionSensitiveWrites() throws {
        let (engine, direction, source) = try fixture()
        try engine.setCaptureSyncEnabled(true, location: location)
        let base = try engine.prepareCaptureSync()
        let prior = try XCTUnwrap(base.nodes.first)
        _ = try engine.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, details: .init(materialKind: .note))
        _ = try engine.saveCapture(text: "本机分支", id: source.id, expectedRevision: 1)
        var peerSource = source
        peerSource.revision = 2
        peerSource.blocks[0].text = "对端分支"
        var remote = base
        remote.nodes.append(try .init(entry: peerSource, parents: [prior.id]))
        let conflict = try engine.acceptCaptureSync(remote, location: location)
        XCTAssertEqual(conflict.heads(recordID: source.id).count, 2)
        let before = engine.snapshot
        XCTAssertThrowsError(try engine.saveCaptureMaterialThought(captureID: source.id, text: "须先择版本", expectedRevision: 2)) {
            XCTAssertEqual($0 as? V2CaptureMaterialError, .sourceConflict)
        }
        XCTAssertThrowsError(try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 2, requestID: "blocked",
            conversion: .init(targetKind: .lightTask, document: "行动", directionID: direction.id))) {
            XCTAssertEqual($0 as? V2CaptureMaterialError, .sourceConflict)
        }
        XCTAssertEqual(engine.snapshot, before)
    }

    func testMaterialAndOrdinaryCreationAcrossSnapshotPagesSurviveUndoAndReopen() throws {
        let (setup, direction, source) = try fixture()
        _ = try setup.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, details: .init(materialKind: .note))
        var seed = setup.snapshot
        for index in 1..<31 {
            seed.tasks.append(.init(id: "existing-\(index)", title: "旧任务 \(index)", createdAt: date, updatedAt: date))
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("snapshot.json"))
        try store.save(seed)
        let engine = try V2Engine.load(from: store)
        let receipt = try engine.applyScheduleProposal(.init(summary: "普通新增", operations: [
            .init(kind: .createTask, title: "第 32 个任务")
        ]), requestID: "ordinary", at: date)
        let action = try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 1, requestID: "from-note",
            conversion: .init(targetKind: .deepTask, document: "第 33 个任务", directionID: direction.id,
                              firstStep: "写下提纲"), at: date + 1)
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.snapshot.tasks, engine.snapshot.tasks)
        XCTAssertEqual(reopened.snapshot.tasks.count, 33)
        XCTAssertEqual(reopened.task(id: action.targetID)?.firstStep, "写下提纲")
        XCTAssertEqual(try reopened.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, 7)
        try reopened.undoScheduleReceipt(id: receipt.id, at: date + 2)
        let shifted = try V2Engine.load(from: store)
        XCTAssertEqual(shifted.snapshot.tasks, seed.tasks + [try XCTUnwrap(engine.task(id: action.targetID))])
        XCTAssertEqual(shifted.snapshot.captureMaterialStatus(captureID: source.id), .converted)
        try shifted.undoScheduleReceipt(id: action.receiptID, at: date + 3)
        let final = try V2Engine.load(from: store)
        XCTAssertEqual(final.snapshot.tasks, seed.tasks)
        XCTAssertEqual(final.snapshot.capture.entries, seed.capture.entries)
        XCTAssertEqual(final.snapshot.captureMaterials[source.id]?.derivedActions.first?.undoneAt, date + 3)
        XCTAssertEqual(try final.prepareScheduleDocument(timeZoneIdentifier: "UTC").version, 7)
    }

    func testFailedDurableWriteDoesNotPublishEitherSideAndCanBeRetried() throws {
        let (setup, direction, source) = try fixture()
        _ = try setup.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, details: .init(materialKind: .note))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("snapshot.json"))
        try store.save(setup.snapshot)
        let stale = try V2Engine.load(from: store)
        let writer = try V2Engine.load(from: store)
        _ = try writer.saveCaptureMaterialThought(captureID: source.id, text: "并发保存的想法", expectedRevision: 1)
        let before = stale.snapshot
        let draft = V2CaptureMaterialConversion(targetKind: .lightTask, document: "验证重试", directionID: direction.id)
        XCTAssertThrowsError(try stale.convertCaptureMaterial(captureID: source.id, expectedRevision: 1,
            requestID: "durable", conversion: draft))
        XCTAssertEqual(stale.snapshot, before)
        let reloaded = try V2Engine.load(from: store)
        XCTAssertEqual(reloaded.snapshot.tasks, [direction])
        XCTAssertTrue(reloaded.snapshot.captureMaterials[source.id]?.derivedActions.isEmpty == true)
        let subsecondDate = Date(timeIntervalSinceReferenceDate: 800_000_000.0.nextUp)
        let action = try reloaded.convertCaptureMaterial(captureID: source.id, expectedRevision: 1,
            requestID: "durable", conversion: draft, at: subsecondDate)
        let restarted = try V2Engine.load(from: store)
        XCTAssertEqual(try restarted.convertCaptureMaterial(captureID: source.id, expectedRevision: 1,
            requestID: "durable", conversion: draft), action)
        XCTAssertEqual(restarted.snapshot.tasks.count, 2)
        XCTAssertEqual(restarted.snapshot.captureMaterials[source.id]?.thoughts.map(\.text), ["并发保存的想法"])
        let undone = try restarted.undoCaptureMaterialConversion(captureID: source.id, actionID: action.id, at: subsecondDate + 1)
        let afterUndo = try V2Engine.load(from: store)
        XCTAssertEqual(try afterUndo.convertCaptureMaterial(captureID: source.id, expectedRevision: 1,
            requestID: "durable", conversion: draft), undone)

    }

    func testSessionUniquenessAndTranscriptMustActuallyBeReadable() throws {
        let engine = V2Engine()
        let transcription = V2TranscriptionRecord(title: "本机转录", source: .video, mediaFileName: "movie.mov",
            status: .complete, transcript: "已经完成")
        let one = try engine.createCaptureMaterial(details: .init(materialKind: .transcription, transcriptionID: transcription.id.uuidString))
        let two = try engine.createCaptureMaterial(text: "文章", details: .init(materialKind: .article))
        XCTAssertThrowsError(try engine.markCaptureMaterialOpened(captureID: one.id, expectedRevision: 1))
        XCTAssertEqual(try engine.markCaptureMaterialOpened(captureID: one.id, expectedRevision: 1,
            transcription: transcription).digestStatus, .reading)
        _ = try engine.bindCaptureMaterialSession(captureID: one.id, sessionID: "shared")
        XCTAssertThrowsError(try engine.bindCaptureMaterialSession(captureID: two.id, sessionID: "shared"))
        XCTAssertEqual(engine.snapshot.captureMaterialStatus(captureID: two.id), .unread)
    }
}

extension V2CaptureMaterialTests {
    func testUndoOfExportedTaskArchivesSoAKnownPeerCannotResurrectIt() throws {
        let (engine, direction, source) = try fixture()
        _ = try engine.saveCaptureMaterial(captureID: source.id, expectedRevision: 1, details: .init(materialKind: .note))
        let action = try engine.convertCaptureMaterial(captureID: source.id, expectedRevision: 1, requestID: "exported",
            conversion: .init(targetKind: .lightTask, document: "已导出", directionID: direction.id))
        let exported = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        try engine.recordScheduleFileWrite(exported)
        _ = try engine.undoCaptureMaterialConversion(captureID: source.id, actionID: action.id)
        XCTAssertEqual(engine.task(id: action.targetID)?.status, .archived)
        let current = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        let synchronized = try V2ScheduleMerge.merge(base: exported, local: current, remote: exported)
        XCTAssertTrue(synchronized.conflicts.isEmpty)
        XCTAssertEqual(synchronized.document.tasks.first(where: { $0.id == action.targetID })?.status, .archived)
        XCTAssertTrue(engine.snapshot.captureMaterialSources(targetID: action.targetID).isEmpty)
    }
}
