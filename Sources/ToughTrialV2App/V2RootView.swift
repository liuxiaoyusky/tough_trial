import SwiftUI
import ToughTrialV2Core
import UniformTypeIdentifiers

struct V2RootView: View {
    @State private var store: V2AppStore?
    @State private var pendingURLs: [URL] = []

    var body: some View {
        Group {
            if let store {
                V2WorkspaceContent(appStore: store, pendingURLs: $pendingURLs)
            } else {
                ProgressView("正在打开本地资料…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(V2Theme.page)
                    .preferredColorScheme(.light)
                    .task {
                        let environment = ProcessInfo.processInfo.environment
                        if environment["TOUGH_TRIAL_UI_TESTING"] == "1" {
                            store = V2WorkspaceContent.makeUITestStore()
                        } else if environment["TOUGH_TRIAL_UI_TEST_EMPTY"] == "1" {
                            store = V2AppStore()
                        } else {
                            store = await V2AppStore.openWorkspace()
                        }
                    }
            }
        }
        .onOpenURL { pendingURLs.append($0) }
    }
}

private struct V2WorkspaceContent: View {
    @ObservedObject private var store: V2AppStore
    @Binding private var pendingURLs: [URL]
    @StateObject private var assistantStore: V2AssistantStore
    @ObservedObject private var plugins = V2PluginStore.shared
    @ObservedObject private var navigation = V2NavigationStore.shared
    @State private var showPlugins = false
    @State private var showHiddenCapture = false
    @State private var showHiddenToday = false
    @State private var showHiddenTasks = false
    @State private var standaloneQuickAction: V2QuickCaptureRequest?
    @ObservedObject private var financeNotifications = V2FinanceNotifications.shared
    @State private var financeDestination: V2FinancePlan?
    @State private var quickCaptureRequest: V2QuickCaptureRequest?
    @State private var selectedTab = V2NavigationID.today
    @State private var standaloneModule: V2NavigationID?
    @State private var incomingTranscriptionURL: URL?
    @State private var showHiddenAssistant = false
    @Environment(\.scenePhase) private var scenePhase
    private let recallDrawingStore: V2RecallDrawingStore

    init(appStore: V2AppStore, pendingURLs: Binding<[URL]>) {
        let isUITesting =
            ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1"
        recallDrawingStore = isUITesting
            ? V2RecallDrawingStore(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "ToughTrialUITesting-\(UUID().uuidString)",
                        isDirectory: true
                    )
            )
            : V2RecallDrawingStore()
        store = appStore
        _pendingURLs = pendingURLs
        _assistantStore = StateObject(wrappedValue: V2AssistantStore(appStore: appStore))
    }

    var body: some View {
        ZStack {
            if store.zenSession == nil {
                VStack(spacing: 0) {
                    if selectedTab != .transcription && selectedTab != .today {
                        HStack { Spacer(); V2SyncStatusButton(store: store) }
                            .padding(.horizontal, 16).background(V2Theme.page)
                    }
                    ZStack {
                        V2TasksView(store: store, isWorkspaceVisible: selectedTab == .tasks)
                            .opacity(selectedTab == .tasks ? 1 : 0).allowsHitTesting(selectedTab == .tasks)
                            .accessibilityHidden(selectedTab != .tasks)
                        if selectedTab != .tasks { rootContent }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    V2BottomNavigationBar(
                        navigation: navigation,
                        availableIDs: availableNavigationIDs,
                        selection: tabSelection
                    )
                }
            } else {
                Color.clear
                    .accessibilityHidden(true)
            }
        }
        .preferredColorScheme(.light)
        .v2Sheet(isPresented: $showPlugins) {
            NavigationStack { V2PluginsView(appStore: store).toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showPlugins = false }.accessibilityIdentifier("plugins.done") } } }
        }
        .v2Sheet(isPresented: $showHiddenCapture) {
            V2CaptureView(appStore: store, client: Self.captureTestClient, quickRequest: $quickCaptureRequest)
        }
        .v2Sheet(isPresented: $showHiddenToday) { V2TodayView(store: store) }
        .v2Sheet(isPresented: $showHiddenTasks) { V2TasksView(store: store) }
        .v2Sheet(item: $standaloneModule) { item in
            standaloneContent(item)
        }
        .v2Sheet(item: $standaloneQuickAction) { request in
            if request.action == .ledger { V2CaptureLedgerForm(store: V2CaptureStore(appStore: store)) }
            else if request.action == .task { V2QuickTaskForm(store: V2CaptureStore(appStore: store)) }
        }
        .v2Sheet(item: $financeDestination) { plan in
            NavigationStack {
                V2FinanceView(captureStore: V2CaptureStore(appStore: store), initialPlanID: plan.id)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { financeDestination = nil } } }
            }
        }
        .onChange(of: store.taskNavigation) { _, navigation in
            guard let navigation else { return }
            if navigation.destination == .today {
                store.state.selectedTaskID = navigation.taskID
                store.state.selectedTimelineItemID = (store.todayTimelineItems.first { navigation.planID != nil && $0.planItemID == navigation.planID }
                    ?? store.todayTimelineItems.first { $0.taskID == navigation.taskID })?.id
                if self.navigation.orderedTabs.contains(.today) { selectedTab = .today } else { showHiddenToday = true }
            } else {
                if self.navigation.orderedTabs.contains(.tasks) { selectedTab = .tasks }
                else if standaloneModule != nil { standaloneModule = .tasks }
                else { showHiddenTasks = true }
            }
        }
        .onChange(of: financeNotifications.selectedPlanID, initial: true) { _, id in
            guard let id else { return }
            if plugins.enabled("finance") { financeDestination = store.engine.snapshot.capture.finance?.plans.first { $0.id == id } }
            else { showPlugins = true }
            financeNotifications.selectedPlanID = nil
        }
        .onAppear {
            navigation.reconcile(availableIDs: availableNavigationIDs)
            if !navigation.orderedTabs.contains(selectedTab) { selectedTab = preferredNavigationTab }
            store.moduleSceneActive = scenePhase == .active
            store.reconcileStoppedModules()
            store.refreshDailyPlans()
            if scenePhase == .active { store.startForegroundScheduleSync(); store.reconcilePlanReminders() }
            #if DEBUG
            if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1",
               let value = ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_QUICK_URL"],
               let url = URL(string: value), let action = V2QuickCaptureAction(url: url), quickCaptureRequest == nil {
                quickCaptureRequest = .init(action: action); selectedTab = .capture
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .v2ModulesChanged)) { _ in
            store.reconcileStoppedModules()
            if plugins.enabled("sync") { store.startForegroundScheduleSync() } else { store.stopForegroundScheduleSync() }
            if !plugins.enabled("tasks") {
                store.scheduleReminderTask?.cancel()
                store.notificationService.cancel(planIDs: Set(store.engine.snapshot.planItems.map(\.id)))
            }
            Task { await financeNotifications.refresh(store.engine.snapshot.capture.finance?.plans ?? []) }
        }
        .onChange(of: plugins.preferences) { _, _ in
            navigation.reconcile(availableIDs: availableNavigationIDs)
            if !navigation.orderedTabs.contains(selectedTab) { selectedTab = preferredNavigationTab }
            if !plugins.enabled("assistant") { assistantStore.cancelCurrentTurn(); store.closePlanAgent() }
            if !plugins.enabled("sync") { store.pendingScheduleConflict = nil }
            if !plugins.enabled("capture") { showHiddenCapture = false }
            if !plugins.enabled("tasks") { showHiddenToday = false; showHiddenTasks = false }
        }
        .onChange(of: navigation.preferences) { _, _ in
            if !navigation.orderedTabs.contains(selectedTab) {
                selectedTab = preferredNavigationTab
            }
        }
        .onChange(of: scenePhase) { _, phase in
            store.moduleSceneActive = phase == .active
            if phase == .active {
                store.refreshDailyPlans()
                store.startForegroundScheduleSync()
                store.reconcilePlanReminders()
                Task { await financeNotifications.refresh(store.engine.snapshot.capture.finance?.plans ?? []) }
            }
            else { store.stopForegroundScheduleSync() }
        }
        .v2Sheet(isPresented: $showHiddenAssistant) { assistantHome }
        .onChange(of: store.isPlanPresented) { _, presented in
            guard presented else { return }
            guard plugins.enabled("assistant") else { store.closePlanAgent(); return }
            if let task = store.planningSourceTask {
                _ = assistantStore.openContextSession(for: V2AgentSourceTask(id: task.id, title: task.title, note: task.subtitle))
            }
            if navigation.orderedTabs.contains(.assistant) { selectedTab = .assistant }
            else { showHiddenAssistant = true }
            store.closePlanAgent()
        }
        .v2FullScreenCover(isPresented: zenPresentationBinding) {
            if let session = store.zenSession {
                V2ZenView(
                    session: session,
                    onToggle: { store.toggleZenSession() },
                    onFinish: { store.finishZen() },
                    onClose: store.closeZen
                )
                .interactiveDismissDisabled()
            }
        }
        .task {
            await financeNotifications.refresh(store.engine.snapshot.capture.finance?.plans ?? [])
            await store.runClock()
        }
        .onChange(of: pendingURLs, initial: true) { _, urls in
            guard !urls.isEmpty else { return }
            pendingURLs.removeAll()
            urls.forEach(open)
        }
    }

    private func open(_ url: URL) {
        if store.clockAlarmService.handle(url) { return }
        if let action = V2QuickCaptureAction(url: url) {
            guard action != .ledger || plugins.enabled("ledger"), action != .task || plugins.enabled("tasks"), action != .note || plugins.enabled("capture") else { showPlugins = true; return }
            store.closePlanAgent(); store.closeZen()
            if !plugins.enabled("capture") {
                standaloneQuickAction = .init(action: action)
                return
            }
            quickCaptureRequest = .init(action: action)
            if navigation.orderedTabs.contains(.capture) { selectedTab = .capture } else { showHiddenCapture = true }
        } else if url.scheme == "toughtrial", url.host == "today" {
            guard plugins.enabled("tasks") else { showPlugins = true; return }
            store.closePlanAgent(); store.closeZen()
            if navigation.orderedTabs.contains(.today) { selectedTab = .today } else { showHiddenToday = true }
        } else if url.isFileURL {
            let type = UTType(filenameExtension: url.pathExtension)
            guard type?.conforms(to: .audio) == true || type?.conforms(to: .movie) == true else { return }
            guard plugins.enabled("transcription") else { showPlugins = true; return }
            store.closePlanAgent(); store.closeZen()
            incomingTranscriptionURL = url
            if navigation.orderedTabs.contains(.transcription) { selectedTab = .transcription }
            else { standaloneModule = .transcription }
        }
    }

    private var availableNavigationIDs: Set<V2NavigationID> {
        Set(V2NavigationID.allCases.filter { item in
            guard V2ReleaseScope.allows(navigationID: item) else { return false }
            guard let moduleID = item.requiredModuleID else { return true }
            return plugins.enabled(moduleID)
        })
    }

    private var preferredNavigationTab: V2NavigationID {
        navigation.orderedTabs.contains(.today) ? .today : (navigation.orderedTabs.first(where: { $0 != .morePlugins }) ?? .morePlugins)
    }

    @ViewBuilder
    private var rootContent: some View {
        switch selectedTab {
        case .assistant:
            assistantHome
        case .today:
            V2TodayView(store: store)
        case .tasks:
            V2TasksView(store: store)
        case .capture:
            V2CaptureView(appStore: store, client: Self.captureTestClient, quickRequest: $quickCaptureRequest)
        case .recall:
            V2RecallView(store: store, drawingStore: recallDrawingStore)
        case .ownProfile:
            V2OwnProfileView()
        case .transcription:
            V2TranscriptionView(incomingURL: $incomingTranscriptionURL, appStore: store)
        case .exploration:
            V2ExplorationView(store: store, openTree: openExplorationTree)
        case .morePlugins:
            V2MorePluginsView(
                appStore: store,
                navigation: navigation,
                availableIDs: availableNavigationIDs,
                openModule: openModuleFromMore
            )
        }
    }

    @ViewBuilder
    private func standaloneContent(_ item: V2NavigationID) -> some View {
        switch item {
        case .assistant: assistantHome
        case .today: V2TodayView(store: store)
        case .tasks: V2TasksView(store: store)
        case .capture: V2CaptureView(appStore: store, client: Self.captureTestClient, quickRequest: $quickCaptureRequest)
        case .recall: V2RecallView(store: store, drawingStore: recallDrawingStore)
        case .ownProfile: V2OwnProfileView()
        case .transcription: V2TranscriptionView(incomingURL: $incomingTranscriptionURL, appStore: store)
        case .exploration: V2ExplorationView(store: store, openTree: openExplorationTree)
        case .morePlugins: EmptyView()
        }
    }

    private func openExplorationTree(_ id: String) {
        guard plugins.enabled("tasks") else { showPlugins = true; return }
        store.closePlanAgent()
        if navigation.orderedTabs.contains(.tasks) { standaloneModule = nil }
        store.taskNavigation = .init(taskID: id, destination: .tree, showTreeOverview: true)
    }

    private func openModuleFromMore(_ item: V2NavigationID) {
        guard availableNavigationIDs.contains(item) else { return }
        if item == .recall { store.refreshRecallEvidence() }
        if navigation.orderedTabs.contains(item) { selectedTab = item }
        else { standaloneModule = item }
    }

    private var assistantHome: some View {
        V2AssistantView(store: assistantStore, appStore: store, onExit: {
            showHiddenAssistant = false
            selectedTab = navigation.orderedTabs.contains(.today) ? .today : preferredNavigationTab
        }, embedded: true, onOpenSource: { id in
            guard plugins.enabled("tasks") else { showPlugins = true; return }
            store.assistantReturnTaskID = id
            if navigation.orderedTabs.contains(.tasks) { selectedTab = .tasks }
            else { showHiddenTasks = true }
        })
    }

    private var assistantEntry: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(V2Theme.blue)
            Text("说点什么，交给助手整理").font(.headline)
            Button("打开助手") { store.openPlanAgent() }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("plugins.assistant.fallback")
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(V2Theme.page)
    }

    private static var captureTestClient: (any V2CaptureClient)? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_CAPTURE"] == "1" { return V2CaptureUITestClient() }
        #endif
        return nil
    }

    private var tabSelection: Binding<V2NavigationID> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                if newTab == .recall { store.refreshRecallEvidence() }
                selectedTab = newTab
            }
        )
    }

    private var zenPresentationBinding: Binding<Bool> {
        Binding(
            get: { store.zenSession != nil },
            set: { isPresented in
                if !isPresented {
                    store.closeZen()
                }
            }
        )
    }

    static func makeUITestStore() -> V2AppStore {
#if DEBUG
        if V2RecurringRulesUITestFixture.isEnabled { return V2RecurringRulesUITestFixture.makeStore() }
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_TIME_CORRECTION"] == "1" {
            let engine = V2Engine()
            let now = Date()
            let task = try! engine.createTask(title: "跨夜跑步", at: now.addingTimeInterval(-43200))
            let segment = try! engine.startExecution(taskID: task.id, title: task.title, source: .normal, at: now.addingTimeInterval(-43200))
            _ = try! engine.pauseExecution(segmentID: segment.id, at: now.addingTimeInterval(-60))
            return V2AppStore(engine: engine, memoryEngine: V2MemoryEngine())
        }
        if V2GitHubFlowUITestFixture.mode != nil {
            let store = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine())
            try? V2GitHubFlowUITestFixture.prepare(store)
            return store
        }
        if V2SyncStatusUITestFixture.mode != nil || V2CaptureSyncUITestFixture.mode != nil {
            let store = V2AppStore(engine: V2Engine(), memoryEngine: V2MemoryEngine())
            try? V2SyncStatusUITestFixture.prepare(store)
            try? V2CaptureSyncUITestFixture.prepare(store)
            return store
        }
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_SIX_LEVELS"] == "1" {
            let engine = V2Engine()
            let titles = ["建立稳定创作系统", "定位与内容策略", "知识分享系列", "写作方法专题", "文章结构训练", "整理三个真实案例并写出各自的开头与结尾"]
            var parentID: String?
            var rootID: String?
            for (index, title) in titles.enumerated() {
                if let task = try? engine.createTask(title: title, parentID: parentID,
                    at: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))) {
                    parentID = task.id
                    if index == 0 { rootID = task.id }
                }
            }
            _ = try? engine.createTask(title: "同级分支：选题库", parentID: rootID)
            _ = try? engine.createTask(title: "另一棵树：健康计划")
            return V2AppStore(engine: engine, memoryEngine: V2MemoryEngine())
        }
        if let fixtureID = ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_FILE_FIXTURE"],
           let id = UUID(uuidString: fixtureID) {
            return makeFileUITestStore(id: id)
        }
#endif
        let engine = V2Engine()
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)

        if let context = try? engine.createTaskContext(
            title: "自媒体成长",
            colorName: "teal",
            at: startedAt
        ), let root = try? engine.createTask(
            title: "建立稳定创作系统",
            contextID: context.id,
            kind: .goal,
            at: startedAt.addingTimeInterval(1)
        ) {
            if let positioning = try? engine.createTask(
                title: "定位",
                parentID: root.id,
                at: startedAt.addingTimeInterval(2)
            ) {
                let boundary = try? engine.createTask(
                    title: "内容边界",
                    parentID: positioning.id,
                    at: startedAt.addingTimeInterval(3)
                )
                _ = try? engine.createTask(
                    title: "目标读者",
                    parentID: positioning.id,
                    at: startedAt.addingTimeInterval(4)
                )
                if let boundary {
                    _ = try? engine.completeTask(
                        id: boundary.id,
                        at: startedAt.addingTimeInterval(5)
                    )
                }
            }

            if let topics = try? engine.createTask(
                title: "选题库",
                parentID: root.id,
                at: startedAt.addingTimeInterval(6)
            ) {
                _ = try? engine.createTask(
                    title: "建立对标账号",
                    parentID: topics.id,
                    at: startedAt.addingTimeInterval(7)
                )
                _ = try? engine.createTask(
                    title: "找对标爆款",
                    parentID: topics.id,
                    at: startedAt.addingTimeInterval(8)
                )
            }
        }

        return V2AppStore(
            engine: engine,
            memoryEngine: V2MemoryEngine()
        )
    }

#if DEBUG
    /// Seed files only; all reads, writes, and recovery run through the normal UI.
    private static func makeFileUITestStore(id: UUID) -> V2AppStore {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("ScheduleFileUITest-\(id.uuidString)", isDirectory: true)
            let snapshotURL = directory.appendingPathComponent("snapshot.json")
            let baselineURL = directory.appendingPathComponent("baseline.json")
            let file = directory.appendingPathComponent("日程.md")
            let snapshotStore = V2JSONSnapshotStore(fileURL: snapshotURL)
            let mode = ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_FILE_MODE"]
            if mode == "seed" || mode == "missing" {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let engine = V2Engine(store: snapshotStore)
                _ = try engine.createTask(title: "文件原始任务")
                let document = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Shanghai")
                try Data(V2ScheduleMarkdown.encode(document).utf8).write(to: file, options: .atomic)
                let read = try V2ScheduleFileIO.read(url: file)
                try engine.recordScheduleFileWrite(document, bookmark: read.bookmark, fileName: file.lastPathComponent)
                try V2JSONSnapshotStore(fileURL: baselineURL).save(engine.snapshot)
                var edited = document
                edited.tasks[0].title = "电脑修改后的任务"
                try Data(V2ScheduleMarkdown.encode(edited).utf8).write(to: file, options: .atomic)
                if mode == "missing" { try FileManager.default.removeItem(at: file) }
            } else if mode == "readback" {
                // Keep the written Markdown, but remove all local changes made by the test.
                try snapshotStore.save(V2JSONSnapshotStore(fileURL: baselineURL).load())
            }
            return V2AppStore(engine: try V2Engine.load(from: snapshotStore), memoryEngine: V2MemoryEngine())
        } catch {
            fatalError("Schedule file UI fixture failed: \(error)")
        }
    }
#endif
}
