import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2DailySnapshotMigrationTests: XCTestCase {
    func testV4SnapshotMigrationBacksUpExactBytesAndDoesNotInventRules() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("snapshot.json")
        let engine = V2Engine()
        let task = try engine.createTask(title: "保留的普通任务", at: Date(timeIntervalSince1970: 1_793_808_000))
        var old = engine.snapshot; old.schemaVersion = 4
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(old)) as? [String: Any])
        value.removeValue(forKey: "recurringRules")
        let original = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        try original.write(to: file)
        let loaded = try V2JSONSnapshotStore(fileURL: file).load()
        XCTAssertEqual(loaded.schemaVersion, V2AppSnapshot.currentSchemaVersion)
        XCTAssertEqual(loaded.tasks, [task])
        XCTAssertTrue(loaded.recurringRules.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("schema-4.backup")), original)
        XCTAssertEqual(try V2JSONSnapshotStore(fileURL: file).load(), loaded)
    }

    func testDailyRuleAndPlanSnapshotRoundTripRetainsImmutableMetadata() throws {
        let date = Date(timeIntervalSince1970: 1_793_808_000)
        let task = V2Task(id: "daily-task:test", title: "测试每日任务", createdAt: date, updatedAt: date)
        let rule = V2RecurringRule(id: "test", taskID: task.id, createdAt: date, versions: [
            .init(id: "template", effectiveDay: "2026-11-05", title: task.title, note: "原正文")
        ])
        let occurrence = V2DailyOccurrence(ruleID: rule.id, localDay: "2026-11-05", templateVersionID: "template",
            timeZoneIdentifier: "Asia/Hong_Kong", originalTitle: task.title, originalNote: "原正文")
        let plan = V2PlanItem(id: occurrence.planID, date: date, taskID: task.id, title: task.title,
            status: .notCompleted, note: "当天调整的正文", dailyOccurrence: occurrence)
        let snapshot = V2AppSnapshot(tasks: [task], planItems: [plan], recurringRules: [rule])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(V2AppSnapshot.self, from: encoder.encode(snapshot))
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.planItems[0].dailyOccurrence?.originalNote, "原正文")
        XCTAssertEqual(decoded.planItems[0].note, "当天调整的正文")
    }
}
