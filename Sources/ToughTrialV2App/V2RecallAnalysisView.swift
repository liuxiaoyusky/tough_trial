import SwiftUI
import ToughTrialV2Core

struct V2RecallAnalysisView: View {
    @ObservedObject var store: V2AppStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = V2RecallAnalysisModel()
    @State private var date: Date
    @State private var configurationError: String?

    init(store: V2AppStore) {
        self.store = store
        _date = State(initialValue: store.recallDate)
    }

    private var input: V2RecallAnalysisInput {
        .init(evidence: store.engine.recallEvidence(date: date, calendar: store.calendar), calendar: store.calendar)
    }

    private var latestDate: Date? {
        let snapshot = store.engine.snapshot
        return (snapshot.executionSegments.map(\.startAt)
            + snapshot.recallEntries.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.date)
            + snapshot.planItems.filter { $0.status != .canceled }.map(\.date))
            .filter { $0 <= Date() }.max()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    DatePicker("分析日期", selection: $date, in: ...Date(), displayedComponents: .date)
                        .environment(\.calendar, store.calendar)
                        .environment(\.timeZone, store.calendar.timeZone)
                        .accessibilityIdentifier("recall.analysis.date")
                    Text("基于所选日期的执行、计划和已保存文字，使用本机 AI 服务分析。内容会发送给该服务；总结单独展示，原始记录保持不变。")
                        .font(V2Theme.TypeRole.bodySmall)
                        .foregroundStyle(V2Theme.ColorRole.textSecondary)
                    Text((model.input ?? input).coverage)
                        .font(V2Theme.TypeRole.bodySmall)
                        .accessibilityIdentifier("recall.analysis.coverage")
                    if !input.hasRecords {
                        Text("这一天还没有可分析的记录。可以选择其他日期。")
                            .accessibilityIdentifier("recall.analysis.empty")
                        if let latestDate {
                            Button("最近有记录的一天") { date = latestDate }
                                .accessibilityIdentifier("recall.analysis.latest")
                        }
                    }
                    if let error = model.error ?? configurationError {
                        Text(error).foregroundStyle(V2Theme.ColorRole.textSecondary)
                            .accessibilityIdentifier("recall.analysis.error")
                    }
                    if model.isLoading {
                        ProgressView("正在根据记录分析…")
                        Button("取消分析") { model.cancel() }
                            .accessibilityIdentifier("recall.analysis.cancel")
                    } else {
                        Button(model.error == nil ? "生成 AI 总结" : "重试") {
                            configurationError = nil
                            do { model.generate(input: input, client: try store.aiProviderSettings.agentClient()) }
                            catch { configurationError = "请先在助手中连接 AI 服务。" }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!input.hasRecords)
                        .accessibilityIdentifier("recall.analysis.generate")
                    }
                    if let result = model.result, let source = model.input {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("AI 观察").font(V2Theme.TypeRole.titleMedium)
                            Text("以下为 AI 对记录的解读，可对照每条依据核对。")
                                .font(V2Theme.TypeRole.bodySmall)
                            ForEach(Array(result.observations.enumerated()), id: \.offset) { _, observation in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(observation.text)
                                    ForEach(source.sources.filter { observation.sourceIDs.contains($0.id) }) { fact in
                                        Text("依据：\(fact.title)\n\(fact.detail)")
                                            .font(V2Theme.TypeRole.bodySmall)
                                            .foregroundStyle(V2Theme.ColorRole.textSecondary)
                                    }
                                }
                            }
                            if !result.suggestions.isEmpty {
                                Text("可尝试的建议").font(V2Theme.TypeRole.titleMedium)
                                ForEach(Array(result.suggestions.enumerated()), id: \.offset) { _, suggestion in
                                    Text(suggestion)
                                }
                            }
                            Text("分析只反映以上记录，建议尚未执行。")
                                .font(V2Theme.TypeRole.bodySmall)
                        }
                        .accessibilityIdentifier("recall.analysis.result")
                    }
                }
                .padding(20)
            }
            .v2ScreenBackground()
            .navigationTitle("AI 总结")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { model.cancel(); dismiss() }
                        .accessibilityIdentifier("recall.analysis.close")
                }
            }
            .onChange(of: date) { _, _ in model.cancel(); configurationError = nil }
            .onDisappear { model.cancel() }
        }
    }
}
