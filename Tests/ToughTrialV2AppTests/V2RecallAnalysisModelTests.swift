import XCTest
import ToughTrialV2Core
@testable import ToughTrial

@MainActor
final class V2RecallAnalysisModelTests: XCTestCase {
    func testCancellationDiscardsLateResponseAndRetrySucceeds() async throws {
        let engine = V2Engine()
        _ = try engine.saveRecallEntry(date: Date(), text: "合成记录")
        let input = V2RecallAnalysisInput(evidence: engine.recallEvidence(date: Date()))
        let model = V2RecallAnalysisModel()
        model.generate(input: input, client: TestClient(delay: true, fails: false))
        XCTAssertTrue(model.isLoading)
        model.cancel()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.result)
        XCTAssertFalse(model.isLoading)
        model.generate(input: input, client: TestClient(delay: false, fails: true))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(model.error)
        model.generate(input: input, client: TestClient(delay: false, fails: false))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(model.result)
        XCTAssertNil(model.error)
        model.cancel()
        XCTAssertNil(model.input)
        XCTAssertNil(model.result)
    }
}

private struct TestClient: V2AgentClient {
    let delay: Bool
    let fails: Bool
    var providerLabel: String { "fixture" }
    func respond(_ request: V2AgentRequest) async throws -> V2AgentModelResult {
        if delay { try? await Task.sleep(for: .milliseconds(50)) }
        if fails { throw V2AgentClientError.missingOutput }
        return .init(action: .answer(text: "{\"observations\":[{\"text\":\"记录范围有限\",\"sourceIDs\":[\"coverage\"]}],\"suggestions\":[]}"), providerLabel: providerLabel, model: "fixture")
    }
}
