import XCTest
@testable import ToughTrialV2Core

final class V2AlarmToolsTests: XCTestCase {
    let zone = TimeZone(identifier: "Asia/Hong_Kong")!
    let now = ISO8601DateFormatter().date(from: "2026-10-24T15:00:00Z")!
    func testNextOccurrenceAndExplicitDate() throws {
        let expected = ISO8601DateFormatter().date(from: "2026-10-24T23:30:00Z")!
        XCTAssertEqual(try V2AlarmTools.date(day: nil, time: "07:30", now: now, timeZone: zone), expected)
        XCTAssertEqual(try V2AlarmTools.date(day: "2026-10-25", time: "07:30", now: now, timeZone: zone), expected)
        XCTAssertThrowsError(try V2AlarmTools.date(day: "2026-10-24", time: "07:30", now: now, timeZone: zone))
    }
    func testInvalidDatesAndMissingTimeDoNotSchedule() {
        for time in [nil, "7:00", "24:00", "12:60", "晚上"] as [String?] {
            XCTAssertThrowsError(try V2AlarmTools.date(day: nil, time: time, now: now, timeZone: zone))
        }
        XCTAssertThrowsError(try V2AlarmTools.date(day: "2027-02-30", time: "07:30", now: now, timeZone: zone))
        XCTAssertThrowsError(try V2AlarmTools.date(day: "2027-03-14", time: "02:30", now: now,
            timeZone: TimeZone(identifier: "America/New_York")!))
    }
    func testAlarmWriteAuthorityAndSchema() throws {
        for text in ["明天早上七点设闹钟", "定个闹钟明早八点", "取消闹钟", "帮我设个闹钟"] {
            XCTAssertTrue(V2AssistantWriteIntent.authorize(text), text)
        }
        for text in ["不要设闹钟", "你能设闹钟吗", "如果我说设闹钟会怎样"] {
            XCTAssertFalse(V2AssistantWriteIntent.authorize(text), text)
        }
        let schema = V2AlarmTools.descriptors[0].inputSchema
        XCTAssertThrowsError(try V2ToolArguments.parse(Data(#"{"action":"delete_all"}"#.utf8), using: schema))
        XCTAssertFalse(V2AgentTurnPolicy.canDirectlyParseCreation("帮我设闹钟明天早上七点"))
    }
}
