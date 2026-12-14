import SwiftUI
import ToughTrialV2Core

extension V2AppStore {
    var scheduleSyncBusy: Bool { isScheduleSyncing || isPreparingScheduleSync }
    var scheduleSyncStatus: V2ScheduleSyncStatus {
        let snapshot = engine.snapshot
        let state = snapshot.scheduleDocumentState
        return .resolve(github: state?.github, document: state.map { snapshot.scheduleDocument(using: $0.document) },
            enabled: V2PluginStore.shared.enabled("sync"), busy: scheduleSyncBusy, hasError: scheduleSyncError != nil)
    }
}

extension V2ScheduleSyncStatus {
    var title: String {
        switch self {
        case .disabled: "同步已停用"
        case .notConnected: "未连接同步"
        case .syncing: "正在同步…"
        case .awaitingFirstSync: "等待首次同步"
        case .awaitingMerge: "待确认合并"
        case let .conflict(count): "\(count) 处冲突待处理"
        case .failed: "同步未完成"
        case .pending: "有内容待同步"
        case .synced: "已同步"
        }
    }
    var symbol: String {
        switch self {
        case .synced: "checkmark.icloud"
        case .failed, .conflict, .awaitingMerge: "exclamationmark.icloud"
        case .disabled, .notConnected: "icloud.slash"
        default: "arrow.triangle.2.circlepath"
        }
    }
    var needsAttention: Bool {
        switch self { case .failed, .conflict, .awaitingMerge: true; default: false }
    }
}

struct V2SyncStatusButton: View {
    @ObservedObject var store: V2AppStore
    @ObservedObject private var plugins = V2PluginStore.shared
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                HStack(spacing: 6) {
                    if store.scheduleSyncBusy || store.isCaptureSyncing { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    else { Image(systemName: store.combinedSyncStatus.symbol) }
                    Text(store.combinedSyncStatus.title)
                    if store.combinedSyncStatus == .synced, let date = store.engine.snapshot.scheduleDocumentState?.github?.lastSyncedAt {
                        Text("· \(date.formatted(.relative(presentation: .numeric)))").lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(store.combinedSyncStatus.needsAttention ? V2Theme.orange : V2Theme.secondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sync.status.open")
        .accessibilityLabel("同步状态：\(store.combinedSyncStatus.title)")
        .accessibilityHint("打开同步结果和立即同步")
        .onChange(of: store.taskNavigation) { _, navigation in
            if navigation?.clearListFilters == true { presented = false }
        }
        .v2Sheet(isPresented: $presented) {
            V2SyncStatusView(store: store)
                #if os(macOS)
                .frame(minWidth: 480, minHeight: 540)
                #else
                .presentationDetents([.large])
                #endif
        }
    }
}

struct V2SyncStatusView: View {
    @ObservedObject var store: V2AppStore
    @ObservedObject private var plugins = V2PluginStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var manualFeedback: String?
    private var github: V2ScheduleGitHubState? { store.engine.snapshot.scheduleDocumentState?.github }
    private var status: V2ScheduleSyncStatus { store.scheduleSyncStatus }
    private var cannotSync: String? {
        if !store.canWrite { return "本机资料暂时只读，恢复保存后才能同步。" }
        if store.isCaptureSyncing { return "正在同步随手记，请稍候；可以关闭此面板。" }
        switch status {
        case .disabled: return "请在功能与插件中开启日程同步。"
        case .notConnected: return "先连接用于任务与日程的 GitHub 私有仓库。"
        case .syncing: return "正在处理本轮同步，请稍候；可以关闭此面板。"
        case .awaitingMerge: return "请先查看并确认首次合并，两端原内容均已保留。"
        case .conflict: return "双方版本已保留，请先查看需要处理的内容。"
        default: return nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(store.combinedSyncStatus.title, systemImage: store.combinedSyncStatus.symbol).font(.title3.bold())
                            .foregroundStyle(store.combinedSyncStatus.needsAttention ? V2Theme.orange : V2Theme.ink)
                            .accessibilityIdentifier("sync.status.current")
                        if let date = github?.lastSyncedAt {
                            Text("任务与日程最近成功：\(date.formatted(date: .abbreviated, time: .standard))")
                                .font(.caption).foregroundStyle(V2Theme.secondary)
                        } else { Text("尚无成功同步记录").font(.caption).foregroundStyle(V2Theme.secondary) }
                        if let error = store.scheduleSyncError {
                            Text(error).foregroundStyle(V2Theme.orange).accessibilityIdentifier("sync.status.error")
                        } else if let failure = github?.lastFailure {
                            Text(failureMessage(failure)).foregroundStyle(V2Theme.orange).accessibilityIdentifier("sync.status.error")
                        }
                        if let reason = cannotSync { Text(reason).font(.callout).foregroundStyle(V2Theme.secondary) }
                    }
                    Button {
                        manualFeedback = nil
                        Task {
                            await store.synchronizeConfiguredSchedule()
                            await store.synchronizeConfiguredCapture()
                            manualFeedback = store.combinedSyncStatus == .synced ? "本次手动同步完成。" : store.combinedSyncStatus.title
                        }
                    } label: {
                        HStack {
                            if store.scheduleSyncBusy || store.isCaptureSyncing { ProgressView().controlSize(.small).accessibilityHidden(true) }
                            Text(store.scheduleSyncBusy || store.isCaptureSyncing ? "正在同步…" : "立即同步")
                        }.frame(maxWidth: .infinity, minHeight: 36)
                    }.buttonStyle(.borderedProminent).disabled(cannotSync != nil)
                        .accessibilityIdentifier("sync.status.now")
                    if let feedback = manualFeedback {
                        Text(feedback).font(.callout).accessibilityIdentifier("sync.status.feedback")
                    }
                    if let report = github?.lastReport {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("最近成功结果").font(.headline)
                            Text(report.completedAt.formatted(date: .abbreviated, time: .standard))
                                .font(.caption).foregroundStyle(V2Theme.secondary)
                            changes("任务", report.tasks, id: "tasks")
                            if let questions = report.explorationQuestions, !questions.isEmpty {
                                changes("探索问题", questions, id: "exploration")
                            }
                            changes("规划", report.plans, id: "plans")
                            changes("执行记录", report.execution, id: "execution")
                            if !report.contexts.isEmpty { changes("任务分类", report.contexts, id: "contexts") }
                            if !report.documentChanged { Text("本轮没有新的变化。").font(.callout) }
                            Text("数量为两端合并后相对上次同步的变化，包含新增、更新和移除。")
                                .font(.caption).foregroundStyle(V2Theme.secondary)
                        }
                    }
                    if V2ReleaseScope.allows(moduleID: "core.capture") { V2CaptureSyncSection(store: store) }
                    VStack(alignment: .leading, spacing: 8) {
                        if let github {
                            Text("\(github.location.owner)/\(github.location.repository)").font(.callout)
                            Text(github.automaticSyncEnabled == false ? "自动同步已暂停，可随时手动同步。" : "使用 App 时自动同步：约 5 秒检查本机改动，约 30 秒检查远端；后台暂停。")
                                .font(.caption).foregroundStyle(V2Theme.secondary)
                        }
                        Text("探索的问题、想法和成长树随日程同步。另一台设备打开同一份日程后即可接收。随手记原文与附件单独显示同步结果。")
                            .font(.caption).foregroundStyle(V2Theme.secondary)
                        NavigationLink(status.needsAttention ? "查看并处理同步问题" : "连接与同步设置") {
                            V2ScheduleGitHubView(store: store)
                        }.accessibilityIdentifier("sync.status.settings")
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("sync.status.content")
            .background(V2Theme.page).navigationTitle("同步")
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button("关闭") { dismiss() }.accessibilityIdentifier("sync.status.close")
            } }
        }.tint(V2Theme.blue)
    }

    private func changes(_ title: String, _ value: V2ScheduleSyncReport.Changes, id: String) -> some View {
        Text("\(title)：新增 \(value.added) · 更新 \(value.updated) · 移除 \(value.removed)")
            .font(.callout).accessibilityIdentifier("sync.status.changes.\(id)")
    }

    private func failureMessage(_ failure: V2ScheduleGitHubState.Failure) -> String {
        switch failure {
        case .network: "网络暂时不可用，本地修改已保留，连接恢复后会重试。"
        case .authorization: "同步凭据暂时不可用，请打开同步设置查看原因。"
        case .invalidDocument: "请检查日程文件格式和大小（上限 1 MB），处理后手动重试。本地修改已保留。"
        case .concurrentChange: "另一端仍在修改，本地修改已保留，请重试。"
        case .other: "上次同步未完成，本地修改已保留，请查看设置或重试。"
        }
    }
}
