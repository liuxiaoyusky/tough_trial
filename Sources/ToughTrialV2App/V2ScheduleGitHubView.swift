import SwiftUI
import ToughTrialV2Core

struct V2ScheduleGitHubView: View {
    @ObservedObject var store: V2AppStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var connection = V2GitHubConnectionModel()
    @StateObject private var simple: V2GitHubSimpleSetupModel
    @State private var showAdvanced = false

    init(store: V2AppStore) {
        self.store = store
        #if DEBUG
        _simple = StateObject(wrappedValue: V2GitHubFlowUITestFixture.simpleModel() ?? V2GitHubSimpleSetupModel())
        #else
        _simple = StateObject(wrappedValue: V2GitHubSimpleSetupModel())
        #endif
    }
    @State private var repository = ""
    @State private var branch = "main"
    @State private var path = "schedule.md"
    @State private var credential = ""
    @State private var didLoad = false
    @State private var conflictGuidance = ""
    @State private var configurationError: String?
    @State private var showCompleted: Bool?
    @State private var flowModel: V2GitHubSyncFlowModel?
    @State private var initialChoices: [String: V2ScheduleConflictResolution.Choice] = [:]
    @State private var manualConflictChoices: [String: V2ScheduleConflictResolution.Choice] = [:]

    private func flowFixture(for repo: V2GitHubRepository) -> V2GitHubSyncFlowModel? {
        #if DEBUG
        return V2GitHubFlowUITestFixture.model(store: store, repository: repo, current: github?.location)
        #else
        return nil
        #endif
    }

    private var github: V2ScheduleGitHubState? { store.engine.snapshot.scheduleDocumentState?.github }
    private var configurationMatches: Bool {
        guard let location = github?.location else { return false }
        return repository == "\(location.owner)/\(location.repository)" && branch == location.branch && path == location.path && credential.isEmpty
    }

    var body: some View {
        Form {
            if showAdvanced {
                V2GitHubConnectionSection(model: connection, current: github?.location)
            } else {
                V2GitHubSimpleSetupSection(connection: connection, model: simple, current: github?.location)
            }
            Section {
                Button(showAdvanced ? "返回简单模式" : "高级设置") {
                    simple.cancel()
                    showAdvanced.toggle()
                    if showAdvanced && connection.account != nil { connection.refresh() }
                }.accessibilityIdentifier("schedule.github.advanced")
                if let current = github?.location, !showAdvanced {
                    DisclosureGroup("同步位置详情") {
                        Text("\(current.owner)/\(current.repository)")
                        Text("分支：\(current.branch) · 文件：\(current.path)")
                    }
                }
            }
            if let proposal = github?.initialMerge {
                Section("首次合并 · 保留两端任务") {
                    Text("本机 \(proposal.original.tasks.count) 项 · 远端 \(proposal.conflict.remote.tasks.count) 项")
                    if !proposal.original.explorationQuestions.isEmpty || !proposal.conflict.remote.explorationQuestions.isEmpty {
                        Text("探索问题 · 本机 \(proposal.original.explorationQuestions.count) 条，远端 \(proposal.conflict.remote.explorationQuestions.count) 条")
                    }
                    Text("将新增 \(proposal.addedTaskCount) 项远端任务；同名但不同 ID 的任务分别保留。")
                    Text("确认后先在本机保存合并前备份，再上传合并结果。网络失败可稍后继续。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(proposal.conflict.conflicts) { item in
                        VStack(alignment: .leading) {
                            Text(conflictTitle(item, in: proposal.conflict))
                            Text("本机：\(display(item.local, for: item))")
                            Text("远端：\(display(item.remote, for: item))")
                            Picker("保留哪一份", selection: Binding(
                                get: { initialChoices[item.id]?.rawValue ?? "" },
                                set: { initialChoices[item.id] = V2ScheduleConflictResolution.Choice(rawValue: $0) }
                            )) {
                                Text("请选择").tag("")
                                Text("本机").tag("local")
                                Text("远端").tag("remote")
                            }
                            .accessibilityIdentifier("schedule.github.initial.choice.\(item.id)")
                        }
                    }
                    Button("保留本机任务并合并") {
                        let choices = proposal.conflict.conflicts.compactMap { item in
                            initialChoices[item.id].map { V2ScheduleConflictResolution(id: item.id, choice: $0) }
                        }
                          do {
                            try store.engine.confirmInitialScheduleMerge(id: proposal.id, resolutions: choices)
                            store.refreshAfterScheduleFileChange()
                            initialChoices = [:]
                            Task { await store.synchronizeConfiguredSchedule(automaticallyResolve: false) }
                        } catch { store.scheduleSyncError = error.localizedDescription }
                    }
                    .disabled(proposal.conflict.conflicts.contains { initialChoices[$0.id] == nil })
                    .accessibilityIdentifier("schedule.github.initial.confirm")
                    Button("暂不合并") {
                          do {
                            try store.engine.cancelInitialScheduleMerge(id: proposal.id)
                            initialChoices = [:]
                            store.scheduleSyncError = nil
                            store.scheduleSyncMessage = "已取消，原数据未改变；自动同步已暂停。点击立即同步可重新预览。"
                            store.refreshAfterScheduleFileChange()
                        } catch { store.scheduleSyncError = error.localizedDescription }
                    }
                    .accessibilityIdentifier("schedule.github.initial.cancel")
                    if !proposal.conflict.conflicts.isEmpty {
                        Text("请逐项选择冲突内容后再确认；不会自动交给 AI 决定。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .id(proposal.id)
                .onAppear { initialChoices = [:] }
            }
            if showAdvanced {
            Section {
                DisclosureGroup("手动 Token / 分支 / 文件") {
                TextField("仓库：owner/repository", text: $repository)
                    .accessibilityIdentifier("schedule.github.repository")
                TextField("分支", text: $branch)
                    .accessibilityIdentifier("schedule.github.branch")
                TextField("日程文件路径", text: $path)
                    .accessibilityIdentifier("schedule.github.path")
                SecureField(github == nil ? "GitHub 访问凭据" : "更换凭据（留空保留）", text: $credential)
                    .accessibilityIdentifier("schedule.github.credential")
                Button("保存配置", action: save)
                    .accessibilityIdentifier("schedule.github.save")
            }
            }
            .v2Autocapitalization(.never)
            .autocorrectionDisabled()
            }
            Section {
                if github != nil {
                    Toggle("使用 App 时自动同步", isOn: Binding(
                        get: { github?.automaticSyncEnabled != false },
                        set: { store.setScheduleAutomaticSync($0) }
                    ))
                    .accessibilityIdentifier("schedule.github.automatic")
                    Label(store.scheduleSyncStatus.title, systemImage: store.scheduleSyncStatus.symbol)
                    if let date = github?.lastSyncedAt {
                        Text("最近同步：\(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("立即同步") { Task { await store.synchronizeConfiguredSchedule() } }
                        .disabled(!configurationMatches || github?.initialMerge != nil)
                        .accessibilityIdentifier("schedule.github.sync")
                    if github?.initialMergeBackup != nil {
                        Text("首次合并前的本机日程已备份。需要恢复时，请打开“日程文件与历史版本”。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if github?.lastFailure == .invalidDocument {
                        Text("请检查日程文件格式和大小（上限 1 MB），处理后手动重试。本地修改已保留。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if github?.lastFailure != nil {
                        Text("上次同步未完成，本地修改已保留。检查网络与凭据后可以重试。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if store.scheduleSyncBusy { ProgressView("正在同步…") }
                if let message = store.scheduleSyncMessage { Text(message).accessibilityIdentifier("schedule.github.status") }
                if let error = configurationError ?? store.scheduleSyncError {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("schedule.github.error")
                }
            } footer: {
                Text(showAdvanced ? "请选择用于个人日程的私有仓库。凭据只保存在本机钥匙串，任务只向确认的日程文件同步。" : "离线时可以继续编辑。使用 App 时会自动同步，退到后台时暂停。")
            }
            if let pending = store.pendingScheduleConflict {
                V2ScheduleConflictPreview(store: store, pending: pending)
            }
            if let versions = store.engine.snapshot.scheduleDocumentState?.versions,
               let latest = versions.last(where: { $0.source == .conflictResolution }),
               !versions.contains(where: { $0.restoredVersionID == latest.id }) {
                Section {
                    Text("已应用冲突处理，相关任务已高亮。")
                    Button("撤销本次处理") { store.undoScheduleConflict(id: latest.id) }
                        .accessibilityIdentifier("schedule.github.conflict.undo")
                }
            }
            if let conflict = github?.conflict {
                Section("需要处理的内容") {
                    if conflict.requiresManualReview {
                        Text("探索问题和关联成长树不会发送给 AI。请逐项选择要保留的版本；确认前双方内容都不会改变。")
                            .font(.footnote).foregroundStyle(.secondary)
                        ForEach(conflict.conflicts) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(conflictTitle(item, in: conflict)).font(.headline)
                                Text("本机：\(display(item.local, for: item))").font(.footnote).foregroundStyle(.secondary)
                                Text("远端：\(display(item.remote, for: item))").font(.footnote).foregroundStyle(.secondary)
                                let choices = manualChoices(for: item, in: conflict)
                                if choices.isEmpty {
                                    Text("这条执行记录受保护，不能覆盖；请先在执行记录中处理时间更正。")
                                        .font(.footnote).foregroundStyle(.orange)
                                } else {
                                    Picker("保留版本", selection: Binding(
                                        get: { manualConflictChoices[item.id]?.rawValue ?? "" },
                                        set: { manualConflictChoices[item.id] = V2ScheduleConflictResolution.Choice(rawValue: $0) }
                                    )) {
                                        Text("请选择").tag("")
                                        ForEach(choices, id: \.rawValue) { choice in
                                            Text(manualChoiceLabel(choice)).tag(choice.rawValue)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .accessibilityIdentifier("schedule.github.conflict.manual.choice.\(item.id)")
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        Button("确认本机与远端选择") {
                            let resolutions = conflict.conflicts.compactMap { item in
                                manualConflictChoices[item.id].map { V2ScheduleConflictResolution(id: item.id, choice: $0) }
                            }
                            Task { await store.confirmManualScheduleConflict(conflictID: conflict.id, resolutions: resolutions) }
                        }
                        .disabled(!canConfirmManualChoices(conflict))
                        .accessibilityIdentifier("schedule.github.conflict.manual.confirm")
                        Button("暂不处理") {
                            manualConflictChoices = [:]
                            store.scheduleSyncMessage = "已取消本次冲突选择，双方内容保持原样。"
                        }
                        .accessibilityIdentifier("schedule.github.conflict.manual.cancel")
                    } else {
                        Button("让 AI 处理") { Task { await store.resolveConfiguredScheduleConflict() } }
                            .accessibilityIdentifier("schedule.github.conflict.resolve")
                        TextField("补充你的处理要求", text: $conflictGuidance, axis: .vertical)
                            .accessibilityIdentifier("schedule.github.conflict.guidance")
                        Button("按我的要求处理") {
                            let guidance = conflictGuidance
                            Task { await store.resolveConfiguredScheduleConflict(guidance: guidance) }
                        }
                        .disabled(conflictGuidance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("schedule.github.conflict.answer")
                        ForEach(conflict.conflicts) { item in
                            DisclosureGroup(conflictTitle(item, in: conflict)) {
                                Text("本地：\(display(item.local, for: item))")
                                Text("远端：\(display(item.remote, for: item))")
                            }
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .disabled(store.scheduleSyncBusy || !store.canWrite)
        .navigationDestination(isPresented: Binding(
            get: { connection.selection != nil && flowModel != nil },
            set: { if !$0 && flowModel?.canDismiss != false { connection.selection = nil } }
        )) {
            if let repo = connection.selection, let flowModel {
                V2GitHubSyncFlowView(store: store, repository: repo, current: github?.location, onShowTasks: { completed in
                    showCompleted = completed
                    connection.selection = nil
                }, model: flowModel)
            }
        }
        .onChange(of: simple.selection?.id) { _, selected in
            guard selected != nil, let target = simple.selection else { return }
            simple.cancel()
            connection.selection = target.repository
            let model = flowFixture(for: target.repository) ?? V2GitHubSyncFlowModel(store: store, repository: target.repository, current: github?.location, expectedAccountID: connection.account?.id)
            flowModel = model
            model.beginSimple(location: target.location, expectedSHA: target.schedule?.sha)
        }
        .onChange(of: connection.selection?.id) { _, selection in
            #if DEBUG
            V2GitHubFlowUITestFixture.record("selection-" + String(selection ?? -1))
            #endif
            if let repo = connection.selection {
                if flowModel?.repository.id != repo.id {
                    flowModel = flowFixture(for: repo) ?? V2GitHubSyncFlowModel(store: store, repository: repo, current: github?.location, expectedAccountID: connection.account?.id)
                }
            } else {
                flowModel = nil
            }
            if selection == nil, let completed = showCompleted {
                showCompleted = nil
                dismiss()
                store.openSynchronizedTasks(completed: completed)
            }
        }
        .navigationTitle("GitHub 同步")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        .onDisappear { connection.suspend(); simple.cancel() }
        .onChange(of: github?.conflict?.id) { _, _ in manualConflictChoices = [:] }
        .onAppear {
            #if DEBUG
            if V2SyncStatusUITestFixture.mode == nil { connection.restore(current: github?.location, loadRepositories: false) }
            #else
            connection.restore(current: github?.location, loadRepositories: false)
            #endif
            guard !didLoad else { return }
            didLoad = true
            if let location = github?.location {
                repository = "\(location.owner)/\(location.repository)"
                branch = location.branch
                path = location.path
            }
        }
    }

    private func save() {
        Task {
          do {
            let parts = repository.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw V2GitHubScheduleError.invalidLocation }
            let location = V2GitHubScheduleLocation(owner: String(parts[0]), repository: String(parts[1]),
                branch: branch.trimmingCharacters(in: .whitespacesAndNewlines), path: path.trimmingCharacters(in: .whitespacesAndNewlines))
            try await store.configureScheduleSync(location: location, newCredential: credential)
            repository = "\(location.owner)/\(location.repository)"; branch = location.branch; path = location.path
            credential = ""
            configurationError = nil
          } catch { configurationError = error.localizedDescription }
        }
    }

    private func conflictTitle(_ item: V2ScheduleConflict, in conflict: V2ScheduleSyncConflict) -> String {
        let title: String
        switch item.objectType {
        case .explorationQuestion:
            title = conflict.local.explorationQuestions.first { $0.id == item.objectID }?.title
                ?? conflict.remote.explorationQuestions.first { $0.id == item.objectID }?.title ?? "探索问题"
        case .task:
            title = conflict.local.tasks.first { $0.id == item.objectID }?.title
                ?? conflict.remote.tasks.first { $0.id == item.objectID }?.title ?? "任务"
        default:
            title = "日程内容"
        }
        let field = item.focusFieldDisplayName
            ?? ["title": "标题", "note": "备注", "startAt": "开始时间", "endAt": "结束时间", "date": "日期", "status": "状态", "presence": "存在状态"][item.field]
            ?? "内容"
        return "\(title) · \(field)"
    }

    private func manualChoices(for item: V2ScheduleConflict, in conflict: V2ScheduleSyncConflict) -> [V2ScheduleConflictResolution.Choice] {
        V2ScheduleConflictResolver.allowedChoices(for: item, in: conflict).filter { $0 != .mergeText }
    }

    private func manualChoiceLabel(_ choice: V2ScheduleConflictResolution.Choice) -> String {
        switch choice {
        case .local: "本机"
        case .remote: "远端"
        case .base: "共同版本"
        case .mergeText: "合并文字"
        }
    }

    private func canConfirmManualChoices(_ conflict: V2ScheduleSyncConflict) -> Bool {
        conflict.conflicts.allSatisfy { item in
            let allowed = manualChoices(for: item, in: conflict)
            guard !allowed.isEmpty, let choice = manualConflictChoices[item.id] else { return false }
            return allowed.contains(choice)
        }
    }

    private func display(_ value: V2SchedulePrimitive, for item: V2ScheduleConflict) -> String {
        if let formatted = item.focusFieldDisplayValue(value) { return formatted }
        if item.field == "presence" {
            return value == .null ? "已移除" : "保留该条记录"
        }
        switch value {
        case .null: return "未设置"
        case let .string(text): return text
        case let .number(number): return String(number)
        case let .boolean(flag): return flag ? "是" : "否"
        }
    }
}

extension V2AppStore {
    static func githubCredentialAccount(_ location: V2GitHubScheduleLocation) -> String {
        "github-schedule.\(location.owner.lowercased())/\(location.repository.lowercased())"
    }

    func configureScheduleSync(location: V2GitHubScheduleLocation, newCredential: String) async throws {
        guard canWrite else { throw V2ScheduleDocumentError.stale }
        let token = newCredential.isEmpty ? try await V2GitHubCredentials.shared.credential(for: location) : newCredential
        _ = try V2GitHubScheduleClient(location: location, token: token).makeReadRequest()
        _ = try engine.prepareScheduleDocument(timeZoneIdentifier: calendar.timeZone.identifier)
        if !newCredential.isEmpty { try await V2GitHubCredentials.shared.saveManual(newCredential, for: location) }
        try engine.configureScheduleGitHub(location)
        scheduleSyncError = nil
        scheduleSyncMessage = "配置已保存，点击同步后连接该仓库。"
        refreshProjection(at: Date())
    }

    func configureOAuthScheduleSync(location: V2GitHubScheduleLocation, expectedAccountID: Int? = nil) async throws {
        guard canWrite else { throw V2ScheduleDocumentError.stale }
        let token = try await V2GitHubCredentials.shared.currentCredential()
        _ = try V2GitHubScheduleClient(location: location, token: token).makeReadRequest()
        _ = try engine.prepareScheduleDocument(timeZoneIdentifier: calendar.timeZone.identifier)
        try await V2GitHubCredentials.shared.bindOAuth(to: location, expectedAccountID: expectedAccountID)
        try engine.configureScheduleGitHub(location)
        scheduleSyncError = nil
        refreshProjection(at: Date())
    }

    func synchronizeConfiguredSchedule(automaticallyResolve: Bool = true) async {
        guard V2PluginStore.shared.enabled("sync") else { scheduleSyncError = "请先在功能与插件中开启日程同步。"; return }
        guard !scheduleSyncBusy, canWrite, let location = engine.snapshot.scheduleDocumentState?.github?.location else { return }
        let ticket: V2ModuleTicket
        do { ticket = try V2PluginStore.shared.ticket(["sync"]) }
        catch { scheduleSyncError = error.localizedDescription; return }
        isPreparingScheduleSync = true
        scheduleSyncError = nil
        scheduleSyncMessage = nil
        var startedNetworkSync = false
        let previousAttemptID = engine.snapshot.scheduleDocumentState?.github?.activeAttemptID
        do {
            #if DEBUG
            if let client = V2SyncStatusUITestFixture.client(for: self) {
                await synchronizeSchedule(using: client)
                isPreparingScheduleSync = false
                return
            }
            #endif
            let token = try await V2GitHubCredentials.shared.credential(for: location)
            try Task.checkCancellation()
            try V2PluginStore.shared.validate(ticket)
            guard engine.snapshot.scheduleDocumentState?.github?.location == location else { throw V2ScheduleSyncError.staleAttempt }
            let transport = V2GitHubAuthenticatedTransport(transport: V2GitHubConnectionTransport(),
                credentials: V2GitHubCredentials.shared, location: location)
            startedNetworkSync = true
            await synchronizeSchedule(using: V2GitHubScheduleClient(location: location, token: token, transport: transport))
            isPreparingScheduleSync = false
            try V2PluginStore.shared.validate(ticket)
            if automaticallyResolve, engine.snapshot.scheduleDocumentState?.github?.conflict != nil,
               engine.snapshot.scheduleDocumentState?.github?.conflict?.requiresManualReview != true,
               pendingScheduleConflict == nil {
                await resolveConfiguredScheduleConflict()
            }
        } catch {
            defer { isPreparingScheduleSync = false }
            if error is CancellationError { return }
            if !startedNetworkSync, (try? V2PluginStore.shared.validate(ticket)) != nil {
                do {
                    try await engine.recordScheduleSyncFailure(location: location, expectedAttemptID: previousAttemptID,
                                                               failure: Self.scheduleSyncFailure(error)) {
                        try V2PluginStore.shared.validate(ticket)
                    }
                } catch { scheduleSyncError = "本地修改已保留，但同步状态暂时无法保存。" }
                refreshCommittedChanges()
            }
            if scheduleSyncError == nil { scheduleSyncError = error.localizedDescription }
        }
    }

    func synchronizeSchedule<Transport: V2PlanningHTTPTransport>(using client: V2GitHubScheduleClient<Transport>) async {
        guard V2PluginStore.shared.enabled("sync") else { scheduleSyncError = "请先在功能与插件中开启日程同步。"; return }
        guard !isScheduleSyncing, canWrite else { return }
        guard let ticket = try? V2PluginStore.shared.ticket(["sync"]) else { return }
        isScheduleSyncing = true
        scheduleSyncError = nil
        scheduleSyncMessage = nil
        defer { isScheduleSyncing = false }
        var attempt: V2ScheduleSyncAttempt?
        let started = Date()
        do {
            let currentAttempt = try await engine.beginScheduleSync {
                try V2PluginStore.shared.validate(ticket)
            }
            attempt = currentAttempt
            let transfer = try await V2ScheduleSynchronizer.transfer(currentAttempt, using: client, preflight: {
                try await MainActor.run { try V2PluginStore.shared.validate(ticket) }
            })
            try V2PluginStore.shared.validate(ticket)
            let beforeSync = engine.workspaceRevision
            let firstSync = engine.snapshot.scheduleDocumentState?.github?.lastSyncedAt == nil
            try await engine.acceptScheduleSync(transfer) {
                try V2PluginStore.shared.validate(ticket)
            }
            if firstSync || beforeSync != engine.workspaceRevision || dailyRulesError != nil {
                refreshAfterScheduleFileChange()
            } else {
                updateClock(at: Date())
            }
            let pending = engine.snapshot.scheduleDocumentState?.github?.requiresRetry == true
            if engine.snapshot.scheduleDocumentState?.github?.initialMerge != nil {
                scheduleSyncMessage = "发现另一份日程，请确认首次合并预览。两端任务尚未改动。"
            } else if engine.snapshot.scheduleDocumentState?.github?.conflict != nil {
                scheduleSyncMessage = "发现内容冲突，双方版本已保存。"
            } else {
                scheduleSyncMessage = pending ? "本轮已同步，期间的新修改仍待同步。" : "日程已同步。"
            }
            V2UsageTrace.shared.record(.init(kind: .syncFinished, source: .sync, operationID: currentAttempt.id, duration: Date().timeIntervalSince(started)))
        } catch {
            guard (try? V2PluginStore.shared.validate(ticket)) != nil else { scheduleSyncMessage = "同步已停止，旧结果未写入本机。"; return }
            if let attempt {
                let failure = Self.scheduleSyncFailure(error)
                do {
                    try await engine.recordScheduleSyncFailure(location: attempt.location, expectedAttemptID: attempt.id,
                                                               failure: failure) {
                        try V2PluginStore.shared.validate(ticket)
                    }
                } catch { scheduleSyncError = "本地日程已保留，但同步状态暂时无法保存。" }
            }
            if scheduleSyncError == nil { scheduleSyncError = error.localizedDescription }
            refreshCommittedChanges()
            V2UsageTrace.shared.record(.init(kind: .syncFailed, source: .sync, operationID: attempt?.id, duration: Date().timeIntervalSince(started)))
        }
    }

    static func scheduleSyncFailure(_ error: Error) -> V2ScheduleGitHubState.Failure {
        switch error {
        case V2GitHubScheduleError.unauthorized, V2GitHubScheduleError.missingCredential, is V2GitHubCredentialError: .authorization
        case V2GitHubScheduleError.conflict: .concurrentChange
        case V2GitHubScheduleError.tooLarge, is V2ScheduleMarkdownError, is V2ScheduleMergeError: .invalidDocument
        case is URLError: .network
        default: .other
        }
    }
}
