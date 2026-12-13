import XCTest
import ToughTrialV2Core
@testable import ToughTrial

/// Opt-in on the authorized physical phone. Credentials stay in its existing Keychain.
@MainActor
final class V2AzureReadOnlyDeviceTests: XCTestCase {
    private func settings() throws -> V2AIProviderSettings {
        #if targetEnvironment(simulator)
        throw XCTSkip("Physical device only")
        #else
        let env = ProcessInfo.processInfo.environment
        guard env["TOUGH_TRIAL_AZURE_READONLY_DEVICE"] == "1" else { throw XCTSkip("Requires explicit device opt-in") }
        XCTAssertNotEqual(env["TOUGH_TRIAL_UI_TESTING"], "1")
        XCTAssertNotEqual(env["TOUGH_TRIAL_UI_TEST_EMPTY"], "1")
        let value = V2AIProviderSettingsStore.load()
        guard value.isEnabled, value.provider == .custom, value.model == "gpt-latest",
              value.thinking == .medium, !value.apiKey.isEmpty else { throw Failure.configuration }
        return value
        #endif
    }

    private func realData() throws -> (URL, Data, V2AppSnapshot) {
        let url = try V2JSONSnapshotStore.defaultFileURL()
        let bytes = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        // Decode directly: no migration, fixture seeding or persistence is allowed in this test.
        return (url, bytes, try decoder.decode(V2AppSnapshot.self, from: bytes))
    }

    func testAzureSearchReadAndCite() async throws {
        continueAfterFailure = false
        let settings = try settings()
        XCTAssertTrue(V2PluginStore.shared.enabled("web"))
        let app = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine(), aiProviderSettings: settings)
        var dependencies = app.makeAssistantDependencies()
        dependencies.toolCatalog = { .empty }
        var searches = 0, reads = 0, readCharacters = 0
        var rejectedQuery = false, usedSiteOperator = false
        var model = try dependencies.modelSnapshot()
        let respond = model.respond
        model.respond = { request in
            let result = try await respond(request)
            if case .webSearch(let query) = result.action {
                rejectedQuery = V2AgentSafeSearchQuery(query) == nil
                usedSiteOperator = query.lowercased().contains("site:")
            }
            return result
        }
        dependencies.modelSnapshot = { model }
        let search = dependencies.webSearch, read = dependencies.webRead
        dependencies.webSearch = { query, limit in
            let value = try await search(query, limit)
            searches += 1
            return value
        }
        dependencies.webRead = { url, limit in
            let value = try await read(url, limit)
            reads += 1; readCharacters += value.count
            return value
        }
        let chat = V2AssistantStore(dependencies: dependencies,
            persistence: .init(load: { .empty }, save: { _ in }), initialWorkspace: .empty)
        XCTAssertTrue(chat.send("请联网搜索 Swift 官方文档，必须搜索后实际读取 swift.org 的一个文档页面，再简短说明该页内容并引用来源。必须完成 web_search 和 web_read，不能只给搜索摘要。只查询，不修改任何数据。"))
        await chat.waitForCurrentTurn()
        let session = try XCTUnwrap(chat.selectedSession)
        let trace = try XCTUnwrap(session.traces.last)
        let answer = try XCTUnwrap(session.messages.last)
        let sources = answer.parts.flatMap { part -> [V2WebSource] in
            if case .sources(let values) = part { return values }; return []
        }
        let succeeded = searches > 0 && reads > 0 && readCharacters > 100
            && trace.steps.contains { $0.tool == .webSearch && $0.status == .succeeded }
            && trace.steps.contains { $0.tool == .webRead && $0.status == .succeeded }
            && sources.contains { $0.url.host?.hasSuffix("swift.org") == true }
            && answer.status == .complete && !answer.plainText.isEmpty
        try report("web", values: ["passed": succeeded, "searches": searches, "reads": reads,
            "readCharacters": readCharacters, "sources": sources.count,
            "rejectedQuery": rejectedQuery, "usedSiteOperator": usedSiteOperator,
            "stepStatuses": trace.steps.map { $0.tool.rawValue + ":" + $0.status.rawValue },
            "errorCodes": trace.steps.compactMap { $0.error?.code.rawValue }])
        XCTAssertTrue(succeeded, "Actual search/read/source chain must complete; see sanitized stage report")
    }

    func testAzureReadsExistingLocalTasksWithoutWriting() async throws {
        continueAfterFailure = false
        let settings = try settings()
        let (url, bytes, snapshot) = try realData()
        let tasks = snapshot.tasks.filter { $0.status != .archived }
        guard !tasks.isEmpty else { throw Failure.noRealRecords }
        let engine = V2Engine(snapshot: snapshot, reconcileExecutions: false)
        let app = V2AppStore(engine: engine, memoryEngine: V2MemoryEngine(), aiProviderSettings: settings)
        var dependencies = app.makeAssistantDependencies()
        let originalCatalog = try dependencies.toolCatalog()
        let catalog = V2ToolCatalog(revision: originalCatalog.revision, modules: originalCatalog.modules,
            tools: originalCatalog.tools.filter { $0.readOnly && $0.id == "core.tasks.query" })
        XCTAssertFalse(catalog.tools.isEmpty)
        dependencies.toolCatalog = { catalog }
        dependencies.toolExecutorForSnapshot = nil
        let execute = dependencies.executeTool
        var queries = 0
        dependencies.executeTool = { call, context in
            _ = try catalog.validate(call)
            let result = try await execute(call, context)
            queries += 1
            return result
        }
        let chat = V2AssistantStore(dependencies: dependencies,
            persistence: .init(load: { .empty }, save: { _ in }), initialWorkspace: .empty)
        XCTAssertTrue(chat.send("请调用 core.tasks.query 查询 App 现有的最多3个任务（不筛选关键词），原样列出查询结果中的任务标题与状态。只读取，不创建、修改或保存任何原始记录。"))
        await chat.waitForCurrentTurn()
        let answer = try XCTUnwrap(chat.selectedSession?.messages.last)
        let foundRealTitle = tasks.contains { answer.plainText.contains($0.title) }
        let diskUnchanged = try Data(contentsOf: url) == bytes
        let unchanged = engine.snapshot == snapshot && diskUnchanged
        try report("local", values: ["passed": queries > 0 && foundRealTitle && unchanged && answer.status == .complete,
            "queries": queries, "foundRealTitle": foundRealTitle, "originalBytesUnchanged": unchanged, "recordCount": tasks.count])
        XCTAssertTrue(queries > 0 && foundRealTitle && unchanged && answer.status == .complete,
            "Real read-only query must return an existing title and preserve all records")
    }

    func testAzureRecallUsesExistingEvidenceWithoutWriting() async throws {
        continueAfterFailure = false
        let settings = try settings()
        let (url, bytes, snapshot) = try realData()
        let engine = V2Engine(snapshot: snapshot, reconcileExecutions: false)
        let candidates = snapshot.executionSegments.map(\.startAt)
            + snapshot.recallEntries.filter { !$0.text.isEmpty }.map(\.date)
        guard let day = candidates.filter({ $0 <= Date() }).max() else { throw Failure.noRealRecords }
        let input = V2RecallAnalysisInput(evidence: engine.recallEvidence(date: day))
        do {
            let result = try await V2RecallAnalysis.generate(input: input, client: settings.agentClient())
            let diskUnchanged = try Data(contentsOf: url) == bytes
            let unchanged = engine.snapshot == snapshot && diskUnchanged
            try report("recall", values: ["passed": unchanged, "day": input.day, "sources": input.sources.count,
                "observations": result.observations.count, "originalBytesUnchanged": unchanged])
            XCTAssertTrue(unchanged, "Recall analysis must never modify original records")
        } catch {
            try report("recall", values: ["passed": false, "stage": "generate-or-validate", "errorType": String(reflecting: type(of: error))])
            throw Failure.acceptance
        }
    }

    private func report(_ stage: String, values: [String: Any]) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("azure-readonly-\(stage).json")
        try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]).write(to: url, options: .atomic)
        print("AZURE_READONLY_STAGE \(stage) \(values["passed"] as? Bool == true ? "PASS" : "FAIL")")
    }
    private enum Failure: Error { case configuration, noRealRecords, acceptance }
}
