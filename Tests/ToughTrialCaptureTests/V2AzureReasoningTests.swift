import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2AzureReasoningTests: XCTestCase {
    private let endpoint = URL(string: "https://example.openai.azure.com/openai/v1/chat/completions")!

    func testVerifiedDeploymentSupportsMediumAndHighWithoutLegacyTokenField() throws {
        let capability = V2AIThinking.capability(for: endpoint, model: "gpt-latest")
        XCTAssertEqual(capability.options, [.automatic, .medium, .high])
        for effort in [V2AIThinking.medium, .high] {
            let body = try V2OpenAIRequestCompatibility.makeBody(
                ["model": "gpt-latest", "max_tokens": 2048], endpoint: endpoint, model: "gpt-latest", thinking: effort)
            XCTAssertEqual(body["reasoning_effort"] as? String, effort.rawValue)
            XCTAssertEqual(body["max_completion_tokens"] as? Int, 32_768)
            XCTAssertNil(body["max_tokens"])
            XCTAssertEqual(body["store"] as? Bool, false)
            XCTAssertNil(body["thinking"])
        }
    }

    func testAutomaticAzureRequestAlsoUsesCompatibleTokenBudget() throws {
        let body = try V2OpenAIRequestCompatibility.makeBody(
            ["max_tokens": 4096], endpoint: endpoint, model: "gpt-latest", thinking: .automatic)
        XCTAssertEqual(body["max_completion_tokens"] as? Int, 8192)
        XCTAssertNil(body["max_tokens"])
        XCTAssertNil(body["reasoning_effort"])
    }

    func testUnknownDeploymentAndLookalikeHostDoNotAcquireCapabilities() {
        for (url, model) in [
            (endpoint, "unverified-deployment"),
            (URL(string: "https://example.openai.azure.com.invalid/openai/v1/chat/completions")!, "gpt-latest"),
            (URL(string: "https://example.openai.azure.com/other/chat/completions")!, "gpt-latest"),
        ] {
            XCTAssertEqual(V2AIThinking.capability(for: url, model: model).options, [.automatic])
            XCTAssertThrowsError(try V2AIThinking.wireFields(for: url, model: model, selection: .medium))
        }
    }
}
