import SwiftUI
import ToughTrialV2Core

/// Reading never binds to the autosaved capture composer. Only Save commits this draft.
struct V2CaptureReaderView: View {
    @ObservedObject var store: V2CaptureStore
    @State private var entry: V2CaptureEntry
    @State private var draft: String
    @State private var editing = false
    @State private var preview = false
    @State private var issue: String?
    @AppStorage("capture.readingFontSize") private var fontSize = 18.0
    @ScaledMetric(relativeTo: .body) private var fontScale = 1.0
    @Environment(\.dismiss) private var dismiss
    let onCollect: () -> Void
    let onOrganize: (V2CaptureEntry) -> Void

    init(store: V2CaptureStore, entry: V2CaptureEntry, onCollect: @escaping () -> Void = {}, onOrganize: @escaping (V2CaptureEntry) -> Void) {
        self.store = store; self.onOrganize = onOrganize; self.onCollect = onCollect
        _entry = State(initialValue: entry)
        _draft = State(initialValue: entry.blocks.first(where: { $0.kind == .text })?.text ?? "")
    }

    private var readingSize: CGFloat { fontSize * fontScale }
    private var sourceText: String { entry.blocks.first(where: { $0.kind == .text })?.text ?? "" }
    private var canSave: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.blocks.contains { $0.kind != .text }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if editing && !preview {
                    Text("支持 Markdown · 修改后点击保存")
                        .font(.subheadline).foregroundStyle(V2Theme.secondary)
                        .frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 24).padding(.top, 16)
                    TextEditor(text: $draft)
                        .font(.system(size: readingSize)).lineSpacing(7)
                        .scrollContentBackground(.hidden).padding(18)
                        .frame(maxWidth: 808, maxHeight: .infinity)
                        .accessibilityIdentifier("capture.reader.input")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            HStack {
                                Text(entry.recordedAt, format: .dateTime.year().month().day())
                                Spacer()
                                Text(preview ? "编辑预览" : "随手记")
                            }.font(.subheadline).foregroundStyle(V2Theme.secondary)
                            if (preview ? draft : sourceText).isEmpty {
                                Text("附件记录").font(.title2.bold())
                            } else {
                                V2MarkdownContent(text: preview ? draft : sourceText, fontSize: readingSize)
                            }
                            if entry.blocks.contains(where: { $0.kind != .text }) {
                                Divider()
                                Text("附件").font(.headline)
                                ForEach(entry.blocks.filter { $0.kind != .text }) { block in
                                    if let asset = store.asset(for: block) {
                                        V2AttachmentTile(asset: asset, store: store.assets)
                                    }
                                }
                            }
                        }.frame(maxWidth: 760, alignment: .leading)
                            .padding(24).frame(maxWidth: .infinity)
                    }.accessibilityIdentifier("capture.reader")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(V2Theme.page)
            .navigationTitle(editing ? "编辑记录" : "阅读记录").v2InlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if editing {
                        Button("取消") { draft = sourceText; editing = false; preview = false }
                            .accessibilityIdentifier("capture.reader.cancel")
                    } else {
                        Button("完成") { dismiss() }.accessibilityIdentifier("capture.reader.close")
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if editing {
                        Button(preview ? "原文" : "预览") { preview.toggle() }
                            .accessibilityIdentifier("capture.reader.preview")
                        Button("保存") { save() }.disabled(!canSave)
                            .keyboardShortcut("s", modifiers: .command)
                            .accessibilityIdentifier("capture.reader.save")
                    } else {
                        Menu {
                            Picker("正文字号", selection: $fontSize) {
                                Text("小 · 16").tag(16.0)
                                Text("标准 · 18").tag(18.0)
                                Text("大 · 22").tag(22.0)
                            }
                        } label: { Label("字号", systemImage: "textformat.size") }
                            .accessibilityIdentifier("capture.reader.font")
                            .accessibilityValue("\(Int(fontSize))")
                        Button("编辑") { draft = sourceText; editing = true }
                            .accessibilityIdentifier("capture.reader.edit")
                        Menu {
                            Button("收为资料", systemImage: "books.vertical") {
                                do { try store.collectMaterial(entry); onCollect(); dismiss() }
                                catch { issue = error.localizedDescription }
                            }.disabled(!store.appStore.canWrite).accessibilityIdentifier("capture.reader.collectMaterial")
                            Button("整理与附件") { onOrganize(entry); dismiss() }
                        } label: { Label("更多", systemImage: "ellipsis.circle") }
                            .accessibilityLabel("更多操作")
                    }
                }
            }
            .interactiveDismissDisabled(editing)
            .alert("未能保存", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("复制我的修改") { V2Platform.copy(draft); issue = nil }
                Button("知道了") { issue = nil }
            } message: { Text(issue ?? "") }
        }
        .tint(V2Theme.blue)
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 840, minHeight: 580, idealHeight: 780)
        #endif
    }

    private func save() {
        guard let saved = store.saveEditedEntry(entry, text: draft) else {
            if let latest = store.state.latestEntries.first(where: { $0.id == entry.id }), latest.revision != entry.revision {
                issue = "这条记录已有更新。你的修改仍保留在编辑框内；请先复制修改内容，再重新打开记录核对，避免覆盖较新的原文。"
            } else {
                issue = store.issue ?? "原文已保留，请稍后重试。"
            }
            store.issue = nil
            return
        }
        entry = saved; editing = false; preview = false
    }
}
