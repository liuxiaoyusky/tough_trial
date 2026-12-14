import XCTest
@testable import ToughTrialV2Core

final class V2FocusCardDeckTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    private func task(_ id: String, parent: String? = nil, energy: V2TaskEnergyLevel? = nil,
                      status: V2Task.Status = .notStarted, theme: Bool = false, note: String = "") -> V2Task {
        .init(id: id, parentID: parent, title: id, note: note, kind: theme ? .goal : nil, status: status,
              createdAt: date, updatedAt: date, growth: theme ? .init(order: 0, colorKey: "color") : nil,
              energyLevel: energy)
    }

    func testFocusRevisionIgnoresOutboxButTracksRestTimingAndMaterials() throws {
        let engine = V2Engine(snapshot: .init())
        let start = engine.focusDeckRevision
        _ = try engine.addCustomRestCard(title: "看看窗外", scheduleDocumentID: "local")
        let preferences = engine.focusDeckRevision
        XCTAssertNotEqual(preferences, start)
        let segment = try engine.startExecution(taskID: nil, title: "练习", source: .normal, at: date)
        let running = engine.focusDeckRevision
        XCTAssertNotEqual(running, preferences)
        try engine.pauseExecutionSession(sessionID: segment.logicalSessionID, at: date.addingTimeInterval(30))
        let paused = engine.focusDeckRevision
        XCTAssertNotEqual(paused, running)

        try engine.requestSideEffect(.taskReminders, at: date)
        let job = try XCTUnwrap(engine.snapshot.outbox.first { $0.kind == .taskReminders })
        let beforeAck = engine.revision
        try engine.finishOutboxJob(id: job.id)
        XCTAssertNotEqual(engine.revision, beforeAck)
        XCTAssertEqual(engine.focusDeckRevision, paused)

        let entry = try engine.saveCapture(text: "留作阅读")
        let captured = engine.focusDeckRevision
        XCTAssertNotEqual(captured, paused)
        _ = try engine.saveCaptureMaterial(captureID: entry.id, expectedRevision: entry.revision,
                                           details: .init(materialKind: .note))
        let collected = engine.focusDeckRevision
        XCTAssertNotEqual(collected, captured)
        _ = try engine.markCaptureMaterialOpened(captureID: entry.id, expectedRevision: entry.revision)
        XCTAssertNotEqual(engine.focusDeckRevision, collected)
    }

    func testThemesValidateDistinctIDsPathsAndBrokenTrees() {
        let root = V2DirectionTreeDefinition.root
        let tasks = [task(root, theme: true), task("方向", parent: root, theme: true), task("子方向", parent: "方向", theme: true),
            task("另一支", parent: root, theme: true), task("扩大", parent: root, theme: true),
            task("第五", parent: root, theme: true), task("任务", parent: "子方向"),
            task("归档", parent: root, status: .archived, theme: true), task("归档子点", parent: "归档", theme: true),
            task("环", parent: "环", theme: true), task("失去父级", parent: "missing", theme: true)]
        let nodes = V2FocusCardEngine.eligibleThemeNodes(in: tasks)
        XCTAssertEqual(nodes.map(\.id), ["方向", "子方向", "另一支", "扩大", "第五"])
        XCTAssertEqual(nodes.first(where: { $0.id == "子方向" })?.path, [root, "方向", "子方向"])
        XCTAssertTrue(V2FocusCardEngine.isDescendantOrSelf(taskID: "任务", of: "方向", in: tasks))
        XCTAssertTrue(V2FocusCardEngine.isDescendantOrSelf(taskID: "方向", of: "方向", in: tasks))
        XCTAssertFalse(V2FocusCardEngine.isDescendantOrSelf(taskID: "环", of: "环", in: tasks))
        let invalid = V2FocusCardEngine.validateFocusThemes(["方向", "方向", "归档"], in: tasks)
        XCTAssertEqual(invalid.themeIDs, ["方向"])
        XCTAssertEqual(invalid.missingCount, 1)
        XCTAssertEqual(invalid.unavailableIDs, ["归档"])
        XCTAssertNotNil(invalid.message)
        XCTAssertTrue(V2FocusCardEngine.validateFocusThemes(["方向", "另一支"], in: tasks).isValid)
        XCTAssertTrue(V2FocusCardEngine.validateFocusThemes(Array(nodes.map(\.id).prefix(4)), in: tasks).isValid)
        XCTAssertFalse(V2FocusCardEngine.validateFocusThemes(nodes.map(\.id), in: tasks).isValid)
    }

    func testPoolsFilterStateContainersTemplatesAndAncestorDuplicates() throws {
        let tasks = [task("parent", theme: true), task("child", parent: "parent", theme: true),
            task("outside", theme: true), task("deep", parent: "child", energy: .deep, note: "# 概述\n- 拿纸笔"),
            task("paused", parent: "child", energy: .deep, status: .paused),
            task("light", parent: "parent", energy: .light),
            task("unmarked", parent: "parent"), task("unfocused", parent: "outside", energy: .deep),
            task("done", parent: "parent", energy: .deep, status: .done),
            task("in progress", parent: "parent", energy: .deep, status: .active),
            task("archived", parent: "parent", energy: .deep, status: .archived),
            task("container", parent: "parent", energy: .deep), task("item", parent: "container"),
            task("daily", parent: "parent", energy: .deep)]
        let engine = V2Engine(snapshot: .init(tasks: tasks, recurringRules: [
            .init(id: "rule", taskID: "daily", createdAt: date, versions: [.init(effectiveDay: "2023-11-14", title: "daily")])
        ]), reconcileExecutions: false)
        let document = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        let prefs = try engine.saveFocusThemes(["parent", "child", "parent"], scheduleDocumentID: document.id)
        let unread = try engine.createCaptureMaterial(text: "轻读", details: .init(materialKind: .note, focusThemeIDs: ["parent", "child"]))
        let reading = try engine.createCaptureMaterial(text: "读到一半", details: .init(materialKind: .note, focusThemeIDs: ["child"]))
        _ = try engine.markCaptureMaterialOpened(captureID: reading.id, expectedRevision: 1)
        let unclassified = try engine.createCaptureMaterial(text: "未分类", details: .init(materialKind: .note))
        _ = try engine.createCaptureMaterial(text: "其他方向", details: .init(materialKind: .note, focusThemeIDs: ["outside"]))

        let snapshot = engine.snapshot
        let deep = V2FocusCardEngine.deepPool(in: snapshot, preferences: prefs)
        XCTAssertEqual(deep.map(\.targetID), ["deep", "paused"])
        XCTAssertEqual(deep.map(\.firstStep), ["拿纸笔", "先打开任务，写下第一步"])
        XCTAssertEqual(V2FocusCardEngine.lightPool(in: snapshot, preferences: prefs).map(\.targetID), ["light", unread.id])
        XCTAssertEqual(V2FocusCardEngine.lightPool(mixFilter: .tasksOnly, in: snapshot, preferences: prefs).map(\.targetID), ["light"])
        XCTAssertEqual(V2FocusCardEngine.lightPool(mixFilter: .materialsOnly, in: snapshot, preferences: prefs).map(\.targetID), [unread.id])
        XCTAssertTrue(V2FocusCardEngine.deepPool(in: snapshot, preferences: .init(scheduleDocumentID: "other", focusThemeIDs: ["parent", "child"])).isEmpty)
        let current = V2FocusCardEngine.search(query: " 拿纸笔 ", scope: .currentPool, mode: .deep, in: snapshot, preferences: prefs)
        XCTAssertEqual(current.map { $0.card.targetID }, ["deep"])
        XCTAssertNotNil(current.first?.context)
        let library = V2FocusCardEngine.search(query: "", scope: .library, mode: .rest, in: snapshot, preferences: prefs)
        XCTAssertTrue(Set(library.map { $0.card.targetID }).isSuperset(of: ["unmarked", "unfocused", reading.id, unclassified.id]))
        XCTAssertFalse(library.contains { $0.card.kind == .rest })
        XCTAssertEqual(engine.snapshot, snapshot)
    }

    func testRestCustomCardsDeterministicDrawAndPreferencesRoundTrip() throws {
        let engine = V2Engine(snapshot: .init(tasks: [task("a", theme: true), task("b", theme: true)]))
        let document = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        XCTAssertThrowsError(try engine.saveFocusThemes(["a"], scheduleDocumentID: document.id))
        let rest = try engine.addCustomRestCard(title: " 看云 ", scheduleDocumentID: document.id)
        XCTAssertThrowsError(try engine.addCustomRestCard(title: " \n", scheduleDocumentID: document.id))
        let prefs = try engine.saveFocusThemes(["a", "b"], scheduleDocumentID: document.id)
        XCTAssertEqual(prefs.customRestCards, [rest])
        XCTAssertTrue(engine.focusPreferences(scheduleDocumentID: "different").customRestCards.isEmpty)
        let snapshot = try JSONDecoder().decode(V2AppSnapshot.self, from: JSONEncoder().encode(engine.snapshot))
        XCTAssertEqual(snapshot.focusDeckPreferences?[document.id], prefs)
        XCTAssertEqual(snapshot.scheduleDocument(using: document).version, document.version)

        let pool = V2FocusCardEngine.restPool(preferences: prefs)
        XCTAssertEqual(pool.count, 6)
        let draw = try XCTUnwrap(V2FocusCardEngine.drawNext(from: pool, excluding: nil, seed: 1))
        XCTAssertEqual(V2FocusCardEngine.drawNext(from: pool, excluding: nil, seed: 1), draw)
        XCTAssertNil(V2FocusCardEngine.drawNext(from: [], excluding: draw.id, seed: 1))
        XCTAssertEqual(V2FocusCardEngine.drawNext(from: [draw, draw], excluding: draw.id, seed: 1), draw)
        let seen = Set((0..<60).compactMap { V2FocusCardEngine.drawNext(from: pool, excluding: draw.id, seed: UInt64($0))?.id })
        XCTAssertEqual(seen, Set(pool.map(\.id)).subtracting([draw.id]))
        let results = V2FocusCardEngine.search(query: "", scope: .currentPool, mode: .rest, in: snapshot, preferences: prefs)
        XCTAssertEqual(results.count, 6)
        XCTAssertTrue(results.allSatisfy { $0.card.kind == .rest })
    }

    func testMaterialSearchIntersectsFiltersAndIndexesTranscriptAndThoughts() throws {
        let engine = V2Engine(snapshot: .init(tasks: [task("a", theme: true), task("b", theme: true)]))
        let transcript = V2TranscriptionRecord(title: "视频", source: .video, mediaFileName: "movie.mov",
            status: .complete, transcript: "视频文字里的动作")
        let meta = try engine.createCaptureMaterial(details: .init(materialKind: .transcription,
            transcriptionID: transcript.id.uuidString, focusThemeIDs: ["a"]))
        _ = try engine.saveCaptureMaterialThought(captureID: meta.id, text: "补一个想法", expectedRevision: 1)
        let sameTitle = try engine.createCaptureMaterial(text: "另一条记录", details: .init(materialKind: .note,
            titleOverride: "视频", focusThemeIDs: ["b"]))
        let snapshot = engine.snapshot
        let matches = V2FocusCardEngine.searchMaterials(query: "视频文字", themeIDs: ["a"], status: .unread,
            in: snapshot, transcriptions: [transcript])
        XCTAssertEqual(matches.map { $0.card.targetID }, [meta.id])
        XCTAssertTrue(V2FocusCardEngine.searchMaterials(query: "视频文字", themeIDs: ["b"],
            in: snapshot, transcriptions: [transcript]).isEmpty)
        let thoughts = V2FocusCardEngine.searchMaterials(query: "一个想法", in: snapshot)
        XCTAssertEqual(thoughts.first?.context, "我的想法 · 补一个想法")
        XCTAssertEqual(Set(V2FocusCardEngine.searchMaterials(query: "视频", in: snapshot, transcriptions: [transcript])
            .map { $0.card.targetID }), [meta.id, sameTitle.id])
    }
}
