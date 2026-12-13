import XCTest
import ToughTrialV2Core
@testable import ToughTrial

@MainActor
final class V2AlarmServiceTests: XCTestCase {
    func service(_ system: AlarmSystemFixture, file: URL? = nil) -> V2AlarmService {
        V2AlarmService(fileURL: file ?? FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("alarms.json"), system: system)
    }
    func call(_ action: String = "create", reference: UUID? = nil, time: String = "08:00") throws -> V2AgentToolCall {
        var args = ["action": action]
        if action != "cancel" {
            args["title"] = "合成闹钟"; args["day"] = "2099-10-25"; args["time"] = time
        }
        if let reference { args["reference"] = reference.uuidString }
        return .init(toolID: V2AlarmTools.manageID, argumentsJSON: try JSONEncoder().encode(args))
    }
    func context(_ id: String = UUID().uuidString, intent: V2ToolIntent = .explicitWrite) -> V2ToolExecutionContext {
        .init(traceID: "trace", assistantRequestID: id, callOrdinal: 0, toolID: V2AlarmTools.manageID,
              submittedText: "2099年10月25日早上八点设闹钟", intent: intent)
    }
    func testCreateReadbackRetryAndReopenDoNotDuplicate() async throws {
        let system = AlarmSystemFixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("a.json")
        let store = service(system, file: file); let context = context(); let call = try call()
        let result = try await store.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(result.state, .applied); XCTAssertTrue(result.summary.contains("闹钟已设置"))
        XCTAssertEqual(system.schedules, 1); XCTAssertEqual(system.values.count, 1)
        let reopened = service(system, file: file)
        let again = try await reopened.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(again, result); XCTAssertEqual(system.schedules, 1)
        XCTAssertEqual(reopened.recover(requestID: context.assistantRequestID), [result])
        _ = try await reopened.undo(result)
        XCTAssertTrue(system.values.isEmpty)
        let undone = try await reopened.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(undone.state, .undone); XCTAssertEqual(system.schedules, 1)
    }
    func testDeniedPermissionFailureRetryAndReadbackMismatch() async throws {
        let system = AlarmSystemFixture(); system.denied = true
        let store = service(system); let context = context(); let call = try call()
        var result = try await store.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(result.state, .failed); XCTAssertTrue(system.values.isEmpty)
        system.denied = false; system.failSchedule = true
        result = try await store.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(result.state, .failed)
        system.failSchedule = false; system.dropWrite = true
        result = try await store.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(result.state, .failed); XCTAssertFalse(result.summary.contains("闹钟已设置"))
        system.dropWrite = false
        result = try await store.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(result.state, .applied); XCTAssertEqual(system.values.count, 1)
    }
    func testStrictConfirmationAndDiscussion() async throws {
        let system = AlarmSystemFixture(); let store = service(system)
        let blocked = try await store.execute(call(), context: context(intent: .discussion), requiresConfirmation: false)
        XCTAssertEqual(blocked.state, .blocked); XCTAssertEqual(system.authorizations, 0)
        let pending = try await store.execute(call(), context: context(), requiresConfirmation: true)
        XCTAssertEqual(pending.state, .pendingConfirmation); XCTAssertEqual(system.authorizations, 0)
        let applied = try await store.confirm(pending)
        XCTAssertEqual(applied.state, .applied); XCTAssertEqual(system.values.count, 1)
    }
    func testUpdateCancelUndoAndStaleUndoConflict() async throws {
        let system = AlarmSystemFixture(); let store = service(system)
        let created = try await store.execute(call(), context: context(), requiresConfirmation: false)
        let id = try XCTUnwrap(system.values.first?.id); let original = system.values.first?.date
        let updated = try await store.execute(call("update", reference: id, time: "09:30"), context: context(), requiresConfirmation: false)
        XCTAssertEqual(updated.state, .applied); XCTAssertEqual(system.values.count, 1)
        XCTAssertNotEqual(system.values.first?.date, original)
        do { _ = try await store.undo(created); XCTFail("Must not overwrite later update") } catch {}
        let cancelled = try await store.execute(call("cancel", reference: id), context: context(), requiresConfirmation: false)
        XCTAssertEqual(cancelled.state, .applied); XCTAssertTrue(system.values.isEmpty)
        _ = try await store.undo(cancelled); XCTAssertEqual(system.values.count, 1)
        _ = try await store.undo(updated); XCTAssertEqual(system.values.first?.date, original)
        _ = try await store.undo(created); XCTAssertTrue(system.values.isEmpty)
    }
    func testFinalJournalFailureRecoversWithoutDuplicateSystemAlarm() async throws {
        let system = AlarmSystemFixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("a.json")
        var saves = 0
        let store = V2AlarmService(fileURL: file, system: system) { data, url in
            saves += 1
            if saves == 3 { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        }
        let call = try call(); let context = context()
        let first = try await store.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(first.state, .failed); XCTAssertEqual(system.schedules, 1)
        let reopened = service(system, file: file)
        let retry = try await reopened.execute(call, context: context, requiresConfirmation: false)
        XCTAssertEqual(retry.state, .applied); XCTAssertEqual(system.schedules, 1)
        _ = try await reopened.undo(retry); XCTAssertTrue(system.values.isEmpty)
    }

    func testInterruptedSameTimeTitleUpdateReplaysAndRepeatedConfirmationDoesNotDuplicate() async throws {
        let system = AlarmSystemFixture(); let store = service(system)
        let pending = try await store.execute(call(), context: context(), requiresConfirmation: true)
        _ = try await store.confirm(pending); _ = try await store.confirm(pending)
        XCTAssertEqual(system.schedules, 1)
        let id = try XCTUnwrap(system.values.first?.id)
        let args = ["action": "update", "reference": id.uuidString, "title": "新标题", "day": "2099-10-25", "time": "08:00"]
        let update = V2AgentToolCall(toolID: V2AlarmTools.manageID, argumentsJSON: try JSONEncoder().encode(args))
        let context = context()
        system.failSchedule = true
        _ = try await store.execute(update, context: context, requiresConfirmation: false)
        system.failSchedule = false
        let retry = try await store.execute(update, context: context, requiresConfirmation: false)
        XCTAssertEqual(retry.state, .applied); XCTAssertEqual(system.schedules, 2)
        XCTAssertEqual(system.titles[id], "新标题")
        _ = try await store.undo(retry)
        XCTAssertEqual(system.titles[id], "合成闹钟")
    }

    func testStorageFailureAndUnsupportedNeverTouchSystem() async throws {
        let system = AlarmSystemFixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("broken".utf8).write(to: file)
        let store = service(system, file: file)
        do { _ = try await store.execute(call(), context: context(), requiresConfirmation: false); XCTFail() } catch {}
        XCTAssertEqual(system.schedules, 0)
        system.available = false
        let result = try await store.execute(call(), context: context(), requiresConfirmation: false)
        XCTAssertEqual(result.state, .blocked)
    }
}

@MainActor
final class AlarmSystemFixture: V2AlarmSystem {
    var available = true
    var denied = false
    var failSchedule = false
    var dropWrite = false
    var values: [V2DeviceAlarm] = []
    var authorizations = 0
    var schedules = 0
    var titles: [UUID: String] = [:]
    func authorize() async throws {
        authorizations += 1
        if denied { throw V2AlarmTools.ValidationError("闹钟权限未开启") }
    }
    func alarms() throws -> [V2DeviceAlarm] { values }
    func schedule(id: UUID, title: String, date: Date) async throws {
        if failSchedule { throw V2AlarmTools.ValidationError("系统写入失败") }
        schedules += 1
        if !dropWrite {
            titles[id] = title
            values.removeAll { $0.id == id }; values.append(.init(id: id, date: date, isAlerting: false))
        }
    }
    func cancel(id: UUID) throws { values.removeAll { $0.id == id } }
}
