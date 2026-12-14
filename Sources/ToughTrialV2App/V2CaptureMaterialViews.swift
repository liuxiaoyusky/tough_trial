import AVKit
import SwiftUI
import ToughTrialV2Core

struct V2MaterialDestination: Identifiable, Hashable {
    let id: String
    var revision: Int? = nil
}

extension V2CaptureDigestStatus {
    var materialLabel: String {
        switch self {
        case .unread: "待看"
        case .reading: "在看"
        case .converted: "已转化"
        }
    }
}

extension V2CaptureMaterialKind {
    var materialLabel: String {
        switch self {
        case .article: "文章"
        case .video: "视频"
        case .note: "记录"
        case .transcription: "本地转录"
        }
    }
}

extension V2CaptureDerivedAction.TargetKind {
    var materialLabel: String {
        switch self {
        case .deepTask: "攻关任务"
        case .lightTask: "轻松任务"
        case .explorationQuestion: "探索问题"
        case .growthTreeLink: "挂入成长树节点"
        }
    }
}

struct V2CaptureMaterialsView: View {
    @ObservedObject var store: V2CaptureStore
    @ObservedObject var appStore: V2AppStore
    @State private var query = ""
    @State private var theme = ""
    @State private var status: V2CaptureDigestStatus?
    @State private var transcriptions: [V2TranscriptionRecord] = []
    @State private var adding = false
    @State private var destination: V2MaterialDestination?

    var body: some View {
        let snapshot = appStore.engine.snapshot
        let themeIDs = theme.isEmpty ? nil : theme == "current" ? appStore.focusPreferences.focusThemeIDs : [theme]
        let results = V2FocusCardEngine.searchMaterials(query: query, themeIDs: themeIDs, status: status,
            in: snapshot, transcriptions: transcriptions)
        VStack(alignment: .leading, spacing: 14) {
            Button("存文章 / 视频", systemImage: "plus") { adding = true }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!appStore.canWrite)
                .accessibilityIdentifier("capture.materials.add")
            TextField("搜索标题、原文、转录或想法", text: $query)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("capture.materials.search")
            ViewThatFits(in: .horizontal) {
                HStack { themeFilter; statusFilter }
                VStack(alignment: .leading) { themeFilter; statusFilter }
            }
            if results.isEmpty {
                if query.isEmpty && theme.isEmpty && status == nil {
                    ContentUnavailableView("还没有资料", systemImage: "books.vertical",
                        description: Text("存入文章、视频，或在原文的更多菜单中选「收为资料」。"))
                } else {
                    Text("没有匹配的资料。").foregroundStyle(V2Theme.secondary)
                    Button("清空筛选") { query = ""; theme = ""; status = nil }
                }
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(results) { result in
                    Button { destination = .init(id: result.card.targetID) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(result.card.title).font(.headline)
                            HStack {
                                Text(snapshot.captureMaterials[result.card.targetID]?.materialKind.materialLabel ?? "资料")
                                Text(snapshot.captureMaterialStatus(captureID: result.card.targetID)?.materialLabel ?? "")
                            }.font(.caption).foregroundStyle(V2Theme.secondary)
                            if let context = result.context {
                                Text(context).font(.subheadline).lineLimit(2).foregroundStyle(V2Theme.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("capture.materials.open." + result.card.targetID)
                    Divider()
                }
            }
        }
        .task { transcriptions = appStore.materialTranscriptions() }
        .v2Sheet(isPresented: $adding) {
            V2MaterialIntake(store: store, nodes: appStore.focusThemeNodes, transcriptions: transcriptions)
        }
        .sheet(item: $destination) { V2MaterialWorkbenchSheet(appStore: appStore, destination: $0) }
    }

    private var themeFilter: some View {
        Picker("主题", selection: $theme) {
            Text("全部主题").tag("")
            Text("当前聚焦").tag("current")
            ForEach(appStore.focusThemeNodes) { Text($0.path.joined(separator: " › ")).tag($0.id) }
        }.pickerStyle(.menu)
    }

    private var statusFilter: some View {
        Picker("状态", selection: $status) {
            Text("全部状态").tag(nil as V2CaptureDigestStatus?)
            ForEach(V2CaptureDigestStatus.allCases, id: \.self) { Text($0.materialLabel).tag(Optional($0)) }
        }.pickerStyle(.menu)
    }
}

private struct V2MaterialIntake: View {
    @ObservedObject var store: V2CaptureStore
    let nodes: [V2FocusThemeNode]
    let transcriptions: [V2TranscriptionRecord]
    @Environment(\.dismiss) private var dismiss
    @State private var kind = V2CaptureMaterialKind.article
    @State private var title = ""
    @State private var link = ""
    @State private var text = ""
    @State private var transcriptID: String?
    @State private var themes: [String] = []
    @State private var issue: String?

    var body: some View {
        V2FocusModal(title: "存为资料", closeTitle: "取消") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("资料类型", selection: $kind) {
                    ForEach([V2CaptureMaterialKind.article, .video, .transcription], id: \.self) {
                        Text($0.materialLabel).tag($0)
                    }
                }.pickerStyle(.segmented)
                TextField("标题（可选）", text: $title).textFieldStyle(.roundedBorder)
                TextField("文章或视频链接", text: $link).textFieldStyle(.roundedBorder)
                TextField("正文或摘要（支持 Markdown）", text: $text, axis: .vertical)
                    .lineLimit(3...9).textFieldStyle(.roundedBorder)
                Picker("关联本机转录", selection: $transcriptID) {
                    Text("无").tag(nil as String?)
                    ForEach(transcriptions) { Text($0.title).tag(Optional($0.id.uuidString)) }
                }
                if kind != .article && transcriptions.isEmpty { Text("暂无可关联的本机转录。").font(.footnote) }
                V2MaterialThemeMenu(nodes: nodes, selected: $themes)
                if !link.isEmpty && V2CaptureStore.materialURL(link) == nil {
                    Text("请输入完整的 http 或 https 链接。").font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive)
                }
                Button("保存") { save() }.buttonStyle(.borderedProminent)
                    .disabled((!link.isEmpty && V2CaptureStore.materialURL(link) == nil) ||
                        (link.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && transcriptID == nil))
                if let issue { Text(issue).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive) }
            }
        }
    }

    private func save() {
        do {
            _ = try store.updateMaterial {
                try $0.createCaptureMaterial(text: text, details: .init(materialKind: kind,
                    sourceURL: V2CaptureStore.materialURL(link)?.absoluteString, transcriptionID: transcriptID,
                    titleOverride: title, focusThemeIDs: themes))
            }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

private struct V2MaterialThemeMenu: View {
    let nodes: [V2FocusThemeNode]
    @Binding var selected: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(nodes.filter { selected.contains($0.id) }.map { $0.path.joined(separator: " › ") }
                .joined(separator: "；").nonEmptyMaterial ?? "未归类")
                .font(.footnote).foregroundStyle(V2Theme.secondary)
            DisclosureGroup("选择归属主题") {
                if nodes.isEmpty { Text("可先在任务结构维护成长方向。").font(.footnote) }
                ForEach(nodes) { node in
                    Toggle(node.path.joined(separator: " › "), isOn: Binding(
                        get: { selected.contains(node.id) },
                        set: { if $0 { selected.append(node.id) } else { selected.removeAll { $0 == node.id } } }
                    )).frame(minHeight: 44)
                }
            }
        }
    }
}

struct V2MaterialWorkbenchSheet: View {
    @StateObject private var capture: V2CaptureStore
    let appStore: V2AppStore
    let destination: V2MaterialDestination
    @Environment(\.dismiss) private var dismiss

    init(appStore: V2AppStore, destination: V2MaterialDestination) {
        self.appStore = appStore
        self.destination = destination
        _capture = StateObject(wrappedValue: V2CaptureStore(appStore: appStore))
    }

    var body: some View {
        let page = V2MaterialWorkbench(store: capture, appStore: appStore, destination: destination, onExit: { dismiss() })
        let done = Button("完成") { dismiss() }
        Group {
            #if os(macOS)
            // Both columns have their own headings. A navigation bar covers them in a split view.
            VStack(spacing: 0) {
                page
                Divider()
                HStack { Spacer(); done.keyboardShortcut(.cancelAction) }.padding(20)
            }
            .frame(minWidth: 840, idealWidth: 1050, minHeight: 560, idealHeight: 740)
            #else
            NavigationStack {
                page.v2InlineNavigationTitle()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { done } }
            }
            #endif
        }
        .tint(V2Theme.blue).preferredColorScheme(.light)
    }
}

private struct V2MaterialConversionDraft: Identifiable {
    let id = UUID().uuidString
    let revision: Int
    let headID: String?
    let scheduleID: String?
    var text: String
    var directionID: String?
}

private struct V2MaterialWorkbench: View {
    @ObservedObject var store: V2CaptureStore
    @ObservedObject var appStore: V2AppStore
    let destination: V2MaterialDestination
    let onExit: () -> Void
    @AppStorage("capture.readingFontSize") private var fontSize = 18.0
    @ScaledMetric(relativeTo: .body) private var readingScale = 1.0
    @State private var thought = ""
    @State private var highlightedThought: String?
    @State private var deletedThought: V2CaptureMaterialThought?
    @State private var conversion: V2MaterialConversionDraft?
    @State private var target: V2CaptureDerivedAction?
    @State private var browser: V2MaterialWebPage?
    @State private var issue: String?
    @State private var player: AVPlayer?
    @State private var transcript: V2TranscriptionRecord?
    @State private var themeEditing = false
    @State private var editedThemes: [String] = []
    @State private var editedURL = ""
    @State private var editedTranscriptID: String?
    @State private var availableTranscriptions: [V2TranscriptionRecord] = []
    @State private var restoredPosition = false
    @State private var readingJump = false
    @State private var thoughtOrigin: V2CaptureEntry?
    @StateObject private var discussion = V2MaterialDiscussion()
    @State private var loadedSession = false

    private var snapshot: V2AppSnapshot { appStore.engine.snapshot }
    private var id: String { destination.id }
    private var meta: V2CaptureMaterialMeta? { snapshot.captureMaterials[id] }
    private var latest: V2CaptureEntry? { snapshot.capture.latestEntries.first { $0.id == id } }
    private var entry: V2CaptureEntry? {
        if let revision = destination.revision {
            return snapshot.capture.entries.first { $0.id == id && $0.revision == revision }
        }
        return latest
    }
    private var title: String {
        meta?.titleOverride ?? transcript?.title ?? entry.map { V2TaskDocumentContent.split($0.text).title }.flatMap(\.nonEmptyMaterial) ?? "资料"
    }
    private var historical: Bool { entry?.revision != latest?.revision }
    private var sourceText: String {
        guard let entry else { return "" }
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == meta?.sourceURL ? "" : text
    }

    var body: some View {
        Group {
            if let entry, let meta {
                #if os(macOS)
                HSplitView {
                    ScrollViewReader { readingProxy in
                        ScrollView { readingColumn(entry, meta).id("material.reading").padding(28) }
                            .onAppear { restorePosition(meta, proxy: readingProxy) }
                            .onChange(of: readingJump) { _, _ in readingProxy.scrollTo("material.reading") }
                    }.frame(minWidth: 380)
                    ScrollViewReader { proxy in
                        ScrollView {
                            discussionColumn(entry, meta, proxy: proxy).padding(24)
                        }.frame(minWidth: 365).defaultScrollAnchor(.top)
                    }
                }
                #else
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        HStack {
                            Button("正文", systemImage: "book") { proxy.scrollTo("material.reading") }
                            Spacer()
                            Button("AI 讨论", systemImage: "bubble.left.and.bubble.right") { proxy.scrollTo("material.discussion") }
                        }.padding(.horizontal, 16).padding(.vertical, 8).background(V2Theme.ColorRole.surfaceRaised)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 26) {
                                readingColumn(entry, meta).id("material.reading")
                                Divider()
                                discussionColumn(entry, meta, proxy: proxy).id("material.discussion")
                            }.padding(16)
                        }.onAppear { restorePosition(meta, proxy: proxy) }
                    }
                }
                #endif
            } else {
                ContentUnavailableView("资料或指定修订无法读取", systemImage: "book.closed",
                    description: Text("请回到资料列表，或确认原资料库仍可用。"))
            }
        }
        .background(V2Theme.page)
        #if !os(macOS)
        .navigationTitle(title)
        #endif
        .task(id: meta?.transcriptionID) {
            loadTranscript()
            if transcript != nil, let entry { markRead(entry) }
        }
        .task(id: entry?.revision) {
            guard let entry, let meta else { return }
            loadTranscript()
            if !loadedSession {
                discussion.load(id: meta.assistantSessionID, directory: appStore.transcriptionDirectory)
                loadedSession = true
            }
            if sourceText.nonEmptyMaterial != nil || transcript != nil || entry.blocks.contains(where: { store.asset(for: $0) != nil }) {
                markRead(entry)
            }
        }
        .onDisappear {
            player?.pause()
            discussion.finishPresentation()
        }
        .sheet(item: $browser) { page in
            V2MaterialBrowserView(page: page) { if let entry { markRead(entry, openedURL: true) } }
        }
        .v2Sheet(item: $conversion) { request in
            V2MaterialConversionSheet(store: store, captureID: id, request: request)
        }
        .v2Sheet(item: $target) { action in
            V2MaterialTargetView(store: appStore, action: action, onExitWorkbench: onExit)
        }
        .v2Sheet(isPresented: $themeEditing) {
            V2FocusModal(title: "资料来源与主题", closeTitle: "取消") {
                VStack(alignment: .leading, spacing: 14) {
                TextField("原页链接", text: $editedURL).textFieldStyle(.roundedBorder)
                Picker("本机转录", selection: $editedTranscriptID) {
                    Text("无").tag(nil as String?)
                    if let missing = editedTranscriptID, !availableTranscriptions.contains(where: { $0.id.uuidString == missing }) {
                        Text("关联的转录暂不可用").tag(Optional(missing))
                    }
                    ForEach(availableTranscriptions) { Text($0.title).tag(Optional($0.id.uuidString)) }
                }
                V2MaterialThemeMenu(nodes: appStore.focusThemeNodes, selected: $editedThemes)
                Button("应用") {
                    guard let entry, let meta else { return }
                    if perform({ engine in
                        try engine.saveCaptureMaterial(captureID: id, expectedRevision: entry.revision,
                            details: .init(materialKind: meta.materialKind, sourceURL: V2CaptureStore.materialURL(editedURL)?.absoluteString,
                                transcriptionID: editedTranscriptID, titleOverride: meta.titleOverride,
                                summary: meta.summary, focusThemeIDs: editedThemes))
                    }) != nil { themeEditing = false }
                }.buttonStyle(.borderedProminent)
                    .disabled(!editedURL.isEmpty && V2CaptureStore.materialURL(editedURL) == nil)
                if let issue { Text(issue).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive) }
                }
            }
        }
        .alert("操作未完成", isPresented: Binding(get: { issue != nil && !themeEditing }, set: { if !$0 { issue = nil } })) {
            Button("知道了") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private func readingColumn(_ entry: V2CaptureEntry, _ meta: V2CaptureMaterialMeta) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack { sourceControls(entry, meta) }
                VStack(alignment: .leading) { sourceControls(entry, meta) }
            }
            if historical { Text("原文修订 \(entry.revision) · 历史版本").font(.footnote).foregroundStyle(V2Theme.secondary) }
            let nodes = appStore.focusThemeNodes.filter { meta.focusThemeIDs.contains($0.id) }
            if !nodes.isEmpty {
                Text(nodes.map { $0.path.joined(separator: " › ") }.joined(separator: "；"))
                    .font(.footnote).foregroundStyle(V2Theme.secondary)
            }
            ForEach(entry.blocks) { block in
                if block.kind == .text, let text = block.text?.nonEmptyMaterial, text != meta.sourceURL {
                    V2MarkdownContent(text: text, fontSize: fontSize * readingScale).id(block.id)
                }
                if let asset = store.asset(for: block) {
                    V2AttachmentTile(asset: asset, store: store.assets).id(block.id)
                }
                if block.kind != .text, let text = block.text?.nonEmptyMaterial {
                    V2MarkdownContent(text: text, fontSize: fontSize * readingScale)
                }
            }
            if let transcript { transcriptContent(transcript) }
            else if meta.materialKind == .video || meta.materialKind == .transcription {
                Text("暂无转录。").foregroundStyle(V2Theme.secondary)
            }
            if sourceText.isEmpty && transcript == nil && !entry.blocks.contains(where: { store.asset(for: $0) != nil }) {
                Text(meta.sourceURL == nil ? "当前没有可读正文。" : "可打开原页阅读。").foregroundStyle(V2Theme.secondary)
            }
            if !historical {
                Button("转为行动", systemImage: "arrow.turn.down.right") {
                    prepareConversion(title, entry: entry, meta: meta)
                }.buttonStyle(.bordered).disabled(!appStore.canWrite)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func sourceControls(_ entry: V2CaptureEntry, _ meta: V2CaptureMaterialMeta) -> some View {
        Text(snapshot.captureMaterialStatus(captureID: id)?.materialLabel ?? "").font(.caption).foregroundStyle(V2Theme.secondary)
        Menu {
            Picker("正文字号", selection: $fontSize) {
                Text("小 · 16").tag(16.0)
                Text("标准 · 18").tag(18.0)
                Text("大 · 22").tag(22.0)
            }
        } label: { Label("字号", systemImage: "textformat.size") }
        if let url = V2CaptureStore.materialURL(meta.sourceURL) {
            Button("打开原页", systemImage: "safari") { browser = .init(url: url) }
        }
        if !historical {
            Button("来源与主题", systemImage: "scope") {
                editedURL = meta.sourceURL ?? ""
                editedTranscriptID = meta.transcriptionID
                availableTranscriptions = appStore.materialTranscriptions()
                editedThemes = appStore.focusThemeNodes.map(\.id).filter(meta.focusThemeIDs.contains)
                issue = nil
                themeEditing = true
            }.disabled(!appStore.canWrite)
        }
    }

    private func transcriptContent(_ transcript: V2TranscriptionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("本机转录").font(.headline)
            if let player {
                VideoPlayer(player: player).frame(height: transcript.source == .video ? 220 : 64)
            }
            if player != nil && !transcript.segments.isEmpty {
                ForEach(Array(transcript.segments.enumerated()), id: \.offset) { _, segment in
                    HStack(alignment: .top) {
                        Button(Duration.seconds(segment.start).formatted(.time(pattern: .minuteSecond))) {
                            player?.seek(to: CMTime(seconds: segment.start, preferredTimescale: 600))
                            player?.play()
                        }.monospacedDigit()
                        Text(segment.text).textSelection(.enabled)
                    }
                }
            } else {
                V2MarkdownContent(text: transcript.transcript, fontSize: fontSize * readingScale)
            }
        }
    }

    private func discussionColumn(_ entry: V2CaptureEntry, _ meta: V2CaptureMaterialMeta, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if !historical {
                V2MaterialDiscussionView(discussion: discussion, store: store, appStore: appStore,
                    entry: entry, meta: meta, sourceText: sourceText, transcript: transcript,
                    onRead: {
                        #if os(macOS)
                        readingJump.toggle()
                        #else
                        proxy.scrollTo("material.reading")
                        #endif
                    },
                    onKeep: { turn in
                        guard turn.revision == entry.revision else { issue = "该回复基于较旧修订。请核对原文后手动记录想法。"; return }
                        if let saved = saveThought(turn.answer, entry: entry, messageID: turn.id, anchor: turn.anchor) {
                            highlightedThought = saved.id
                            proxy.scrollTo(saved.id)
                        }
                    },
                    onConvert: { turn in
                        guard turn.revision == entry.revision else { issue = "该回复基于较旧修订。请核对后输入要采取的行动。"; return }
                        prepareConversion(turn.answer, entry: entry, meta: meta)
                    })
                Divider()
            }
            Text("我的想法").font(.title3.bold())
            if !historical {
                TextField("记下自己的想法", text: $thought, axis: .vertical).lineLimit(2...8)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: thought) { _, text in
                        if text.isEmpty { thoughtOrigin = nil }
                        else if thoughtOrigin == nil { thoughtOrigin = entry }
                    }
                Button("保存想法") {
                    if let saved = saveThought(thought, entry: thoughtOrigin ?? entry) {
                        thought = ""; highlightedThought = saved.id
                    }
                }.buttonStyle(.bordered).disabled(thought.nonEmptyMaterial == nil || !appStore.canWrite)
            }
            if let deletedThought, !historical {
                Button("撤销删除想法") {
                    if deletedThought.sourceRevision == entry.revision, saveThought(deletedThought.text, entry: entry,
                        messageID: deletedThought.sourceMessageID, anchor: deletedThought.anchor) != nil {
                        self.deletedThought = nil
                    } else if deletedThought.sourceRevision != entry.revision { issue = "原文已更新，无法恢复旧想法的原文引用。" }
                }
            }
            ForEach(meta.thoughts.filter { !historical || $0.sourceRevision == entry.revision }) { saved in
                VStack(alignment: .leading, spacing: 6) {
                    Text(saved.text).textSelection(.enabled)
                    Text((saved.sourceMessageID == nil ? "手写想法" : "来自 AI 回复") + " · 修订 \(saved.sourceRevision)")
                        .font(.caption).foregroundStyle(V2Theme.secondary)
                    if !historical {
                        HStack {
                            Button("转为行动") { prepareConversion(saved.text, entry: entry, meta: meta) }
                            Button("删除", role: .destructive) {
                                if let removed = perform({ try $0.removeCaptureMaterialThought(captureID: id, thoughtID: saved.id) }) {
                                    deletedThought = removed
                                }
                            }
                        }.buttonStyle(.borderless).disabled(!appStore.canWrite)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(highlightedThought == saved.id ? V2Theme.ColorRole.primaryContainer : V2Theme.ColorRole.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: 12)).id(saved.id)
            }
            let actions = meta.derivedActions.filter { $0.undoneAt == nil }
            if !actions.isEmpty {
                Divider()
                Text("已转化行动").font(.title3.bold())
                ForEach(actions) { action in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(action.targetKind.materialLabel).font(.caption).foregroundStyle(V2Theme.secondary)
                        Button(action.title, systemImage: "arrow.up.right") { target = action }
                        if !historical {
                            Button("撤销转化", role: .destructive) {
                                _ = perform { try $0.undoCaptureMaterialConversion(captureID: id, actionID: action.id) }
                            }.disabled(!appStore.canWrite)
                        }
                    }.buttonStyle(.borderless)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func loadTranscript() {
        transcript = appStore.materialTranscriptions().first { $0.id.uuidString == meta?.transcriptionID }
        player?.pause()
        player = nil
        if let transcript, transcript.mediaFileName == (transcript.mediaFileName as NSString).lastPathComponent {
            let url = appStore.transcriptionDirectory.appendingPathComponent(transcript.mediaFileName)
            if FileManager.default.fileExists(atPath: url.path) { player = AVPlayer(url: url) }
        }
    }

    private func restorePosition(_ meta: V2CaptureMaterialMeta, proxy: ScrollViewProxy) {
        if !restoredPosition, meta.openedSourceRevision == entry?.revision, let anchor = meta.readingAnchor {
            proxy.scrollTo(anchor.blockID)
        }
        restoredPosition = true
    }

    private func markRead(_ entry: V2CaptureEntry, openedURL: Bool = false) {
        guard !historical, appStore.canWrite, meta?.openedSourceRevision != entry.revision || openedURL else { return }
        let anchor = entry.blocks.first.map { V2CaptureMaterialAnchor(blockID: $0.id) }
        _ = perform {
            try $0.markCaptureMaterialOpened(captureID: id, expectedRevision: entry.revision,
                anchor: anchor, transcription: transcript)
        }
    }

    private func saveThought(_ text: String, entry: V2CaptureEntry, messageID: String? = nil,
                             anchor: V2CaptureMaterialAnchor? = nil) -> V2CaptureMaterialThought? {
        perform {
            try $0.saveCaptureMaterialThought(captureID: id, text: text, expectedRevision: entry.revision,
                sourceMessageID: messageID, anchor: anchor)
        }
    }

    private func prepareConversion(_ text: String, entry: V2CaptureEntry, meta: V2CaptureMaterialMeta) {
        let eligible = Set(appStore.focusThemeNodes.map(\.id))
        let direction = appStore.focusPreferences.focusThemeIDs.first { meta.focusThemeIDs.contains($0) && eligible.contains($0) }
            ?? meta.focusThemeIDs.first(where: eligible.contains)
        conversion = .init(revision: entry.revision, headID: meta.sourceRevision == entry.revision ? meta.sourceHeadID : nil,
            scheduleID: snapshot.scheduleDocumentState?.document.id, text: text, directionID: direction)
    }

    private func perform<Result>(_ operation: (V2Engine) throws -> Result) -> Result? {
        do { return try store.updateMaterial(operation) }
        catch { issue = error.localizedDescription; return nil }
    }
}

private struct V2MaterialConversionSheet: View {
    @ObservedObject var store: V2CaptureStore
    @Environment(\.dismiss) private var dismiss
    let captureID: String
    let request: V2MaterialConversionDraft
    @State private var kind = V2CaptureDerivedAction.TargetKind.deepTask
    @State private var text = ""
    @State private var direction: String?
    @State private var firstStep = ""
    @State private var issue: String?
    private var nodes: [V2FocusThemeNode] { store.appStore.focusThemeNodes }
    private var needsDirection: Bool { kind != .explorationQuestion }

    var body: some View {
        V2FocusModal(title: "确认转为行动", closeTitle: "取消") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("行动类型", selection: $kind) {
                    ForEach(V2CaptureDerivedAction.TargetKind.allCases, id: \.self) { Text($0.materialLabel).tag($0) }
                }
                if kind != .growthTreeLink {
                    Text("首段是标题，后续段落是正文。").font(.footnote).foregroundStyle(V2Theme.secondary)
                    TextEditor(text: $text).frame(minHeight: 130).padding(6)
                        .scrollContentBackground(.hidden).background(V2Theme.ColorRole.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))
                    if kind == .deepTask {
                        TextField("最小第一步（可选）", text: $firstStep).textFieldStyle(.roundedBorder)
                    }
                }
                if needsDirection {
                    Picker("写入方向", selection: $direction) {
                        Text("请选择方向").tag(nil as String?)
                        ForEach(nodes) { Text($0.path.joined(separator: " › ")).tag(Optional($0.id)) }
                    }
                    if nodes.isEmpty { Text("请先在任务结构维护可用方向。").font(.footnote) }
                }
                Button("确认" + kind.materialLabel) { save() }.buttonStyle(.borderedProminent)
                    .disabled((kind != .growthTreeLink && text.nonEmptyMaterial == nil) ||
                        (needsDirection && !nodes.contains { $0.id == direction }))
                if let issue { Text(issue).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive) }
            }
        }
        .onAppear { text = request.text; direction = request.directionID }
    }

    private func save() {
        do {
            guard request.scheduleID == store.appStore.engine.snapshot.scheduleDocumentState?.document.id else {
                throw V2CaptureMaterialError.differentSchedule
            }
            let target = needsDirection ? direction : nil
            _ = try store.updateMaterial { engine in
                try engine.convertCaptureMaterial(captureID: captureID, expectedRevision: request.revision,
                    expectedHeadID: request.headID, expectedScheduleDocumentID: request.scheduleID, requestID: request.id,
                    conversion: .init(targetKind: kind, document: text, directionID: target,
                        expectedDirection: target.flatMap { engine.task(id: $0) }, firstStep: firstStep))
            }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct V2TaskMaterialSources: View {
    @ObservedObject var store: V2AppStore
    let taskID: String
    @State private var destination: V2MaterialDestination?

    var body: some View {
        let snapshot = store.engine.snapshot
        ForEach(snapshot.captureMaterialSources(targetID: taskID)) { source in
            if let action = source.derivedActions.last(where: { $0.targetID == taskID && $0.undoneAt == nil }) {
                Button(source.titleOverride.map { "来源 · " + $0 } ?? "查看来源资料", systemImage: "book") {
                    destination = .init(id: source.captureID, revision: action.sourceRevision)
                }.buttonStyle(.borderless)
            }
        }
        .sheet(item: $destination) { V2MaterialWorkbenchSheet(appStore: store, destination: $0) }
    }
}

private struct V2MaterialTargetView: View {
    @ObservedObject var store: V2AppStore
    let action: V2CaptureDerivedAction
    let onExitWorkbench: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        V2FocusModal(title: action.targetKind.materialLabel) {
            VStack(alignment: .leading, spacing: 12) {
                if action.scheduleDocumentID != nil && action.scheduleDocumentID != store.engine.snapshot.scheduleDocumentState?.document.id {
                    Text("请切回原日程查看这个行动。")
                } else if let task = store.engine.task(id: action.targetID), task.status != .archived {
                    Text(task.title).font(.title2.bold())
                    if !task.note.isEmpty { V2MarkdownContent(text: task.note, fontSize: 16) }
                    if let firstStep = task.firstStep { Label(firstStep, systemImage: "arrow.right.circle") }
                    Button("打开任务详情", systemImage: "arrow.up.right") { navigate(task.id, to: .tree) }
                    if task.status == .notStarted || task.status == .paused, task.energyLevel != nil {
                        Button("查看任务卡", systemImage: "rectangle.on.rectangle") {
                            store.focusCardDestination = task.id
                            navigate(task.id, to: .today)
                        }
                    }
                } else if let question = store.engine.snapshot.explorationQuestions.first(where: { $0.id == action.targetID }) {
                    Text(question.title).font(.title2.bold())
                    V2MarkdownContent(text: question.note, fontSize: 16)
                } else { Text("对应行动已不可用。") }
            }
        }
    }

    private func navigate(_ id: String, to page: V2TaskNavigation.Destination) {
        dismiss()
        onExitWorkbench()
        store.taskNavigation = .init(taskID: id, destination: page, openDetails: page != .today)
    }
}

private struct V2MaterialWebPage: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct V2MaterialBrowserView: View {
    @StateObject private var controller: V2AssistantBrowserController
    @State private var didOpen = false
    let onOpen: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(page: V2MaterialWebPage, onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        _controller = StateObject(wrappedValue: V2AssistantBrowserController(
            state: .init(id: page.url.absoluteString, sourceID: "capture.material", lastURL: page.url),
            onNavigationChange: { _ in }))
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("返回上一页", systemImage: "chevron.left") { controller.goBack() }.disabled(!controller.canGoBack)
                    Text(controller.currentURL.absoluteString).font(.caption).lineLimit(1).textSelection(.enabled)
                    if controller.isLoading { ProgressView().controlSize(.small) }
                }.padding(10)
                if let issue = controller.navigationError {
                    HStack {
                        Text(issue)
                        Button("重试") { controller.retry() }
                    }.padding(10)
                }
                V2AssistantWebViewRepresentable(controller: controller)
            }
            .navigationTitle("原页").v2InlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回阅读") { dismiss() } } }
        }
        .onChange(of: controller.isLoading) { _, loading in
            if !loading, controller.navigationError == nil, !didOpen {
                didOpen = true; onOpen()
            }
        }
        .onDisappear { controller.invalidate() }
        #if os(macOS)
        .frame(minWidth: 700, minHeight: 550)
        #endif
    }
}

extension String {
    var nonEmptyMaterial: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
