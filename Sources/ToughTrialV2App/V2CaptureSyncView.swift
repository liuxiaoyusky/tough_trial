import SwiftUI
import ToughTrialV2Core

private struct V2CaptureConflictSelection: Identifiable {
    let id: String
    let heads: [V2CaptureSyncNode]
}

struct V2CaptureSyncSection: View {
    @ObservedObject var store: V2AppStore
    @State private var conflict: V2CaptureConflictSelection?
    private var state: V2CaptureSyncState? { store.engine.snapshot.captureSyncState }
    private var enabled: Bool { state?.enabled == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Text("随手记").font(.headline)
            Toggle("同步原文与附件", isOn: Binding(get: { enabled }, set: { value in
                store.setCaptureSynchronizationEnabled(value)
                if value { Task { await store.synchronizeConfiguredCapture() } }
            }))
            .accessibilityIdentifier("capture.sync.enabled")
            .disabled(!store.canWrite || (state == nil && store.engine.snapshot.scheduleDocumentState?.github == nil))
            Text("原文、历史修订和原始附件会保存到同一个私有 GitHub 数据仓库。账本与 AI 整理结果仍在原设备；同步不会再次执行整理。")
                .font(.caption).foregroundStyle(V2Theme.secondary)
            if enabled {
                if let location = state?.location {
                    Text("\(location.owner)/\(location.repository) · \(location.branch)")
                        .font(.caption).foregroundStyle(V2Theme.secondary)
                }
                Label(store.captureSyncStatus.title, systemImage: store.captureSyncStatus.symbol)
                    .foregroundStyle(store.captureSyncStatus.needsAttention ? V2Theme.orange : V2Theme.secondary)
                    .accessibilityIdentifier("capture.sync.status")
                if let date = state?.lastSyncedAt {
                    Text("随手记最近成功：\(date.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption).foregroundStyle(V2Theme.secondary)
                }
                if let message = store.captureSyncError ?? state?.lastError ?? store.captureSyncMessage {
                    Text(message).font(.callout).accessibilityIdentifier("capture.sync.feedback")
                }
                if let document = state?.document {
                    ForEach(document.conflictedRecordIDs.sorted(), id: \.self) { id in
                        Button {
                            conflict = .init(id: id, heads: document.heads(recordID: id))
                        } label: {
                            Label(V2MarkdownSummary.title(document.heads(recordID: id).first?.entry.text ?? "") + " · 查看冲突",
                                  systemImage: "doc.on.doc")
                                .frame(minHeight: 36)
                        }.accessibilityIdentifier("capture.sync.conflict.\(id)")
                            .disabled(store.isCaptureSyncing)
                    }
                }
                Button {
                    Task { await store.synchronizeConfiguredCapture() }
                } label: {
                    HStack {
                        if store.isCaptureSyncing { ProgressView().controlSize(.small) }
                        Text(store.isCaptureSyncing ? "随手记同步中…" : "立即同步随手记")
                    }.frame(minHeight: 36)
                }.buttonStyle(.bordered)
                    .disabled(store.isCaptureSyncing || !store.canWrite || !V2PluginStore.shared.enabled("sync"))
                    .accessibilityIdentifier("capture.sync.now")
                if !V2PluginStore.shared.enabled("sync") {
                    Text("同步功能已停用，请先在功能与插件中开启。").font(.caption)
                }
            } else {
                Text(state == nil && store.engine.snapshot.scheduleDocumentState?.github == nil
                     ? "先连接私有 GitHub 数据仓库，再开启随手记同步。"
                     : "随手记当前仅保存在本机；开启后，其他已开启同步的设备也能读取。")
                    .font(.caption).foregroundStyle(V2Theme.secondary)
            }
        }
        .sheet(item: $conflict) { selection in
            V2CaptureConflictView(store: store, selection: selection)
                #if os(macOS)
                .frame(minWidth: 600, idealWidth: 800, minHeight: 550)
                #endif
        }
    }
}

private struct V2CaptureConflictView: View {
    @ObservedObject var store: V2AppStore
    let selection: V2CaptureConflictSelection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("这篇记录在不同设备上同时修改。选择当前要使用的版本；旧版本仍保留在同步数据中，目前需从备份恢复。")
                        .foregroundStyle(V2Theme.secondary)
                    ForEach(Array(selection.heads.enumerated()), id: \.element.id) { index, node in
                        VStack(alignment: .leading, spacing: 14) {
                            Text("版本 \(index + 1)").font(.headline)
                            V2MarkdownContent(text: node.entry.text, fontSize: 18)
                            let attachments = node.entry.blocks.filter { $0.kind != .text }.count
                            if attachments > 0 { Text("包含 \(attachments) 个附件").font(.caption) }
                            Button("使用版本 \(index + 1)") {
                                store.resolveCaptureConflict(recordID: selection.id, choosing: node.id,
                                    expectedHeads: selection.heads.map(\.id))
                                if store.captureSyncError == nil {
                                    dismiss()
                                    Task { await store.synchronizeConfiguredCapture() }
                                }
                            }.buttonStyle(.borderedProminent).disabled(store.isCaptureSyncing)
                                .accessibilityIdentifier("capture.sync.choose.\(index)")
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                            .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                    }
                    if let error = store.captureSyncError { Text(error).foregroundStyle(V2Theme.orange) }
                }.padding(20).frame(maxWidth: 760)
            }.background(V2Theme.page).navigationTitle("选择随手记版本")
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("稍后处理") { dismiss() }.accessibilityIdentifier("capture.sync.conflict.cancel")
                } }
        }.tint(V2Theme.blue)
    }
}
