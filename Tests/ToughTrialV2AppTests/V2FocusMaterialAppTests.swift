import XCTest
import ToughTrialV2Core
#if os(macOS)
@testable import ToughTrialMac
#else
@testable import ToughTrial
#endif

@MainActor
final class V2FocusMaterialAppTests: XCTestCase {
    func testRestPausesWithoutWritingExecutionAndCanEndWithoutResuming() throws {
        let engine = V2Engine(snapshot: .init())
        let store = V2AppStore(engine: engine)
        let start = Date()
        let segment = try engine.startExecution(taskID: nil, title: "原任务", source: .normal, at: start)
        store.refreshCommittedChanges()

        let rest = start.addingTimeInterval(30)
        XCTAssertTrue(store.beginFocusRest(at: rest))
        XCTAssertEqual(store.focusRestStartedAt, rest)
        XCTAssertTrue(engine.openExecutionSegments().isEmpty)
        XCTAssertEqual(engine.snapshot.executionSegments.count, 1)
        XCTAssertEqual(engine.snapshot.executionSegments.first?.id, segment.id)
        XCTAssertEqual(engine.snapshot.executionSegments.first?.endAt, rest)

        store.focusRestStartedAt = nil
        XCTAssertTrue(engine.openExecutionSegments().isEmpty)
        XCTAssertEqual(engine.snapshot.executionSegments.count, 1)
    }

    func testCollectUsesOriginalIdentityAndDoesNotReviseSource() throws {
        let engine = V2Engine(snapshot: .init())
        let app = V2AppStore(engine: engine)
        let capture = V2CaptureStore(appStore: app)
        let entry = try engine.saveCapture(text: "学习笔记\n\n一段原文")
        try capture.collectMaterial(entry)
        try capture.collectMaterial(entry)
        XCTAssertEqual(engine.snapshot.capture.entries, [entry])
        XCTAssertEqual(engine.snapshot.captureMaterials.count, 1)
        XCTAssertEqual(engine.snapshot.captureMaterialStatus(captureID: entry.id), .unread)
        _ = try capture.updateMaterial { try $0.markCaptureMaterialOpened(captureID: entry.id, expectedRevision: entry.revision) }
        XCTAssertEqual(engine.snapshot.captureMaterialStatus(captureID: entry.id), .reading)
        XCTAssertEqual(engine.snapshot.capture.entries, [entry])
    }

    func testConvertedTasksEnterFocusPoolAndKeepExecutedTargetsOnUndo() throws {
        let now = Date()
        let directions: [V2Task] = ["a", "b"].map { id in
            V2Task(id: id, title: id, kind: .goal, createdAt: now, updatedAt: now, growth: .init(colorKey: id))
        }
        let engine = V2Engine(snapshot: .init(tasks: directions))
        let app = V2AppStore(engine: engine)
        let capture = V2CaptureStore(appStore: app)
        XCTAssertTrue(app.saveFocusThemes(directions.map(\.id), documentID: app.focusDocumentID))

        let material = try capture.updateMaterial {
            try $0.createCaptureMaterial(text: "一段待看原文", details: .init(materialKind: .article, focusThemeIDs: ["a"]))
        }
        XCTAssertEqual(V2FocusCardEngine.lightPool(mixFilter: .materialsOnly, in: engine.snapshot,
            preferences: app.focusPreferences).map(\.targetID), [material.id])
        let before = engine.snapshot.capture.entries
        let actions = try V2CaptureDerivedAction.TargetKind.allCases.map { kind in
            try capture.updateMaterial { engine in
                let conversion = V2CaptureMaterialConversion(targetKind: kind, document: "验证行动\n\n正文",
                    directionID: "a", expectedDirection: directions.first, firstStep: "写下第一步")
                let action = try engine.convertCaptureMaterial(captureID: material.id, expectedRevision: material.sourceRevision,
                    requestID: kind.rawValue, conversion: conversion)
                let retry = try engine.convertCaptureMaterial(captureID: material.id, expectedRevision: material.sourceRevision,
                    requestID: kind.rawValue, conversion: conversion)
                XCTAssertEqual(retry, action)
                return action
            }
        }
        let deep = try XCTUnwrap(actions.first { $0.targetKind == .deepTask })
        let light = try XCTUnwrap(actions.first { $0.targetKind == .lightTask })
        XCTAssertEqual(engine.snapshot.captureMaterialStatus(captureID: material.id), .converted)
        XCTAssertEqual(engine.snapshot.captureMaterialSources(targetID: light.targetID).map(\.id), [material.id])
        XCTAssertEqual(V2FocusCardEngine.deepPool(in: engine.snapshot, preferences: app.focusPreferences).first?.firstStep, "写下第一步")
        XCTAssertEqual(V2FocusCardEngine.lightPool(in: engine.snapshot, preferences: app.focusPreferences).map(\.targetID), [light.targetID])
        XCTAssertTrue(app.explorationQuestions.contains { $0.title == "验证行动" })

        XCTAssertTrue(app.startFocusCardTask(id: light.targetID, at: now))
        XCTAssertTrue(app.startFocusCardTask(id: deep.targetID, at: now.addingTimeInterval(30)))
        XCTAssertEqual(engine.openExecutionSegments().map(\.taskID), [deep.targetID])
        XCTAssertEqual(engine.snapshot.executionSegments.first?.endAt, now.addingTimeInterval(30))
        XCTAssertThrowsError(try capture.updateMaterial { try $0.undoCaptureMaterialConversion(captureID: material.id, actionID: light.id) })
        for action in actions where action.targetKind == .explorationQuestion || action.targetKind == .growthTreeLink {
            _ = try capture.updateMaterial { try $0.undoCaptureMaterialConversion(captureID: material.id, actionID: action.id) }
        }
        XCTAssertTrue(app.explorationQuestions.isEmpty)
        XCTAssertEqual(engine.snapshot.capture.entries, before)
    }

}
