import XCTest
@testable import ToughTrialV2Core

final class V2ExecutionCorrectionTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1792702800)
    func fixture() throws -> (V2Engine, V2ExecutionSegment) {
        let e = V2Engine(snapshot: .empty)
        let t = try e.createTask(title: "跑步", at: now.addingTimeInterval(-43000))
        let s = try e.startExecution(taskID: t.id, title: t.title, source: .normal, at: now.addingTimeInterval(-43200))
        return (e, s)
    }
    func document(_ e: V2Engine) -> V2ScheduleDocument {
        .init(id: "test", timeZoneIdentifier: "Asia/Hong_Kong", taskContexts: e.snapshot.taskContexts,
              tasks: e.snapshot.tasks, planItems: e.snapshot.planItems, executionSegments: e.snapshot.executionSegments,
              activityTags: e.snapshot.activityTags)
    }
    func testOvernightCorrectionStopsTimerPreservesTaskAndUndo() throws {
        let (e,s) = try fixture()
        let receipt = try e.correctExecutionTime(s, start: s.startAt, end: s.startAt.addingTimeInterval(1800), at: now)
        XCTAssertEqual(e.snapshot.executionSegments[0].duration(through: now), 1800)
        XCTAssertEqual(e.snapshot.tasks[0].status, .paused)
        XCTAssertNil(e.snapshot.tasks[0].completedAt)
        XCTAssertTrue(e.openExecutionSegments().isEmpty)
        _ = try e.undoExecutionCorrection(receiptID: receipt.id, at: now)
        XCTAssertNil(e.snapshot.executionSegments[0].endAt)
        XCTAssertEqual(e.snapshot.tasks[0].status, .active)
        XCTAssertThrowsError(try e.undoExecutionCorrection(receiptID: receipt.id, at: now))
    }
    func testValidationStaleAndUndoCannotStartSecondTimer() throws {
        let (e,s) = try fixture()
        XCTAssertThrowsError(try e.correctExecutionTime(s, start: now, end: now, at: now))
        XCTAssertThrowsError(try e.correctExecutionTime(s, start: s.startAt, end: now.addingTimeInterval(1), at: now))
        let receipt = try e.correctExecutionTime(s, start: s.startAt, end: s.startAt.addingTimeInterval(60), at: now)
        XCTAssertThrowsError(try e.correctExecutionTime(s, start: s.startAt, end: now, at: now))
        let other = try e.createTask(title: "B", at: now)
        _ = try e.startExecution(taskID: other.id, title: other.title, source: .normal, at: now)
        let before = e.snapshot
        XCTAssertThrowsError(try e.undoExecutionCorrection(receiptID: receipt.id, at: now))
        XCTAssertEqual(e.snapshot, before)
    }
    func testCorrectedTimeRoundTripsAndSyncsWithoutAcceptingUntrackedEdits() throws {
        let (e,s) = try fixture()
        _ = try e.pauseExecution(segmentID: s.id, at: now)
        let base = document(e), original = e.snapshot.executionSegments[0]
        _ = try e.correctExecutionTime(original, start: s.startAt.addingTimeInterval(60), end: s.startAt.addingTimeInterval(1800), at: now)
        let corrected = document(e)
        XCTAssertEqual(corrected.version, 4)
        let roundtrip = try V2ScheduleMarkdown.decode(V2ScheduleMarkdown.encode(corrected))
        XCTAssertEqual(roundtrip.executionSegments, corrected.executionSegments)
        let merged = try V2ScheduleMerge.merge(base: base, local: base, remote: roundtrip)
        XCTAssertTrue(merged.conflicts.isEmpty)
        XCTAssertEqual(merged.document.executionSegments, corrected.executionSegments)
        var bare = base; bare.executionSegments[0].endAt = s.startAt.addingTimeInterval(120)
        XCTAssertFalse(try V2ScheduleMerge.merge(base: base, local: base, remote: bare).conflicts.isEmpty)
    }
    func testConcurrentCorrectionsDoNotSpliceIntervals() throws {
        let (e,s) = try fixture(); _ = try e.pauseExecution(segmentID: s.id, at: now)
        let other = V2Engine(snapshot: e.snapshot), base = document(e), original = e.snapshot.executionSegments[0]
        _ = try e.correctExecutionTime(original, start: s.startAt, end: s.startAt.addingTimeInterval(60), at: now)
        _ = try other.correctExecutionTime(original, start: s.startAt.addingTimeInterval(20), end: s.startAt.addingTimeInterval(120), at: now)
        let merged = try V2ScheduleMerge.merge(base: base, local: document(e), remote: document(other))
        XCTAssertFalse(merged.conflicts.isEmpty)
        XCTAssertEqual(merged.document.executionSegments, base.executionSegments)
    }
    func testCorrectionStopsSessionWithoutRewritingAuditAndProjectsVersion() throws {
        let (e,s) = try fixture()
        _ = try e.correctExecutionTime(s, start: s.startAt, end: s.startAt.addingTimeInterval(60), at: now)
        let corrected = document(e)
        try e.stopExecutionSession(sessionID: s.logicalSessionID, at: now)
        XCTAssertEqual(e.snapshot.executionSegments.count, 2)
        XCTAssertEqual(e.snapshot.executionSegments[0], corrected.executionSegments[0])
        let projected = e.snapshot.scheduleDocument(using: corrected)
        XCTAssertEqual(projected.version, 4)
        XCTAssertTrue(try V2ScheduleMerge.merge(base: corrected, local: corrected, remote: projected).conflicts.isEmpty)
    }
    func testExistingOverlapCanBeReducedAndUndone() throws {
        let (e,s) = try fixture()
        var snapshot = e.snapshot
        snapshot.executionSegments[0].endAt = now
        snapshot.executionSegments[0].endReason = .paused
        snapshot.executionSegments.append(.init(id: "other", titleSnapshot: "其他", startAt: s.startAt.addingTimeInterval(3600), endAt: now, endReason: .paused, source: .normal))
        let engine = V2Engine(snapshot: snapshot)
        let receipt = try engine.correctExecutionTime(snapshot.executionSegments[0], start: s.startAt, end: s.startAt.addingTimeInterval(1800), at: now)
        _ = try engine.undoExecutionCorrection(receiptID: receipt.id, at: now)
        XCTAssertEqual(engine.snapshot.executionSegments[0].endAt, now)
    }
    func testHistoryCanBeShortenedButCannotAddOverlap() throws {
        let (e,s) = try fixture(); _ = try e.pauseExecution(segmentID: s.id, at: s.startAt.addingTimeInterval(60))
        let other = try e.createTask(title: "B", at: now)
        _ = try e.startExecution(taskID: other.id, title: other.title, source: .normal, at: s.startAt.addingTimeInterval(120))
        let original = e.snapshot.executionSegments[0]
        XCTAssertThrowsError(try e.correctExecutionTime(original, start: s.startAt, end: now, at: now))
        _ = try e.correctExecutionTime(original, start: s.startAt, end: s.startAt.addingTimeInterval(30), at: now)
        XCTAssertEqual(e.snapshot.executionSegments[0].duration(through: now), 30)
    }
}
