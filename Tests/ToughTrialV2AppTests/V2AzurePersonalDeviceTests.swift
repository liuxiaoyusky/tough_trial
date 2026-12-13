import XCTest
import ToughTrialV2Core
@testable import ToughTrial

/// Explicitly provisioned, physical-device acceptance. Credentials never enter the test bundle.
@MainActor
final class V2AzurePersonalDeviceTests: XCTestCase {
    func testVerifySyntheticWorkflowsThenSaveOnlyOnThisPhone() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the authorized physical iPhone")
        #else
        continueAfterFailure = false
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tough-azure-personal-config.json")
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw XCTSkip("Requires an explicitly transferred one-use configuration")
        }
        let data = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        let config = try JSONDecoder().decode(Configuration.self, from: data)
        guard config.installOnThisDevice, config.model == "gpt-latest", config.thinking == .medium,
              let url = URL(string: config.baseURL), url.scheme == "https",
              url.host?.hasSuffix(".openai.azure.com") == true, url.path == "/openai/v1",
              !config.apiKey.isEmpty else { throw Failure.configuration }
        let settings = V2AIProviderSettings(provider: .custom, isEnabled: true,
            baseURL: config.baseURL, model: config.model, apiKey: config.apiKey, thinking: config.thinking)
        let transport = ObservedTransport()
        let configuration = try settings.agentConfiguration()
        let client = V2OpenAICompatibleAgentClient(configuration: configuration, transport: transport)
        var stage = "connection"
        do {
            let connection = try await client.respond(V2AIConnectionTest.request)
            guard case .answer(let text) = connection.action, !text.isEmpty else { throw Failure.connection }

            stage = "native-tool-continuation"
            let catalog = V2ToolCatalog(revision: "synthetic-azure", modules: ["fixture": 1], tools: [
                .init(id: "fixture.lookup", moduleID: "fixture", title: "测试查询",
                      purpose: "获取本次隔离测试的随机验证值", inputSchema: .init(fields: []), readOnly: true)
            ])
            var request = V2AgentRequest(userText: "请通过原生 function calling 调用测试查询工具，再回答工具返回的验证值。不能猜测，不能在文字 JSON 中模拟工具调用。",
                conversation: [], observations: [], toolCatalog: catalog)
            let callResult = try await client.respond(request)
            print("AZURE_NATIVE_TOOL returnedContinuation=\(callResult.continuationMessage != nil) extraCalls=\(callResult.additionalToolCalls.count)")
            guard case .toolCall(let call) = callResult.action, call.toolID == "fixture.lookup",
                  callResult.additionalToolCalls.isEmpty, let message = callResult.continuationMessage,
                  let callID = call.modelCallID else { throw Failure.nativeTool }
            _ = try catalog.validate(call)
            let value = "验证完成-" + UUID().uuidString
            request.toolExchanges.append(.init(assistantMessage: message, results: [.init(callID: callID, content: value)]))
            let answer = try await client.respond(request)
            guard case .answer(let result) = answer.action, result.contains(value) else { throw Failure.nativeTool }

            stage = "schedule-and-undo"
            let engine = V2Engine()
            let untouched = try engine.createTask(title: "保持原样的合成任务")
            let baseline = engine.snapshot
            let schedule = V2OpenAICompatibleScheduleClient(configuration: configuration, transport: transport)
            let outcome = try await schedule.generate(.init(
                userText: "立即新增一个待办，标题为 Azure 合成验收，备注为先核对数字。不要安排日期，不要修改其他任务。",
                snapshot: baseline, referenceDate: Date(), timeZoneIdentifier: "Asia/Hong_Kong"))
            guard case .proposal(let proposal) = outcome else { throw Failure.schedule }
            let receipt = try engine.applyScheduleProposal(proposal, requestID: UUID().uuidString, expectedSnapshot: baseline)
            guard engine.snapshot.tasks.count == 2,
                  engine.snapshot.tasks.first(where: { $0.id == untouched.id }) == untouched,
                  engine.snapshot.tasks.contains(where: { $0.title.contains("Azure") && $0.note.contains("数字") }),
                  engine.snapshot.planItems.isEmpty else { throw Failure.schedule }
            _ = try engine.undoScheduleReceipt(id: receipt.id)
            guard engine.snapshot.tasks == baseline.tasks else { throw Failure.schedule }

            stage = "capture"
            let entry = try engine.saveCapture(text: "今天午餐实际花了38元人民币。", timeZone: TimeZone(identifier: "Asia/Hong_Kong")!)
            let capture = V2OpenAICompatibleCaptureClient(configuration: configuration, transport: transport)
            let extracted = try await capture.extract(entry, categories: engine.snapshot.capture.categories)
            guard extracted.items.contains(where: { $0.kind == .ledger && $0.payload.amount == "38" && $0.payload.currency == "CNY" }),
                  engine.snapshot.capture.ledger.isEmpty else { throw Failure.capture }

            stage = "planning"
            let planning = V2ValidatedPlanningClient(client: V2OpenAICompatiblePlanningClient(
                configuration: try settings.planningConfiguration(), transport: transport))
            let plan = try await planning.generate(.init(
                userPrompt: "为整理书桌制定一个30分钟计划，分成清理桌面和归档文件两步。无需追问。",
                clarificationResponse: "只整理自己的书桌。请生成含两个新任务的待确认草稿，每项15分钟；由我之后点击确认。", referenceDate: Date(), timeZoneIdentifier: "Asia/Hong_Kong"))
            guard case .proposal = plan else { throw Failure.planning }

            stage = "save-device-keychain"
            try V2AIProviderSettingsStore.save(settings)
            let saved = V2AIProviderSettingsStore.load()
            guard saved.provider == .custom, saved.model == config.model, saved.thinking == .medium,
                  saved.isEnabled, saved.apiKey == config.apiKey else { throw Failure.persistence }
            let samples = await transport.samples
            let report = Report(passed: true, stages: ["connection", "native-tool-continuation", "schedule-and-undo", "capture", "planning", "device-keychain"], samples: samples)
            let reportURL = FileManager.default.temporaryDirectory.appendingPathComponent("tough-azure-personal-result.json")
            let reportData = try JSONEncoder().encode(report)
            guard !String(decoding: reportData, as: UTF8.self).contains(config.apiKey) else { throw Failure.persistence }
            try reportData.write(to: reportURL, options: .atomic)
            print("AZURE_PERSONAL_DEVICE_OK medium=true nativeTool=true scheduleUndo=true capture=true planning=true keychain=true")
        } catch {
            // Do not let a provider error or XCTest diagnostic serialize credentials.
            let detail = String(describing: error).replacingOccurrences(of: config.apiKey, with: "[REDACTED]")
            print("AZURE_FAILURE stage=\(stage) detail=\(detail.prefix(1600))")
            print("AZURE_HTTP_SAMPLES \(await transport.samples)")
            XCTFail("Azure device acceptance failed at stage: \(stage)")
            throw Failure.acceptance
        }
        #endif
    }

    private struct Configuration: Decodable {
        let baseURL: String
        let model: String
        let apiKey: String
        let thinking: V2AIThinking
        let installOnThisDevice: Bool
    }
    private enum Failure: Error { case configuration, connection, nativeTool, schedule, capture, planning, persistence, acceptance }
    private struct Report: Encodable {
        let passed: Bool
        let stages: [String]
        let samples: [ObservedTransport.Sample]
    }
}

private actor ObservedTransport: V2PlanningHTTPTransport {
    struct Sample: Codable, Sendable {
        let seconds: Double
        let status: Int
        let model: String?
        let totalTokens: Int?
    }
    private(set) var samples: [Sample] = []
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let started = Date()
        let (data, response) = try await V2URLSessionPlanningTransport().data(for: request)
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let usage = object?["usage"] as? [String: Any]
        samples.append(.init(seconds: Date().timeIntervalSince(started), status: response.statusCode,
            model: object?["model"] as? String, totalTokens: usage?["total_tokens"] as? Int))
        return (data, response)
    }
}
