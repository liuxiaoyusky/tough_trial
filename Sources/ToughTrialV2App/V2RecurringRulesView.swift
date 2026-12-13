import SwiftUI
import ToughTrialV2Core

/// The iPhone and Mac use the same rule manager and document editor.
struct V2RecurringRulesView: View {
    @ObservedObject var store: V2AppStore
    var initialRuleID: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var draft: V2RecurringRuleDraft?
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("每天自动加入今天，不设提醒时间。修改、暂停、恢复和结束都从明天生效，今天的记录会保留。")
                        .font(V2Theme.TypeRole.bodyMedium).foregroundStyle(V2Theme.secondary)
                    if let issue = store.dailyRulesError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(issue).foregroundStyle(V2Theme.ColorRole.destructive)
                                .accessibilityIdentifier("recurring.error")
                            Button("重试生成今天的任务") { store.refreshDailyPlans(force: true) }
                                .accessibilityIdentifier("recurring.retry")
                        }
                    }
                    if let issue = store.errorMessage {
                        Text(issue).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive)
                            .accessibilityIdentifier("recurring.status.error")
                    }
                    Button { draft = .init(rule: nil) } label: {
                        Label("新增每日规则", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent).disabled(!store.canWrite)
                        .accessibilityIdentifier("recurring.new")
                    if store.engine.snapshot.recurringRules.isEmpty {
                        Text("还没有每日规则。把每天想做的一件小事写下来。")
                            .foregroundStyle(V2Theme.secondary).padding(.vertical, 24)
                            .accessibilityIdentifier("recurring.empty")
                    }
                    if let feedback { Text(feedback).font(.footnote).foregroundStyle(V2Theme.secondary).accessibilityIdentifier("recurring.feedback") }
                    ForEach(store.engine.snapshot.recurringRules.sorted { $0.createdAt < $1.createdAt }) { rule in
                        ruleRow(rule)
                    }
                    #if DEBUG
                    if V2RecurringRulesUITestFixture.isEnabled {
                        if V2RecurringRulesUITestFixture.hasBlockedStore(store) {
                            Button("测试：恢复本机写入") {
                                do { try V2RecurringRulesUITestFixture.repairBlockedStore(store); feedback = "测试写入已恢复，请重试生成。" }
                                catch { feedback = error.localizedDescription }
                            }.accessibilityIdentifier("recurring.test.repairStore")
                        }
                        Button("测试：进入明天") {
                            V2RecurringRulesUITestFixture.advanceDay(store)
                            feedback = "已进入测试的下一天"
                        }.accessibilityIdentifier("recurring.test.nextDay")
                        Text(V2RecurringRulesUITestFixture.stateSummary(store))
                            .font(.caption).accessibilityIdentifier("recurring.test.state")
                    }
                    #endif
                }.padding(22)
            }.accessibilityIdentifier("recurring.content")
                .background(V2Theme.page)
                .navigationTitle("每日规则")
                .v2InlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { dismiss() }.accessibilityIdentifier("recurring.close")
                    }
                }
                .v2Sheet(item: $draft) { context in
                    V2RecurringRuleEditor(draft: context, onSave: { title, note in
                        if let original = context.rule,
                           store.engine.snapshot.recurringRules.first(where: { $0.id == original.id }) != original {
                            return "规则已在其他地方修改。请保留需要的文字，取消后重新打开。"
                        }
                        guard store.saveRecurringRule(id: context.rule?.id, title: title, note: note) else {
                            return store.dailyRulesError ?? "保存失败，请重试。"
                        }
                        feedback = context.rule == nil ? "已创建，今天就可以开始。" : "已保存，明天生效。今天的记录保持原样。"
                        draft = nil
                        return nil
                    }, onCancel: { draft = nil })
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
        .onAppear {
            store.refreshDailyPlans()
            if let initialRuleID, let rule = store.engine.snapshot.recurringRules.first(where: { $0.id == initialRuleID }) { draft = .init(rule: rule) }
        }
        .overlay(alignment: .bottomTrailing) { V2TaskCompletionToast(store: store).padding(20) }
    }

    private func ruleRow(_ rule: V2RecurringRule) -> some View {
        let latest = rule.versions.sorted { $0.effectiveDay == $1.effectiveDay ? $0.id < $1.id : $0.effectiveDay < $1.effectiveDay }.last
        let day = V2AppStore.dailyRuleDay(at: store.dailyRulesNow(), timeZoneIdentifier: rule.timeZoneIdentifier)
        let plan = store.engine.dailyPlanItem(taskID: rule.taskID, at: store.dailyRulesNow()).flatMap { $0.status == .canceled ? nil : $0 }
        return VStack(alignment: .leading, spacing: 12) {
            if let latest {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(latest.title).font(V2Theme.TypeRole.titleMedium)
                        if !latest.note.isEmpty { Text(latest.note).font(V2Theme.TypeRole.bodyMedium).foregroundStyle(V2Theme.secondary) }
                        Text(latest.isEnded ? "已结束" : latest.isPaused ? "已暂停" : "每天 · " + (rule.timeZoneIdentifier == "Asia/Hong_Kong" ? "香港时间" : rule.timeZoneIdentifier))
                            .font(V2Theme.TypeRole.labelSmall).foregroundStyle(V2Theme.secondary)
                        if latest.effectiveDay > day {
                            Text("\(latest.effectiveDay) 起生效，今天的记录不变。")
                                .font(.footnote).foregroundStyle(V2Theme.secondary)
                                .accessibilityIdentifier("recurring.effective.\(rule.id)")
                        }
                    }
                    Spacer(minLength: 0)
                }
                if !latest.isEnded {
                    ViewThatFits(in: .horizontal) {
                        HStack { ruleControls(rule, version: latest) }
                        VStack(alignment: .leading) { ruleControls(rule, version: latest) }
                    }.buttonStyle(.bordered).controlSize(.large).disabled(!store.canWrite)
                }
            }
            if let plan, let occurrence = plan.dailyOccurrence {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text(occurrence.localDay + " · " + (plan.status == .completed ? "已完成" : plan.status == .notCompleted ? "今天没做" : "待完成"))
                        .font(V2Theme.TypeRole.labelSmall).foregroundStyle(V2Theme.secondary)
                    Text(plan.title).font(V2Theme.TypeRole.bodyMedium)
                        .foregroundStyle(plan.status == .completed || plan.status == .notCompleted ? V2Theme.secondary : V2Theme.ink)
                    if let note = plan.note, !note.isEmpty { Text(note).font(.footnote).foregroundStyle(V2Theme.secondary) }
                }.accessibilityIdentifier("recurring.today.\(rule.id)")
                HStack {
                    if plan.status == .completed || plan.status == .notCompleted {
                        Button("恢复") { _ = store.setDailyPlanStatus(plan.id, status: .planned) }
                            .accessibilityIdentifier("recurring.today.restore.\(rule.id)")
                    } else {
                        Button("完成今天") { _ = store.setDailyPlanStatus(plan.id, status: .completed) }
                            .accessibilityIdentifier("recurring.today.complete.\(rule.id)")
                        Button("今天没做") { _ = store.setDailyPlanStatus(plan.id, status: .notCompleted) }
                            .accessibilityIdentifier("recurring.today.skip.\(rule.id)")
                    }
                }.buttonStyle(.bordered).controlSize(.large).disabled(!store.canWrite)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recurring.rule.\(rule.id)")
    }

    @ViewBuilder private func ruleControls(_ rule: V2RecurringRule, version: V2RecurringRuleVersion) -> some View {
        Button("编辑") { draft = .init(rule: rule) }.frame(minHeight: 44).accessibilityIdentifier("recurring.edit.\(rule.id)")
        Button(version.isPaused ? "恢复规则" : "暂停规则") {
            if store.changeRecurringRule(rule, paused: !version.isPaused) { feedback = version.isPaused ? "规则已恢复，明天生效。" : "规则已暂停，明天起不再生成。" }
        }.frame(minHeight: 44).accessibilityIdentifier("recurring.pause.\(rule.id)")
        Button("结束规则", role: .destructive) {
            if store.changeRecurringRule(rule, end: true) { feedback = "规则已结束，明天起不再生成。已有记录已保留。" }
        }.frame(minHeight: 44).accessibilityIdentifier("recurring.end.\(rule.id)")
    }
}

private struct V2RecurringRuleDraft: Identifiable {
    let rule: V2RecurringRule?
    var id: String { rule?.id ?? "new" }
    var version: V2RecurringRuleVersion? { rule?.versions.sorted { $0.effectiveDay == $1.effectiveDay ? $0.id < $1.id : $0.effectiveDay < $1.effectiveDay }.last }
}

private struct V2RecurringRuleEditor: View {
    let draft: V2RecurringRuleDraft
    let onSave: (String, String) -> String?
    let onCancel: () -> Void
    @State private var document: String
    @State private var issue: String?
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    init(draft: V2RecurringRuleDraft, onSave: @escaping (String, String) -> String?, onCancel: @escaping () -> Void) {
        self.draft = draft; self.onSave = onSave; self.onCancel = onCancel
        _document = State(initialValue: V2TaskDocumentContent.join(title: draft.version?.title ?? "", note: draft.version?.note ?? ""))
    }
    private var original: String { V2TaskDocumentContent.join(title: draft.version?.title ?? "", note: draft.version?.note ?? "") }
    private var fields: (title: String, note: String) { V2TaskDocumentContent.split(document) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("取消") { if document != original { confirmDiscard = true } else { onCancel() } }
                    .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("recurring.editor.cancel")
                Spacer()
                Text(draft.rule == nil ? "新增每日规则" : "编辑每日规则").font(.headline)
                Spacer()
                Button("保存") {
                    V2Platform.endEditing(); focused = false
                    issue = onSave(fields.title, fields.note)
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(fields.title.isEmpty)
                    .accessibilityIdentifier("recurring.editor.save")
            }
            Text(draft.rule == nil ? "每天 · 香港时间 · 创建后今天生效" : "明天生效，今天和历史记录保留原来的内容")
                .font(.footnote).foregroundStyle(V2Theme.secondary)
            ZStack(alignment: .topLeading) {
                if document.isEmpty { Text("第一段写标题，回车继续写正文。正文可留空。")
                    .foregroundStyle(V2Theme.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) }
                TextEditor(text: $document).scrollContentBackground(.hidden).focused($focused)
                    .font(V2Theme.TypeRole.bodyMedium).accessibilityIdentifier("recurring.editor.document")
            }.frame(minHeight: 220)
            if let issue { Text(issue).foregroundStyle(V2Theme.ColorRole.destructive).accessibilityIdentifier("recurring.editor.error") }
        }.padding(22).background(V2Theme.page).tint(V2Theme.blue)
            .interactiveDismissDisabled(document != original)
            .onAppear { focused = true }
            .alert("放弃未保存的修改？", isPresented: $confirmDiscard) {
                Button("放弃修改", role: .destructive, action: onCancel)
                Button("继续编辑", role: .cancel) {}
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 480)
            #endif
    }
}
