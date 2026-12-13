import XCTest
import ToughTrialV2Core
#if os(macOS)
@testable import ToughTrialMac
#else
@testable import ToughTrial
#endif

@MainActor
final class V2TranscriptionAssistantTests: XCTestCase {
    func testAssistantCatalogCanReadTranscriptionLibrary() throws {
        let app = V2AppStore(engine: V2Engine())
        let catalog = try app.makeAssistantDependencies().toolCatalog()
        XCTAssertNotNil(catalog.tool("core.transcription.search"))
        XCTAssertNotNil(catalog.tool("core.transcription.read"))
    }
}

extension V2TranscriptionAssistantTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("assistant-transcription-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func result(_ tool: String, arguments: [String: Any] = [:], app: V2AppStore) async throws -> V2ToolExecutionResult {
        let call = V2AgentToolCall(toolID: tool, argumentsJSON: try JSONSerialization.data(withJSONObject: arguments))
        let context = V2ToolExecutionContext(traceID: "synthetic", assistantRequestID: UUID().uuidString,
            callOrdinal: 0, toolID: tool, submittedText: "查看本机转录", intent: .discussion)
        return try await app.makeAssistantDependencies().executeTool(call, context)
    }

    private func decode(_ result: V2ToolExecutionResult) throws -> V2TranscriptionAssistant.Result {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(V2TranscriptionAssistant.Result.self, from: Data(XCTUnwrap(result.observation).utf8))
    }

    func testLiveSavedRecordsAfterSessionCreationEditsAndDeletion() async throws {
        let folder = try directory()
        let app = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine(), transcriptionDirectory: folder)
        var requests: [V2AgentRequest] = []
        var script = [V2AgentAction]()
        var dependencies = app.makeAssistantDependencies()
        dependencies.providerStatus = { .init(isConfigured: true, providerLabel: "fixture", message: nil) }
        dependencies.modelSnapshot = {
            .init(identity: .init(key: "fixture", label: "fixture", model: "fixture"), respond: { request in
                requests.append(request)
                return .init(action: script.removeFirst(), providerLabel: "fixture", model: "fixture")
            }, generatePlan: { _, _, _ in throw V2AssistantTurnError.planUnavailable })
        }
        app.bindDynamicTools(to: &dependencies)
        let assistant = V2AssistantStore(dependencies: dependencies, persistence: .init(load: { .empty }, save: { _ in }))
        script = [.answer(text: "连接正常")]
        assistant.send("这是连接测试，本轮不要调用工具")
        await assistant.waitForCurrentTurn()
        let library = V2TranscriptionStore(directory: folder)
        var recording = V2TranscriptionRecord(title: "合成访谈", source: .video, mediaFileName: "never-read.mov",
            status: .complete, transcript: "来自视频的真实测试文字，与聊天文字不同。", summary: "合成摘要")
        try library.update(recording)
        script = [
            .toolCall(.init(toolID: "core.transcription.search", argumentsJSON: Data("{}".utf8))),
            .toolCall(.init(toolID: "core.transcription.read", argumentsJSON: try JSONSerialization.data(withJSONObject: ["recordReference": recording.id.uuidString]))),
            .answer(text: "已读取合成访谈")
        ]
        assistant.send("你能看到我最新转录的内容吗？请读取视频的逐字稿。")
        await assistant.waitForCurrentTurn()
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(assistant.selectedSession?.messages.last?.plainText, "已读取合成访谈")
        XCTAssertTrue(requests.last?.observations.last?.summary.contains(recording.transcript) == true)
        XCTAssertTrue(requests[1].context.attachmentSources?.isEmpty == true)
        XCTAssertFalse(requests[1].context.wireObject.description.contains(recording.transcript), "No eager transcript upload")
        XCTAssertTrue(requests[1].conversation.contains { $0.text.contains("本轮不要调用工具") })
        XCTAssertNotNil(requests[1].toolCatalog.tool("core.transcription.search"))

        recording.transcript = "编辑后最新文字"
        try library.update(recording)
        let edited = try await result("core.transcription.read", arguments: ["recordReference": recording.id.uuidString], app: app)
        XCTAssertEqual(try decode(edited).records.first?.transcript, recording.transcript)
        try library.delete(recording.id)
        let deleted = try await result("core.transcription.read", arguments: ["recordReference": recording.id.uuidString], app: app)
        XCTAssertTrue(try decode(deleted).records.isEmpty)
        XCTAssertTrue(deleted.summary.contains("已不存在"))
        XCTAssertTrue(app.engine.snapshot.toolOperations.isEmpty)
        XCTAssertTrue(app.engine.snapshot.tasks.isEmpty)
    }

    func testPartialProcessingReadDoesNotRunRecoveryOrLeakDiagnostics() async throws {
        let folder = try directory()
        let library = V2TranscriptionStore(directory: folder)
        let record = V2TranscriptionRecord(title: "合成处理中录音", source: .audio, mediaFileName: "private-path.m4a",
            status: .processing, transcript: "第一段已保存", errorMessage: "private-error", processingStage: .recognition,
            diagnosticDetails: "private-diagnostics")
        try library.update(record)
        let before = try Data(contentsOf: folder.appendingPathComponent("records.json"))
        let app = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine(), transcriptionDirectory: folder)
        let response = try await result("core.transcription.read", arguments: ["recordReference": record.id.uuidString], app: app)
        let read = try decode(response)
        XCTAssertEqual(read.records.first?.status, .processing)
        XCTAssertEqual(read.records.first?.partial, true)
        XCTAssertEqual(read.records.first?.stage, "语音识别")
        XCTAssertEqual(read.records.first?.transcript, record.transcript)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("records.json")), before)
        for secret in [record.mediaFileName, "private-error", "private-diagnostics", folder.path] {
            XCTAssertFalse(response.observation?.contains(secret) == true)
        }
        var failed = record; failed.status = .failed; try library.update(failed)
        let failedRead = try await result("core.transcription.read", arguments: ["recordReference": record.id.uuidString], app: app)
        XCTAssertEqual(try decode(failedRead).records.first?.status, .failed)
        XCTAssertEqual(try decode(failedRead).records.first?.transcript, record.transcript)
    }

    func testEmptyCorruptDisabledAndLegacySearchAreDistinct() async throws {
        let folder = try directory()
        let app = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine(), transcriptionDirectory: folder)
        let empty = try await result("core.transcription.search", app: app)
        XCTAssertEqual(empty.state, .applied)
        XCTAssertTrue(empty.summary.contains("暂无记录"))
        let library = V2TranscriptionStore(directory: folder)
        let record = V2TranscriptionRecord(title: "合成空稿", source: .video, mediaFileName: "unused.mov")
        try library.update(record)
        let draft = try await result("core.transcription.read", arguments: ["recordReference": record.title], app: app)
        XCTAssertTrue(draft.summary.contains("尚无已保存文字"))
        XCTAssertTrue(app.assistantLocalSearchSummary(query: "能看到我最新转录的内容吗").contains(record.id.uuidString))
        try Data("invalid-index".utf8).write(to: folder.appendingPathComponent("records.json"))
        let broken = try await result("core.transcription.search", app: app)
        XCTAssertEqual(broken.state, .failed)
        XCTAssertTrue(broken.summary.contains("读取失败"))
        XCTAssertFalse(broken.summary.contains("暂无记录"))
        XCTAssertTrue(app.assistantLocalSearchSummary(query: "最新转录").contains("读取失败"))
        let originalPreferences = app.engine.moduleRuntime.preferences
        defer { app.engine.moduleRuntime.update(preferences: originalPreferences) }
        var preferences = originalPreferences
        preferences.disabled.insert("core.transcription")
        app.engine.moduleRuntime.update(preferences: preferences)
        XCTAssertNil(try app.makeAssistantDependencies().toolCatalog().tool("core.transcription.search"))
        do {
            _ = try await result("core.transcription.search", app: app)
            XCTFail("Disabled module must not read")
        } catch { XCTAssertTrue(error is V2ToolSchemaError) }
        XCTAssertTrue(app.assistantLocalSearchSummary(query: "最新转录").contains("已停用"))
    }
}
