import XCTest
import ToughTrialV2Core
@testable import ToughTrial

@MainActor
final class V2ClockAlarmServiceTests: XCTestCase {
    func call() -> V2AgentToolCall { .init(toolID: V2ClockAlarmTools.createID, argumentsJSON: Data(#"{"minutesFromNow":5,"title":"合成时钟测试"}"#.utf8)) }
    func context(intent: V2ToolIntent = .explicitWrite) -> V2ToolExecutionContext {
        .init(traceID: "clock-test", assistantRequestID: UUID().uuidString, callOrdinal: 0,
            toolID: V2ClockAlarmTools.createID, submittedText: "五分钟后设闹钟", intent: intent)
    }
    func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("clock.json") }
    func callback(_ run: URL, status: String = "success", valid: Bool = true) -> URL {
        let q = URLComponents(url: run, resolvingAgainstBaseURL: false)!.queryItems!
        var c = URLComponents(string: q.first { $0.name == "x-" + status }!.value!)!
        if status == "success" {
            let token = c.queryItems!.first { $0.name == "token" }!.value!
            c.queryItems!.append(.init(name: "result", value: valid ? "TT_CLOCK_CREATED_V1:" + token : "wrong"))
        }
        return c.url!
    }
    func testSuccessReceiptRetryAndReopenNeverLaunchTwice() async throws {
        let path = file(); var launches = 0; var service: V2ClockAlarmService!
        service = .init(fileURL: path, available: true, open: { url in
            launches += 1; service.handle(self.callback(url)); return true
        })
        let c = context(); let result = try await service.execute(call(), context: c, requiresConfirmation: false)
        XCTAssertEqual(result.state, .applied); XCTAssertFalse(result.canUndo)
        XCTAssertFalse(result.summary.contains("正在响铃"))
        let reopened = V2ClockAlarmService(fileURL: path, available: true, open: { _ in launches += 1; return true })
        let again = try await reopened.execute(call(), context: c, requiresConfirmation: false)
        XCTAssertEqual(again, result); XCTAssertEqual(launches, 1)
    }
    func testNoReceiptAndReopenNeverReplay() async throws {
        let path = file(); var launches = 0
        let service = V2ClockAlarmService(fileURL: path, available: true, timeout: .milliseconds(10), open: { _ in launches += 1; return true })
        let c = context(); let result = try await service.execute(call(), context: c, requiresConfirmation: false)
        XCTAssertEqual(result.state, .blocked)
        let reopened = V2ClockAlarmService(fileURL: path, available: true, open: { _ in launches += 1; return true })
        let again = try await reopened.execute(call(), context: c, requiresConfirmation: false)
        XCTAssertEqual(again.state, .blocked); XCTAssertEqual(launches, 1)
    }
    func testStrictConfirmationAndDiscussionDoNotLaunch() async throws {
        var launches = 0; var service: V2ClockAlarmService!
        service = .init(fileURL: file(), available: true, open: { url in launches += 1; service.handle(self.callback(url)); return true })
        let discussion = try await service.execute(call(), context: context(intent: .discussion), requiresConfirmation: false)
        XCTAssertEqual(discussion.state, .blocked)
        let pending = try await service.execute(call(), context: context(), requiresConfirmation: true)
        XCTAssertEqual(pending.state, .pendingConfirmation); XCTAssertEqual(launches, 0)
        let applied = try await service.confirm(pending)
        XCTAssertEqual(applied.state, .applied); XCTAssertEqual(launches, 1)
    }
    func testCancelErrorAndInvalidReceiptCannotClaimCreation() async throws {
        for (status, valid, expected) in [("cancel", true, V2ToolExecutionState.cancelled), ("error", true, .failed), ("success", false, .blocked)] {
            var service: V2ClockAlarmService!
            service = .init(fileURL: file(), available: true, open: { url in service.handle(self.callback(url, status: status, valid: valid)); return true })
            let result = try await service.execute(call(), context: context(), requiresConfirmation: false)
            XCTAssertEqual(result.state, expected)
        }
    }
    func testOpenFailureAndUnsupportedDevice() async throws {
        let service = V2ClockAlarmService(fileURL: file(), available: true, open: { _ in false })
        let result = try await service.execute(call(), context: context(), requiresConfirmation: false)
        XCTAssertEqual(result.state, .failed)
        let unsupported = V2ClockAlarmService(fileURL: file(), available: false, open: { _ in XCTFail(); return true })
        let blocked = try await unsupported.execute(call(), context: context(), requiresConfirmation: false)
        XCTAssertEqual(blocked.state, .blocked)
    }
}
