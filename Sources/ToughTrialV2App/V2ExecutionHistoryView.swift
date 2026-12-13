import SwiftUI
import ToughTrialV2Core

struct V2ExecutionHistoryButton: View {
    @ObservedObject var store: V2AppStore
    let taskID: String
    @State private var presented = false
    var body: some View {
        Button("执行记录 · 调整时间", systemImage: "clock.arrow.circlepath") { presented = true }
            .frame(minHeight: 44).accessibilityIdentifier("execution.history.\(taskID)")
            .sheet(isPresented: $presented) { V2ExecutionHistoryView(store: store, taskID: taskID) }
    }
}

struct V2ExecutionHistoryView: View {
    @ObservedObject var store: V2AppStore
    let taskID: String
    @Environment(\.dismiss) private var dismiss
    @State private var editing: V2ExecutionSegment?
    @State private var receipt: String?
    @State private var feedback: String?
    private var records: [V2ExecutionSegment] {
        store.engine.snapshot.executionSegments.filter { $0.taskID == taskID }.sorted { $0.startAt > $1.startAt }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("按每次开始到暂停的实际记录调整。修改后会重新计算累计和每日用时，不改变任务是否完成。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if records.isEmpty { Text("还没有执行记录") }
                    ForEach(records) { record in
                        Button { editing = record } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.startAt.formatted(date: .abbreviated, time: .shortened))
                                Text(record.endAt.map { "至 " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "仍在计时 · 可补填实际结束时间")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Text("\(Int(record.duration(through: Date())) / 60) 分钟 · 点击调整")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }.disabled(!store.canWrite).accessibilityIdentifier("execution.record.\(record.id)")
                    }
                }
                if let feedback {
                    Section {
                        Text(feedback).accessibilityIdentifier("execution.feedback")
                        if let receipt {
                            Button("撤销时间修正") {
                                do {
                                    _ = try store.engine.undoExecutionCorrection(receiptID: receipt)
                                    store.refreshProjection(at: Date()); self.receipt = nil; self.feedback = "已撤销时间修正"
                                } catch { self.feedback = error.localizedDescription }
                            }.accessibilityIdentifier("execution.undo").disabled(!store.canWrite)
                        }
                    }
                }
            }.navigationTitle("执行记录")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.accessibilityIdentifier("execution.close") } }
                .sheet(item: $editing) { record in
                    V2ExecutionTimeEditor(store: store, original: record) { id in
                        receipt = id; feedback = "已修正执行时间，累计及每日用时已更新"
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 450)
        #endif
    }
}

private struct V2ExecutionTimeEditor: View {
    @ObservedObject var store: V2AppStore
    let original: V2ExecutionSegment
    let saved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date
    @State private var issue: String?
    init(store: V2AppStore, original: V2ExecutionSegment, saved: @escaping (String) -> Void) {
        self.store = store; self.original = original; self.saved = saved
        _start = State(initialValue: original.startAt); _end = State(initialValue: original.endAt ?? Date())
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("实际执行时间") {
                    DatePicker("开始", selection: $start, displayedComponents: [.date, .hourAndMinute]).accessibilityIdentifier("execution.start")
                    DatePicker("结束", selection: $end, displayedComponents: [.date, .hourAndMinute]).accessibilityIdentifier("execution.end")
                    if end > Date() { Text("结束时间不能晚于现在").foregroundStyle(.red) }
                    if end > start { Text("修正后 \(Int(end.timeIntervalSince(start)) / 60) 分钟").foregroundStyle(.secondary) }
                    else { Text("结束时间需晚于开始时间").foregroundStyle(.red) }
                    if original.endAt == nil { Text("保存将停止这次计时，任务保持未完成。请填入实际结束的日期和时间。") .font(.footnote) }
                    if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("execution.error") }
                }
            }.navigationTitle("调整时间")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.accessibilityIdentifier("execution.cancel") }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            do {
                                let result = try store.engine.correctExecutionTime(original, start: start, end: end)
                                store.refreshProjection(at: Date()); saved(result.id); dismiss()
                            } catch { issue = error.localizedDescription }
                        }.disabled(!store.canWrite || end <= start || end > Date())
                            .accessibilityIdentifier("execution.save")
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 320)
        #endif
    }
}
