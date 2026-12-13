import Foundation

/// Azure reasoning + tools require Responses. Keep the existing host action validation.
enum V2AzureResponsesAdapter {
    static func requestBody(chat: [String: Any], exchanges: [V2AgentToolExchange]) throws -> [String: Any] {
        guard let model = chat["model"] as? String, let budget = chat["max_completion_tokens"] as? Int else {
            throw V2AgentClientError.invalidConfiguration("Azure 请求缺少模型或输出预算")
        }
        var input = chat["messages"] as? [[String: Any]] ?? []
        for exchange in exchanges {
            guard let continuation = try JSONSerialization.jsonObject(with: exchange.assistantMessage) as? [String: Any],
                  let output = continuation["azure_responses_output"] as? [[String: Any]] else {
                throw V2AgentClientError.invalidOutput("Azure 工具续传结构无效")
            }
            input += output
            input += exchange.results.map { ["type": "function_call_output", "call_id": $0.callID, "output": $0.content] }
        }
        var body: [String: Any] = [
            "model": model, "input": input, "store": false, "stream": false,
            "max_output_tokens": budget,
            "text": ["format": ["type": "json_object"]],
            "include": ["reasoning.encrypted_content"],
        ]
        if let effort = chat["reasoning_effort"] { body["reasoning"] = ["effort": effort] }
        if let tools = chat["tools"] as? [[String: Any]] {
            body["tools"] = tools.compactMap { tool -> [String: Any]? in
                guard var function = tool["function"] as? [String: Any] else { return nil }
                function["type"] = "function"
                // Our tool schemas intentionally distinguish optional fields.
                function["strict"] = false
                return function
            }
            body["parallel_tool_calls"] = false
        }
        return body
    }

    static func chatResponse(_ data: Data) throws -> (data: Data, continuation: Data) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["status"] as? String == "completed",
              let output = root["output"] as? [[String: Any]] else {
            throw V2AgentClientError.invalidOutput("Azure 响应尚未完成或结构无效")
        }
        var calls: [[String: Any]] = []
        var texts: [String] = []
        var refusal: String?
        for item in output {
            switch item["type"] as? String {
            case "function_call":
                guard let id = item["call_id"] as? String, !id.isEmpty,
                      let name = item["name"] as? String,
                      let arguments = item["arguments"] as? String else {
                    throw V2AgentClientError.invalidOutput("Azure 工具调用结构无效")
                }
                calls.append(["id": id, "type": "function", "function": ["name": name, "arguments": arguments]])
            case "message":
                for content in item["content"] as? [[String: Any]] ?? [] {
                    if content["type"] as? String == "output_text", let text = content["text"] as? String { texts.append(text) }
                    if content["type"] as? String == "refusal" { refusal = content["refusal"] as? String }
                }
            default: break // Reasoning stays solely in the ephemeral continuation.
            }
        }
        var message: [String: Any] = ["role": "assistant", "content": texts.joined()]
        if !calls.isEmpty { message["tool_calls"] = calls }
        if let refusal { message["refusal"] = refusal }
        var envelope: [String: Any] = ["choices": [["message": message]]]
        envelope["id"] = root["id"]
        if let usage = root["usage"] as? [String: Any] {
            var mapped: [String: Any] = [:]
            mapped["prompt_tokens"] = usage["input_tokens"]
            mapped["completion_tokens"] = usage["output_tokens"]
            mapped["total_tokens"] = usage["total_tokens"]
            envelope["usage"] = mapped
        }
        return (try JSONSerialization.data(withJSONObject: envelope),
                try JSONSerialization.data(withJSONObject: ["azure_responses_output": output]))
    }
}
