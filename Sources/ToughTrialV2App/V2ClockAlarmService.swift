import Foundation
import ToughTrialV2Core
#if os(iOS)
import UIKit
#endif

/// Clock is owned by Shortcuts. A durable launch marker prevents retries from
/// creating duplicates when the external app finishes without a callback.
@MainActor
final class V2ClockAlarmService {
    struct Operation: Codable {
        var call: V2AgentToolCall
        var result: V2ToolExecutionResult
        var date: Date
        var timeZoneID: String
        var title: String
        var token: String
        var launched = false
        var finished = false
    }
    private let fileURL: URL
    private let open: @MainActor (URL) async -> Bool
    private let available: Bool
    private let timeout: Duration
    private var waiter: (String, CheckedContinuation<V2ToolExecutionResult, Never>)?

    init(fileURL: URL, available: Bool? = nil, timeout: Duration = .seconds(120), open: (@MainActor (URL) async -> Bool)? = nil) {
        self.fileURL = fileURL; self.timeout = timeout
        #if os(iOS)
        self.available = available ?? true
        self.open = open ?? { await UIApplication.shared.open($0) }
        #else
        self.available = available ?? false
        self.open = open ?? { _ in false }
        #endif
    }
    private func load() throws -> [Operation] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        return try JSONDecoder().decode([Operation].self, from: Data(contentsOf: fileURL))
    }
    private func save(_ operation: Operation) throws {
        var all = try load()
        if let i = all.firstIndex(where: { $0.result.id == operation.result.id }) { all[i] = operation } else { all.append(operation) }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: fileURL, options: .atomic)
    }
    private func result(_ op: Operation, _ state: V2ToolExecutionState, _ summary: String) -> V2ToolExecutionResult {
        let r = op.result
        return .init(toolID: r.toolID, state: state, operationID: r.operationID, idempotencyKey: r.idempotencyKey,
            summary: summary, traceID: r.traceID, assistantRequestID: r.assistantRequestID, callOrdinal: r.callOrdinal,
            argumentsJSON: r.argumentsJSON, modelCallID: r.modelCallID, submittedText: r.submittedText, observation: summary)
    }
    private func description(_ op: Operation) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.timeZone = TimeZone(identifier: op.timeZoneID); f.dateFormat = "M月d日 HH:mm"
        return "\(f.string(from: op.date)) · \(op.title)"
    }
    private func unknown(_ op: Operation) -> V2ToolExecutionResult {
        result(op, .blocked, "尚未收到时钟创建回执。请先到 iPhone「时钟 → 闹钟」核对「\(description(op))」。为避免重复，重试不会再次创建。")
    }
    func recover(requestID: String) -> [V2ToolExecutionResult] {
        ((try? load()) ?? []).filter { $0.result.assistantRequestID == requestID }.map { $0.launched && !$0.finished ? unknown($0) : $0.result }
    }
    func execute(_ call: V2AgentToolCall, context: V2ToolExecutionContext, requiresConfirmation: Bool,
                 now: Date = Date(), timeZone: TimeZone = .current) async throws -> V2ToolExecutionResult {
        func response(_ state: V2ToolExecutionState, _ text: String) -> V2ToolExecutionResult {
            V2ToolExecutionResult(toolID: call.toolID, state: state, operationID: context.operationID,
                idempotencyKey: context.idempotencyKey, summary: text).bound(to: call, context: context)
        }
        guard available else { return response(.blocked, "请在 iPhone 助手中设置时钟闹钟。") }
        guard context.intent == .explicitWrite else { return response(.blocked, "没有明确的设置闹钟请求，未创建闹钟。") }
        if let old = try load().first(where: { $0.result.id == context.operationID }) {
            guard old.call.argumentsJSON == call.argumentsJSON else { return response(.conflict, "这项请求的内容已改变，请重新说明闹钟时间。") }
            if old.launched { return old.finished ? old.result : unknown(old) }
            if !(requiresConfirmation || context.requiresReview) || context.confirmation == .human { return try await launch(old) }
            return old.result
        }
        let args = try V2ToolArguments.parse(call.argumentsJSON, using: V2ClockAlarmTools.descriptor.inputSchema)
        let date: Date
        do { date = try V2ClockAlarmTools.date(arguments: args, now: now, timeZone: timeZone) }
        catch { return response(.needsInformation, error.localizedDescription) }
        let title = args.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
        var op = Operation(call: call, result: response(.pendingConfirmation, ""), date: date, timeZoneID: timeZone.identifier,
            title: title?.isEmpty == false ? title! : "助手闹钟", token: UUID().uuidString)
        op.result = result(op, .pendingConfirmation, "将在 iPhone 时钟创建：" + description(op))
        try save(op)
        if (requiresConfirmation || context.requiresReview), context.confirmation != .human { return op.result }
        return try await launch(op)
    }
    func confirm(_ value: V2ToolExecutionResult) async throws -> V2ToolExecutionResult {
        guard let op = try load().first(where: { $0.result.id == value.id }) else { throw V2AssistantTurnError.toolUnavailable }
        if op.launched { return op.finished ? op.result : unknown(op) }
        return try await launch(op)
    }
    private func launch(_ value: Operation) async throws -> V2ToolExecutionResult {
        guard waiter == nil else { return result(value, .blocked, "上一项时钟操作尚未返回，请先完成它。") }
        guard value.date > Date() else { return result(value, .needsInformation, "原定时间已过去，请重新给出时间；未创建闹钟。") }
        try Task.checkCancellation()
        var op = value; op.launched = true; op.result = unknown(op); try save(op)
        let url = try V2ClockAlarmTools.runURL(time: V2ClockAlarmTools.time(op.date, timeZone: TimeZone(identifier: op.timeZoneID) ?? .current), title: op.title, token: op.token)
        return await withCheckedContinuation { continuation in
            waiter = (op.token, continuation)
            Task { [weak self] in
                guard let self else { return }
                if !(await self.open(url)) {
                    self.finish(token: op.token, state: .failed, text: "无法打开快捷指令，闹钟未创建。请安装苹果「快捷指令」及专用时钟快捷指令。")
                }
            }
            Task { [weak self, timeout] in
                try? await Task.sleep(for: timeout)
                guard let self, self.waiter?.0 == op.token else { return }
                self.waiter = nil; continuation.resume(returning: self.unknown(op))
            }
        }
    }
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "toughtrial", url.host == "clock-alarm" else { return false }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              items.filter({ $0.name == "token" }).count == 1,
              let token = items.first(where: { $0.name == "token" })?.value,
              let op = try? load().first(where: { $0.token == token && $0.launched && !$0.finished }) else { return true }
        switch url.path {
        case "/success":
            guard items.filter({ $0.name == "result" }).count == 1,
                  items.first(where: { $0.name == "result" })?.value == "TT_CLOCK_CREATED_V1:" + token else {
                finish(token: token, state: .blocked, text: "快捷指令返回内容无法核验。请到时钟核对，未再次创建闹钟。")
                return true
            }
            finish(token: token, state: .applied, text: "已在 iPhone「时钟」创建闹钟：\(description(op))。可在时钟中调整铃声、关闭或删除。")
        case "/cancel": finish(token: token, state: .cancelled, text: "快捷指令已取消；若曾显示创建完成，请到时钟核对。未自动重试。")
        case "/error": finish(token: token, state: .failed, text: "快捷指令未返回创建成功。请检查专用时钟快捷指令是否已安装，并到时钟核对；未自动重试。")
        default: break
        }
        return true
    }
    private func finish(token: String, state: V2ToolExecutionState, text: String) {
        guard var op = try? load().first(where: { $0.token == token && !$0.finished }) else { return }
        op.finished = true; op.result = result(op, state, text)
        do { try save(op) }
        catch { op.result = result(op, .blocked, "时钟操作已返回，但回执保存失败。请到时钟核对；不会自动重复创建。") }
        if waiter?.0 == token { let continuation = waiter!.1; waiter = nil; continuation.resume(returning: op.result) }
    }
}
