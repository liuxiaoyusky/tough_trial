import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2AzureResponsesTests: XCTestCase {
    private let client = V2OpenAICompatibleAgentClient(configuration: .init(
        endpoint: URL(string: "https://example.openai.azure.com/openai/v1/chat/completions")!,
        apiKey: "test-fixture-key", model: "gpt-latest", thinking: .medium))
    private let catalog = V2ToolCatalog(revision: "test", modules: ["fixture": 1], tools: [
        .init(id: "fixture.lookup", moduleID: "fixture", title: "Lookup", purpose: "Lookup synthetic data",
              inputSchema: .init(fields: [.init(id: "query", label: "Query", type: .text, required: false)]), readOnly: true)
    ])

    func testReasoningToolsUseStatelessResponsesAndRoundTripEncryptedContinuation() throws {
        let first = try client.makeURLRequest(for: .init(userText: "lookup", conversation: [], observations: [], toolCatalog: catalog))
        XCTAssertEqual(first.url?.path, "/openai/v1/responses")
        let body = try object(XCTUnwrap(first.httpBody))
        XCTAssertEqual((body["reasoning"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertEqual(body["max_output_tokens"] as? Int, 32768)
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertNil(body["max_tokens"])
        XCTAssertNil(body["max_completion_tokens"])
        XCTAssertNil(body["messages"])
        XCTAssertNil(body["previous_response_id"])
        XCTAssertEqual(body["include"] as? [String], ["reasoning.encrypted_content"])
        let tool = try XCTUnwrap((body["tools"] as? [[String: Any]])?.first)
        XCTAssertEqual(tool["strict"] as? Bool, false)
        XCTAssertNil(tool["function"])
        XCTAssertFalse(String(decoding: first.httpBody!, as: UTF8.self).contains("test-fixture-key"))

        let name = try XCTUnwrap(tool["name"] as? String)
        let output: [[String: Any]] = [
            ["type": "reasoning", "id": "rs_1", "summary": [], "encrypted_content": "opaque-test-only"],
            ["type": "function_call", "id": "fc_1", "call_id": "call_1", "name": name, "arguments": "{}"]
        ]
        let result = try client.decodeResponse(response(output: output), catalog: catalog)
        guard case .toolCall(let call) = result.action else { return XCTFail("Expected native tool") }
        XCTAssertEqual(call.toolID, "fixture.lookup")
        XCTAssertEqual(call.modelCallID, "call_1")
        _ = try catalog.validate(call)
        let next = try client.makeURLRequest(for: .init(userText: "lookup", conversation: [], observations: [], toolCatalog: catalog,
            toolExchanges: [.init(assistantMessage: XCTUnwrap(result.continuationMessage), results: [.init(callID: "call_1", content: "verified-value")])]))
        let nextBody = try object(XCTUnwrap(next.httpBody))
        let input = try XCTUnwrap(nextBody["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 5)
        XCTAssertEqual(input[2]["encrypted_content"] as? String, "opaque-test-only")
        XCTAssertEqual(input[3]["call_id"] as? String, "call_1")
        XCTAssertEqual(input[4]["type"] as? String, "function_call_output")
        XCTAssertEqual(input[4]["output"] as? String, "verified-value")
        let answer = try client.decodeResponse(response(output: [
            ["type": "message", "content": [["type": "output_text", "text": "{\"action\":\"answer\",\"text\":\"verified-value\",\"query\":\"\",\"url\":\"\"}"]]]
        ]), catalog: catalog)
        XCTAssertEqual(answer.action, .answer(text: "verified-value"))
        XCTAssertEqual(answer.totalTokens, 42)
        XCTAssertNil(answer.continuationMessage)
    }

    func testRejectsIncompleteResponsesUnauthorizedToolsAndRepeatedCallIDs() throws {
        let name = try XCTUnwrap(((object(XCTUnwrap(client.makeURLRequest(for: .init(userText: "lookup", conversation: [], observations: [], toolCatalog: catalog)).httpBody)))["tools"] as? [[String: Any]])?.first?["name"] as? String)
        let valid: [String: Any] = ["type": "function_call", "call_id": "call_1", "name": name, "arguments": "{}"]
        XCTAssertThrowsError(try client.decodeResponse(response(output: [valid], status: "incomplete"), catalog: catalog))
        XCTAssertThrowsError(try client.decodeResponse(response(output: [valid, valid]), catalog: catalog))
        XCTAssertThrowsError(try client.decodeResponse(response(output: [["type": "function_call", "call_id": "call_1", "name": "unknown", "arguments": "{}"]]), catalog: catalog))
        XCTAssertThrowsError(try client.decodeResponse(response(output: [["type": "function_call", "name": name, "arguments": "{}"]]), catalog: catalog))
        XCTAssertThrowsError(try client.decodeResponse(response(output: [["type": "message", "content": [["type": "refusal", "refusal": "Cannot help"]]]]), catalog: catalog))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func response(output: [[String: Any]], status: String = "completed") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["id": "resp_test", "status": status, "output": output,
            "usage": ["input_tokens": 30, "output_tokens": 12, "total_tokens": 42]])
    }
}
