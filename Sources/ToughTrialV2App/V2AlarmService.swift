import Foundation
import ToughTrialV2Core
#if os(iOS)
import AlarmKit
import SwiftUI
#endif

struct V2DeviceAlarm: Equatable, Sendable {
    let id: UUID
    let date: Date?
    let isAlerting: Bool
}

@MainActor
protocol V2AlarmSystem {
    var available: Bool { get }
    func authorize() async throws
    func alarms() throws -> [V2DeviceAlarm]
    func schedule(id: UUID, title: String, date: Date) async throws
    func cancel(id: UUID) throws
}

@MainActor
final class V2NativeAlarmSystem: V2AlarmSystem {
    var available: Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }
    func authorize() async throws {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            let manager = AlarmManager.shared
            let state = manager.authorizationState == .notDetermined
                ? try await manager.requestAuthorization() : manager.authorizationState
            guard state == .authorized else {
                throw V2AlarmTools.ValidationError("闹钟未设置：请在系统设置中允许 Tough Trial 使用闹钟。")
            }
            return
        }
        #endif
        throw V2AlarmTools.ValidationError("真正响铃的闹钟需要在 iOS 26 或更新版本的 iPhone 上设置。")
    }
    func alarms() throws -> [V2DeviceAlarm] {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            guard AlarmManager.shared.authorizationState != .denied else {
                throw V2AlarmTools.ValidationError("系统闹钟权限已关闭，请到设置中开启后再核验。")
            }
            return try AlarmManager.shared.alarms.map { alarm in
                let date: Date?
                if case .fixed(let value) = alarm.schedule { date = value } else { date = nil }
                return .init(id: alarm.id, date: date, isAlerting: alarm.state == .alerting)
            }
        }
        #endif
        throw V2AlarmTools.ValidationError("此设备不支持 AlarmKit 闹钟，请在 iPhone 上操作。")
    }
    func schedule(id: UUID, title: String, date: Date) async throws {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title),
                stopButton: .init(text: "停止", textColor: .white, systemImageName: "stop.fill"))
            let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert),
                metadata: Metadata(), tintColor: Color.blue)
            _ = try await AlarmManager.shared.schedule(id: id,
                configuration: .alarm(schedule: .fixed(date), attributes: attributes, sound: .default))
            return
        }
        #endif
        throw V2AlarmTools.ValidationError("此设备不支持真正响铃的闹钟。")
    }
    func cancel(id: UUID) throws {
        #if os(iOS)
        if #available(iOS 26.0, *) { try AlarmManager.shared.cancel(id: id); return }
        #endif
        throw V2AlarmTools.ValidationError("此设备不支持真正响铃的闹钟。")
    }
    #if os(iOS)
    @available(iOS 26.0, *)
    private struct Metadata: AlarmMetadata {}
    #endif
}

/// Local journal and system alarms have separate durability. Save intent first,
/// reuse its UUID on retry, and never recreate alarms while reading/recovering.
@MainActor
final class V2AlarmService {
    struct Record: Codable, Equatable {
        var id: UUID
        var title: String
        var date: Date
    }
    struct Operation: Codable {
        var call: V2AgentToolCall
        var result: V2ToolExecutionResult
        var before: Record?
        var after: Record?
        var committing: Bool = false
        var undoing: Bool = false
    }
    struct Journal: Codable {
        var records: [Record] = []
        var operations: [Operation] = []
    }
    let system: any V2AlarmSystem
    private let fileURL: URL
    private let writeData: (Data, URL) throws -> Void
    private var busy = false

    init(fileURL: URL, system: (any V2AlarmSystem)? = nil,
         writeData: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.fileURL = fileURL; self.system = system ?? V2NativeAlarmSystem()
        self.writeData = writeData
    }
    private func load() throws -> Journal {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return Journal() }
        return try JSONDecoder().decode(Journal.self, from: Data(contentsOf: fileURL))
    }
    private func save(_ journal: Journal) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeData(JSONEncoder().encode(journal), fileURL)
    }
    private func matches(_ record: Record?, id: UUID, actual: [V2DeviceAlarm]) -> Bool {
        guard let record else { return !actual.contains { $0.id == id } }
        return actual.contains { $0.id == record.id && $0.date == record.date }
    }
    private func description(_ record: Record) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"; return "\(f.string(from: record.date)) · \(record.title)"
    }
    private func result(_ old: V2ToolExecutionResult, state: V2ToolExecutionState, summary: String,
                        canUndo: Bool = false) -> V2ToolExecutionResult {
        .init(toolID: old.toolID, state: state, operationID: old.operationID,
            idempotencyKey: old.idempotencyKey, summary: summary, entityReferences: old.entityReferences,
            undoReference: canUndo ? old.operationID : nil, traceID: old.traceID,
            assistantRequestID: old.assistantRequestID, callOrdinal: old.callOrdinal,
            argumentsJSON: old.argumentsJSON, modelCallID: old.modelCallID,
            submittedText: old.submittedText, observation: summary)
    }
    private func commit(_ operation: Operation, to journal: inout Journal) {
        let id = operation.after?.id ?? operation.before!.id
        journal.records.removeAll { $0.id == id }
        if let after = operation.after { journal.records.append(after) }
        if let index = journal.operations.firstIndex(where: { $0.result.id == operation.result.id }) {
            journal.operations[index] = operation
        } else { journal.operations.append(operation) }
    }

    func execute(_ call: V2AgentToolCall, context: V2ToolExecutionContext,
                 requiresConfirmation: Bool, now: Date = Date(), timeZone: TimeZone = .current) async throws -> V2ToolExecutionResult {
        let descriptor = V2AlarmTools.descriptors.first { $0.id == call.toolID }!
        let args = try V2ToolArguments.parse(call.argumentsJSON, using: descriptor.inputSchema)
        func response(_ state: V2ToolExecutionState, _ text: String) -> V2ToolExecutionResult {
            V2ToolExecutionResult(toolID: call.toolID, state: state, operationID: context.operationID,
                idempotencyKey: context.idempotencyKey, summary: text, observation: text).bound(to: call, context: context)
        }
        guard system.available else { return response(.blocked, "真正响铃的闹钟需要在 iOS 26 或更新版本的 iPhone 上设置。") }
        if call.toolID == V2AlarmTools.listID {
            let journal = try load(); let actual = try system.alarms()
            let text = journal.records.map { record in
                let alarm = actual.first { $0.id == record.id }
                let state = alarm?.isAlerting == true ? "正在响铃" : alarm?.date == record.date ? "已设置" : "已结束或已取消"
                return "reference=\(record.id.uuidString) · \(description(record)) · \(state)"
            }.joined(separator: "\n")
            return response(.applied, text.isEmpty ? "Tough Trial 在本机暂无闹钟。" : text)
        }
        guard context.intent == .explicitWrite else { return response(.blocked, "没有明确的闹钟操作请求，未设置闹钟。") }
        guard !busy else { return response(.blocked, "正在处理上一项闹钟操作，请稍后重试。") }
        busy = true; defer { busy = false }
        var journal = try load()
        var operation: Operation
        if let saved = journal.operations.first(where: { $0.result.id == context.operationID }) {
            guard saved.call.argumentsJSON == call.argumentsJSON else {
                return response(.conflict, "这项操作的内容已经改变，请重新发送闹钟请求。")
            }
            if saved.result.state == .applied || saved.result.state == .undone { return saved.result }
            operation = saved
        } else {
            let action = args.string("action") ?? ""
            let reference = args.string("reference") ?? ""
            let before = action == "create" ? nil : journal.records.first { $0.id.uuidString.caseInsensitiveCompare(reference) == .orderedSame }
            if action != "create", before == nil { return response(.needsInformation, "请先查看闹钟，选择要修改或取消的那一项。") }
            let after: Record?
            if action == "cancel" { after = nil }
            else {
                let date: Date
                do { date = try V2AlarmTools.date(day: args.string("day"), time: args.string("time"), now: now, timeZone: timeZone) }
                catch { return response(.needsInformation, error.localizedDescription) }
                let title = args.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
                after = .init(id: before?.id ?? UUID(), title: title?.isEmpty == false ? title! : before?.title ?? "闹钟", date: date)
            }
            operation = .init(call: call, result: response(.pendingConfirmation,
                after.map { "将设置闹钟：" + description($0) } ?? "将取消闹钟：" + description(before!)), before: before, after: after)
            journal.operations.append(operation)
            try save(journal)
        }
        if (requiresConfirmation || context.requiresReview), context.confirmation != .human {
            return operation.result
        }
        var systemVerified = false
        do {
            if operation.after != nil { try await system.authorize() }
            try Task.checkCancellation()
            let actual = try system.alarms()
            let id = operation.after?.id ?? operation.before!.id
            let sameTimeUpdate = operation.before != nil && operation.after != nil
                && operation.before?.date == operation.after?.date
            if operation.committing, !sameTimeUpdate, matches(operation.after, id: id, actual: actual) {
                // A previous interrupted attempt already reached the system.
            } else {
                guard journal.records.first(where: { $0.id == id }) == operation.before,
                      matches(operation.before, id: id, actual: actual) else {
                    return response(.conflict, "闹钟状态已变化，未覆盖。请查看闹钟后重新操作。")
                }
                if let after = operation.after, after.date <= Date() {
                    return response(.needsInformation, "指定时间已经过去，未设置闹钟，请重新给出时间。")
                }
                operation.committing = true
                if let index = journal.operations.firstIndex(where: { $0.result.id == context.operationID }) { journal.operations[index] = operation }
                try save(journal)
                if let after = operation.after { try await system.schedule(id: id, title: after.title, date: after.date) }
                else { try system.cancel(id: id) }
                guard matches(operation.after, id: id, actual: try system.alarms()) else {
                    throw V2AlarmTools.ValidationError("系统尚未确认闹钟状态，请重试核验。")
                }
            }
            systemVerified = true
            operation.committing = false
            operation.result = result(operation.result, state: .applied,
                summary: operation.after.map { "闹钟已设置：\(description($0))。到点由系统响铃。" }
                    ?? "闹钟已取消：\(description(operation.before!))。", canUndo: true)
            var committedJournal = journal
            commit(operation, to: &committedJournal); try save(committedJournal)
            return operation.result
        } catch is CancellationError { throw CancellationError() }
        catch {
            if systemVerified { operation.committing = true }
            operation.result = response(.failed, "闹钟操作未完成核验：" + error.localizedDescription)
            if let index = journal.operations.firstIndex(where: { $0.result.id == context.operationID }) {
                journal.operations[index] = operation
                try? save(journal)
            }
            return operation.result
        }
    }

    func confirm(_ value: V2ToolExecutionResult) async throws -> V2ToolExecutionResult {
        let journal = try load()
        guard let operation = journal.operations.first(where: { $0.result.id == value.id }),
              let requestID = value.assistantRequestID else { throw V2AlarmTools.ValidationError("闹钟操作记录不存在。") }
        return try await execute(operation.call, context: .init(traceID: UUID().uuidString,
            assistantRequestID: requestID, callOrdinal: value.callOrdinal ?? 0, toolID: value.toolID,
            submittedText: value.submittedText ?? "", confirmation: .human), requiresConfirmation: false)
    }

    func undo(_ value: V2ToolExecutionResult) async throws -> V2ToolExecutionResult {
        guard !busy else { throw V2AlarmTools.ValidationError("正在处理闹钟，请稍后重试。") }
        busy = true; defer { busy = false }
        var journal = try load()
        guard let index = journal.operations.firstIndex(where: { $0.result.id == value.id }) else {
            throw V2AlarmTools.ValidationError("找不到这次闹钟操作。")
        }
        var operation = journal.operations[index]
        if operation.result.state == .undone { return operation.result }
        guard operation.result.state == .applied else { throw V2AlarmTools.ValidationError("这次操作尚未完成。") }
        let id = operation.after?.id ?? operation.before!.id
        let actual = try system.alarms()
        let sameTimeUpdate = operation.before != nil && operation.after != nil
            && operation.before?.date == operation.after?.date
        if !(operation.undoing && !sameTimeUpdate && matches(operation.before, id: id, actual: actual)) {
            guard journal.records.first(where: { $0.id == id }) == operation.after,
                  matches(operation.after, id: id, actual: actual) else {
                throw V2AlarmTools.ValidationError("闹钟已被修改或已经结束，不能覆盖后续操作。")
            }
            if let before = operation.before {
                guard before.date > Date() else { throw V2AlarmTools.ValidationError("原闹钟时间已过，无法恢复。") }
                try await system.authorize()
            }
            try Task.checkCancellation()
            operation.undoing = true; journal.operations[index] = operation; try save(journal)
            if let before = operation.before { try await system.schedule(id: id, title: before.title, date: before.date) }
            else { try system.cancel(id: id) }
            guard matches(operation.before, id: id, actual: try system.alarms()) else {
                throw V2AlarmTools.ValidationError("系统尚未确认撤销，请重试。")
            }
        }
        journal.records.removeAll { $0.id == id }
        if let before = operation.before { journal.records.append(before) }
        operation.undoing = false
        operation.result = result(operation.result, state: .undone, summary: "已撤销这次闹钟修改。")
        journal.operations[index] = operation; try save(journal)
        return operation.result
    }

    func recover(requestID: String) -> [V2ToolExecutionResult] {
        // No writes or scheduling on a read. Interrupted commits remain retryable.
        guard let journal = try? load() else { return [] }
        return journal.operations.filter { $0.result.assistantRequestID == requestID }.map { operation in
            if operation.committing {
                return result(operation.result, state: .failed, summary: "闹钟操作曾被中断，请重试核验系统状态；不会重复创建。")
            }
            return operation.result
        }
    }
}
