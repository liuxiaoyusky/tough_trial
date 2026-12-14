import SwiftUI
import Combine
import ToughTrialV2Core
import ToughTrialAppShared

struct MacTaskSearch: Equatable, Sendable {
    let text: String
    let revision: UInt64

    @concurrent
    func matches(in records: [V2Task]) async -> [V2Task]? {
        // Bound parallel work, then join by input position. IDs in older files can repeat.
        let width = max(512, (records.count + 3) / 4)
        return await withTaskGroup(of: (Int, [V2Task]).self) { group in
            var parts: [[V2Task]] = []
            for start in stride(from: 0, to: records.count, by: width) {
                parts.append([])
                group.addTask {
                    var matches: [V2Task] = []
                    for i in start..<min(start + width, records.count) {
                        if Task.isCancelled { break }
                        if records[i].status != .archived,
                           (records[i].title + "\n" + records[i].note).localizedCaseInsensitiveContains(text) {
                            matches.append(records[i])
                        }
                    }
                    return (start / width, matches)
                }
            }
            for await (index, rows) in group { parts[index] = rows }
            return Task.isCancelled ? nil : parts.flatMap { $0 }
        }
    }
}

struct MacTaskWorkspaceView: View {
    let workspace: V2TaskWorkspace
    @ObservedObject var store: V2AppStore
    var onPlan: (String) -> Void
    var isWorkspaceVisible = true
    var retainList = false
    @State private var listMounted = false
    @State private var scale = V2TaskTimeScale.week
    @State private var anchor = Date()
    @State private var goalIDs: Set<String>?
    @State private var lens: Lens = .list
    @State private var search = ""
    @State private var searchResult: (request: MacTaskSearch, tasks: [V2Task])?
    @State private var highlightedTaskID: String?
    @State private var selectedID: String?
    @State private var draftID: String?
    @State private var listSort: V2TaskListSort = .created
    @State private var listFilter: V2TaskListFilter = .current
    @State private var activityFilter = ""
    @State private var heldUpdate: [String: Date] = [:]
    @State private var autosave: Task<Void, Never>?
    @State private var discardConfirmation = false
    @State private var completionError: String?
    @State private var readOnlyTask: V2Task?
    @State private var showRecurringRules = false
    @State private var recurringRuleToEditID: String?
    @FocusState private var searchFocused: Bool
    enum Lens: String, CaseIterable { case list = "列表", structure = "结构", time = "时间", fishbone = "鱼骨" }

    var body: some View {
        let showContent = isWorkspaceVisible || (retainList && listMounted && lens == .list && search.isEmpty)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                if isWorkspaceVisible && lens == .structure {
                    V2GrowthTreeWorkspaceView(store: store, onChange: { workspace.refresh() })
                } else if showContent {
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(V2Theme.secondary)
                            TextField("搜索任务与正文", text: $search).textFieldStyle(.plain).focused($searchFocused)
                                .disabled(!isWorkspaceVisible)
                                .accessibilityIdentifier("mac.tasks.search")
                        }.padding(12).background(V2Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 24).padding(.bottom, 18)
                        if lens == .list { listControls }
                        Group {
                            if lens == .list {
                                ScrollViewReader { proxy in
                                    ScrollView {
                                        groupedList
                                    }
                                    .onChange(of: store.taskNavigation, initial: true) { _, navigation in
                                        if let navigation, navigation.destination == .list {
                                            DispatchQueue.main.async { proxy.scrollTo(navigation.taskID, anchor: .center) }
                                        }
                                    }
                                }
                                .onAppear { listMounted = true }
                                .onDisappear { listMounted = false }
                            } else if lens == .time {
                                timeline
                            } else {
                                ScrollView { fishbone }
                            }
                        }.padding(.horizontal, 24).padding(.bottom, 24)
                    }
                }
            }.frame(minWidth: 430, maxWidth: .infinity)
            if showContent && lens != .structure {
                Rectangle().fill(V2Theme.line).frame(width: 1)
                MacTaskEditor(workspace: workspace, store: store, onPlan: onPlan, listSort: listSort, visible: isWorkspaceVisible,
                    heldUpdate: $heldUpdate, autosave: $autosave, discardConfirmation: $discardConfirmation,
                    scheduleAutosave: scheduleAutosave)
                    .frame(minWidth: 330, idealWidth: 410, maxWidth: 480)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isWorkspaceVisible && lens != .structure && !showRecurringRules {
                VStack(alignment: .trailing, spacing: 8) {
                    if let completionError {
                        Text(completionError).font(.caption).foregroundStyle(.red)
                            .accessibilityIdentifier("mac.tasks.completion.error")
                    }
                    V2TaskCompletionToast(store: store,
                        beforeUndo: { workspace.saveBeforeLeaving() },
                        onUndo: { workspace.refreshExternalChanges() })
                }.padding(20)
            }
        }
        .background(V2Theme.page)
        .v2Sheet(isPresented: $showRecurringRules) { V2RecurringRulesView(store: store, initialRuleID: recurringRuleToEditID) }
        .v2Sheet(item: $readOnlyTask) { task in
            VStack(alignment: .trailing, spacing: 16) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        V2ReadOnlyTaskContent(task: task, duplicate: store.engine.duplicateTaskIDs.contains(task.id))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("关闭") { readOnlyTask = nil }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("mac.tasks.readOnly.close")
            }.padding(24).frame(minWidth: 380, minHeight: 260).background(V2Theme.page)
        }
        .tint(V2Theme.blue)
        .onChange(of: store.taskNavigation) { _, navigation in
            guard let navigation, navigation.destination != .today else { return }
            guard navigation.taskID.isEmpty || canOpenTask(navigation.taskID) else { return }
            if let rule = store.engine.snapshot.recurringRules.first(where: { $0.taskID == navigation.taskID }) {
                guard workspace.saveBeforeLeaving() else { return }
                if navigation.openDetails { recurringRuleToEditID = rule.id; showRecurringRules = true; return }
                workspace.discardDraft()
            } else if navigation.taskID.isEmpty {
                guard workspace.saveBeforeLeaving() else { return }
            } else {
                guard workspace.select(navigation.taskID) else { return }
            }
            search = ""
            listFilter = navigation.listFilter ?? (workspace.displayedTask(id: navigation.taskID)?.status == .done ? .completed : .current)
            if navigation.clearListFilters { activityFilter = "" }
            highlightedTaskID = navigation.taskID
            lens = Lens(rawValue: navigation.destination.rawValue) ?? .list
            if navigation.destination == .time,
               let plan = store.engine.snapshot.planItems.first(where: { $0.id == navigation.planID }) { anchor = plan.date }
            if navigation.destination == .fishbone { goalIDs = nil }
        }
        // Selecting a different document affects the list. Typing in it only affects the editor.
        .onReceive(workspace.$draft) { draft in
            if selectedID != draft?.original?.id { selectedID = draft?.original?.id }
            if draftID != draft?.id {
                draftID = draft?.id
                autosave?.cancel()
                heldUpdate = [:]
            }
        }
        .onChange(of: isWorkspaceVisible) { _, visible in
            if !visible { searchFocused = false }
        }
        .onChange(of: lens) { heldUpdate = [:] }
        .onChange(of: listSort) { heldUpdate = [:] }
        .onDisappear { autosave?.cancel() }
        .toolbar {
            if isWorkspaceVisible {
                Button("查找", systemImage: "magnifyingglass") { searchFocused = true }.keyboardShortcut("f")
            }
        }
        .confirmationDialog("放弃当前草稿？", isPresented: $discardConfirmation) {
            Button("放弃草稿", role: .destructive) { autosave?.cancel(); workspace.discardDraft() }
            Button("继续编辑", role: .cancel) { scheduleAutosave() }
        } message: { Text("已保存的任务不会删除。") }
    }

    private var listControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("排序", selection: $listSort) {
                ForEach(V2TaskListSort.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.menu).fixedSize().accessibilityIdentifier("mac.tasks.sort")
            V2ActivityTagFilter(store: store, selection: $activityFilter)
            // A retained segmented picker can ignore the first click on return.
            if isWorkspaceVisible {
                Picker("任务状态", selection: $listFilter) {
                    ForEach(V2TaskListFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("mac.tasks.filter")
            }
        }.padding(.horizontal, 24).padding(.bottom, 18)
    }

    @ViewBuilder
    private var groupedList: some View {
        let request = MacTaskSearch(text: search, revision: store.taskPresentationRevision)
        if search.isEmpty {
            taskSections(store.dailyPresentationTasks)
        } else if let result = searchResult, result.request == request {
            taskSections(result.tasks)
        } else {
            ProgressView("正在搜索…").frame(maxWidth: .infinity).padding()
                .accessibilityIdentifier("mac.tasks.searching")
                .task(id: request) {
                    guard let tasks = await request.matches(in: store.dailyPresentationTasks),
                          !Task.isCancelled, search == request.text,
                          store.taskPresentationRevision == request.revision else { return }
                    searchResult = (request, tasks)
                }
        }
    }

    // Keep the retained list across page switches. A new projection, selection or query replaces the rows.
    private struct ListInputs: Equatable {
        let store: ObjectIdentifier
        let workspace: ObjectIdentifier
        let query: MacTaskSearch
        let sort: V2TaskListSort
        let filter: V2TaskListFilter
        let activity: String
        let held: [String: Date]
        let selected: String?
    }

    private func taskSections(_ records: [V2Task]) -> some View {
        let inputs = ListInputs(store: ObjectIdentifier(store), workspace: ObjectIdentifier(workspace),
                                query: MacTaskSearch(text: search, revision: store.taskPresentationRevision),
                                sort: listSort, filter: listFilter, activity: activityFilter,
                                held: heldUpdate, selected: selectedID)
        return TaskSections(store: store, inputs: inputs, records: records) { task, started, date in
            row(task, hasExecution: started, now: date)
        }.equatable()
    }

    private struct TaskSections<Row: View>: View, Equatable {
        @ObservedObject var store: V2AppStore
        let inputs: ListInputs
        let records: [V2Task]
        let row: (V2Task, Bool, Date) -> Row

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.inputs == rhs.inputs }

        var body: some View {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let started = store.dailyPresentationStartedTaskIDs
                let activity = inputs.activity
                let visible = activity.isEmpty ? records : records.filter {
                    $0.status != .archived && V2ActivityTagFilter.matches($0, selection: activity)
                }
                let sections = V2TaskListPresentation.sections(tasks: visible, sort: inputs.sort,
                    filter: inputs.filter, startedTaskIDs: started, heldUpdate: inputs.held, now: timeline.date)
                LazyVStack(alignment: .leading, spacing: 24) {
                    if sections.isEmpty && !visible.contains(where: { $0.status != .archived }) {
                        ContentUnavailableView(inputs.query.text.isEmpty ? "给想做的事一个位置" : "没有匹配的任务", systemImage: "square.and.pencil")
                    } else if sections.isEmpty {
                        ContentUnavailableView("暂无\(inputs.filter.title)的任务", systemImage: "line.3.horizontal.decrease",
                            description: Text("试试切换到其他状态。"))
                    }
                    ForEach(sections) { section in
                        LazyVStack(alignment: .leading, spacing: 10) {
                            Text("\(section.id.title) · \(section.tasks.count)")
                                .font(V2Theme.TypeRole.titleMedium).foregroundStyle(V2Theme.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("mac.tasks.group.\(section.id.rawValue)")
                            taskListRows(section.tasks, duplicates: store.engine.duplicateTaskIDs) { task in
                                row(task, started.contains(task.id), timeline.date)
                            }
                        }
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("任务").font(V2Theme.TypeRole.displayLarge)
                Spacer()
                if lens != .structure {
                Button { workspace.beginNew() } label: { Label("新增任务", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("mac.tasks.new")
                }
            }
            HStack(spacing: 4) {
                ForEach(Lens.allCases, id: \.self) { item in
                    Button { lens = item } label: {
                        Text(item.rawValue).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                    }.buttonStyle(.plain).foregroundStyle(lens == item ? V2Theme.ink : V2Theme.secondary)
                        .background(lens == item ? V2Theme.panel : .clear, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("mac.tasks.lens.\(item.rawValue)")
                        .accessibilityAddTraits(lens == item ? .isSelected : [])
                }
            }.padding(4).background(V2Theme.ColorRole.surfaceMuted, in: RoundedRectangle(cornerRadius: 14))
        }.padding(24)
    }

    private func row(_ task: V2Task, hasExecution: Bool = false, now: Date = Date()) -> some View {
        let dailyPlan = store.engine.dailyPlanItem(taskID: task.id, at: store.dailyRulesNow())
        let status = statusLabel(task, hasExecution: hasExecution, dailyPlan: dailyPlan)
        return HStack(alignment: .top, spacing: 12) {
            Button {
                guard canAct(on: task) else { return }
                autosave?.cancel()
                guard workspace.saveBeforeLeaving() else { return }
                completionError = nil
                if store.setTaskCompletion(taskID: task.id, completed: task.status != .done) == nil {
                    completionError = store.errorMessage ?? "完成状态未能保存，请重试。"
                }
                workspace.refreshExternalChanges()
            } label: {
                Image(systemName: dailyPlan?.status == .notCompleted ? "minus.circle.fill" : task.status == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(task.status == .done ? V2Theme.ColorRole.taskComplete : V2Theme.blue)
                    .frame(width: 32, height: 36)
            }.buttonStyle(.plain).accessibilityLabel(task.status == .done ? "恢复待办：\(task.title)" : "完成任务：\(task.title)")
                .accessibilityIdentifier("mac.tasks.complete.\(task.id)")
            VStack(alignment: .leading, spacing: 0) {
            Button { if canAct(on: task) { selectTask(task.id) } } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(task.title).font(.system(size: 16, weight: .semibold)).lineLimit(3)
                        .strikethrough(task.status == .done)
                        .foregroundStyle(lens == .list && task.status == .done ? V2Theme.secondary : V2Theme.ink)
                    if lens == .list && task.status.listGroup(hasExecution: hasExecution) == .inProgress {
                        Text(status)
                            .font(V2Theme.TypeRole.labelSmall)
                            .foregroundStyle(task.status == .active ? V2Theme.ColorRole.taskActive : V2Theme.ColorRole.taskPaused)
                    }
                    if lens == .list {
                        Text(V2TaskListPresentation.timestampSummary(task, now: now))
                            .font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !task.note.isEmpty { Text(task.note).font(.system(size: 13)).foregroundStyle(V2Theme.secondary).lineLimit(2) }
                    if let plan = dailyPlan, let occurrence = plan.dailyOccurrence {
                        Text(occurrence.localDay + (plan.status == .notCompleted ? " · 今天没做" : ""))
                            .font(.caption).foregroundStyle(V2Theme.tertiary)
                    }
                }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("mac.tasks.open.\(task.id)")
                .accessibilityValue(status)
            if lens == .list && task.status != .done && !store.engine.snapshot.recurringRules.contains(where: { $0.taskID == task.id }) {
                V2TaskActionsView(store: store, taskID: task.id, compact: true,
                    beforeAction: { canAct(on: task) && workspace.saveBeforeLeaving() },
                    onChange: { workspace.refreshExternalChanges() }, onNavigate: { store.taskNavigation = $0 })
            }
            }
        }.padding(14).frame(minWidth: 300, maxWidth: 600, alignment: .leading)
            .background(selectedID == task.id ? V2Theme.ColorRole.primaryContainer : V2Theme.panel,
                        in: RoundedRectangle(cornerRadius: 16))
    }

    private func statusLabel(_ task: V2Task, hasExecution: Bool, dailyPlan: V2PlanItem?) -> String {
        if dailyPlan?.status == .notCompleted { return "今天没做" }
        if task.status == .paused { return "已暂停" }
        if task.status == .notStarted && hasExecution { return "待继续" }
        return task.status.listGroup?.title ?? "已归档"
    }

    private var timeline: some View {
        V2TimeLensView(scale: $scale, anchor: $anchor,
            scheduledTasks: search.isEmpty ? store.state.scheduledTasks : store.state.scheduledTasks.filter { $0.title.localizedCaseInsensitiveContains(search) },
            activeTaskIDs: Set(store.state.activeSessions.compactMap(\.taskID)), onOpenTask: openTask,
            requestedPlanID: store.taskNavigation?.destination == .time ? store.taskNavigation?.planID : nil,
            onOpenRecurringRules: {
                guard workspace.saveBeforeLeaving() else { return }
                recurringRuleToEditID = nil; showRecurringRules = true
            })
    }
    private var fishbone: some View {
        let tasks = store.state.flattenTasks()
        var seen = Set<String>()
        let goals: [V2GoalFilter] = tasks.compactMap { task in
            let id = task.goal.isEmpty ? "未归类" : task.goal
            guard seen.insert(id).inserted else { return nil }
            return V2GoalFilter(id: id, title: id, color: V2Theme.goalColor(task.colorName))
        }
        return V2FishboneLensView(goals: goals, visibleGoalIDs: goalIDs ?? Set(goals.map(\.id)),
            timelineItems: store.engine.taskCompletionHistory(calendar: store.calendar), tasks: tasks,
            onToggleGoal: { id in
                var selection = goalIDs ?? Set(goals.map(\.id))
                if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
                goalIDs = selection
            }, onOpenTask: openTask, highlightedTaskID: highlightedTaskID)
    }

    private func canAct(on task: V2Task) -> Bool {
        guard store.ancestorTitles(of: task.id) != nil else {
            readOnlyTask = task
            return false
        }
        return true
    }

    private func canOpenTask(_ id: String) -> Bool {
        guard !store.engine.duplicateTaskIDs.contains(id) else {
            completionError = "任务编号重复，请从列表中选择要查看的那一条。"
            return false
        }
        guard let task = store.displayTask(id: id) else { return true }
        return canAct(on: task)
    }

    private func openTask(_ id: String) {
        if canOpenTask(id) { selectTask(id) }
    }

    private func selectTask(_ id: String) {
        if let rule = store.engine.snapshot.recurringRules.first(where: { $0.taskID == id }) {
            guard workspace.saveBeforeLeaving() else { return }
            recurringRuleToEditID = rule.id; showRecurringRules = true
        } else { _ = workspace.select(id) }
    }

    private func scheduleAutosave() {
        autosave?.cancel()
        guard let pending = workspace.draft, !pending.isNew, workspace.canSave else { return }
        autosave = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard workspace.draft?.id == pending.id, workspace.draft?.text == pending.text,
                  workspace.draft?.isNew == false, !workspace.isComposing, !discardConfirmation else { return }
            workspace.save()
        }
    }
}

private struct MacTaskEditor: View {
    @State private var focusTask: V2Task?
    @ObservedObject var workspace: V2TaskWorkspace
    let store: V2AppStore
    let onPlan: (String) -> Void
    let listSort: V2TaskListSort
    let visible: Bool
    @Binding var heldUpdate: [String: Date]
    @Binding var autosave: Task<Void, Never>?
    @Binding var discardConfirmation: Bool
    let scheduleAutosave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let draft = workspace.draft {
                HStack {
                    Text(draft.isNew ? "新增任务" : "任务内容").font(.headline)
                    Spacer()
                    if !draft.isNew, let id = draft.original?.id {
                        Button("精力档与第一步", systemImage: "scope") {
                            autosave?.cancel()
                            if workspace.saveBeforeLeaving() { focusTask = store.engine.task(id: id) }
                        }.accessibilityIdentifier("task.actions.focus")
                        Button("AI 计划") { onPlan(id) }
                    }
                    Button(draft.isNew ? "取消" : (workspace.hasExternalChange && !workspace.hasChanges ? "查看最新版本" : "放弃修改")) {
                        autosave?.cancel()
                        if workspace.hasChanges { discardConfirmation = true } else { workspace.discardDraft() }
                    }.disabled(!draft.isNew && !workspace.hasChanges && !workspace.hasExternalChange).accessibilityIdentifier("mac.tasks.cancel")
                }.padding(24)
                if let original = draft.original, let current = workspace.displayedTask(id: original.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("添加：" + V2TaskListPresentation.fullTimestamp(current.createdAt))
                        Text("更新：" + V2TaskListPresentation.fullTimestamp(current.updatedAt))
                    }.font(.caption).foregroundStyle(V2Theme.secondary).padding(.horizontal, 24).padding(.bottom, 12)
                        .accessibilityIdentifier("mac.tasks.timestamps")
                }
                if let id = draft.original?.id, !draft.isNew {
                    V2TaskMaterialSources(store: store, taskID: id).padding(.horizontal, 24)
                    MacTaskOptions(workspace: workspace, store: store, taskID: id)
                        .id(id)
                }
                if draft.text.isEmpty {
                    Text("第一段写标题，回车继续写正文").font(.caption).foregroundStyle(V2Theme.tertiary).padding(.horizontal, 26)
                }
                if visible {
                    MacTaskDocumentInput(text: draft.text, onSubmit: {
                        autosave?.cancel()
                        if workspace.save() { heldUpdate = [:] }
                    }) { text, composing in
                        autosave?.cancel()
                        if listSort == .updated, let current = workspace.draft?.original, heldUpdate[current.id] == nil {
                            heldUpdate[current.id] = current.updatedAt
                        }
                        workspace.updateText(text, isComposing: composing)
                        if !composing { scheduleAutosave() }
                    }.id(draft.id)
                } else { Spacer() }
                if let issue = workspace.issue {
                    Text(issue).font(.callout).foregroundStyle(V2Theme.ColorRole.destructive)
                        .padding(.horizontal, 24).padding(.bottom, 12).accessibilityIdentifier("mac.tasks.issue")
                }
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(workspace.hasChanges ? "草稿保留在本机" : "已保存到本机").font(.caption)
                        Text("正文可留空 · ⇧↩ / ⌘S 保存").font(.caption2).foregroundStyle(V2Theme.tertiary)
                    }.foregroundStyle(V2Theme.secondary)
                    Spacer()
                    Button(draft.isNew ? "创建任务" : "保存") { autosave?.cancel(); if workspace.save() { heldUpdate = [:] } }
                        .buttonStyle(.borderedProminent).disabled(!workspace.canSave).accessibilityIdentifier("mac.tasks.save")
                }.padding(24)
            } else {
                ContentUnavailableView("从一件事开始", systemImage: "text.alignleft",
                    description: Text("选择任务直接编辑，或按 ⌘N 新建。"))
                if let issue = workspace.issue { Text(issue).foregroundStyle(V2Theme.ColorRole.destructive).padding() }
            }
            if workspace.lastReceiptID != nil {
                Button("撤销上次保存") { autosave?.cancel(); workspace.undoLastSave() }
                    .disabled(workspace.hasChanges).padding(.horizontal, 24).padding(.bottom, 20)
                    .accessibilityIdentifier("mac.tasks.undoSave")
            }
        }.background(V2Theme.ColorRole.surfaceRaised)
            .v2Sheet(item: $focusTask) { task in
                V2TaskFocusEditor(store: store, task: task, onSave: { workspace.refreshExternalChanges() })
            }
    }

}
