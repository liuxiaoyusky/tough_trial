import XCTest
@testable import ToughTrialV2Core

final class V2ClockAlarmToolsTests: XCTestCase {
    let zone = TimeZone(identifier: "Asia/Hong_Kong")!
    let now = ISO8601DateFormatter().date(from: "2026-10-25T07:59:45Z")!
    func args(_ json: String) throws -> V2ToolArguments { try .parse(Data(json.utf8), using: V2ClockAlarmTools.descriptor.inputSchema) }
    func testRelativeMinutesAreHostResolvedAndRoundedUp() throws {
        let date = try V2ClockAlarmTools.date(arguments: args(#"{"minutesFromNow":5}"#), now: now, timeZone: zone)
        XCTAssertEqual(date.timeIntervalSince(now), 315)
        XCTAssertEqual(V2ClockAlarmTools.time(date, timeZone: zone), "16:05")
        for json in [#"{"minutesFromNow":0}"#, #"{"minutesFromNow":1440}"#, #"{"minutesFromNow":5,"time":"16:30"}"#] {
            XCTAssertThrowsError(try V2ClockAlarmTools.date(arguments: args(json), now: now, timeZone: zone))
        }
    }
    func testClockCannotRepresentAFutureDayBeyondNextOccurrence() throws {
        XCTAssertThrowsError(try V2ClockAlarmTools.date(arguments: args(#"{"day":"2026-10-26","time":"16:30"}"#), now: now, timeZone: zone))
        let date = try V2ClockAlarmTools.date(arguments: args(#"{"day":"2026-10-26","time":"07:00"}"#), now: now, timeZone: zone)
        XCTAssertEqual(V2ClockAlarmTools.time(date, timeZone: zone), "07:00")
    }
    func testURLCarriesEscapedDataAndDistinctCallbacks() throws {
        let url = try V2ClockAlarmTools.runURL(time: "16:05", title: "喝水 & 休息 #1", token: "token-test")
        let q = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(url.scheme, "shortcuts")
        let data = try XCTUnwrap(q.first { $0.name == "text" }?.value?.data(using: .utf8))
        let payload = try JSONDecoder().decode([String: String].self, from: data)
        XCTAssertEqual(payload["title"], "喝水 & 休息 #1")
        XCTAssertEqual(payload["receipt"], "TT_CLOCK_CREATED_V1:token-test")
        XCTAssertTrue(q.first { $0.name == "x-success" }!.value!.contains("/success?token=token-test"))
        XCTAssertTrue(q.first { $0.name == "x-cancel" }!.value!.contains("/cancel?token=token-test"))
    }
}
