import SwiftUI
import ToughTrialV2Core

struct V2GitHubSyncFlowView: View {
    @ObservedObject var store: V2AppStore
    let repository: V2GitHubRepository
    let current: V2GitHubScheduleLocation?
    let onShowTasks: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: V2GitHubSyncFlowModel

    init(
        store: V2AppStore,
        repository: V2GitHubRepository,
        current: V2GitHubScheduleLocation?,
        onShowTasks: @escaping (Bool) -> Void,
        model injectedModel: V2GitHubSyncFlowModel? = nil
    ) {
        self.store = store
        self.repository = repository
        self.current = current
        self.onShowTasks = onShowTasks
        _model = StateObject(wrappedValue: injectedModel ?? V2GitHubSyncFlowModel(
            store: store, repository: repository, current: current
        ))
    }

    var body: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !model.simplePresentation { progressHeader }
                    Group {
                        switch model.phase {
                        case .files: fileSelection
                        case .confirmation: connectionConfirmation
                        case .working: workingState
                        case .merge: mergeReview
                        case .result: syncResult
                        }
                    }
                    if let issue = model.issue {
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(V2Theme.TypeRole.bodyMedium)
                            .foregroundStyle(V2Theme.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("schedule.github.flow.error")
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(V2Theme.page)
            .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
            .navigationTitle("连接与同步")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.phase == .confirmation && model.canDismiss {
                        Button("返回") {
                            if model.simplePresentation { model.cancelBeforeWrite(); dismiss() }
                            else { model.returnToFiles() }
                        }
                            .accessibilityIdentifier("schedule.github.flow.back")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.mutationStarted ? "关闭" : "取消") {
                        guard model.canDismiss else { return }
                        if !model.mutationStarted { model.cancelBeforeWrite() }
                        dismiss()
                    }
                    .disabled(!model.canDismiss)
                    .accessibilityIdentifier("schedule.github.flow.cancel")
                }
            }
        .tint(V2Theme.blue)
        .preferredColorScheme(.light)
        .interactiveDismissDisabled(!model.canDismiss)
        .navigationBarBackButtonHidden(!model.canDismiss)
        .task {
            #if DEBUG
            V2GitHubFlowUITestFixture.record("flow-start")
            #endif
            model.beginIfNeeded()
        }
        .onDisappear { model.cancelBeforeWrite() }
        #if os(macOS)
        .frame(minWidth: 600, minHeight: 650)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                stepMarker("1", title: "选日程", active: model.phase == .files)
                Rectangle().fill(V2Theme.line).frame(height: 1)
                stepMarker("2", title: "确认位置", active: model.phase == .confirmation || model.phase == .working)
                Rectangle().fill(V2Theme.line).frame(height: 1)
                stepMarker("3", title: "合并 / 完成", active: model.phase == .merge || model.phase == .result)
            }
            Text("选择仓库里的正确日程文件，再确认连接。任务会合并到本机后显示在任务列表。")
                .font(V2Theme.TypeRole.bodySmall)
                .foregroundStyle(V2Theme.secondary)
        }
    }

    private func stepMarker(_ number: String, title: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Text(number)
                .font(V2Theme.TypeRole.labelSmall)
                .foregroundStyle(active ? Color.white : V2Theme.secondary)
                .frame(width: 20, height: 20)
                .background(active ? V2Theme.blue : V2Theme.line, in: Circle())
            Text(title)
                .font(V2Theme.TypeRole.labelSmall)
                .foregroundStyle(active ? V2Theme.ink : V2Theme.secondary)
                .fixedSize()
        }
    }

    private var fileSelection: some View {
        VStack(alignment: .leading, spacing: 16) {
            card {
                VStack(alignment: .leading, spacing: 12) {
                    Label(repository.full_name, systemImage: "externaldrive.fill")
                        .font(V2Theme.TypeRole.titleMedium)
                        .foregroundStyle(V2Theme.ink)
                        .accessibilityIdentifier("schedule.github.flow.repository")
                    HStack(alignment: .bottom, spacing: 10) {
                        TextField("分支名称", text: $model.branch)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .v2Autocapitalization(.never)
                            .disabled(model.isConnecting)
                            .accessibilityIdentifier("schedule.github.flow.branch")
                            .onSubmit { model.scanBranch() }
                        Button(model.branchNeedsScan ? "查找分支" : "重新查找") { model.scanBranch() }
                            .buttonStyle(.bordered)
                            .disabled(model.isConnecting || model.branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("schedule.github.flow.scanBranch")
                    }
                    if model.isDiscovering {
                        ProgressView("正在查找该分支的 Markdown 文件…")
                            .accessibilityIdentifier("schedule.github.flow.discoveryProgress")
                    } else if let discovery = model.discovery {
                        Label(
                            discovery.isComplete ? "已完成查找 · \(discovery.candidates.count) 份可用日程" : "已查到 \(discovery.candidates.count) 份，仍有文件待查",
                            systemImage: discovery.isComplete ? "checkmark.circle.fill" : "magnifyingglass"
                        )
                        .font(V2Theme.TypeRole.bodySmall)
                        .foregroundStyle(discovery.isComplete ? V2Theme.ColorRole.taskComplete : V2Theme.secondary)
                        .accessibilityIdentifier("schedule.github.flow.discoverySummary")
                    }
                }
            }

            if !model.candidates.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("选择日程文件")
                        .font(V2Theme.TypeRole.titleMedium)
                    if !model.scanIsComplete {
                        Text("查找完成后才能确定完整选项；暂时不会默认替你选文件。")
                            .font(V2Theme.TypeRole.bodySmall)
                            .foregroundStyle(V2Theme.secondary)
                    }
                    ForEach(model.candidates) { candidate in
                        candidateRow(candidate)
                    }
                    if model.canContinueSearch {
                        Button("继续查找剩余文件") { model.continueSearch() }
                            .buttonStyle(.bordered)
                            .disabled(model.isBusy)
                            .accessibilityIdentifier("schedule.github.flow.continueSearch")
                    }
                }
            }

            if model.scanIsComplete && model.candidates.isEmpty {
                card {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("没有找到可用的日程文件", systemImage: "doc.text.magnifyingglass")
                            .font(V2Theme.TypeRole.titleMedium)
                        Text("查找已完整结束。可以明确新建一份日程，或手动指定已有 Markdown 文件。")
                            .font(V2Theme.TypeRole.bodySmall)
                            .foregroundStyle(V2Theme.secondary)
                    }
                }
                card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("新建日程文件")
                            .font(V2Theme.TypeRole.titleMedium)
                        TextField("例如 schedule.md 或 personal/schedule.md", text: $model.newFilePath)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .v2Autocapitalization(.never)
                            .accessibilityIdentifier("schedule.github.flow.newPath")
                        Text("只有确认此路径不存在后才会创建；已有文件不会被覆盖。")
                            .font(V2Theme.TypeRole.bodySmall)
                            .foregroundStyle(V2Theme.secondary)
                    }
                }
            }

            card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("手动指定日程路径")
                        .font(V2Theme.TypeRole.titleMedium)
                    TextField("例如 personal/schedule.md", text: $model.manualPath)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .v2Autocapitalization(.never)
                        .accessibilityIdentifier("schedule.github.flow.manualPath")
                    Button("验证这个路径") { model.reviewManualPath() }
                        .buttonStyle(.bordered)
                        .disabled(model.isBusy || model.branchNeedsScan)
                        .accessibilityIdentifier("schedule.github.flow.verifyPath")
                    if model.branchNeedsScan {
                        Text("先查找所填写的分支，再验证手填路径。")
                            .font(V2Theme.TypeRole.bodySmall)
                            .foregroundStyle(V2Theme.secondary)
                    }
                }
            }
        }
    }

    private func candidateRow(_ candidate: V2GitHubScheduleDiscoveredSchedule) -> some View {
        let selected = model.selectedCandidateID == candidate.id
        return Button { model.selectCandidate(candidate.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? V2Theme.blue : V2Theme.tertiary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(candidate.location.path)
                        .font(V2Theme.TypeRole.titleMedium)
                        .foregroundStyle(V2Theme.ink)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(candidate.taskCount) 项 · 未完成 \(candidate.unfinishedCount) · 已完成 \(candidate.completedCount)")
                        .font(V2Theme.TypeRole.bodySmall)
                        .foregroundStyle(V2Theme.secondary)
                    Text("文档 ID：\(candidate.documentID)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(V2Theme.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? V2Theme.ColorRole.primaryContainer : V2Theme.panel,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? V2Theme.blue : V2Theme.line, lineWidth: selected ? 1.5 : 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(!model.scanIsComplete || model.isConnecting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(candidate.location.path)，共 \(candidate.taskCount) 项，未完成 \(candidate.unfinishedCount)，已完成 \(candidate.completedCount)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("schedule.github.flow.candidate.\(candidate.id)")
    }

    @ViewBuilder
    private var connectionConfirmation: some View {
        if model.simplePresentation { simpleConfirmation }
        else { detailedConfirmation }
    }

    private var simpleConfirmation: some View {
        VStack(alignment: .leading, spacing: 20) {
            card {
                VStack(alignment: .leading, spacing: 14) {
                    Label(model.confirmationIsNewFile ? "你的同步空间已准备好" : "找到你的日程了", systemImage: "checkmark.icloud")
                        .font(V2Theme.TypeRole.titleLarge)
                    Text("本机有 \(store.engine.snapshot.tasks.count) 项任务")
                    if !model.confirmationIsNewFile {
                        Text("已有日程包含 \(model.confirmationTaskCount) 项任务")
                    }
                    if let preview = model.previewMerge {
                        if !preview.original.explorationQuestions.isEmpty || !preview.conflict.remote.explorationQuestions.isEmpty {
                            Text("探索问题 · 本机 \(preview.original.explorationQuestions.count) 条，远端 \(preview.conflict.remote.explorationQuestions.count) 条")
                        }
                        Text("合并后保留 \(preview.original.tasks.count + preview.addedTaskCount) 项任务")
                            .font(V2Theme.TypeRole.titleMedium)
                        if !preview.conflict.conflicts.isEmpty {
                            Text("有 \(preview.conflict.conflicts.count) 处内容需要你选择，下一步会逐项展示。")
                                .foregroundStyle(V2Theme.orange)
                        }
                    }
                    Text(model.bindingIsSaved ? "连接已保存，任务尚未同步完成。可以重试。" : "两端不同的任务都会保留。合并前会自动备份；以后使用 App 时自动同步。")
                        .font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.secondary)
                        .accessibilityIdentifier("schedule.github.flow.confirmationNotice")
                }
            }
            card {
                DisclosureGroup("同步位置详情") {
                    locationLine("GitHub 账号", model.accountName ?? "正在确认…")
                    locationLine("仓库", repository.full_name)
                    locationLine("分支", model.confirmationLocation?.branch ?? model.branch)
                    locationLine("日程文件", model.confirmationLocation?.path ?? "")
                }
            }
        }
    }

    private var detailedConfirmation: some View {
        VStack(alignment: .leading, spacing: 16) {
            card {
                VStack(alignment: .leading, spacing: 12) {
                    Label("连接前核对位置", systemImage: "checkmark.shield.fill")
                        .font(V2Theme.TypeRole.titleLarge)
                        .foregroundStyle(V2Theme.ink)
                    locationLine("GitHub 账号", model.accountName ?? "正在确认授权账号…")
                    locationLine("仓库", repository.full_name)
                    locationLine("分支", model.confirmationLocation?.branch ?? model.branch)
                    locationLine("日程文件", model.confirmationLocation?.path ?? "")
                    Divider()
                    if model.confirmationIsNewFile {
                        Label("该路径不存在，将新建文件", systemImage: "doc.badge.plus")
                            .font(V2Theme.TypeRole.bodyMedium)
                            .foregroundStyle(V2Theme.blue)
                        Text("将从本机写入 \(model.confirmationTaskCount) 项任务；不会覆盖已有文件。")
                            .font(V2Theme.TypeRole.bodySmall)
                            .foregroundStyle(V2Theme.secondary)
                    } else {
                        Text("已读取并校验日程内容")
                            .font(V2Theme.TypeRole.titleMedium)
                        Text("共 \(model.confirmationTaskCount) 项 · 未完成 \(model.confirmationUnfinishedCount) · 已完成 \(model.confirmationCompletedCount)")
                            .font(V2Theme.TypeRole.bodyMedium)
                            .foregroundStyle(V2Theme.secondary)
                    }
                }
            }
            Text(model.bindingIsSaved
                 ? "连接配置已保存；任务尚未确认同步完成。可以重试同步。"
                 : "点“连接并同步”后才会保存此位置并开始同步。首次合并会先展示预览，确认前不会修改任务。")
                .font(V2Theme.TypeRole.bodySmall)
                .foregroundStyle(V2Theme.secondary)
                .accessibilityIdentifier("schedule.github.flow.confirmationNotice")
        }
    }

    private var workingState: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityIdentifier("schedule.github.flow.workingProgress")
                Text(model.mutationStarted ? "正在读取、合并并同步日程…" : "正在最后核对文件…")
                    .font(V2Theme.TypeRole.titleMedium)
                Text(model.mutationStarted
                     ? "正在保留两端任务，请等待同步结果。"
                     : "任务还没有改动；可以取消并返回。")
                    .font(V2Theme.TypeRole.bodySmall)
                    .foregroundStyle(V2Theme.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
        }
    }

    @ViewBuilder
    private var mergeReview: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let proposal = model.initialMerge {
                VStack(alignment: .leading, spacing: 16) {
                    card {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("首次合并预览", systemImage: "arrow.triangle.merge")
                                .font(V2Theme.TypeRole.titleLarge)
                            Text("本机 \(proposal.original.tasks.count) 项 · 远端 \(proposal.conflict.remote.tasks.count) 项")
                                .font(V2Theme.TypeRole.titleMedium)
                            if !proposal.original.explorationQuestions.isEmpty || !proposal.conflict.remote.explorationQuestions.isEmpty {
                                Text("探索问题 · 本机 \(proposal.original.explorationQuestions.count) 条，远端 \(proposal.conflict.remote.explorationQuestions.count) 条")
                            }
                            Text("预计合并后 \(proposal.original.tasks.count + proposal.addedTaskCount) 项唯一任务，其中新增 \(proposal.addedTaskCount) 项。")
                                .font(V2Theme.TypeRole.bodyMedium)
                                .foregroundStyle(V2Theme.secondary)
                            Text("尚未合并。只有点击确认后，才会保存本机备份、更新任务并上传合并结果。")
                                .font(V2Theme.TypeRole.bodySmall)
                                .foregroundStyle(V2Theme.secondary)
                                .accessibilityIdentifier("schedule.github.flow.mergePending")
                        }
                    }
                    if proposal.conflict.conflicts.isEmpty {
                        card {
                            Label("没有字段冲突", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(V2Theme.ColorRole.taskComplete)
                            Text("两端不同的任务会合并保留。仍需你确认后才会写入。")
                                .font(V2Theme.TypeRole.bodySmall)
                                .foregroundStyle(V2Theme.secondary)
                        }
                    } else {
                        ForEach(proposal.conflict.conflicts) { conflict in
                            conflictRow(conflict, proposal: proposal)
                        }
                    }
                }
            } else {
                card {
                    Text("首次合并预览已变化，请重试同步以重新读取。")
                        .foregroundStyle(V2Theme.secondary)
                }
            }
        }
    }

    private func conflictRow(_ conflict: V2ScheduleConflict, proposal: V2ScheduleInitialMerge) -> some View {
        let title = conflictTitle(conflict, proposal: proposal)
        let choices = model.allowedMergeChoices(for: conflict)
        return card {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(V2Theme.TypeRole.titleMedium)
                Text("本机：\(display(conflict.local))")
                    .font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.secondary)
                Text("远端：\(display(conflict.remote))")
                    .font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.secondary)
                Picker("保留内容", selection: Binding(
                    get: { model.mergeChoices[conflict.id]?.rawValue ?? "" },
                    set: { value in
                        if let choice = V2ScheduleConflictResolution.Choice(rawValue: value) {
                            model.setMergeChoice(choice, for: conflict.id)
                        }
                    }
                )) {
                    Text("请选择").tag("")
                    ForEach(choices, id: \.rawValue) { choice in
                        Text(choiceTitle(choice)).tag(choice.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("schedule.github.flow.mergeChoice.\(conflict.id)")
                if choices.isEmpty {
                    Text("该执行记录字段受保护，当前不能在此页面修改；请先取消合并并在同步设置里查看。")
                        .font(V2Theme.TypeRole.bodySmall)
                        .foregroundStyle(V2Theme.orange)
                }
            }
        }
    }

    private var syncResult: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let result = model.result {
                card {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(resultTitle(result.outcome), systemImage: resultSymbol(result.outcome))
                            .font(V2Theme.TypeRole.titleLarge)
                            .foregroundStyle(result.outcome == .synced ? V2Theme.ColorRole.taskComplete : V2Theme.ink)
                            .accessibilityIdentifier("schedule.github.flow.resultTitle")
                        Text("本轮导入 \(result.importedTaskCount) 项 · 当前未归档任务 \(result.activeTaskCount) 项")
                            .font(V2Theme.TypeRole.titleMedium)
                            .accessibilityIdentifier("schedule.github.flow.resultCounts")
                        if model.simplePresentation {
                            DisclosureGroup("同步位置详情") {
                                locationLine("同步位置", "\(result.location.owner)/\(result.location.repository)")
                                locationLine("分支", result.location.branch)
                                locationLine("日程文件", result.location.path)
                            }
                        } else {
                            locationLine("同步位置", "\(result.location.owner)/\(result.location.repository)")
                            locationLine("分支", result.location.branch)
                            locationLine("日程文件", result.location.path)
                        }
                    }
                }
                if result.outcome == .mergedButUploadPending {
                    Button {
                        model.retrySync()
                    } label: {
                        Label(model.isConnecting ? "正在重试…" : "重试同步", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 42)
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isConnecting)
                    .accessibilityIdentifier("schedule.github.flow.retrySync")
                }
            }
        }
    }

    @ViewBuilder
    private var actionBar: some View {
        if model.phase == .result, let result = model.result {
            HStack(spacing: 12) {
                Button("查看任务") { onShowTasks(false) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("schedule.github.flow.viewTasks")
                Button("查看已完成") { onShowTasks(true) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("schedule.github.flow.viewCompleted")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial)
            .disabled(model.isConnecting)
        } else if model.phase == .merge {
            HStack(spacing: 12) {
                Button("暂不合并") { model.cancelMerge() }
                    .buttonStyle(.bordered)
                    .disabled(model.isConnecting)
                    .accessibilityIdentifier("schedule.github.flow.cancelMerge")
                Button("确认合并并同步") { model.confirmMerge() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canConfirmMerge || model.isConnecting)
                    .accessibilityIdentifier("schedule.github.flow.confirmMerge")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial)
        } else {
            VStack(spacing: 8) {
                Button(action: performMainAction) {
                    HStack(spacing: 8) {
                        if model.isBusy { ProgressView().controlSize(.small) }
                        Text(mainActionTitle)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!mainActionEnabled)
                .accessibilityIdentifier("schedule.github.flow.primary")
                if model.phase == .confirmation {
                    Text(model.simplePresentation ? "确认前，现有任务不会改动。" : "只有点击此按钮才会保存同步绑定。")
                        .font(V2Theme.TypeRole.labelSmall)
                        .foregroundStyle(V2Theme.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial)
        }
    }

    private var mainActionTitle: String {
        switch model.phase {
        case .files:
            if model.branchNeedsScan { return "查找此分支" }
            if model.isDiscovering { return "正在查找…" }
            if model.canContinueSearch { return "继续查找剩余文件" }
            if model.issue != nil { return "重试查找" }
            if model.noValidFilesFound { return "核对并新建日程" }
            if model.selectedCandidate != nil { return "核对所选日程" }
            return model.candidates.isEmpty ? "正在准备查找" : "先选择一份日程"
        case .confirmation:
            return model.bindingIsSaved ? "重试同步" : model.simplePresentation ? "保留并连接" : "连接并同步"
        case .working:
            return "正在处理…"
        case .merge:
            return "请确认合并预览"
        case .result:
            return "完成"
        }
    }

    private var mainActionEnabled: Bool {
        guard !model.isBusy else { return false }
        switch model.phase {
        case .files:
            if model.branchNeedsScan || model.issue != nil || model.canContinueSearch { return true }
            if model.noValidFilesFound { return true }
            return model.scanIsComplete && model.selectedCandidate != nil
        case .confirmation: return model.accountName != nil
        case .working, .merge, .result: return false
        }
    }

    private func performMainAction() {
        switch model.phase {
        case .files:
            if model.branchNeedsScan { model.scanBranch() }
            else if model.issue != nil { model.retrySearch() }
            else if model.canContinueSearch { model.continueSearch() }
            else if model.noValidFilesFound { model.reviewNewFile() }
            else { model.reviewSelectedCandidate() }
        case .confirmation: model.connectAndSync()
        case .working, .merge, .result: break
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(V2Theme.line.opacity(0.72), lineWidth: 1)
            }
    }

    private func locationLine(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(V2Theme.TypeRole.labelSmall).foregroundStyle(V2Theme.secondary)
            Text(value).font(V2Theme.TypeRole.bodyMedium).foregroundStyle(V2Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func conflictTitle(_ conflict: V2ScheduleConflict, proposal: V2ScheduleInitialMerge) -> String {
        let title: String
        switch conflict.objectType {
        case .explorationQuestion:
            title = proposal.conflict.local.explorationQuestions.first { $0.id == conflict.objectID }?.title
                ?? proposal.conflict.remote.explorationQuestions.first { $0.id == conflict.objectID }?.title ?? "探索问题"
        case .task:
            title = proposal.conflict.local.tasks.first { $0.id == conflict.objectID }?.title
                ?? proposal.conflict.remote.tasks.first { $0.id == conflict.objectID }?.title ?? "任务"
        default:
            title = "日程内容"
        }
        let field = ["title": "标题", "note": "备注", "startAt": "开始时间", "endAt": "结束时间",
                     "date": "日期", "status": "状态"][conflict.field] ?? "内容"
        return "\(title) · \(field)"
    }

    private func display(_ value: V2SchedulePrimitive) -> String {
        switch value {
        case .null: "未设置"
        case let .string(text): text
        case let .number(number): String(number)
        case let .boolean(flag): flag ? "是" : "否"
        }
    }

    private func choiceTitle(_ choice: V2ScheduleConflictResolution.Choice) -> String {
        switch choice {
        case .local: "保留本机"
        case .remote: "保留远端"
        case .base: "保留共同版本"
        case .mergeText: "合并文字"
        }
    }

    private func resultTitle(_ outcome: V2GitHubSyncFlowModel.ResultSummary.Outcome) -> String {
        switch outcome {
        case .synced: "日程已同步"
        case .mergedButUploadPending: "合并已保存，等待上传"
        case .mergeCancelled: "已取消合并"
        case .conflict: "同步需要处理"
        }
    }

    private func resultSymbol(_ outcome: V2GitHubSyncFlowModel.ResultSummary.Outcome) -> String {
        switch outcome {
        case .synced: "checkmark.icloud.fill"
        case .mergedButUploadPending, .conflict: "exclamationmark.icloud.fill"
        case .mergeCancelled: "pause.circle.fill"
        }
    }
}
