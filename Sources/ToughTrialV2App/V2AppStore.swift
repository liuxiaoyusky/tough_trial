import Combine
import Foundation
import SwiftUI
import ToughTrialV2Core

@MainActor
private final class V2WebUITestFailureState {
    var hasFailed = false
}

@MainActor
final class V2AppStore: ObservableObject {
    @Published var state: V2PrototypeState
    @Published var isPlanPresented = false
    @Published var zenSession: V2ActiveSession?
    @Published private(set) var planningSourceTask: V2TaskNode?
    @Published var completionUndoNotice: V2TaskCompletionNotice?
    var completionUndoExpiry: Task<Void, Never>?
    @Published var errorMessage: String?
    @Published var dailyRulesError: String?
    private var projectedRevision: UInt64?
    private(set) var taskPresentationRevision: UInt64 = 0
    private(set) var dailyPresentationTasks: [V2Task] = []
    private(set) var dailyPresentationStartedTaskIDs = Set<String>()
    private(set) var presentationTotals: [String: TimeInterval] = [:]
    var taskRowIndex: V2TaskRowIndex?
    private var clockRevision: UInt64?
    private var clockDay = Date.distantPast..<Date.distantPast
    var dailyGenerationRules: [V2RecurringRule]?
    var dailyGenerationDays: [String] = []
    var dailyGenerationPlans: [V2PlanItem] = []
    var dailyGenerationPlanIDs = Set<String>()
    var isEnsuringDailyPlans = false
    #if DEBUG
    var dailyRulesTestDate: Date?
    #endif
    @Published var highlightedScheduleIDs = Set<String>() {
        didSet { scheduleHighlightExpiresAt = highlightedScheduleIDs.isEmpty ? nil : Date().addingTimeInterval(8) }
    }
    private var scheduleHighlightExpiresAt: Date?
    @Published var isScheduleSyncing = false
    @Published var isPreparingScheduleSync = false
    @Published var isCaptureSyncing = false
    @Published var captureSyncError: String?
    @Published var captureSyncMessage: String?
    #if DEBUG
    var syncStatusTestTransport: V2SyncStatusUITestTransport?
    var captureSyncTestTransport: V2CaptureSyncUITestTransport?
    #endif
    @Published var scheduleSyncMessage: String?
    @Published var scheduleSyncError: String?
    @Published var pendingScheduleConflict: V2PendingScheduleConflict?
    @Published private(set) var pendingPlanDrafts: [V2PlanDraftRecord] = []
    @Published private(set) var recallDate = Date()
    @Published private(set) var recallText = ""
    @Published private(set) var recallCandidates: [V2RecallReferenceCandidate] = []
    @Published private(set) var selectedRecallCandidateIDs = Set<String>()
    @Published private(set) var savedRecallEntry: V2RecallEntry?
    @Published private(set) var isRecallDirty = false
    @Published private(set) var isPlanning = false
    @Published private(set) var planningProviderLabel = "AI 未连接"
    @Published private(set) var planningSuggestedReplies: [String] = []
    @Published private(set) var planningFailureMessage: String?
    @Published private(set) var aiProviderSettings = V2AIProviderSettings.defaults
    @Published private(set) var aiModelCatalog = V2AIModelCatalogState()
    @Published private(set) var memoryRecords: [V2UserMemoryRecord] = []
    @Published private(set) var memoryIssueMessage: String?
    private var dreamingDate = Date()
    private var cachedDreamingCandidates: [V2DreamingCandidate]?
    var dreamingCandidates: [V2DreamingCandidate] {
        if let cachedDreamingCandidates { return cachedDreamingCandidates }
        let candidates = V2DreamingEngine.candidates(
            snapshot: engine.snapshot, memoryRecords: memoryEngine.activeRecords(at: dreamingDate),
            now: dreamingDate, calendar: calendar
        )
        cachedDreamingCandidates = candidates
        return candidates
    }
    @Published var explorationSnapshot = V2ExplorationSnapshot.empty
    @Published var explorationIssueMessage: String?
    var explorationJSONStore: V2ExplorationJSONStore?

    lazy var activityClassifier = V2ActivityClassificationModel(
        engine: engine,
        fileURL: canWrite ? activityTagQueueURL : nil,
        client: { [weak self] in
            guard V2ReleaseScope.allows(moduleID: "core.assistant"), let self, self.aiProviderSettings.isEnabled else {
                throw V2AIProviderSettingsError.invalidValue("请先在设置中连接 AI 服务")
            }
            return V2OpenAICompatibleActivityTagClient(configuration: try self.aiProviderSettings.agentConfiguration())
        }, onChange: { [weak self] in self?.refreshProjection(at: Date()) })

    let engine: V2Engine
    let transcriptionDirectory: URL
    private let activityTagQueueURL: URL?
    private var planningClient: any V2PlanningClient
    private let aiModelCatalogClient: any V2AIModelCatalogClient
    let memoryEngine: V2MemoryEngine
    var scheduleReminderTask: Task<Void, Never>?
    var foregroundScheduleSyncTask: Task<Void, Never>?
    var foregroundCaptureSyncTask: Task<Void, Never>?
    var captureSyncEpoch = 0
    var isStoppingServices = false
    var isDrainingModuleOutbox = false
    // Only the plugin page subscribes. A retry must not invalidate every task view.
    let outboxCount = CurrentValueSubject<Int, Never>(0)
    var moduleSceneActive = true
    lazy var alarmService: V2AlarmService = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1" {
            return V2AlarmService(fileURL: transcriptionDirectory.appendingPathComponent("device-alarms.json"))
        }
        #endif
        return V2AlarmService(fileURL: transcriptionDirectory.deletingLastPathComponent().appendingPathComponent("device-alarms.json"))
    }()
    lazy var clockAlarmService = V2ClockAlarmService(fileURL: transcriptionDirectory.appendingPathComponent("clock-alarm-operations.json"))
    let notificationService: V2NotificationService
    private let liveActivityService = V2LiveActivityService()
    let calendar: Calendar
    let canWrite: Bool
    private let canWriteMemory: Bool
    private let allowsPlanningWithoutSavedAIService: Bool
    private let startupErrorMessage: String?
    private var aiProviderProfiles: [V2AIProviderPreset: V2AIProviderSettings]
    private var focusedSessionID: String?
    private var zenSessionID: String?
    private var baseRecallReferences = V2RecallReferences()
    private var recallWorkingDrafts: [Date: V2RecallWorkingDraft] = [:]
    private var activePlanningPrompt: String?
    private var activePlanningConversationID = UUID().uuidString
    private var recallStopGuardID: UUID?

    static func openWorkspace(at fileURL: URL? = nil) async -> V2AppStore? {
        let opened: Result<V2Engine, Error>
        do {
            let store = try V2JSONSnapshotStore(fileURL: fileURL ?? V2JSONSnapshotStore.defaultFileURL())
            opened = .success(try await V2Engine.open(from: store))
        } catch {
            opened = .failure(error)
        }
        guard !Task.isCancelled else { return nil }
        return V2AppStore(openedSnapshot: opened)
    }

    init(
        engine injectedEngine: V2Engine? = nil,
        openedSnapshot: Result<V2Engine, Error>? = nil,
        planningClient injectedPlanningClient: (any V2PlanningClient)? = nil,
        aiModelCatalogClient injectedAIModelCatalogClient: (any V2AIModelCatalogClient)? = nil,
        memoryEngine injectedMemoryEngine: V2MemoryEngine? = nil,
        aiProviderSettings injectedAIProviderSettings: V2AIProviderSettings? = nil,
        memoryStoreURL: URL? = nil,
        explorationStoreURL: URL? = nil,
        transcriptionDirectory: URL? = nil,
        initialState: V2PrototypeState = .empty(),
        notificationService: V2NotificationService? = nil,
        calendar: Calendar = .current
    ) {
        let environment = ProcessInfo.processInfo.environment
        let isEmptyUITestMode = environment["TOUGH_TRIAL_UI_TEST_EMPTY"] == "1"
        let isUITestMode =
            isEmptyUITestMode
            || environment["TOUGH_TRIAL_UI_TESTING"] == "1"
        let isPlanningFailureUITest = environment["TOUGH_TRIAL_UI_TEST_PLANNING_FAILURE"] == "1"
        let requiresAIConfigurationUITest =
            environment["TOUGH_TRIAL_UI_TEST_REQUIRE_AI_CONFIGURATION"] == "1"
        #if DEBUG
        let hasDebugAIConfiguration = !(environment["TOUGH_TRIAL_AI_API_KEY"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        #else
        let hasDebugAIConfiguration = false
        #endif
        self.state = initialState
        do {
            let fileURL: URL?
            if let explorationStoreURL {
                fileURL = explorationStoreURL
            } else if isUITestMode || (injectedEngine != nil && memoryStoreURL == nil) {
                fileURL = nil
            } else if let memoryStoreURL {
                fileURL = memoryStoreURL.deletingLastPathComponent()
                    .appendingPathComponent("exploration-questions.json", isDirectory: false)
            } else {
                fileURL = try V2ExplorationJSONStore.defaultFileURL()
            }
            let store = V2ExplorationJSONStore(fileURL: fileURL)
            self.explorationSnapshot = try store.loadOrCreateEmpty()
            self.explorationJSONStore = store
        } catch {
            self.explorationSnapshot = .empty
            self.explorationJSONStore = nil
            self.explorationIssueMessage = "探索问题无法读取，原文件已保留。修复前不会覆盖。"
        }
        self.transcriptionDirectory = transcriptionDirectory ?? V2TranscriptionStore.defaultDirectory
        // In-memory test stores have no shared workspace. The parent of the
        // test transcription folder may be the system temporary directory.
        if transcriptionDirectory == nil && (isUITestMode || (injectedEngine != nil && memoryStoreURL == nil)) {
            self.activityTagQueueURL = nil
        } else {
            self.activityTagQueueURL = self.transcriptionDirectory.deletingLastPathComponent()
                .appendingPathComponent("activity-tag-batch.json")
        }
        self.notificationService = notificationService ?? V2NotificationService()
        self.calendar = calendar
        self.allowsPlanningWithoutSavedAIService =
            injectedPlanningClient != nil
            || (isUITestMode && !requiresAIConfigurationUITest)
            || hasDebugAIConfiguration
        let loadedAISettings = injectedAIProviderSettings ?? (isUITestMode
            ? V2AIProviderSettings.defaults
            : V2AIProviderSettingsStore.load())
        self.aiProviderProfiles = Dictionary(
            uniqueKeysWithValues: V2AIProviderPreset.allCases.map { provider in
                let settings = isUITestMode
                    ? provider.defaultSettings()
                    : V2AIProviderSettingsStore.loadProfile(for: provider)
                return (provider, settings)
            }
        )
        self.aiProviderProfiles[loadedAISettings.provider] = loadedAISettings
        self.aiProviderSettings = loadedAISettings
        self.aiModelCatalog = isUITestMode
            ? V2AIModelCatalogState()
            : V2AIModelCatalogStore.load()
        self.aiModelCatalogClient = injectedAIModelCatalogClient
            ?? (isUITestMode
                ? V2UITestAIModelCatalogClient()
                : V2SiliconFlowModelCatalogClient())
        let basePlanningClient = injectedPlanningClient
            ?? (isPlanningFailureUITest
                ? V2UnavailablePlanningClient(message: "测试服务暂时不可用")
                : (isUITestMode
                    ? V2DeterministicPlanningClient()
                    : Self.configuredPlanningClient(settings: loadedAISettings)))
        let resolvedPlanningClient = V2ValidatedPlanningClient(client: basePlanningClient)
        self.planningClient = resolvedPlanningClient
        self.planningProviderLabel = resolvedPlanningClient.providerLabel
        self.activePlanningPrompt = initialState.planMessages.first(where: { $0.role == .user })?.text

        if let injectedEngine {
            self.engine = injectedEngine
            self.canWrite = true
            self.startupErrorMessage = nil
            self.errorMessage = nil
        } else if isEmptyUITestMode && openedSnapshot == nil {
            self.engine = V2Engine()
            self.canWrite = true
            self.startupErrorMessage = nil
            self.errorMessage = nil
        } else {
            do {
                self.engine = try openedSnapshot?.get() ?? V2Engine.load(
                    from: V2JSONSnapshotStore(fileURL: V2JSONSnapshotStore.defaultFileURL()))
                self.canWrite = true
                self.startupErrorMessage = nil
                self.errorMessage = nil
            } catch {
                let message = "本地数据无法读取，原文件已保留。修复前不会写入新数据。"
                self.engine = V2Engine()
                self.canWrite = false
                self.startupErrorMessage = message
                self.errorMessage = message
            }
        }

        self.engine.moduleRuntime = V2PluginStore.shared.runtime

        if let injectedMemoryEngine {
            self.memoryEngine = injectedMemoryEngine
            self.canWriteMemory = true
            self.memoryIssueMessage = nil
        } else if isEmptyUITestMode {
            self.memoryEngine = V2MemoryEngine()
            self.canWriteMemory = true
            self.memoryIssueMessage = nil
        } else {
            do {
                let url = try memoryStoreURL ?? V2MemoryJSONStore.defaultFileURL()
                self.memoryEngine = try V2MemoryEngine.load(from: V2MemoryJSONStore(fileURL: url))
                self.canWriteMemory = true
                self.memoryIssueMessage = nil
            } catch {
                self.memoryEngine = V2MemoryEngine()
                self.canWriteMemory = false
                self.memoryIssueMessage = "记忆数据无法读取，原文件已保留。修复前不会覆盖。"
            }
        }
        self.memoryEngine.moduleRuntime = self.engine.moduleRuntime
        self.memoryRecords = self.memoryEngine.activeRecords()

        if self.explorationJSONStore != nil {
            do {
                if self.canWrite { try self.migrateLegacyExplorationIfNeeded() }
            } catch {
                self.explorationIssueMessage = "探索问题迁移未完成，旧文件已保留。下次启动会继续尝试。"
            }
        } else {
            self.explorationSnapshot = .init(questions: self.engine.snapshot.explorationQuestions)
        }

        self.engine.onCommandCommitted = { [weak self] descriptor in
            Task { @MainActor in
                self?.activityClassifier.observeNewTasks()
                V2UsageTrace.shared.record(.init(kind: .commandApplied, moduleID: descriptor.moduleID, commandID: descriptor.id))
            }
        }
        recallStopGuardID = V2PluginStore.shared.registerStopGuard(moduleID: "core.recall") { [weak self] in
            guard let self, self.isRecallDirty else { return }
            guard self.saveRecall() else { throw V2CaptureError.persistenceFailure }
        }

        if canWrite, !engine.snapshot.activityTags.contains(where: { $0.id == V2ActivityTag.health.id || V2ActivityTag.normalizedName($0.name) == "健康" }) {
            do { _ = try engine.createActivityTag(name: V2ActivityTag.health.name, group: V2ActivityTag.health.group,
                description: V2ActivityTag.health.description, expectedCatalogRevision: engine.snapshot.activityTagCatalogRevision) }
            catch { errorMessage = error.localizedDescription }
        }
        ensureDailyPlansIfNeeded(at: Date())
        refreshProjection(at: Date())
        updateClock(at: Date())
        loadRecallDay(Date(), now: Date())
        activityClassifier.resumeAutomatic()
        syncLiveActivityForFocusedSession()
        #if DEBUG
        if environment["TOUGH_TRIAL_ENABLE_CAPTURE_SYNC"] == "1", !isUITestMode {
            setCaptureSynchronizationEnabled(true)
        }
        #endif
    }

    deinit {
        let token = recallStopGuardID
        Task { @MainActor in if let token { V2PluginStore.shared.removeStopGuard(token) } }
    }

    @Published var assistantReturnTaskID: String?
    @Published var taskNavigation: V2TaskNavigation?
    @Published var focusRestStartedAt: Date?
    @Published var focusCardDestination: String?


    func openPlanAgent() {
        guard V2PluginStore.shared.enabled("assistant") else { errorMessage = "助手已停用，可在功能与插件中开启。"; return }
        if planningSourceTask != nil || state.planConversationPhase == .complete {
            resetPlanConversation()
        }
        planningSourceTask = nil
        isPlanPresented = true
    }

    func openPlanAgent(for task: V2TaskNode) {
        guard V2PluginStore.shared.enabled("assistant") else { errorMessage = "助手已停用，可在功能与插件中开启。"; return }
        if planningSourceTask?.id != task.id || state.planConversationPhase == .complete {
            resetPlanConversation()
        }
        state.selectedTaskID = task.id
        planningSourceTask = task
        isPlanPresented = true
    }

    func closePlanAgent() {
        isPlanPresented = false
    }

    func startNewPlanConversation() {
        planningSourceTask = nil
        resetPlanConversation()
    }

    func resumePlanDraft(_ record: V2PlanDraftRecord) {
        let draft = record.editableDraft()
        planningSourceTask = nil
        activePlanningPrompt = draft.userPrompt
        activePlanningConversationID = "plan-draft-\(record.id)"
        planningSuggestedReplies = []
        planningFailureMessage = nil
        state.planScope = nil
        state.currentPlanDraft = draft
        state.planConversationPhase = .reviewingDraft
        state.planMessages = [
            V2PlanMessage(
                id: "plan-user-restored-\(record.id)",
                role: .user,
                text: draft.userPrompt
            ),
            V2PlanMessage(
                id: "plan-agent-restored-\(record.id)",
                role: .agent,
                text: "已恢复这份未完成的计划。你可以直接修改，或者继续告诉我怎么调整。"
            ),
        ]
    }

    func updateCurrentPlanScheduleItem(
        _ updatedItem: V2PlanDraftScheduleItem,
        at date: Date = Date()
    ) {
        guard var draft = state.currentPlanDraft,
              let index = draft.scheduleItems.firstIndex(where: { $0.id == updatedItem.id })
        else { return }

        draft.scheduleItems[index] = updatedItem
        state.currentPlanDraft = draft
        saveCurrentPlanDraft(at: date)
    }

    var hasConnectedAIService: Bool {
        let hasKey = !aiProviderSettings.apiKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        if isUsingSiliconFlow {
            return hasLoadedSiliconFlowModels
                && aiProviderSettings.isEnabled
                && aiModelCatalog.isSelectedModelAvailable
        }
        return hasKey && aiProviderSettings.isEnabled
    }

    var hasLoadedSiliconFlowModels: Bool {
        let hasKey = !aiProviderSettings.apiKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        return isUsingSiliconFlow
            && hasKey
            && aiModelCatalog.lastSuccessfulSyncAt != nil
            && !aiModelCatalog.models.isEmpty
    }

    var canUsePlanningAI: Bool {
        hasConnectedAIService || allowsPlanningWithoutSavedAIService
    }

    var isUsingSiliconFlow: Bool {
        aiProviderSettings.provider == .siliconFlow
    }

    func aiProviderProfile(for provider: V2AIProviderPreset) -> V2AIProviderSettings {
        aiProviderProfiles[provider] ?? provider.defaultSettings()
    }

    func updatePlanningSettings(_ settings: V2AIProviderSettings) throws {
        let basePlanningClient = try Self.makePlanningClient(settings: settings)
        try V2AIProviderSettingsStore.save(settings)
        let resolvedPlanningClient = V2ValidatedPlanningClient(client: basePlanningClient)
        aiProviderSettings = settings
        aiProviderProfiles[settings.provider] = settings
        planningClient = resolvedPlanningClient
        planningProviderLabel = resolvedPlanningClient.providerLabel
        planningFailureMessage = nil
        errorMessage = nil
        activityClassifier.resumeAutomatic()
    }

    func fetchConfigurationModels(apiKey: String) async throws -> [V2AIModel] {
        try await aiModelCatalogClient.fetchModels(apiKey: apiKey)
    }

    func saveConfigurationCatalog(_ catalog: V2AIModelCatalogState) throws {
        try V2AIModelCatalogStore.save(catalog)
        aiModelCatalog = catalog
    }

    func disconnectAIService() throws {
        let settings = aiProviderSettings.provider.defaultSettings()
        let basePlanningClient = try Self.makePlanningClient(settings: settings)
        try V2AIProviderSettingsStore.save(settings)
        aiProviderSettings = settings
        aiProviderProfiles[settings.provider] = settings
        let resolvedPlanningClient = V2ValidatedPlanningClient(client: basePlanningClient)
        planningClient = resolvedPlanningClient
        planningProviderLabel = resolvedPlanningClient.providerLabel
        planningFailureMessage = nil
        errorMessage = nil
        activityClassifier.cancel()
    }

    func submitPlanPrompt(_ prompt: String, at date: Date = Date()) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isPlanning else { return }
        guard canUsePlanningAI else {
            planningFailureMessage = "请先配置 AI 服务。"
            return
        }

        if state.planConversationPhase == .complete {
            resetPlanConversation()
        }

        if let draft = state.currentPlanDraft {
            await requestPlan(
                visibleUserText: trimmed,
                userPrompt: draft.userPrompt,
                clarificationResponse: trimmed,
                currentDraft: draft,
                at: date
            )
            return
        }

        activePlanningPrompt = trimmed
        await requestPlan(
            visibleUserText: trimmed,
            userPrompt: trimmed,
            clarificationResponse: nil,
            currentDraft: nil,
            at: date
        )
    }

    func submitPlanClarification(_ response: String, at date: Date = Date()) async {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isPlanning else { return }
        guard canUsePlanningAI else {
            planningFailureMessage = "请先配置 AI 服务。"
            return
        }
        guard let prompt = activePlanningPrompt
            ?? state.planMessages.first(where: { $0.role == .user })?.text
        else {
            errorMessage = "找不到这次规划的原始输入，请重新开始。"
            return
        }

        await requestPlan(
            visibleUserText: trimmed,
            userPrompt: prompt,
            clarificationResponse: trimmed,
            currentDraft: state.currentPlanDraft,
            at: date
        )
    }

    func saveCurrentPlanDraft(at date: Date = Date()) {
        guard let draft = state.currentPlanDraft else { return }
        let record = draft.durableRecord(at: date)
        guard mutate(at: date, {
            try engine.savePlanDraft(record, at: date, calendar: calendar)
        }) != nil else {
            return
        }
        state.saveCurrentPlanDraft()
    }

    func acceptCurrentPlanDraft(at date: Date = Date()) {
        guard let draft = state.currentPlanDraft else { return }
        let record = draft.durableRecord(at: date)
        guard let acceptance = mutate(at: date, {
            _ = try engine.savePlanDraft(record, at: date, calendar: calendar)
            return try engine.acceptPlanDraft(id: record.id, at: date, calendar: calendar)
        }) else {
            return
        }
        state.completeCurrentPlanDraftAcceptance()
        Task {
            do {
                _ = try await notificationService.scheduleIfAuthorized(
                    planItems: acceptance.createdPlanItems,
                    now: date,
                    calendar: calendar
                )
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    func makeBaseAssistantDependencies() -> V2AssistantDependencies {
        let environment = ProcessInfo.processInfo.environment
        let isUITestMode = environment["TOUGH_TRIAL_UI_TEST_EMPTY"] == "1"
            || environment["TOUGH_TRIAL_UI_TESTING"] == "1"
        let usesBrowserFixture = environment["TOUGH_TRIAL_UI_TEST_BROWSER_FIXTURE"] == "1"

        if isUITestMode {
            let webFailure = V2WebUITestFailureState()
            return V2AssistantDependencies(
                modelSnapshot: { [weak self] in
                    guard let self else { throw V2AssistantAppStoreError.storeUnavailable }
                    let planningClient = self.planningClient
                    return V2AssistantModelSnapshot(
                        identity: V2AssistantProviderIdentity(
                            key: "ui-test-agent",
                            label: "UI 测试 Agent",
                            model: "deterministic-ui-test"
                        ),
                        respond: { request in
                            let action: V2AgentAction
                            if let observation = request.observations.last(where: { $0.tool == .plan }) {
                                action = .answer(text: observation.summary)
                            } else if !request.observations.isEmpty {
                                action = .answer(text: "测试回复已根据工具结果生成。")
                            } else if request.userText.contains("网页") || request.userText.contains("搜索") {
                                action = .webSearch(query: "Tough Trial 测试搜索")
                            } else if request.userText.contains("资料") {
                                action = .localSearch(query: request.userText)
                            } else if request.userText.contains("计划") || request.userText.contains("安排") {
                                action = .plan(query: request.userText)
                            } else {
                                action = .answer(text: "测试回复：\(request.userText)")
                            }
                            return V2AgentModelResult(
                                action: action,
                                providerLabel: "UI 测试 Agent",
                                model: "deterministic-ui-test"
                            )
                        },
                        generatePlan: { [weak self] session, query, date in
                            guard let self else { throw V2AssistantAppStoreError.storeUnavailable }
                            return try await self.assistantPlanningOutcome(
                                session: session,
                                query: query,
                                at: date,
                                using: planningClient
                            )
                        }
                    )
                },
                webSearch: { _, limit in
                    if environment["TOUGH_TRIAL_UI_WEB_FAIL_ONCE"] == "1", !webFailure.hasFailed {
                        webFailure.hasFailed = true
                        throw URLError(.timedOut)
                    }
                    var results = [
                        V2WebSearchResult(
                            title: "Tough Trial 测试来源",
                            url: URL(string: "https://example.com/tough-trial")!,
                            snippet: "仅用于 UI 自动化的确定性搜索结果。",
                            siteName: "example.com"
                        )
                    ]
                    if usesBrowserFixture {
                        results.append(
                            V2WebSearchResult(
                                title: "Tough Trial 第二测试来源",
                                url: URL(string: "https://example.com/tough-trial/second")!,
                                snippet: "用于验证多个内嵌网页会话。",
                                siteName: "example.com"
                            )
                        )
                    }
                    return Array(results.prefix(limit))
                },
                webRead: { url, maxCharacters in
                    String("UI 自动化读取：\(url.host ?? "example.com")".prefix(maxCharacters))
                },
                localSearch: { [weak self] query in
                    self?.assistantLocalSearchSummary(query: query) ?? "未找到相关本地资料。"
                },
                planAcceptance: { [weak self] draft, date in
                    guard let self else { throw V2AssistantAppStoreError.storeUnavailable }
                    return try self.acceptAssistantPlan(draft, at: date)
                },
                planDraftStatus: { [weak self] id in self?.assistantPlanDraftStatus(id: id) },
                providerStatus: { [weak self] in
                    let isConfigured = self?.canUsePlanningAI == true
                    return V2AssistantProviderStatus(
                        isConfigured: isConfigured,
                        providerLabel: isConfigured ? "UI 测试 Agent" : "AI 未连接",
                        message: isConfigured ? nil : "请先配置 AI 服务。"
                    )
                }
            )
        }

        let searchClient = V2DuckDuckGoSearchClient()
        let pageReader = V2URLSessionWebPageReader()
        return V2AssistantDependencies(
            modelSnapshot: { [weak self] in
                guard let self else { throw V2AssistantAppStoreError.storeUnavailable }
                let settings = self.aiProviderSettings
                let client = try settings.agentClient()
                let planningClient = self.planningClient
                let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
                let baseURL = settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                return V2AssistantModelSnapshot(
                    identity: V2AssistantProviderIdentity(
                        key: "\(settings.provider.rawValue)|\(baseURL)|\(model)|\(settings.thinking.rawValue)|\(planningClient.providerLabel)",
                        label: client.providerLabel,
                        model: model
                    ),
                    respond: { request in try await client.respond(request) },
                    generatePlan: { [weak self] session, query, date in
                        guard let self else { throw V2AssistantAppStoreError.storeUnavailable }
                        return try await self.assistantPlanningOutcome(
                            session: session,
                            query: query,
                            at: date,
                            using: planningClient
                        )
                    }
                )
            },
            webSearch: { query, limit in
                try await searchClient.search(query: query, limit: limit)
            },
            webRead: { url, maxCharacters in
                try await pageReader.read(url: url, maxCharacters: maxCharacters)
            },
            localSearch: { [weak self] query in
                self?.assistantLocalSearchSummary(query: query) ?? "未找到相关本地资料。"
            },
            planAcceptance: { [weak self] draft, date in
                guard let self else { throw V2AssistantAppStoreError.storeUnavailable }
                return try self.acceptAssistantPlan(draft, at: date)
            },
            planDraftStatus: { [weak self] id in self?.assistantPlanDraftStatus(id: id) },
            providerStatus: { [weak self] in
                guard let self else {
                    return V2AssistantProviderStatus(
                        isConfigured: false,
                        providerLabel: "AI 未连接",
                        message: "助手状态不可用。"
                    )
                }
                return V2AssistantProviderStatus(
                    isConfigured: self.hasConnectedAIService,
                    providerLabel: self.hasConnectedAIService
                        ? self.planningProviderLabel
                        : "AI 未连接",
                    message: self.hasConnectedAIService ? nil : "请先配置 AI 服务。"
                )
            }
        )
    }

    func assistantPlanningOutcome(
        session: V2AgentSession,
        query: String,
        at date: Date = Date(),
        using planningClient: any V2PlanningClient
    ) async throws -> V2PlanningOutcome {
        let request = V2PlanningRequest(
            agentSession: session,
            query: query,
            tasks: assistantPlanningTasks(session: session, query: query),
            memoryStatements: assistantPlanningMemories(session: session, query: query, at: date),
            referenceDate: date,
            timeZoneIdentifier: calendar.timeZone.identifier
        )
        return try await planningClient.generate(request)
    }

    func assistantPlanDraftStatus(id: String) -> V2PlanDraftRecord.Status? {
        engine.snapshot.planDrafts.first(where: { $0.id == id })?.status
    }

    @discardableResult
    func acceptAssistantPlan(
        _ draft: V2PlanDraft,
        at date: Date = Date()
    ) throws -> V2PlanDraftRecord.Status {
        guard canWrite else {
            throw V2AssistantAppStoreError.storageUnavailable(
                startupErrorMessage ?? "本地数据当前不可写。"
            )
        }
        if let status = assistantPlanDraftStatus(id: draft.id) {
            switch status {
            case .accepted:
                return .accepted
            case .discarded:
                throw V2AssistantTurnError.planDiscarded
            case .draft:
                break
            }
        }
        let record = draft.durableRecord(at: date)
        _ = try engine.savePlanDraft(record, at: date, calendar: calendar)
        let acceptance = try engine.acceptPlanDraft(id: record.id, at: date, calendar: calendar)
        errorMessage = nil
        refreshProjection(at: date)
        Task {
            do {
                _ = try await notificationService.scheduleIfAuthorized(
                    planItems: acceptance.createdPlanItems,
                    now: date,
                    calendar: calendar
                )
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
        return .accepted
    }

    func assistantPlanningTasks(
        session: V2AgentSession,
        query: String
    ) -> [V2PlanningTaskContext] {
        let activeTasks = engine.snapshot.tasks.filter { $0.status != .archived }
        let byID = Dictionary(uniqueKeysWithValues: activeTasks.map { ($0.id, $0) })
        var selected: [V2Task] = []
        var selectedIDs = Set<String>()

        func append(_ task: V2Task?) {
            guard let task, selectedIDs.insert(task.id).inserted, selected.count < 24 else { return }
            selected.append(task)
        }

        if let sourceID = session.sourceTask?.id, let source = byID[sourceID] {
            append(source)
            var parentID = source.parentID
            while let id = parentID, let parent = byID[id], selected.count < 12 {
                append(parent)
                parentID = parent.parentID
            }
            activeTasks.filter { $0.parentID == source.id }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(6)
                .forEach { append($0) }
            if let parentID = source.parentID {
                activeTasks.filter { $0.parentID == parentID && $0.id != source.id }
                    .sorted { $0.updatedAt > $1.updatedAt }
                    .prefix(4)
                    .forEach { append($0) }
            }
        }

        let terms = Self.assistantSpecificTerms(query)
        activeTasks.filter { task in
            guard !selectedIDs.contains(task.id) else { return false }
            let value = "\(task.title) \(Self.assistantStatusLabel(task.status))".lowercased()
            return terms.contains(where: value.contains)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
        .forEach { append($0) }

        return selected.prefix(24).map {
            V2PlanningTaskContext(
                id: $0.id,
                title: $0.title,
                parentID: $0.parentID,
                contextID: $0.contextID,
                kind: $0.kind,
                status: $0.status
            )
        }
    }

    func assistantPlanningMemories(
        session: V2AgentSession,
        query: String,
        at date: Date
    ) -> [String] {
        let normalized = query.lowercased()
        let terms = Self.assistantSpecificTerms(query)
        let asksForSchedule = ["安排", "计划", "时间", "日程", "空闲", "routine", "schedule", "plan"]
            .contains(where: normalized.contains)
        let constraintTerms = ["可用", "时间", "工作日", "周末", "每天", "每周", "习惯", "例行", "通常",
                               "available", "availability", "weekday", "weekend", "daily", "weekly", "routine"]

        var selected: [String] = []
        var selectedIDs = Set<String>()
        let records = memoryEngine.activeRecords(at: date)
        func append(_ record: V2UserMemoryRecord) {
            guard selected.count < 12, selectedIDs.insert(record.id).inserted else { return }
            selected.append(String(record.statement.prefix(500)))
        }

        if let source = session.sourceTask {
            records.filter { record in
                (record.scope == .task && record.scopeID == source.id)
                    || (record.scope == .context && record.scopeID == source.contextID)
            }
            .forEach { append($0) }
        }
        records.filter { record in
            let value = record.statement.lowercased()
            if terms.contains(where: value.contains) { return true }
            return asksForSchedule && constraintTerms.contains(where: value.contains)
        }
        .forEach { append($0) }
        return selected
    }

    static func assistantSpecificTerms(_ query: String) -> [String] {
        let genericTerms = [
            "查找", "搜索", "看看", "告诉我", "显示", "列出", "我的", "相关", "资料", "记录",
            "有哪些", "是什么", "怎么样", "一下", "任务", "计划", "记忆", "状态", "安排",
            "show", "list", "find", "what", "which", "are", "is", "my", "me",
            "task", "tasks", "plan", "plans", "memory", "schedule"
        ]
        let normalized = genericTerms.reduce(query.lowercased()) {
            $0.replacingOccurrences(of: $1, with: " ")
        }
        return normalized
            .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    func assistantLocalSearchSummary(
        query: String,
        at date: Date = Date()
    ) -> String {
        let normalizedQuery = query.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return "未找到相关本地资料。" }

        let genericTerms = [
            "查找", "搜索", "看看", "告诉我", "显示", "列出", "我的", "相关", "资料", "记录",
            "有哪些", "是什么", "怎么样", "一下", "任务", "计划", "记忆", "状态",
            "show", "list", "find", "what", "which", "are", "is", "my", "me",
            "task", "tasks", "plan", "plans", "memory"
        ]
        let specificQuery = genericTerms.reduce(normalizedQuery) {
            $0.replacingOccurrences(of: $1, with: " ")
        }
        let terms = specificQuery
            .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
            .map(String.init)
            .filter { !$0.isEmpty }
        func matches(_ value: String, categoryTerms: [String]) -> Bool {
            let candidate = value.lowercased()
            if !terms.isEmpty {
                return terms.contains(where: candidate.contains)
            }
            return categoryTerms.contains(where: normalizedQuery.contains)
        }

        let taskLines = (V2PluginStore.shared.enabled("tasks") ? engine.snapshot.tasks : [])
            .filter {
                $0.status != .archived
                    && matches(
                        "\($0.title) \(Self.assistantStatusLabel($0.status))",
                        categoryTerms: ["任务", "task"]
                    )
            }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(5)
            .map { "- \(String($0.title.prefix(180))) [\(Self.assistantStatusLabel($0.status))]" }

        let planLines = (V2PluginStore.shared.enabled("tasks") ? engine.snapshot.planItems : [])
            .filter {
                $0.status != .canceled
                    && matches(
                        "\($0.title) \(Self.assistantDateLabel($0.date, calendar: calendar))",
                        categoryTerms: ["计划", "plan"]
                    )
            }
            .sorted { $0.date > $1.date }
            .prefix(5)
            .map {
                "- \(String($0.title.prefix(180))) [\(Self.assistantDateLabel($0.date, calendar: calendar))]"
            }

        let memoryLines = (V2PluginStore.shared.enabled("notes") ? memoryEngine.activeStatements(at: date) : [])
            .filter { matches($0, categoryTerms: ["记忆", "memory", "资料"]) }
            .prefix(5)
            .map { "- \(String($0.prefix(240)))" }

        var sections: [String] = []
        let asksForTranscription = ["转录", "逐字稿", "录音", "视频", "语音文件", "transcript", "audio", "video"]
            .contains(where: normalizedQuery.contains)
        if engine.moduleRuntime.availability("core.transcription").isActive,
           V2PluginStore.shared.enabled("transcription") {
            do {
                let records = try V2TranscriptionStore.readRecords(directory: transcriptionDirectory)
                let matches = V2TranscriptionAssistant.search(records, query: query, at: date)
                if matches.totalMatches > 0 {
                    sections.append(try matches.json())
                } else if asksForTranscription {
                    sections.append("未找到精确关键词；以下是最近转录的候选索引，请按引用读取核对：\n"
                        + (try V2TranscriptionAssistant.search(records, at: date).json()))
                }
            } catch {
                sections.append("本机转录库读取失败，不能据此断言没有记录。请到转录页检查。")
            }
        } else if asksForTranscription { sections.append("转录已停用，请在功能与插件开启后查询。") }
        if !taskLines.isEmpty { sections.append("任务\n" + taskLines.joined(separator: "\n")) }
        if !planLines.isEmpty { sections.append("计划\n" + planLines.joined(separator: "\n")) }
        if !memoryLines.isEmpty { sections.append("Memory\n" + memoryLines.joined(separator: "\n")) }
        guard !sections.isEmpty else { return "在任务、规划、记忆和已启用的本机转录索引中未找到匹配；这不代表其他模块没有资料。" }
        return String(sections.joined(separator: "\n\n").prefix(8_000))
    }

    @discardableResult
    func addMemory(
        statement: String,
        kind: V2UserMemoryRecord.Kind,
        isTemporary: Bool,
        availability: V2WeeklyAvailability? = nil,
        at date: Date = Date()
    ) -> Bool {
        let result = mutateMemory(at: date) {
            try memoryEngine.add(
                statement: statement,
                kind: kind,
                origin: isTemporary ? .temporaryContext : .explicitUser,
                expiresAt: isTemporary
                    ? calendar.date(byAdding: .day, value: 7, to: date)
                    : nil,
                availability: availability,
                at: date
            )
        }
        return result != nil
    }

    @discardableResult
    func correctMemory(
        id: String,
        statement: String,
        kind: V2UserMemoryRecord.Kind,
        isTemporary: Bool,
        availability: V2WeeklyAvailability? = nil,
        at date: Date = Date()
    ) -> Bool {
        let result = mutateMemory(at: date) {
            try memoryEngine.correct(
                id: id,
                statement: statement,
                kind: kind,
                origin: isTemporary ? .temporaryContext : .explicitUser,
                expiresAt: isTemporary
                    ? calendar.date(byAdding: .day, value: 7, to: date)
                    : nil,
                availability: availability,
                at: date
            )
        }
        return result != nil
    }

    @discardableResult
    func forgetMemory(id: String, at date: Date = Date()) -> Bool {
        let result: Void? = mutateMemory(at: date) {
            try memoryEngine.forget(id: id)
        }
        return result != nil
    }

    func openDreamingCandidate(_ candidate: V2DreamingCandidate) {
        activePlanningPrompt = candidate.draft.userPrompt
        state.currentPlanDraft = candidate.draft
        state.planConversationPhase = .reviewingDraft
        appendPlanAgentMessage(
            "\(candidate.summary)\n\n我先把它放成草稿；只有你点“加入计划”后才会保存。"
        )
    }

    func selectRecallDate(_ date: Date, now: Date = Date()) {
        cacheCurrentRecallWork()
        loadRecallDay(date, now: now)
    }

    func updateRecallText(_ text: String) {
        recallText = text
        isRecallDirty = true
    }

    func validateCaptureRecallDate(_ date: Date) throws {
        let day = calendar.startOfDay(for: date)
        if (calendar.isDate(recallDate, inSameDayAs: day) && isRecallDirty)
            || recallWorkingDrafts[day]?.isDirty == true { throw V2CaptureError.staleTarget }
    }

    func refreshAfterCapture() {
        // A clean UI cache must not mask newly appended domain data or later overwrite it.
        recallWorkingDrafts = recallWorkingDrafts.filter { $0.value.isDirty }
        if !isRecallDirty { loadRecallDay(recallDate, now: Date()) }
        refreshProjection(at: Date())
    }

    func refreshRecallEvidence(now: Date = Date()) {
        cacheCurrentRecallWork()
        loadRecallDay(recallDate, now: now)
    }

    func toggleRecallReference(_ candidate: V2RecallReferenceCandidate) {
        if selectedRecallCandidateIDs.contains(candidate.id) {
            selectedRecallCandidateIDs.remove(candidate.id)
        } else {
            selectedRecallCandidateIDs.insert(candidate.id)
        }
        isRecallDirty = true
    }

    func isRecallReferenceSelected(_ candidate: V2RecallReferenceCandidate) -> Bool {
        selectedRecallCandidateIDs.contains(candidate.id)
    }

    @discardableResult
    func saveRecall(hasHandwriting: Bool = false, at date: Date = Date()) -> Bool {
        let references = selectedRecallReferences()
        guard let entry = mutate(at: date, {
            try engine.saveRecallEntry(
                date: recallDate,
                text: recallText,
                hasHandwriting: hasHandwriting,
                references: references,
                at: date,
                calendar: calendar
            )
        }) else {
            return false
        }
        savedRecallEntry = entry
        baseRecallReferences = Self.subtract(
            V2RecallReferences(
                taskIDs: entry.referencedTaskIDs,
                segmentIDs: entry.referencedSegmentIDs,
                planItemIDs: entry.referencedPlanItemIDs
            ),
            referencesFromSelectedRecallCandidates()
        )
        isRecallDirty = false
        cacheCurrentRecallWork()
        return true
    }

    func runClock() async {
        while !Task.isCancelled && !isStoppingServices {
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            guard !Task.isCancelled, !isStoppingServices else { return }
            updateClock(at: Date())
            await drainModuleOutbox()
        }
    }

    func updateClock(at date: Date) {
        refreshOutboxCount()
        let now = dailyRulesNow(date)
        expireScheduleHighlights(at: now)
        let dayChanged = !clockDay.contains(now)
        guard dayChanged || clockRevision != engine.workspaceRevision else { return }
        ensureDailyPlansIfNeeded(at: now)
        if (dayChanged && clockRevision != nil) || projectedRevision != engine.workspaceRevision {
            refreshProjection(at: now)
        }
        clockRevision = engine.workspaceRevision
        // The device and a daily rule can cross midnight at different times.
        let calendars = [calendar] + engine.snapshot.recurringRules.map(\.calendar)
        let days = calendars.compactMap { $0.dateInterval(of: .day, for: now) }
        clockDay = (days.map(\.start).max() ?? now)..<(days.map(\.end).min() ?? now)
    }

    func refreshCommittedChanges() {
        refreshOutboxCount()
        if projectedRevision != engine.workspaceRevision { refreshProjection(at: Date()) }
    }

    func dismissError() {
        errorMessage = nil
    }

    func enablePlanReminders(at date: Date = Date()) async throws -> Int {
        try await notificationService.requestPermission()
        // Read after the permission dialog: edits/undo may have happened while it was open.
        return try await notificationService.rebuildOwned(
            planItems: planReminderItems(at: date), now: date, calendar: calendar
        )
    }

    /// Running sessions retain projection order; the focused session is the head.
    var todayRunningSessions: [V2ActiveSession] {
        state.activeSessions.filter { $0.status == .running }
    }

    /// The unified timeline keeps other running work, without repeating the focus card.
    var todayTimelineItems: [V2TimelineItem] {
        guard let primary = todayRunningSessions.first else { return state.timelineItems }
        return state.timelineItems.filter { todayRunningSession(for: $0)?.id != primary.id }
    }

    func todayRunningSession(for item: V2TimelineItem) -> V2ActiveSession? {
        todayRunningSessions.first { session in
            if let planID = item.planItemID, session.planItemID == planID { return session.taskID == item.taskID }
            if item.dailyOccurrence != nil { return false }
            if let taskID = item.taskID { return session.taskID == taskID }
            return item.id.hasPrefix("execution-session-\(session.id)-")
        }
    }

    func lifetimeSeconds(for session: V2ActiveSession, at date: Date = Date()) -> Int {
        Int(engine.lifetimeDuration(taskID: session.taskID, sessionID: session.id, through: date))
    }

    var focusDocumentID: String { engine.snapshot.scheduleDocumentState?.document.id ?? "local" }

    var focusPreferences: V2FocusDeckPreferences {
        engine.focusPreferences(scheduleDocumentID: focusDocumentID)
    }

    var focusThemeNodes: [V2FocusThemeNode] {
        V2FocusCardEngine.eligibleThemeNodes(in: engine.snapshot.tasks)
    }

    func saveFocusThemes(_ ids: [String], documentID: String) -> Bool {
        guard documentID == focusDocumentID else {
            errorMessage = "日程已经切换，请重新打开聚焦主题。"
            return false
        }
        return mutate(at: .now) { try engine.saveFocusThemes(ids, scheduleDocumentID: documentID) } != nil
    }

    func saveRestCard(_ title: String) -> Bool {
        mutate(at: .now) { try engine.addCustomRestCard(title: title, scheduleDocumentID: focusDocumentID) } != nil
    }

    func saveTaskFocus(_ task: V2Task, energy: V2TaskEnergyLevel?, firstStep: String) -> Bool {
        mutate(at: .now) {
            try engine.updateTaskFocus(id: task.id, energyLevel: energy, firstStep: firstStep, expectedTask: task)
        } != nil
    }

    func startFocusCardTask(id: String, at date: Date = .now) -> Bool {
        if engine.openExecutionSegments().count == 1, engine.openExecutionSegments().first?.taskID == id {
            focusRestStartedAt = nil
            return true
        }
        guard let task = engine.task(id: id) else { return false }
        let item = state.timelineItems.first { $0.kind == .task && $0.taskID == id && !$0.isDone }
            ?? V2TimelineItem(id: "focus-card-" + id, timeLabel: "", title: task.title,
                              detail: task.note, taskID: id, isDone: false)
        startTodayItem(item, at: date)
        return engine.openExecutionSegments().contains { $0.taskID == id }
    }

    func beginFocusRest(at date: Date = .now) -> Bool {
        if focusRestStartedAt != nil { return true }
        let running = engine.openExecutionSegments()
        guard running.count <= 1 else {
            errorMessage = "有多段计时正在运行，请先回到今日执行处理。"
            return false
        }
        if let segment = running.first {
            guard mutate(at: date, { try engine.pauseExecutionSession(sessionID: segment.logicalSessionID, at: date) }) != nil else { return false }
            syncLiveActivityForFocusedSession()
        }
        focusRestStartedAt = date
        return true
    }

    /// Today pause closes the time segment; continuing creates a fresh one.
    func pauseTodaySession(_ id: String, at date: Date = Date()) {
        _ = endSession(id, at: date)
    }

    func completeTodaySession(_ session: V2ActiveSession, at date: Date = Date()) {
        guard let running = engine.snapshot.executionSegments.last(where: {
            $0.endAt == nil && $0.logicalSessionID == session.id
        }), running.taskID == session.taskID, running.createdFromPlanItemID == session.planItemID else {
            errorMessage = "计时已变化，请重新选择。"
            return
        }
        // A running session can outlive its rule's local day. Finish its own
        // occurrence, even when the timeline only shows the next one.
        if let id = session.planItemID {
            do {
                let plan = try engine.planItemForAction(id: id)
                guard plan.taskID == session.taskID, plan.status != .canceled else {
                    throw V2EngineError.planExecutionMismatch(id)
                }
                if plan.dailyOccurrence != nil {
                    if setDailyPlanStatus(plan, status: .completed, at: date) != nil { clearTodaySelection() }
                    return
                }
            } catch V2EngineError.invalidScheduleOperation(let message) {
                errorMessage = message
                return
            } catch {
                errorMessage = "计划已变化，请重新选择。"
                return
            }
        }
        if let taskID = session.taskID, engine.snapshot.recurringRules.contains(where: { $0.taskID == taskID }) {
            errorMessage = "无法确认这次计时对应的每日计划，请先结束计时。"
            return
        }
        if let item = state.timelineItems.first(where: {
            if let taskID = session.taskID { return $0.taskID == taskID }
            return session.planItemID != nil && $0.planItemID == session.planItemID
        }), item.kind == .task {
            completeTodayItem(item, at: date)
        } else {
            _ = endSession(session.id, at: date)
        }
    }

    func selectTodayItem(_ item: V2TimelineItem) {
        state.selectedTaskID = item.kind == .task ? item.taskID : nil
        state.selectedTimelineItemID = item.kind == .task ? item.id : nil
    }

    func clearTodaySelection() {
        state.selectedTaskID = nil
        state.selectedTimelineItemID = nil
    }

    func focusSession(_ id: String) {
        focusedSessionID = id
        if let session = state.activeSessions.first(where: { $0.id == id }) {
            state.selectedTaskID = session.taskID
            state.selectedTimelineItemID = state.timelineItems.first {
                if let planItemID = session.planItemID {
                    return $0.planItemID == planItemID && $0.taskID == session.taskID
                }
                return $0.taskID == session.taskID
            }?.id
        }
        refreshProjection(at: Date())
        syncLiveActivityForFocusedSession()
    }

    @discardableResult
    func quickAddTodayTask(title: String, note: String = "", at date: Date = Date()) -> Bool {
        guard let created = mutate(at: date, {
            try engine.quickInsertTodayTask(title: title, note: note, at: date, calendar: calendar)
        }) else {
            return false
        }
        state.selectedTaskID = created.task.id
        state.selectedTimelineItemID = created.planItem.id
        return true
    }

    @discardableResult
    func quickAddScheduledTask(title: String, note: String = "", on date: Date) -> Bool {
        guard let created = mutate(at: Date(), {
            try engine.quickInsertScheduledTask(title: title, note: note, on: date, calendar: calendar)
        }) else {
            return false
        }
        state.selectedTaskID = created.task.id
        return true
    }

    @discardableResult
    func createTaskFromTasks(
        title: String,
        note: String = "",
        parentTaskID: String?,
        at date: Date = Date()
    ) -> Bool {
        guard let task = mutate(at: date, {
            try engine.createTask(
                title: title,
                parentID: parentTaskID,
                note: note,
                at: date
            )
        }) else {
            return false
        }
        state.selectedTaskID = task.id
        return true
    }

    func startTodayItem(
        _ item: V2TimelineItem,
        source: V2ExecutionSegment.Source = .normal,
        at date: Date = Date()
    ) {
        let date = dailyRulesNow(date)
        guard item.kind == .task, validateTodayPlan(item) else { return }
        if let paused = state.activeSessions.first(where: { session in
            if dailyPlan(for: item) != nil { return session.status == .paused && session.planItemID == item.planItemID }
            return session.status == .paused && (item.taskID != nil ? session.taskID == item.taskID : session.planItemID == item.planItemID && item.planItemID != nil)
        }) {
            focusedSessionID = paused.id
            toggleSession(paused.id, at: date)
            return
        }
        guard let segment = mutate(at: date, refresh: false, {
            try engine.startExecution(
                taskID: item.taskID,
                title: item.title,
                source: source,
                at: date,
                createdFromPlanItemID: item.planItemID
            )
        }) else {
            return
        }
        focusedSessionID = segment.logicalSessionID
        refreshProjection(at: date, selecting: item)
        syncLiveActivityForFocusedSession()
    }

    func toggleSession(_ id: String, at date: Date = Date()) {
        let date = dailyRulesNow(date)
        guard let session = state.activeSessions.first(where: { $0.id == id }) else { return }
        switch session.status {
        case .running:
            _ = mutate(at: date) {
                try engine.pauseExecutionSession(sessionID: id, at: date)
            }
        case .paused:
            _ = mutate(at: date) {
                try engine.resumeExecutionSession(sessionID: id, at: date)
            }
        }
        syncLiveActivityForFocusedSession()
    }

    @discardableResult
    func endSession(_ id: String, at date: Date = Date()) -> Bool {
        let date = dailyRulesNow(date)
        let endingSession = state.activeSessions.first(where: { $0.id == id })
        let result: Void? = mutate(at: date) {
            try engine.stopExecutionSession(sessionID: id, at: date)
        }
        if let endingSession, result != nil {
            Task {
                await liveActivityService.end(session: endingSession)
                if let nextSession = state.activeSessions.first {
                    try? await liveActivityService.sync(session: nextSession)
                }
            }
        }
        return result != nil
    }

    func completeTodayItem(_ item: V2TimelineItem, at date: Date = Date()) {
        guard item.kind == .task, validateTodayPlan(item) else { return }
        if let plan = dailyPlan(for: item) {
            if setDailyPlanStatus(plan, status: .completed, at: date) != nil { clearTodaySelection() }
            return
        }
        if let taskID = item.taskID {
            if setTaskCompletion(taskID: taskID, completed: true, at: date) != nil { clearTodaySelection() }
            return
        }
        let ending = todayRunningSessions.filter { session in
            item.taskID.map { session.taskID == $0 } ?? (item.planItemID != nil && session.planItemID == item.planItemID)
        }
        let result: Void? = mutate(at: date) {
            try engine.completeTodayItem(planItemID: item.planItemID, taskID: nil, at: date, finishExecution: true)
        }
        if result != nil {
            clearTodaySelection()
            Task {
                for session in ending { await liveActivityService.end(session: session) }
                if let next = todayRunningSessions.first { try? await liveActivityService.sync(session: next) }
            }
        }
    }

    func endCompletedTaskActivities(_ ending: [V2ActiveSession]) {
        Task {
            for session in ending { await liveActivityService.end(session: session) }
            if let next = todayRunningSessions.first { try? await liveActivityService.sync(session: next) }
        }
    }

    func setGrowthTaskCompletion(_ original: V2Task, completed: Bool, at date: Date = Date()) throws -> V2ScheduleReceipt {
        let ending = state.activeSessions.filter { $0.taskID == original.id }
        let receipt = try engine.setGrowthTaskCompletion(original, completed: completed, at: date, calendar: calendar)
        refreshProjection(at: date)
        if completed {
            Task {
                for session in ending { await liveActivityService.end(session: session) }
                if let next = todayRunningSessions.first { try? await liveActivityService.sync(session: next) }
            }
        }
        return receipt
    }

    func restoreTodayItem(_ item: V2TimelineItem, at date: Date = Date()) {
        guard item.kind == .task, validateTodayPlan(item) else { return }
        if let plan = dailyPlan(for: item) {
            _ = setDailyPlanStatus(plan, status: .planned, at: date)
            return
        }
        _ = mutate(at: date) {
            if let taskID = item.taskID {
                _ = try engine.setTaskCompletion(taskID: taskID, completed: false, at: date, calendar: calendar)
            } else {
                try engine.restoreTodayItem(planItemID: item.planItemID, taskID: nil, at: date)
            }
        }
        state.selectedTaskID = item.taskID
        state.selectedTimelineItemID = item.id
    }

    func startZen(
        planItemID: String? = nil,
        taskID: String?,
        title: String,
        at date: Date = Date()
    ) {
        let date = dailyRulesNow(date)
        let planItemID = taskID.flatMap { engine.dailyPlanItem(taskID: $0, at: dailyRulesNow(date))?.id } ?? planItemID
        if let existing = state.activeSessions.first(where: {
            if let planItemID {
                return $0.planItemID == planItemID
            }
            if let taskID {
                return $0.taskID == taskID
            }
            return $0.planItemID == nil
                && $0.taskID == nil
                && $0.title == title
        }) {
            if existing.status == .paused {
                guard mutate(at: date, { try engine.resumeExecutionSession(sessionID: existing.id, at: date) }) != nil else { return }
            }
            focusedSessionID = existing.id
            zenSessionID = existing.id
            zenSession = state.activeSessions.first { $0.id == existing.id }
            syncLiveActivityForFocusedSession()
            return
        }

        guard let segment = mutate(at: date, refresh: false, {
            try engine.startExecution(
                taskID: taskID,
                title: title,
                source: .zen,
                at: date,
                createdFromPlanItemID: planItemID
            )
        }) else {
            return
        }
        focusedSessionID = segment.logicalSessionID
        zenSessionID = segment.logicalSessionID
        refreshProjection(at: date)
        syncLiveActivityForFocusedSession()
    }

    func finishZen(at date: Date = Date()) {
        guard let zenSessionID else { return }
        guard endSession(zenSessionID, at: date) else { return }
        self.zenSessionID = nil
        zenSession = nil
    }

    func toggleZenSession(at date: Date = Date()) {
        guard let zenSessionID else { return }
        toggleSession(zenSessionID, at: date)
    }

    func closeZen() {
        zenSessionID = nil
        zenSession = nil
    }

    private func syncLiveActivityForFocusedSession() {
        guard engine.moduleRuntime.availability("core.tasks").isActive else { return }
        guard let session = state.activeSessions.first else { return }
        Task {
            do {
                try await liveActivityService.sync(session: session)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    func stopAllLiveActivities() async {
        await liveActivityService.endAll()
    }

    private func expireScheduleHighlights(at now: Date) {
        if let expiry = scheduleHighlightExpiresAt, now >= expiry {
            withAnimation(.easeOut(duration: 0.4)) { highlightedScheduleIDs = [] }
        }
    }

    func refreshProjection(at date: Date, selecting item: V2TimelineItem? = nil) {
        if focusRestStartedAt != nil, !engine.openExecutionSegments().isEmpty { focusRestStartedAt = nil }
        refreshOutboxCount()
        let now = dailyRulesNow(date)
        projectedRevision = engine.workspaceRevision
        refreshExplorationSnapshot()
        expireScheduleHighlights(at: now)
        let presentation = engine.todayPresentation(date: now, now: now, calendar: calendar)
        let today = presentation.snapshot
        pendingPlanDrafts = engine.snapshot.planDrafts
            .filter { $0.status == .draft }
            .sorted { $0.updatedAt > $1.updatedAt }
        var next = state
        if let item {
            next.selectedTaskID = item.taskID
            next.selectedTimelineItemID = item.id
        }
        let totals = presentation.totals
        let todayTotals = presentation.todayTotals
        presentationTotals = totals
        dailyPresentationTasks = engine.dailyTaskPresentation(at: now)
        taskPresentationRevision &+= 1
        dailyPresentationStartedTaskIDs = Set(totals.keys).subtracting(engine.snapshot.recurringRules.map(\.taskID))
        taskRowIndex = nil
        next.setTaskProjections(tasks: { [dailyPresentationTasks, contexts = engine.snapshot.taskContexts] in
            Self.projectedTasks(dailyPresentationTasks, contexts: contexts, totals: totals)
        }, scheduledTasks: { [tasks = engine.snapshot.tasks, plans = engine.snapshot.planItems, calendar] in
            Self.projectedSchedule(tasks: tasks, plans: plans, calendar: calendar)
        })
        next.timelineItems = today.items.map { item in
            let plan = item.planItemID.flatMap { presentation.plans[item.kind == .task ? item.id : $0] }
            return V2TimelineItem(
                id: item.id,
                kind: item.kind == .task ? .task : .executionRecord,
                planItemID: item.planItemID,
                dailyOccurrence: plan?.dailyOccurrence,
                timeLabel: item.plannedAt.map(Self.shortTime) ?? "今天",
                title: item.kind == .task && plan?.dailyOccurrence == nil
                    ? (item.taskID.flatMap { presentation.tasks[$0]?.title } ?? item.title) : item.title,
                detail: item.taskID.map { taskID in
                    let timing = "累计 \(Self.durationText(totals[taskID, default: 0])) · 今日 \(Self.durationText(todayTotals[taskID, default: 0]))"
                    if let occurrence = plan?.dailyOccurrence {
                        return [occurrence.localDay, plan?.note ?? occurrence.originalNote, timing].filter { !$0.isEmpty }.joined(separator: "\n")
                    }
                    return timing
                } ?? Self.todayDetail(for: item),
                taskID: item.taskID,
                isDone: item.isDone
            )
        }

        var sessions = today.sessions.map { session in
            let currentSeconds = max(0, Int(session.currentDuration.rounded(.down)))
            let totalSeconds = max(0, Int(session.totalDuration.rounded(.down)))
            return V2ActiveSession(
                id: session.id,
                planItemID: session.planItemID,
                taskID: session.taskID,
                title: session.title,
                startedAtLabel: Self.shortTime(session.startedAt),
                currentElapsed: currentSeconds / 60,
                totalElapsed: totalSeconds / 60,
                currentElapsedSeconds: currentSeconds,
                totalElapsedSeconds: totalSeconds,
                sampledAt: now,
                status: session.status == .running ? .running : .paused
            )
        }
        sessions = sessions.filter { $0.status == .running } + sessions.filter { $0.status == .paused }
        if let focusedSessionID,
           let focusedIndex = sessions.firstIndex(where: { $0.id == focusedSessionID && $0.status == .running }) {
            let focused = sessions.remove(at: focusedIndex)
            sessions.insert(focused, at: 0)
        } else {
            focusedSessionID = sessions.first?.id
        }
        // Conflicting legacy/offline timers are presented for explicit reconciliation,
        // never as several normally running hero cards.
        next.activeSessions = presentation.openCount > 1 ? [] : sessions

        if let selectedTaskID = next.selectedTaskID,
           !dailyPresentationTasks.contains(where: { $0.id == selectedTaskID && $0.status != .archived }) {
            next.selectedTaskID = nil
        }
        if let selectedTimelineItemID = next.selectedTimelineItemID,
           !next.timelineItems.contains(where: { $0.id == selectedTimelineItemID }) {
            next.selectedTimelineItemID = nil
        }
        state = next
        refreshDreaming(at: now)

        if let zenSessionID {
            zenSession = sessions.first(where: { $0.id == zenSessionID })
            if zenSession == nil {
                self.zenSessionID = nil
            }
        }
    }

    private func loadRecallDay(_ date: Date, now: Date) {
        let day = calendar.startOfDay(for: date)
        recallDate = day
        let saved = engine.recallEntry(on: recallDate, calendar: calendar)
        recallCandidates = engine.recallReferenceCandidates(
            date: recallDate,
            now: now,
            calendar: calendar
        )
        savedRecallEntry = saved

        if let working = recallWorkingDrafts[day] {
            recallText = working.text
            selectedRecallCandidateIDs = working.selectedCandidateIDs.intersection(
                Set(recallCandidates.map(\.id))
            )
            baseRecallReferences = working.baseReferences
            isRecallDirty = working.isDirty
            return
        }

        recallText = saved?.text ?? ""
        let selectedIDs = Set(
            recallCandidates
                .filter { candidate in
                    guard let entry = saved else { return false }
                    return Self.references(candidate.references, areIncludedIn: entry)
                }
                .map(\.id)
        )
        selectedRecallCandidateIDs = selectedIDs
        let savedReferences = V2RecallReferences(
            taskIDs: saved?.referencedTaskIDs ?? [],
            segmentIDs: saved?.referencedSegmentIDs ?? [],
            planItemIDs: saved?.referencedPlanItemIDs ?? []
        )
        baseRecallReferences = Self.subtract(
            savedReferences,
            referencesFromSelectedRecallCandidates()
        )
        isRecallDirty = false
        cacheCurrentRecallWork()
    }

    private func selectedRecallReferences() -> V2RecallReferences {
        let selected = referencesFromSelectedRecallCandidates()
        return V2RecallReferences(
            taskIDs: Self.unique(baseRecallReferences.taskIDs + selected.taskIDs),
            segmentIDs: Self.unique(baseRecallReferences.segmentIDs + selected.segmentIDs),
            planItemIDs: Self.unique(baseRecallReferences.planItemIDs + selected.planItemIDs)
        )
    }

    private func referencesFromSelectedRecallCandidates() -> V2RecallReferences {
        let selected = recallCandidates.filter { selectedRecallCandidateIDs.contains($0.id) }
        return V2RecallReferences(
            taskIDs: Self.unique(selected.flatMap(\.references.taskIDs)),
            segmentIDs: Self.unique(selected.flatMap(\.references.segmentIDs)),
            planItemIDs: Self.unique(selected.flatMap(\.references.planItemIDs))
        )
    }

    private func cacheCurrentRecallWork() {
        let day = calendar.startOfDay(for: recallDate)
        recallWorkingDrafts[day] = V2RecallWorkingDraft(
            text: recallText,
            selectedCandidateIDs: selectedRecallCandidateIDs,
            baseReferences: baseRecallReferences,
            isDirty: isRecallDirty
        )
    }

    // A detail sheet only needs one task and its ancestors. The full tree can stay lazy.
    func displayTask(id: String) -> V2Task? {
        guard let task = engine.task(id: id), task.status != .archived else { return nil }
        guard engine.snapshot.recurringRules.contains(where: { $0.taskID == id }) else { return task }
        return dailyPresentationTasks.first { $0.id == id }
    }

    func ancestorTitles(of id: String) -> [String]? {
        guard !engine.duplicateTaskIDs.contains(id), let task = displayTask(id: id) else { return nil }
        var seen: Set<String> = [id]
        var titles: [String] = []
        var next = task.parentID
        while let parent = next, let ancestor = displayTask(id: parent) {
            guard seen.insert(parent).inserted else { return nil }
            titles.append(ancestor.title)
            next = ancestor.parentID
        }
        return titles.reversed()
    }

    nonisolated private static func projectedTasks(_ tasks: [V2Task], contexts: [V2TaskContext],
                                                   totals: [String: TimeInterval]) -> [V2TaskNode] {
        let contextByID = Dictionary(contexts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ids = Set<String>()
        var byParent: [String: [Int]] = [:]
        for index in tasks.indices where tasks[index].status != .archived {
            ids.insert(tasks[index].id)
            if let parent = tasks[index].parentID { byParent[parent, default: []].append(index) }
        }
        let roots = tasks.indices.filter { index in
            tasks[index].status != .archived && !(tasks[index].parentID.map(ids.contains) ?? false)
        }
        func earlier(_ lhs: Int, _ rhs: Int) -> Bool { tasks[lhs].createdAt < tasks[rhs].createdAt }
        var path = Set<String>()

        var pending: [(Int, Int?)] = roots.sorted(by: earlier).reversed().map { ($0, nil) }
        var built: [V2TaskNode] = []
        while let (index, count) = pending.popLast() {
            let task = tasks[index]
            if count == nil, let indices = byParent[task.id], path.insert(task.id).inserted {
                pending.append((index, indices.count))
                for child in indices.sorted(by: earlier).reversed() { pending.append((child, nil)) }
                continue
            }
            let context = task.contextID.flatMap { contextByID[$0] }
            let children = Array(built.suffix(count ?? 0))
            if let count {
                built.removeLast(count)
                path.remove(task.id)
            }
            built.append(V2TaskNode(
                id: task.id,
                title: task.title,
                subtitle: task.note,
                goal: context?.title ?? "未归类",
                colorName: context?.colorName ?? "teal",
                status: Self.prototypeStatus(task.status),
                spentMinutes: Int(totals[task.id, default: 0] / 60),
                children: children
            ))
        }
        return built
    }

    nonisolated private static func projectedSchedule(tasks: [V2Task], plans: [V2PlanItem], calendar: Calendar) -> [V2ScheduledTask] {
        let taskByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return plans.compactMap { item in
            guard item.status != .canceled else { return nil }
            let task = item.taskID.flatMap { taskByID[$0] }
            let placement: V2SchedulePlacement
            if let startAt = item.startAt {
                let components = calendar.dateComponents([.hour, .minute], from: startAt)
                let startMinute = (components.hour ?? 0) * 60 + (components.minute ?? 0)
                let duration = item.endAt.map {
                    max(15, Int($0.timeIntervalSince(startAt) / 60))
                } ?? 30
                placement = .timed(startMinute: startMinute, durationMinutes: duration)
            } else {
                placement = .allDay
            }
            return V2ScheduledTask(
                id: item.id,
                title: item.dailyOccurrence == nil ? task?.title ?? item.title : item.title,
                detail: item.dailyOccurrence == nil ? (item.startAt == nil ? "仅确定日期，时间可以之后再安排。" : "已放在时间轴。")
                    : [item.dailyOccurrence!.localDay, item.status == .notCompleted ? "今天没做" : item.status == .completed ? "已完成" : "待完成", item.note ?? item.dailyOccurrence!.originalNote].filter { !$0.isEmpty }.joined(separator: " · "),
                taskID: item.taskID,
                date: item.date,
                placement: placement,
                isDone: item.dailyOccurrence == nil ? task?.status == .done : item.status == .completed || item.status == .notCompleted
            )
        }
    }

    private func mutate<Result>(at date: Date, refresh: Bool = true, _ operation: () throws -> Result) -> Result? {
        guard canWrite else {
            errorMessage = startupErrorMessage
            return nil
        }
        do {
            let result = try operation()
            errorMessage = nil
            V2UsageTrace.shared.record(.init(kind: .manualEdit, source: .manual, at: date))
            if refresh { refreshProjection(at: date) }
            return result
        } catch {
            errorMessage = Self.message(for: error)
            return nil
        }
    }

    private func requestPlan(
        visibleUserText: String,
        userPrompt: String,
        clarificationResponse: String?,
        currentDraft: V2PlanDraft?,
        at date: Date
    ) async {
        let ticket: V2ModuleTicket
        do { ticket = try V2PluginStore.shared.ticket(["assistant", "tasks"]) }
        catch { planningFailureMessage = error.localizedDescription; return }
        let previousPhase = state.planConversationPhase
        state.planMessages.append(
            V2PlanMessage(
                id: "plan-user-\(state.planMessages.count + 1)-\(UUID().uuidString)",
                role: .user,
                text: visibleUserText
            )
        )
        if previousPhase == .empty || previousPhase == .complete {
            state.planConversationPhase = .clarifying
        }
        planningSuggestedReplies = []
        planningFailureMessage = nil
        isPlanning = true
        defer { isPlanning = false }

        let request = V2PlanningRequest(
            userPrompt: userPrompt,
            clarificationResponse: clarificationResponse,
            scope: planningRequestScope,
            conversationIdentifier: activePlanningConversationID,
            referenceDate: date,
            timeZoneIdentifier: calendar.timeZone.identifier,
            tasks: engine.snapshot.tasks
                .filter { $0.status != .archived }
                .prefix(100)
                .map {
                    V2PlanningTaskContext(
                        id: $0.id,
                        title: $0.title,
                        parentID: $0.parentID,
                        contextID: $0.contextID,
                        kind: $0.kind,
                        status: $0.status
                    )
                },
            memoryStatements: memoryEngine.activeStatements(at: date),
            conversation: state.planMessages.suffix(40).map {
                V2PlanningConversationMessage(role: $0.role, text: $0.text)
            },
            currentDraft: currentDraft
        )

        do {
            let outcome = try await planningClient.generate(request)
            try V2PluginStore.shared.validate(ticket)
            switch outcome {
            case .clarification(let clarification):
                state.currentPlanDraft = nil
                state.planConversationPhase = .clarifying
                planningSuggestedReplies = clarification.suggestedReplies
                appendPlanAgentMessage(clarification.question)
            case .proposal(let proposal):
                state.currentPlanDraft = proposal.draft
                state.planConversationPhase = .reviewingDraft
                planningSuggestedReplies = []
                appendPlanAgentMessage(proposal.message)
                saveCurrentPlanDraft(at: date)
            }
            planningFailureMessage = nil
            errorMessage = nil
        } catch {
            state.planConversationPhase = previousPhase == .empty ? .complete : previousPhase
            planningSuggestedReplies = []
            planningFailureMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    private var planningRequestScope: String? {
        guard let task = planningSourceTask else {
            return state.planScope
        }
        return "聚焦任务：\(task.title)（task_id: \(task.id)）"
    }

    private func appendPlanAgentMessage(_ text: String) {
        state.planMessages.append(
            V2PlanMessage(
                id: "plan-agent-\(state.planMessages.count + 1)-\(UUID().uuidString)",
                role: .agent,
                text: text
            )
        )
    }

    private func resetPlanConversation() {
        activePlanningPrompt = nil
        activePlanningConversationID = UUID().uuidString
        planningSuggestedReplies = []
        planningFailureMessage = nil
        state.planMessages = []
        state.planConversationPhase = .empty
        state.planScope = nil
        state.currentPlanDraft = nil
    }

    private static func configuredPlanningClient(
        settings: V2AIProviderSettings
    ) -> any V2PlanningClient {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let apiKey = environment["TOUGH_TRIAL_AI_API_KEY"], !apiKey.isEmpty {
            let endpoint: URL
            if let value = environment["TOUGH_TRIAL_AI_ENDPOINT"] {
                guard let configuredURL = URL(string: value) else {
                    return V2UnavailablePlanningClient(message: "TOUGH_TRIAL_AI_ENDPOINT 不是有效 URL")
                }
                endpoint = configuredURL
            } else {
                endpoint = URL(string: "https://api.openai.com/v1/responses")!
            }

            let configuration = V2RemotePlanningConfiguration(
                endpoint: endpoint,
                apiKey: apiKey,
                model: environment["TOUGH_TRIAL_AI_MODEL"] ?? "gpt-5-mini"
            )
            return V2RemotePlanningClient(configuration: configuration)
        }
        #endif

        do {
            return try makePlanningClient(settings: settings)
        } catch {
            return V2UnavailablePlanningClient(
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }
    }

    private static func makePlanningClient(
        settings: V2AIProviderSettings
    ) throws -> any V2PlanningClient {
        guard settings.isEnabled else {
            return V2UnavailablePlanningClient(message: "请先配置 AI 服务")
        }
        return V2OpenAICompatiblePlanningClient(
            configuration: try settings.planningConfiguration()
        )
    }

    private func mutateMemory<Result>(
        at date: Date,
        _ operation: () throws -> Result
    ) -> Result? {
        guard canWriteMemory else {
            errorMessage = memoryIssueMessage
            return nil
        }
        do {
            let result = try operation()
            memoryRecords = memoryEngine.activeRecords(at: date)
            refreshDreaming(at: date)
            memoryIssueMessage = nil
            errorMessage = nil
            return result
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return nil
        }
    }

    private func refreshDreaming(at date: Date) {
        dreamingDate = date
        cachedDreamingCandidates = nil
    }

    nonisolated private static func prototypeStatus(_ status: V2Task.Status) -> V2TaskNode.Status {
        switch status {
        case .notStarted, .archived:
            .planned
        case .active:
            .active
        case .paused:
            .paused
        case .done:
            .done
        }
    }

    private static func assistantStatusLabel(_ status: V2Task.Status) -> String {
        switch status {
        case .notStarted:
            "未开始"
        case .active:
            "进行中"
        case .paused:
            "已暂停"
        case .done:
            "已完成"
        case .archived:
            "已归档"
        }
    }

    private static func assistantDateLabel(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    private static func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func durationText(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded(.down)))
        if seconds >= 3_600 {
            return "\(seconds / 3_600)小时\((seconds % 3_600) / 60)分钟"
        }
        if seconds >= 60 {
            return "\(seconds / 60)分钟"
        }
        return "\(seconds)秒"
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    private static func subtract(
        _ references: V2RecallReferences,
        _ removed: V2RecallReferences
    ) -> V2RecallReferences {
        let removedTaskIDs = Set(removed.taskIDs)
        let removedSegmentIDs = Set(removed.segmentIDs)
        let removedPlanItemIDs = Set(removed.planItemIDs)
        return V2RecallReferences(
            taskIDs: references.taskIDs.filter { !removedTaskIDs.contains($0) },
            segmentIDs: references.segmentIDs.filter { !removedSegmentIDs.contains($0) },
            planItemIDs: references.planItemIDs.filter { !removedPlanItemIDs.contains($0) }
        )
    }

    private static func references(
        _ references: V2RecallReferences,
        areIncludedIn entry: V2RecallEntry
    ) -> Bool {
        let hasReference = !references.taskIDs.isEmpty ||
            !references.segmentIDs.isEmpty ||
            !references.planItemIDs.isEmpty
        guard hasReference else { return false }
        return Set(references.taskIDs).isSubset(of: Set(entry.referencedTaskIDs)) &&
            Set(references.segmentIDs).isSubset(of: Set(entry.referencedSegmentIDs)) &&
            Set(references.planItemIDs).isSubset(of: Set(entry.referencedPlanItemIDs))
    }

    private static func todayDetail(for item: V2TodayItemSnapshot) -> String {
        switch item.kind {
        case .task where item.spentDuration > 0:
            return "今天已记录 \(durationText(item.spentDuration))。"
        case .task:
            return "今天要处理的任务。"
        case .executionRecord:
            return "记录了 \(durationText(item.spentDuration)) 的执行时间。"
        }
    }

    private static func message(for error: Error) -> String {
        switch error {
        case V2EngineError.taskCompleted(_):
            return "这个任务已经完成，恢复后才能再次开始。"
        case V2EngineError.multipleRunningExecutions:
            return "有多个未结束的计时，请先在今天页面选择保留哪一个。"
        case V2EngineError.taskAlreadyRunning(_):
            return "这个任务已经在计时。"
        case V2EngineError.blankTitle:
            return "任务名称不能为空。"
        case V2EngineError.blankRecallText:
            return "写下一点内容或手写后再完成。"
        default:
            return "操作没有保存，请稍后再试。"
        }
    }
}

private enum V2AssistantAppStoreError: LocalizedError {
    case aiNotConfigured
    case storageUnavailable(String)
    case storeUnavailable

    var errorDescription: String? {
        switch self {
        case .aiNotConfigured:
            "请先配置 AI 服务。"
        case let .storageUnavailable(message):
            message
        case .storeUnavailable:
            "助手依赖的 App 状态已不可用。"
        }
    }
}

private struct V2RecallWorkingDraft {
    var text: String
    var selectedCandidateIDs: Set<String>
    var baseReferences: V2RecallReferences
    var isDirty: Bool
}

private struct V2UITestAIModelCatalogClient: V2AIModelCatalogClient {
    func fetchModels(apiKey: String) async throws -> [V2AIModel] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw V2AIModelCatalogClientError.missingAPIKey
        }
        return [
            V2AIModel(id: "Qwen/Qwen3-32B"),
            V2AIModel(id: "deepseek-ai/DeepSeek-V3"),
            V2AIModel(id: "moonshotai/Kimi-K2"),
        ]
    }
}

private struct V2UnavailablePlanningClient: V2PlanningClient {
    let providerLabel = "AI 配置错误"
    let message: String

    func generate(_ request: V2PlanningRequest) async throws -> V2PlanningOutcome {
        throw V2PlanningClientError.invalidConfiguration(message)
    }
}
