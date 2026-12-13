import AVFoundation
import AVKit
import CoreTransferable
import PhotosUI
import SwiftUI
import ToughTrialV2Core
import UniformTypeIdentifiers

private struct V2SelectedTranscriptionVideo: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("picked-video-\(UUID().uuidString).\(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)")
            try FileManager.default.copyItem(at: received.file, to: destination)
            return Self(url: destination)
        }
    }
}

struct V2TranscriptionView: View {
    private let appStore: V2AppStore?
    @Binding private var incomingURL: URL?
    @StateObject private var store: V2TranscriptionStore
    @State private var path: [UUID] = []
    @State private var query = ""
    @State private var importing = false
    @State private var selectedVideo: PhotosPickerItem?
    @State private var importingMedia = false
    @State private var issue: String?

    private var filteredRecords: [V2TranscriptionRecord] { store.records.filter { $0.matches(query) } }

    init(directory: URL? = nil, incomingURL: Binding<URL?> = .constant(nil), appStore: V2AppStore? = nil) {
        self.appStore = appStore
        _incomingURL = incomingURL
        let store = directory.map { V2TranscriptionStore(directory: $0) } ?? V2TranscriptionStore.shared
        #if DEBUG
        // Isolated UI fixtures use real local WAV data and persistence, never service credentials.
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1", store.records.isEmpty,
           let fixture = ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_TRANSCRIPTION"] {
            var record = V2TranscriptionRecord(title: "转录测试录音", source: .audio, mediaFileName: "fixture.wav",
                status: fixture == "processing" ? .processing : ["complete", "reading"].contains(fixture) ? .complete : .draft,
                transcript: fixture == "draft" ? "" : "这是本机保存的测试逐字稿。",
                summary: fixture == "draft" ? nil : "测试摘要")
            if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_REFINEMENT"] == "continued" {
                for index in 0..<6 {
                    let text = index == 0 ? record.transcript : "第\(index + 1)段合成测试文字。"
                    record.segments.append(V2TranscriptionSegment(start: Double(index * 10),
                        end: Double((index + 1) * 10), text: text))
                }
            }
            if fixture == "reading" {
                record.provider = .funASR
                record.segments = (0..<4).map { index in
                    .init(start: Double(index * 300), end: Double((index + 1) * 300),
                          text: String(repeating: "第\(index + 1)段原始录音内容需要完整显示不能被下方遮挡。", count: 50))
                }
                record.transcript = record.segments.map(\.text).joined(separator: "\n")
                record.summary = (1...30).map { "摘要第\($0)段。这是用于验证上下滚动的长摘要，需要完整阅读所有内容。" }.joined(separator: "\n\n")
                record.readableBlocks = record.segments.enumerated().map { index, segment in
                    .init(text: String(repeating: "第\(index + 1)段整理后的内容，已经补充标点和段落。\n\n", count: 8),
                          start: segment.start, end: segment.end)
                }
            }
            if let wav = try? V2RecordedSpeechClient.wavData(pcm: Data(repeating: 0, count: 32_000)) {
                try? wav.write(to: store.mediaURL(for: record))
                try? store.update(record)
            }
        }
        #endif
        _store = StateObject(wrappedValue: store)
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    importActions
                    if let message = store.issue ?? issue {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(V2Theme.orange)
                            .accessibilityIdentifier("transcription.issue")
                    }
                    if importingMedia { ProgressView("正在保存原文件…") }
                    if store.records.isEmpty {
                        ContentUnavailableView("把声音留成可查的文字", systemImage: "waveform",
                            description: Text("导入语音备忘录或相册视频，转录后就能按内容搜索。"))
                            .frame(maxWidth: .infinity, minHeight: 330)
                    } else if filteredRecords.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .frame(maxWidth: .infinity, minHeight: 260)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(filteredRecords) { record in
                                NavigationLink(value: record.id) {
                                    recordRow(record)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("transcription.open.\(record.id)")
                            }
                        }
                    }
                }
                .padding(20)
            }
            .scrollContentBackground(.hidden)
            .background(V2Theme.page)
            .foregroundStyle(V2Theme.ink)
            .navigationTitle("转录")
            .toolbar {
                if let appStore {
                    ToolbarItem(placement: .primaryAction) { V2SyncStatusButton(store: appStore) }
                }
            }
            .searchable(text: $query, prompt: "搜索文件名、摘要或逐字稿")
            .navigationDestination(for: UUID.self) { id in
                V2TranscriptionDetailView(store: store, recordID: id)
            }
            .onAppear { importIncomingFile() }
            .onChange(of: incomingURL) { _, _ in importIncomingFile() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie], allowsMultipleSelection: false) { result in
                switch result {
                case let .success(urls):
                    guard let url = urls.first else { return }
                    let type = UTType(filenameExtension: url.pathExtension)
                    importMedia(url, source: type?.conforms(to: .movie) == true ? .video : .audio)
                case let .failure(error): issue = error.localizedDescription
                }
            }
            .onChange(of: selectedVideo) { _, item in
                guard let item else { return }
                Task {
                    defer { selectedVideo = nil }
                    do {
                        guard let video = try await item.loadTransferable(type: V2SelectedTranscriptionVideo.self) else {
                            throw V2TranscriptionProcessingError.noAudio
                        }
                        defer { try? FileManager.default.removeItem(at: video.url) }
                        await importMedia(video.url, source: .video)
                    } catch { issue = error.localizedDescription }
                }
            }
        }
        .preferredColorScheme(.light)
    }

    private var importActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建转录").font(.headline)
            HStack(spacing: 10) {
                PhotosPicker(selection: $selectedVideo, matching: .videos) {
                    Label("相册视频", systemImage: "video")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("transcription.import.photos")
                Button { importing = true } label: {
                    Label("文件录音或视频", systemImage: "doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("transcription.import.files")
            }
            .disabled(importingMedia)
            Text("语音备忘录可从“分享 → 在 Tough Trial 中打开”导入；若未显示，也可先存到“文件”。")
                .font(.caption).foregroundStyle(V2Theme.secondary)
        }
        .padding(16)
        .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private func recordRow(_ record: V2TranscriptionRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: record.source == .video ? "video.fill" : "waveform")
                    .foregroundStyle(V2Theme.blue)
                Text(record.title).font(.headline).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(V2Theme.tertiary)
            }
            if !record.preview.isEmpty {
                Text(record.preview).font(.subheadline).foregroundStyle(V2Theme.secondary).lineLimit(2)
            }
            if let job = store.jobs[record.id] {
                Label(job.progress, systemImage: "waveform")
                    .font(.caption).foregroundStyle(V2Theme.blue)
                    .accessibilityIdentifier("transcription.job.row")
            }
            Text("\(record.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(record.provider == .apple ? "苹果原生" : record.provider == .funASR ? "FunASR" : "未开始") · \(statusLabel(record.status))")
                .font(.caption).foregroundStyle(V2Theme.tertiary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private func statusLabel(_ status: V2TranscriptionRecord.Status) -> String {
        switch status {
        case .draft: "待转录"
        case .processing: "正在转录"
        case .failed: "可继续"
        case .complete: "已完成"
        }
    }

    private func importMedia(_ url: URL, source: V2TranscriptionRecord.Source) {
        Task { await importMedia(url, source: source) }
    }

    private func importIncomingFile() {
        guard let url = incomingURL else { return }
        incomingURL = nil
        let type = UTType(filenameExtension: url.pathExtension)
        importMedia(url, source: type?.conforms(to: .movie) == true ? .video : .audio)
    }

    private func importMedia(_ url: URL, source: V2TranscriptionRecord.Source) async {
        importingMedia = true
        defer { importingMedia = false }
        do {
            let record = try await store.importMedia(from: url, source: source)
            issue = nil
            path.append(record.id)
        } catch { issue = error.localizedDescription }
    }
}

private struct V2TranscriptionDetailView: View {
    @ObservedObject var store: V2TranscriptionStore
    let recordID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var provider: V2TranscriptionRecord.Provider
    @State private var issue: String?
    @State private var editingSummary = false
    @State private var editedSummary = ""
    @State private var confirmingDelete = false
    @State private var showingDiagnostics = false
    @State private var copiedDiagnostics = false

    init(store: V2TranscriptionStore, recordID: UUID) {
        self.store = store
        self.recordID = recordID
        _provider = State(initialValue: store.record(recordID)?.provider
            ?? (V2SpeechSettings.provider == .apple ? .apple : .funASR))
    }

    private var job: V2TranscriptionJob? { store.jobs[recordID] }
    private var processingStage: String { job?.progress ?? "正在准备转录…" }
    private var generatingSummary: Bool { job?.kind == .summary }
    private var readingProgress: String? { job?.kind == .refinement ? job?.progress : nil }
    private var record: V2TranscriptionRecord? { store.record(recordID) }

    var body: some View {
        ScrollView {
            if let record {
                LazyVStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(record.title).font(.title2.bold()).lineSpacing(4)
                            .foregroundStyle(V2Theme.ink)
                        Text("\(record.source == .video ? "相册或文件视频" : "录音文件") · \(record.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(V2Theme.secondary)
                    }
                    if record.status != .complete { preparation(record) }
                    if let job {
                        Text(job.backgroundMessage).font(.caption).foregroundStyle(V2Theme.secondary)
                            .accessibilityIdentifier("transcription.job.background")
                    }
                    if let message = issue ?? store.jobIssues[recordID] ?? record.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(V2Theme.orange)
                            .accessibilityIdentifier("transcription.issue")
                    }
                    if let details = store.jobDiagnostics[recordID] ?? record.diagnosticDetails {
                        DisclosureGroup(isExpanded: $showingDiagnostics) {
                            Text(details).font(.caption.monospaced()).textSelection(.enabled)
                                .accessibilityIdentifier("transcription.diagnostics.text")
                            Button(copiedDiagnostics ? "已复制诊断信息" : "复制诊断信息") {
                                V2Platform.copy(details); copiedDiagnostics = true
                            }
                            .accessibilityIdentifier("transcription.diagnostics.copy")
                            .frame(minHeight: 44)
                        } label: { Text("诊断信息") }
                        .foregroundStyle(V2Theme.secondary)
                    }
                    summarySection(record)
                    transcriptSection(record)
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
            }
        }
        .background(V2Theme.page)
        .accessibilityIdentifier("transcription.detail.scroll")
        .foregroundStyle(V2Theme.ink)
        .v2InlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("删除记录与原文件", role: .destructive) { confirmingDelete = true }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityIdentifier("transcription.record.menu")
            }
        }
        .confirmationDialog("删除这条转录记录及本机原文件？", isPresented: $confirmingDelete) {
            Button("删除", role: .destructive) {
                do { try store.delete(recordID); dismiss() }
                catch { issue = error.localizedDescription }
            }
            Button("取消", role: .cancel) { }
        }
        .sheet(isPresented: $editingSummary) {
            NavigationStack {
                TextEditor(text: $editedSummary).padding()
                    .accessibilityIdentifier("transcription.summary.input")
                    .navigationTitle("编辑摘要")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editingSummary = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                guard var current = record else { return }
                                current.summary = editedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                                do { try store.update(current); issue = nil; editingSummary = false }
                                catch { issue = error.localizedDescription }
                            }
                        }
                    }
            }
        }
    }

    private func preparation(_ record: V2TranscriptionRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(record.status == .processing ? "正在转录" : "准备转录").font(.headline)
            Picker("识别方式", selection: $provider) {
                Text("苹果原生").tag(V2TranscriptionRecord.Provider.apple)
                Text("FunASR 云端").tag(V2TranscriptionRecord.Provider.funASR)
            }
            .pickerStyle(.segmented)
            .disabled(record.status == .processing)
            .accessibilityIdentifier("transcription.provider")
            Text(provider == .apple
                ? "音频在本机识别。需要 iOS 26 / macOS 26 和中文语音模型。"
                : "只上传音轨到阿里云百炼，不上传视频画面；每段最多 5 分钟，按服务用量计费。")
                .font(.subheadline).foregroundStyle(V2Theme.secondary)
            if record.status == .failed, provider == .apple, !record.transcript.isEmpty {
                Text(record.provider == .apple && !record.segments.isEmpty
                    ? "从上次保存的位置继续，已有文字会保留。"
                    : "这次从头识别，新文字返回后才替换已有内容。")
                    .font(.caption).foregroundStyle(V2Theme.secondary)
            }
            Text("转录完成后，若已配置 AI 服务，逐字稿会发送给该服务整理文字和生成摘要；原始稿与原文件保留在本机。")
                .font(.caption).foregroundStyle(V2Theme.secondary)
            if record.status == .processing || job?.kind == .transcription {
                ProgressView(processingStage)
                    .tint(V2Theme.blue)
                    .accessibilityIdentifier("transcription.progress")
                Button("暂停，稍后继续") { store.cancelJob(recordID) }
                    .disabled(job?.cancelling == true)
                    .foregroundStyle(V2Theme.blue)
                    .accessibilityIdentifier("transcription.pause")
            } else {
                Button(record.status == .failed ? "继续转录" : "开始转录") { start(record) }
                    .disabled(job != nil)
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("transcription.start")
                NavigationLink("打开语音设置") { V2SpeechSettingsView() }
                    .foregroundStyle(V2Theme.blue)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private func summarySection(_ record: V2TranscriptionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("自动摘要", systemImage: "text.alignleft").font(.headline)
                Spacer()
                if record.summary != nil {
                    Button("编辑") { editedSummary = record.summary ?? ""; editingSummary = true }
                        .font(.subheadline).foregroundStyle(V2Theme.blue)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(record.status == .processing || job != nil)
                        .accessibilityIdentifier("transcription.summary.edit")
                }
            }
            if let summary = record.summary, !summary.isEmpty {
                Text(summary).textSelection(.enabled)
                    .font(.subheadline).lineSpacing(5)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                NavigationLink {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            Text(record.title).font(.subheadline.weight(.medium))
                                .foregroundStyle(V2Theme.secondary)
                            Divider()
                            V2TranscriptionParagraphs(text: summary, emphasizesHeadings: true)
                            Text("摘要结束").font(.caption).foregroundStyle(V2Theme.tertiary)
                                .accessibilityIdentifier("transcription.summary.end")
                        }
                        .frame(maxWidth: 640, alignment: .leading)
                        .padding(24).padding(.bottom, 24)
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("transcription.summary.scroll")
                    .background(V2Theme.page)
                    .navigationTitle("自动摘要")
                    .v2InlineNavigationTitle()
                } label: {
                    V2TranscriptionReadingLink(title: "阅读全文")
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("transcription.summary.open")
            } else {
                Text(record.transcript.isEmpty ? "转录完成后显示摘要。" : "摘要尚未生成；完整逐字稿已经保存。")
                    .foregroundStyle(V2Theme.secondary)
            }
            if !record.transcript.isEmpty {
                Button(generatingSummary ? "正在生成摘要…" : "重新生成摘要") { summarize(record) }
                    .font(.caption).frame(minHeight: 44)
                    .disabled(record.status == .processing || job != nil)
                    .foregroundStyle(V2Theme.blue)
                    .accessibilityIdentifier("transcription.summary.retry")
                if generatingSummary {
                    Button("取消生成") { store.cancelJob(recordID) }
                        .disabled(job?.cancelling == true)
                        .frame(minHeight: 44)
                }
            }
            if record.status == .processing {
                Text("转录中暂时无法编辑；暂停后可以修改已保存的内容。")
                    .font(.caption).foregroundStyle(V2Theme.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private func transcriptSection(_ record: V2TranscriptionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("逐字稿", systemImage: "text.quote").font(.headline)
                Spacer()
                if record.readableBlocks != nil {
                    Text("已整理").font(.caption.weight(.medium)).foregroundStyle(V2Theme.blue)
                }
            }
            if let readingProgress {
                ProgressView(readingProgress)
                Button("取消整理") { store.cancelJob(recordID) }.frame(minHeight: 44)
                    .disabled(job?.cancelling == true)
            }
            if record.transcript.isEmpty {
                Text("原文件已保存，等待转录。")
                    .foregroundStyle(V2Theme.secondary)
            } else {
                Text(record.readableBlocks?.first?.text ?? record.transcript)
                    .font(.subheadline).lineSpacing(5).lineLimit(4)
                    .foregroundStyle(V2Theme.ink)
            }
            NavigationLink {
                V2TranscriptionTextView(store: store, recordID: recordID)
            } label: {
                V2TranscriptionReadingLink(title: "阅读全文与回听")
            }
            .accessibilityIdentifier("transcription.transcript.open")
            .foregroundStyle(V2Theme.blue)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private func start(_ record: V2TranscriptionRecord) {
        issue = nil; showingDiagnostics = false; copiedDiagnostics = false
        store.startTranscription(record, provider: provider)
    }

    private func summarize(_ record: V2TranscriptionRecord) {
        issue = nil
        store.startSummary(record)
    }

}

private struct V2TranscriptionReadingLink: View {
    let title: String

    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
        }
        .foregroundStyle(V2Theme.blue)
        .padding(.horizontal, 14).frame(minHeight: 48)
        .background(V2Theme.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

private struct V2TranscriptionParagraphs: View {
    let text: String
    var emphasizesHeadings = false

    var body: some View {
        ForEach(Array(V2TranscriptionReading.paragraphs(text).enumerated()), id: \.offset) { _, paragraph in
            let content = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            let heading = emphasizesHeadings && content.count <= 18
                && (content.hasSuffix("：") || content.hasSuffix(":"))
            Text(content)
                .font(heading ? .headline : .body).lineSpacing(8)
                .foregroundStyle(V2Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

private struct V2TranscriptionTextView: View {
    @ObservedObject var store: V2TranscriptionStore
    let recordID: UUID
    @State private var editing = false
    @State private var draft = ""
    @State private var issue: String?
    @State private var player: AVPlayer?
    @State private var playing = false
    @State private var showOriginal = false

    private var job: V2TranscriptionJob? { store.jobs[recordID] }
    private var refining: Bool { job?.kind == .refinement }
    private var progress: String { job?.progress ?? "" }
    private var record: V2TranscriptionRecord? { store.record(recordID) }

    var body: some View {
        ScrollView {
            if let record {
                LazyVStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 14) {
                        if record.source == .video {
                            VideoPlayer(player: player)
                                .frame(height: 230)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        } else {
                            Button(playing ? "暂停原录音" : "播放原录音", systemImage: playing ? "pause.fill" : "play.fill") {
                                if playing { player?.pause() } else { player?.play() }
                                playing.toggle()
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("transcription.audio.play")
                        }
                        HStack {
                            Text("阅读与回听").font(.headline)
                            Spacer()
                            Button("编辑原始稿") { draft = record.transcript; editing = true }
                                .font(.subheadline)
                                .disabled(record.status == .processing || job != nil)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("transcription.transcript.edit")
                        }
                        if let message = issue ?? store.jobIssues[recordID] ?? record.errorMessage {
                            Text(message).foregroundStyle(V2Theme.orange)
                        }
                        if record.readableBlocks != nil {
                            Picker("文字版本", selection: $showOriginal) {
                                Text("整理稿").tag(false)
                                Text("原始稿").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("transcription.reading.version")
                        }
                        Text(record.readableBlocks != nil && !showOriginal
                             ? "AI 已补标点、分段并去除口头重复，可切换原始稿核对。"
                             : "原始识别文字保留不变，整理后可切换对照。")
                            .font(.caption).foregroundStyle(V2Theme.secondary)
                        if refining {
                            ProgressView(progress)
                            Button("取消整理") { store.cancelJob(recordID) }
                                .disabled(job?.cancelling == true)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("transcription.reading.cancel")
                        } else {
                            Button(record.readableBlocks == nil ? "整理逐字稿" : "重新整理") { refine(record) }
                                .buttonStyle(.bordered)
                                .disabled(record.transcript.isEmpty || record.status == .processing || job != nil)
                                .accessibilityIdentifier("transcription.reading.refine")
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                    if let job {
                        Text(job.backgroundMessage).font(.caption).foregroundStyle(V2Theme.secondary)
                            .accessibilityIdentifier("transcription.job.background")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.readableBlocks != nil && !showOriginal ? "整理稿" : "原始稿")
                            .font(.title3.bold())
                        if record.segments.isEmpty && !record.transcript.isEmpty {
                            Text("这份原稿没有时间信息，无法按文字定位播放。")
                                .font(.caption).foregroundStyle(V2Theme.secondary)
                        } else if record.provider == .funASR {
                            Text("点击时间回听原音 · 时间对应识别片段，并非逐句对齐")
                                .font(.caption).foregroundStyle(V2Theme.secondary)
                        }
                    }
                    .padding(.top, 8)
                    let blocks = !showOriginal ? record.readableBlocks ?? V2TranscriptionReading.sourceBlocks(record)
                        : V2TranscriptionReading.sourceBlocks(record)
                    if blocks.isEmpty { Text("暂无逐字稿。").foregroundStyle(V2Theme.secondary) }
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        VStack(alignment: .leading, spacing: 22) {
                            if let start = block.start, let end = block.end {
                                Button {
                                    player?.seek(to: CMTime(seconds: start, preferredTimescale: 600))
                                    player?.play(); playing = true
                                } label: {
                                    Label("\(record.provider == .funASR ? "片段 " : "")\(V2TranscriptionReading.time(start)) – \(V2TranscriptionReading.time(end))", systemImage: "play.circle")
                                        .font(.subheadline.monospacedDigit())
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 44)
                                        .background(V2Theme.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain).foregroundStyle(V2Theme.blue)
                                .accessibilityHint("从这个时间开始播放原录音")
                                .accessibilityIdentifier("transcription.transcript.seek")
                            }
                            V2TranscriptionParagraphs(text: block.text)
                        }
                        .padding(.bottom, 8)
                        Divider()
                    }
                    Text("逐字稿结束").font(.caption).foregroundStyle(V2Theme.tertiary)
                        .accessibilityIdentifier("transcription.transcript.end")
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
            }
        }
        .background(V2Theme.page)
        .foregroundStyle(V2Theme.ink)
        .accessibilityIdentifier("transcription.text.scroll")
        .navigationTitle("逐字稿")
        .v2InlineNavigationTitle()
        .onAppear {
            if let record { player = AVPlayer(url: store.mediaURL(for: record)) }
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            #endif
        }
        .onDisappear { player?.pause(); playing = false }
        .onChange(of: record?.readableBlocks) { _, blocks in
            if blocks != nil { showOriginal = false }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                TextEditor(text: $draft).padding()
                    .accessibilityIdentifier("transcription.transcript.input")
                    .navigationTitle("编辑逐字稿")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                guard var current = record else { return }
                                current.transcript = draft
                                current.segments = []
                                current.summary = nil
                                do { try store.update(current); issue = nil; editing = false }
                                catch { issue = error.localizedDescription }
                            }
                        }
                    }
            }
        }
    }

    private func refine(_ record: V2TranscriptionRecord) {
        issue = nil
        store.startRefinement(record)
    }
}
