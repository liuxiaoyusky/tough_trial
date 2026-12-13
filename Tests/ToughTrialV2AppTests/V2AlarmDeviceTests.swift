import XCTest
import ToughTrialV2Core
@testable import ToughTrial

/// Explicit live check: synthetic chat, isolated journal, and only its own alarm is cleaned up.
@MainActor
final class V2AlarmDeviceTests: XCTestCase {
    func testRealProviderCreatesUpdatesAndCancelsSystemAlarm() async throws {
        let flag = FileManager.default.temporaryDirectory.appendingPathComponent("alarm-live.flag")
        guard FileManager.default.fileExists(atPath: flag.path) else { throw XCTSkip("Requires explicit real-device alarm check") }
        try FileManager.default.removeItem(at: flag)
        let settings = V2AIProviderSettingsStore.load()
        let client = try settings.agentClient()
        let engine = V2Engine()
        let app = V2AppStore(engine: engine, memoryEngine: V2MemoryEngine(), aiProviderSettings: settings)
        let native = V2NativeAlarmSystem()
        let journal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("alarm.json")
        app.alarmService = V2AlarmService(fileURL: journal, system: native)
        var dependencies = app.makeAssistantDependencies()
        let model = V2AssistantModelSnapshot(identity: .init(key: "live-alarm", label: client.providerLabel, model: settings.model),
            respond: { try await client.respond($0) },
            generatePlan: { _, _, _ in throw V2AssistantTurnError.planUnavailable },
            generateSchedule: { _ in throw V2AssistantTurnError.scheduleUnavailable })
        dependencies.modelSnapshot = { model }
        dependencies.selectedModelSnapshot = { _ in model }
        dependencies.providerStatus = { .init(isConfigured: true, providerLabel: client.providerLabel, message: nil) }
        dependencies.toolExecutorForSnapshot = nil
        let chat = V2AssistantStore(dependencies: dependencies, persistence: .init(load: { .empty }, save: { _ in }))
        let oldStrict = V2ScheduleSettings.defaults.object(forKey: "schedule.requiresConfirmation")
        V2ScheduleSettings.defaults.set(false, forKey: "schedule.requiresConfirmation")
        var ownedID: UUID?
        defer {
            if let ownedID { try? native.cancel(id: ownedID) }
            if let oldStrict { V2ScheduleSettings.defaults.set(oldStrict, forKey: "schedule.requiresConfirmation") }
            else { V2ScheduleSettings.defaults.removeObject(forKey: "schedule.requiresConfirmation") }
        }
        func lastResult() throws -> V2ToolExecutionResult {
            let message = try XCTUnwrap(chat.selectedSession?.messages.last)
            print("LIVE_ALARM_REPLY \(message.plainText)")
            return try XCTUnwrap(message.parts.compactMap { part -> V2ToolExecutionResult? in
                if case .tool(let result) = part, result.toolID == V2AlarmTools.manageID { return result }
                return nil
            }.last)
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let target = formatter.string(from: Date().addingTimeInterval(600))
        chat.send("请设置一个真正响铃的闹钟，时间是 \(target)，名称是合成闹钟测试。只设闹钟，不建任务。")
        await chat.waitForCurrentTurn()
        let created = try lastResult(); XCTAssertEqual(created.state, .applied)
        let records = try JSONDecoder().decode(V2AlarmService.Journal.self, from: Data(contentsOf: journal)).records
        ownedID = try XCTUnwrap(records.first?.id)
        XCTAssertTrue(try native.alarms().contains { $0.id == ownedID })
        XCTAssertFalse(chat.selectedSession!.messages.last!.plainText.contains("确认后执行"))
        let updatedTime = formatter.string(from: Date().addingTimeInterval(1200))
        chat.send("把刚才的合成闹钟测试改到 \(updatedTime)，不要新增。")
        await chat.waitForCurrentTurn()
        XCTAssertEqual(try lastResult().state, .applied)
        let updated = try XCTUnwrap(native.alarms().first { $0.id == ownedID })
        XCTAssertEqual(updated.date.map(formatter.string), updatedTime)
        chat.send("取消刚才的合成闹钟测试闹钟。")
        await chat.waitForCurrentTurn()
        XCTAssertEqual(try lastResult().state, .applied)
        XCTAssertFalse(try native.alarms().contains { $0.id == ownedID })
        XCTAssertTrue(engine.snapshot.tasks.isEmpty)
        print("LIVE_ALARM_VERIFIED create=true update=true cancel=true tasks=0 model=\(settings.model)")
    }
}
