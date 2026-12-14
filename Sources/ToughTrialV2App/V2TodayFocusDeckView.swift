import SwiftUI
import ToughTrialV2Core

struct V2TodayFocusDeckView: View {
    @ObservedObject var store: V2AppStore
    let mode: V2FocusCardMode
    let onStartTask: () -> Void
    let onShowThemes: () -> Void
    let onShowGallery: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(V2PixelCompanionCatalog.preferenceKey) private var preferredID = ""
    @State private var filter = V2FocusCardMixFilter.all
    @State private var card: V2FocusCard?
    @State private var companion: V2PixelCompanion?
    @State private var shuffle: V2PixelCompanion?
    @State private var shuffleTask: Task<Void, Never>?
    @State private var showSearch = false
    @State private var searchedCard: V2FocusCard?
    @State private var showRestEditor = false
    @State private var restTitle = ""
    @State private var material: V2MaterialDestination?
    @State private var issue: String?
    @State private var deck: Deck?
    @State private var locatedOutsidePool = false
    private let catalog = V2PixelCompanionCatalog.shared

    private var snapshot: V2AppSnapshot { store.engine.snapshot }
    private var preferences: V2FocusDeckPreferences { store.focusPreferences }
    private struct Request: Equatable, Sendable {
        let revision: UInt64
        let filter: V2FocusCardMixFilter
        let transcriptionDirectory: URL?
    }

    private struct Deck: Sendable {
        let request: Request
        let cards: [V2FocusCard]
        let message: String?
        let transcriptions: [V2TranscriptionRecord]
    }

    private var request: Request {
        Request(revision: store.engine.focusDeckRevision, filter: filter,
                transcriptionDirectory: store.materialTranscriptionDirectory)
    }

    private var pool: [V2FocusCard] { deck?.cards ?? [] }
    private var transcriptions: [V2TranscriptionRecord] { deck?.transcriptions ?? [] }

    @concurrent
    private static func load(_ request: Request, mode: V2FocusCardMode, snapshot: V2AppSnapshot,
                             preferences: V2FocusDeckPreferences) async -> Deck {
        let records = V2AppStore.materialTranscriptions(in: request.transcriptionDirectory)
        let cards = switch mode {
        case .deep: V2FocusCardEngine.deepPool(in: snapshot, preferences: preferences)
        case .light: V2FocusCardEngine.lightPool(mixFilter: request.filter, in: snapshot, preferences: preferences, transcriptions: records)
        case .rest: V2FocusCardEngine.restPool(preferences: preferences)
        }
        let message = mode == .rest ? nil : V2FocusCardEngine.validateFocusThemes(preferences.focusThemeIDs, in: snapshot.tasks).message
        return Deck(request: request, cards: cards, message: message, transcriptions: records)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if mode == .light {
                Picker("抽卡范围", selection: $filter) {
                    Text("混合抽").tag(V2FocusCardMixFilter.all)
                    Text("只抽轻任务").tag(V2FocusCardMixFilter.tasksOnly)
                    Text("只抽新内容").tag(V2FocusCardMixFilter.materialsOnly)
                }.pickerStyle(.segmented).accessibilityIdentifier("today.focus.filter")
            }
            if deck?.request != request {
                ProgressView("正在整理卡片…").frame(maxWidth: .infinity, minHeight: 140)
            } else if let card {
                if let message = deck?.message {
                    Text(message).font(.footnote).foregroundStyle(V2Theme.secondary)
                }
                paper(card).id(card.id)
                    .transition(reduceMotion ? .identity : .offset(y: 5).combined(with: .opacity))
                if locatedOutsidePool {
                    Text("从全库定位 · 当前聚焦卡池未包含这张卡").font(.footnote).foregroundStyle(V2Theme.secondary)
                } else if pool.count == 1 && mode != .rest {
                    Text("这个范围目前只有一张卡。").font(.footnote).foregroundStyle(V2Theme.secondary)
                }
            } else {
                Text("这个范围暂时没有卡片。").font(.headline)
                if let message = deck?.message {
                    Text(message).font(.subheadline).foregroundStyle(V2Theme.secondary)
                }
                Button("调整聚焦主题", action: onShowThemes).buttonStyle(.bordered)
            }
            if mode == .rest {
                Button("添加自定义放空卡", systemImage: "plus") { restTitle = ""; showRestEditor = true }
                    .frame(minHeight: 44)
            }
            Button("不满意？搜索或浏览全部", systemImage: "magnifyingglass") { showSearch = true }
                .frame(minHeight: 44)
                .accessibilityIdentifier("today.focus.search")
            if let issue { Text(issue).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive) }
        }
        .foregroundStyle(V2Theme.ink)
        .task(id: request) {
            let result = await Self.load(request, mode: mode, snapshot: snapshot, preferences: preferences)
            guard !Task.isCancelled, result.request == request else { return }
            deck = result
            if let target = store.focusCardDestination {
                locate(target)
            } else if let card, let current = result.cards.first(where: { $0.id == card.id }) {
                self.card = current
                locatedOutsidePool = false
            } else if !locatedOutsidePool {
                draw()
            }
        }
        .onChange(of: store.focusCardDestination) { _, target in
            guard deck?.request == request, let target, let task = store.engine.task(id: target),
                  mode == (task.energyLevel == .deep ? .deep : .light) else { return }
            locate(target)
        }
        .onChange(of: preferredID) { _, _ in if let card { apply(card) } }
        .onChange(of: reduceMotion) { _, active in if active { shuffleTask?.cancel(); shuffle = nil } }
        .onDisappear { shuffleTask?.cancel() }
        .v2Sheet(isPresented: $showSearch, onDismiss: {
            if let result = searchedCard {
                searchedCard = nil
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(220))
                    material = .init(id: result.targetID)
                }
            }
        }) {
            V2FocusSearchSheet(store: store, mode: mode, filter: filter, transcriptions: transcriptions) { selected, scope in
                guard deck?.request == request else { return false }
                if selected.kind == .material {
                    let eligible = scope == .library ? library.map(\.card) : pool
                    guard eligible.contains(where: { $0.id == selected.id }) else { return false }
                    searchedCard = selected
                    return true
                }
                return activate(selected, scope: scope)
            }
        }
        .v2Sheet(item: $material) { item in
            V2MaterialWorkbenchSheet(appStore: store, destination: item)
        }
        .v2Sheet(isPresented: $showRestEditor) {
            V2FocusModal(title: "自定义放空卡") {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("想怎么休息？", text: $restTitle).textFieldStyle(.roundedBorder)
                    Button("保存") {
                        if store.saveRestCard(restTitle) { showRestEditor = false }
                    }.buttonStyle(.borderedProminent)
                        .disabled(restTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let error = store.errorMessage { Text(error).foregroundStyle(V2Theme.ColorRole.destructive) }
                }
            }
        }
    }

    private var library: [V2FocusCardSearchResult] {
        V2FocusCardEngine.search(query: "", scope: .library, mode: mode, in: snapshot,
            preferences: preferences, transcriptions: transcriptions)
    }

    private func locate(_ taskID: String) {
        if let result = library.first(where: { $0.card.targetID == taskID && $0.card.kind == .task }) {
            locatedOutsidePool = !pool.contains(where: { $0.id == result.id })
            apply(result.card)
        } else {
            draw()
            issue = "这项任务现在无法从卡池启动，可以到任务详情查看。"
        }
        store.focusCardDestination = nil
    }

    private func scene(for card: V2FocusCard) -> V2PixelCompanion.Scene {
        if card.kind == .material { return .read }
        switch mode {
        case .deep: return .deep
        case .light: return .light
        case .rest: return .rest
        }
    }

    private func apply(_ next: V2FocusCard?) {
        let previous = companion?.id
        card = next
        companion = next.flatMap { catalog.choose(scene: scene(for: $0), preferredID: preferredID, excluding: previous) }
    }

    private func draw(animated: Bool = false) {
        locatedOutsidePool = false
        let next = V2FocusCardEngine.drawNext(from: pool, excluding: card?.id, seed: UInt64.random(in: .min ... .max))
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.24)) { apply(next) }
            shuffleTask?.cancel()
            shuffle = catalog.choose(scene: .shuffle)
            shuffleTask = Task {
                try? await Task.sleep(for: .milliseconds(420))
                if !Task.isCancelled { shuffle = nil }
            }
        } else { apply(next) }
        if animated, let next { AccessibilityNotification.Announcement(next.title).post() }
    }

    private func activate(_ selected: V2FocusCard, scope: V2FocusCardSearchScope) -> Bool {
        issue = nil
        guard deck?.request == request else { return false }
        let eligible = scope == .library ? library.map(\.card) : pool
        guard eligible.contains(where: { $0.id == selected.id }) ||
              (selected.kind == .task && store.engine.openExecutionSegments().first?.taskID == selected.targetID) else {
            issue = "这张卡的内容或归属已变化，请重新选择。"
            if scope == .currentPool { draw() }
            return false
        }
        switch selected.kind {
        case .task:
            guard store.startFocusCardTask(id: selected.targetID) else {
                issue = store.errorMessage ?? "任务暂时无法启动。"
                return false
            }
            onStartTask()
        case .material:
            material = .init(id: selected.targetID)
        case .rest:
            if store.focusRestStartedAt != nil { store.focusRestStartedAt = nil }
            else if !store.beginFocusRest() { issue = store.errorMessage; return false }
        }
        return true
    }

    private func paper(_ card: V2FocusCard) -> some View {
        let scene = scene(for: card)
        let shape = RoundedRectangle(cornerRadius: 22)
        return VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { cardText(card).frame(minWidth: 190); artwork.frame(width: 144) }
                VStack(alignment: .leading, spacing: 10) { artwork.frame(maxWidth: .infinity); cardText(card) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LinearGradient(colors: scene.colors, startPoint: .leading, endPoint: .bottomTrailing)
                Canvas { context, size in
                    for x in stride(from: 3.0, to: size.width, by: 6) {
                        for y in stride(from: 3.0, to: size.height, by: 6) {
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1, height: 1)),
                                with: .color(V2Theme.ink.opacity(0.15 * x / size.width)))
                        }
                    }
                }.accessibilityHidden(true)
            }
            Path { path in
                path.move(to: .zero); path.addLine(to: CGPoint(x: 1200, y: 0))
            }.stroke(V2Theme.line, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                .frame(height: 1).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack { cardActions(card) }
                VStack(alignment: .leading, spacing: 8) { cardActions(card) }
            }.padding(.horizontal, 16).padding(.vertical, 10)
            if card.kind == .task, !snapshot.captureMaterialSources(targetID: card.targetID).isEmpty {
                V2TaskMaterialSources(store: store, taskID: card.targetID).padding([.horizontal, .bottom], 16)
            }
        }
        .background(V2Theme.ColorRole.surfaceRaised)
        .clipShape(shape)
        .overlay(shape.strokeBorder(V2Theme.line))
        .shadow(color: V2Theme.ink.opacity(0.07), radius: 12, y: 6)
        .background {
            shape.strokeBorder(V2Theme.line).padding(.horizontal, 5).offset(y: 5)
            shape.strokeBorder(V2Theme.line).padding(.horizontal, 10).offset(y: 10)
        }.padding(.bottom, 10)
    }

    @ViewBuilder private func cardActions(_ card: V2FocusCard) -> some View {
        Button {
            _ = activate(card, scope: locatedOutsidePool ? .library : .currentPool)
        } label: {
            Text(primaryLabel(for: card)).frame(minHeight: 38).padding(.horizontal, 8)
        }.buttonStyle(.borderedProminent).disabled(!store.canWrite && card.kind != .material)
            .accessibilityIdentifier("today.focus.primary")
        if pool.count > 1 || locatedOutsidePool {
            Button("换一张", systemImage: "shuffle") { issue = nil; draw(animated: true) }
                .frame(minHeight: 44).accessibilityIdentifier("today.focus.shuffle")
        }
    }

    private func cardText(_ card: V2FocusCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("today.focus.card.title")
            if let firstStep = card.firstStep {
                Text("最小第一步").font(.caption.weight(.semibold)).foregroundStyle(V2Theme.secondary)
                Text(firstStep).font(.body)
            }
            if card.kind == .rest, let started = store.focusRestStartedAt {
                Text(started, style: .timer).font(V2Theme.TypeRole.timerLarge)
                    .accessibilityLabel("放空计时")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artwork: some View {
        Button(action: onShowGallery) {
            if let item = shuffle ?? companion {
                V2PixelGIFImageView(companion: item).frame(height: 92)
            } else { Image(systemName: "sparkles").frame(minWidth: 44, minHeight: 44) }
        }
        .buttonStyle(.plain).accessibilityLabel(companion.map { "像素伙伴图鉴 · " + $0.title } ?? "像素伙伴图鉴")
    }

    private func primaryLabel(for card: V2FocusCard) -> String {
        switch card.kind {
        case .task: "就做这个"
        case .material: "打开阅读"
        case .rest: store.focusRestStartedAt == nil ? "开始放空" : "结束放空"
        }
    }
}

struct V2FocusModal<Content: View>: View {
    let title: String
    var closeTitle = "关闭"
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                content().frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }.background(V2Theme.page)
                .navigationTitle(title).v2InlineNavigationTitle()
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(closeTitle) { dismiss() } } }
        }
        .tint(V2Theme.blue).preferredColorScheme(.light)
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 370)
        #endif
    }
}

struct V2FocusThemePicker: View {
    @ObservedObject var store: V2AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [String] = []
    @State private var documentID = ""

    var body: some View {
        let validation = V2FocusCardEngine.validateFocusThemes(selected, in: store.engine.snapshot.tasks)
        V2FocusModal(title: "聚焦主题", closeTitle: "取消") {
            VStack(alignment: .leading, spacing: 10) {
                Text("选择 2–4 个方向，抽取其中的任务与待看资料。").font(.subheadline)
                ForEach(validation.unavailableIDs, id: \.self) { id in
                    Button("移除失效方向 · " + (store.engine.task(id: id)?.title ?? id), systemImage: "minus.circle") {
                        selected.removeAll { $0 == id }
                    }.frame(minHeight: 44, alignment: .leading)
                }
                ForEach(store.focusThemeNodes) { node in
                    Toggle(node.path.joined(separator: " › "), isOn: Binding(
                        get: { selected.contains(node.id) },
                        set: { checked in
                            if checked { selected.append(node.id) }
                            else { selected.removeAll { $0 == node.id } }
                        }
                    )).frame(minHeight: 44).disabled(selected.count >= 4 && !selected.contains(node.id))
                }
                if let message = validation.message { Text(message).font(.footnote).foregroundStyle(V2Theme.secondary) }
                if selected.count == 4 { Text("已选满四个方向。取消一项后可以替换。").font(.footnote).foregroundStyle(V2Theme.secondary) }
                Button("应用") { if store.saveFocusThemes(selected, documentID: documentID) { dismiss() } }
                    .buttonStyle(.borderedProminent).disabled(!validation.isValid || !store.canWrite)
                if let error = store.errorMessage { Text(error).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive) }
            }
        }.onAppear { selected = store.focusPreferences.focusThemeIDs; documentID = store.focusDocumentID }
    }
}

private struct V2FocusSearchSheet: View {
    @ObservedObject var store: V2AppStore
    let mode: V2FocusCardMode
    let filter: V2FocusCardMixFilter
    let transcriptions: [V2TranscriptionRecord]
    let onSelect: (V2FocusCard, V2FocusCardSearchScope) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var scope = V2FocusCardSearchScope.currentPool
    @State private var issue: String?

    private struct Search: Equatable, Sendable {
        let query: String
        let scope: V2FocusCardSearchScope
        let revision: UInt64
    }
    @State private var completed: Search?
    @State private var matches: [V2FocusCardSearchResult] = []

    private var search: Search { Search(query: query, scope: scope, revision: store.engine.focusDeckRevision) }

    @concurrent
    private static func results(for input: Search, mode: V2FocusCardMode, filter: V2FocusCardMixFilter,
                                snapshot: V2AppSnapshot, preferences: V2FocusDeckPreferences,
                                transcriptions: [V2TranscriptionRecord]) async -> [V2FocusCardSearchResult] {
        V2FocusCardEngine.search(query: input.query, scope: input.scope, mode: mode, mixFilter: filter,
                                in: snapshot, preferences: preferences, transcriptions: transcriptions)
    }

    var body: some View {
        V2FocusModal(title: "搜索与浏览") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("搜索范围", selection: $scope) {
                    Text("当前档位卡池").tag(V2FocusCardSearchScope.currentPool)
                    Text("全部任务与资料").tag(V2FocusCardSearchScope.library)
                }.pickerStyle(.segmented)
                TextField("搜索标题或内容", text: $query).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("today.focus.search.query")
                if let issue { Text(issue).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive) }
                if completed != search {
                    ProgressView("正在查找…")
                } else if matches.isEmpty {
                    Text("没有匹配结果。可以更换关键词或搜索范围。").foregroundStyle(V2Theme.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(completed == search ? matches : []) { result in
                        Button {
                            guard completed == search else { return }
                            if onSelect(result.card, scope) { dismiss() }
                            else { issue = store.errorMessage ?? "这张卡已变化，请重新选择。" }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                switch result.card.kind {
                                case .task: Label(result.card.title, systemImage: "play.circle")
                                case .material: Label(result.card.title, systemImage: "book")
                                case .rest: Label(result.card.title, systemImage: "cloud")
                                }
                                if let context = result.context {
                                    Text(context).lineLimit(2).font(.caption).foregroundStyle(V2Theme.secondary)
                                }
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
        .task(id: search) {
            let input = search
            if !input.query.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            let results = await Self.results(for: input, mode: mode, filter: filter, snapshot: store.engine.snapshot,
                                             preferences: store.focusPreferences, transcriptions: transcriptions)
            guard !Task.isCancelled, input == search else { return }
            matches = results
            completed = input
        }
    }
}

struct V2TaskFocusEditor: View {
    @ObservedObject var store: V2AppStore
    let task: V2Task
    var onSave: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var energy: V2TaskEnergyLevel?
    @State private var firstStep = ""

    var body: some View {
        V2FocusModal(title: "精力档与第一步", closeTitle: "取消") {
            VStack(alignment: .leading, spacing: 14) {
                Text(task.title).font(.headline)
                Picker("精力档", selection: $energy) {
                    Text("未指定").tag(nil as V2TaskEnergyLevel?)
                    Text("攻克难关").tag(Optional(V2TaskEnergyLevel.deep))
                    Text("轻松推进").tag(Optional(V2TaskEnergyLevel.light))
                }.pickerStyle(.segmented)
                TextField("最小第一步（可选）", text: $firstStep, axis: .vertical).textFieldStyle(.roundedBorder)
                Button("保存") {
                    if store.saveTaskFocus(task, energy: energy, firstStep: firstStep) { onSave(); dismiss() }
                }.buttonStyle(.borderedProminent).disabled(!store.canWrite)
                if let error = store.errorMessage { Text(error).font(.footnote).foregroundStyle(V2Theme.ColorRole.destructive) }
            }
        }.onAppear { energy = task.energyLevel; firstStep = task.firstStep ?? "" }
    }
}
