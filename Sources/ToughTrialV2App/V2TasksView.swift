import Foundation
import SwiftUI
import ToughTrialV2Core

struct V2TasksView: View {
    @ObservedObject var store: V2AppStore
    var isWorkspaceVisible = true

    @State private var lens = V2TaskLens.list
    @State private var listSort = V2TaskListSort.created
    @State private var listFilter = V2TaskListFilter.current
    @State private var activityFilter = ""
    @State private var timeScale = V2TaskTimeScale.week
    @State private var timeAnchor = Calendar.current.startOfDay(for: Date())
    @State private var visibleGoalIDs: Set<String> = []
    @State private var isTaskCapturePresented = false
    @State private var presentedTask: V2TaskDetailContext?
    @State private var taskActionMessage: String?
    @State private var planTaskAfterDetail: V2TaskNode?
    @State private var pendingNavigation: V2TaskNavigation?
    @State private var highlightedTaskID: String?
    @State private var showRecurringRules = false
    @State private var recurringRuleToEditID: String?

    private var allTasks: [V2TaskNode] {
        store.state.flattenTasks()
    }

    private func goals(for tasks: [V2TaskNode]) -> [V2GoalFilter] {
        var seen = Set<String>()
        return tasks.compactMap { task in
            let id = task.goal.isEmpty ? "未归类" : task.goal
            guard seen.insert(id).inserted else { return nil }
            return V2GoalFilter(id: id, title: id, color: V2Theme.goalColor(task.colorName))
        }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if isWorkspaceVisible {
                lenses
                if lens != .structure { captureControl }
            }
        }
        .v2ScreenBackground()
        .preferredColorScheme(.light)
        .environment(\.scheduleHighlightedIDs, store.highlightedScheduleIDs)
        .onAppear { openAssistantSource() }
        .overlay(alignment: .bottomTrailing) {
            if isWorkspaceVisible && lens != .structure && presentedTask == nil && !showRecurringRules {
                VStack(alignment: .trailing) {
                    if let message = taskActionMessage { Text(message).font(.caption).foregroundStyle(.red) }
                    V2TaskCompletionToast(store: store)
                }.padding(.horizontal, 18).padding(.bottom, 96)
            }
        }
        .onChange(of: store.taskNavigation, initial: true) { previous, navigation in
            guard previous != navigation || navigation?.showTreeOverview == true else { return }
            guard let navigation, navigation.destination != .today else { return }
            highlightedTaskID = navigation.taskID
            presentedTask = nil
            lens = V2TaskLens(rawValue: navigation.destination.rawValue) ?? .list
            if navigation.destination == .time,
               let plan = store.engine.snapshot.planItems.first(where: { $0.id == navigation.planID }) {
                timeAnchor = plan.date
            }
            if navigation.destination == .list {
                listFilter = navigation.listFilter ?? (store.dailyPresentationTasks.first { $0.id == navigation.taskID }?.status == .done ? .completed : .current)
                if navigation.clearListFilters { activityFilter = "" }
            }
            if navigation.destination == .fishbone { visibleGoalIDs = [] }
            if navigation.openDetails { presentTaskDetailsByID(navigation.taskID) }
        }
        .onChange(of: store.assistantReturnTaskID) { _, _ in openAssistantSource() }
        .v2Sheet(isPresented: $showRecurringRules) { V2RecurringRulesView(store: store, initialRuleID: recurringRuleToEditID) }
        .v2Sheet(isPresented: $isTaskCapturePresented) {
            NavigationStack {
                V2TaskEditor(mode: .create(location: taskCaptureLocationTitle, identifier: lens == .time ? "tasks.timeCapture" : "tasks.capture"), onSave: { title, note in
                    let saved = lens == .time
                        ? store.quickAddScheduledTask(title: title, note: note, on: timeAnchor)
                        : store.createTaskFromTasks(title: title, note: note, parentTaskID: nil)
                    if saved {
                        isTaskCapturePresented = false
                        return nil
                    }
                    return store.errorMessage ?? "保存失败，请重试。"
                }, onCancel: dismissTaskCapture)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .v2Sheet(item: $presentedTask, onDismiss: {
            openPendingPlanTask()
            if let pendingNavigation { self.pendingNavigation = nil; store.taskNavigation = pendingNavigation }
        }) { context in
            V2TaskDetailSheet(
                context: context,
                store: store,
                onClose: { presentedTask = nil },
                onPlan: {
                    planTaskAfterDetail = allTasks.first { $0.id == context.id }
                    presentedTask = nil
                },
                onNavigate: { navigation in pendingNavigation = navigation; presentedTask = nil }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private var lenses: some View {
        VStack(spacing: 8) {
            header.padding(.horizontal, 18)
            Group {
                switch lens {
                case .list:
                    V2TaskListView(store: store, records: store.dailyPresentationTasks,
                        startedTaskIDs: store.dailyPresentationStartedTaskIDs,
                        onOpenDetails: presentListTask, onToggleCompletion: toggleTaskCompletion,
                        highlightedTaskID: highlightedTaskID, sort: $listSort, filter: $listFilter, activityFilter: $activityFilter)
                case .structure:
                    V2GrowthTreeWorkspaceView(store: store)
                case .time:
                    V2TimeLensView(scale: $timeScale, anchor: $timeAnchor, scheduledTasks: store.state.scheduledTasks,
                        activeTaskIDs: activeTaskIDs, onOpenTask: presentTaskDetailsByID,
                        requestedPlanID: store.taskNavigation?.destination == .time ? store.taskNavigation?.planID : nil,
                        onOpenRecurringRules: { recurringRuleToEditID = nil; showRecurringRules = true })
                case .fishbone:
                    let tasks = allTasks
                    let goals = goals(for: tasks)
                    let active = visibleGoalIDs.isEmpty ? Set(goals.map(\.id)) : visibleGoalIDs
                    ScrollView {
                        V2FishboneLensView(goals: goals, visibleGoalIDs: active,
                            timelineItems: store.engine.taskCompletionHistory(calendar: store.calendar), tasks: tasks,
                            onToggleGoal: { visibleGoalIDs = active.symmetricDifference([$0]) },
                            onOpenTask: presentTaskDetailsByID, highlightedTaskID: highlightedTaskID)
                            .padding(.horizontal, 18).padding(.bottom, 100)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(.top, 12)
    }

    private var captureControl: some View {
        Button { isTaskCapturePresented = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(V2Theme.ColorRole.onPrimary)
                .frame(width: 52, height: 52)
                .background(V2Theme.ColorRole.primary, in: Circle())
                .shadow(color: V2Theme.ColorRole.primary.opacity(0.24), radius: 16, y: 7)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("新增任务记录")
        .accessibilityIdentifier("tasks.capture.open")
        .padding(.trailing, 20)
        .padding(.bottom, 20)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("任务")
                .font(V2Theme.TypeRole.displayMedium)
                .foregroundStyle(V2Theme.ColorRole.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)

            HStack(spacing: 2) {
                ForEach(V2TaskLens.allCases) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            lens = item
                        }
                    } label: {
                        Text(item.rawValue)
                            .font(V2Theme.TypeRole.labelMedium)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .foregroundStyle(
                                lens == item
                                    ? V2Theme.ColorRole.textPrimary
                                    : V2Theme.ColorRole.textSecondary
                            )
                            .background(
                                lens == item
                                    ? V2Theme.ColorRole.surfaceRaised
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .shadow(
                                color: lens == item ? V2Theme.ColorRole.textPrimary.opacity(0.07) : .clear,
                                radius: 6,
                                y: 2
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(lens == item ? "已选中" : "未选中")
                    .accessibilityIdentifier("tasks.lens.\(item.identifierComponent)")
                }
            }
            .padding(3)
            .background(
                V2Theme.ColorRole.surfaceMuted,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
    }

    private var activeTaskIDs: Set<String> {
        Set(
            store.state.activeSessions.compactMap { session in
                session.status == .running ? session.taskID : nil
            }
        )
    }

    private var taskCaptureLocationTitle: String {
        switch lens {
        case .list:
            return "列表 / 新建任务"
        case .structure:
            return "结构 / 新建根任务"
        case .fishbone:
            return "鱼骨 / 未归类"
        case .time:
            return timeAnchor.formatted(.dateTime.month(.defaultDigits).day())
        }
    }

    private func toggleTaskCompletion(_ task: V2Task) {
        guard store.ancestorTitles(of: task.id) != nil else { presentListTask(task); return }
        if store.setTaskCompletion(taskID: task.id, completed: task.status != .done) != nil {
            taskActionMessage = nil
        } else { taskActionMessage = store.errorMessage }
    }

    private func dismissTaskCapture() {
        isTaskCapturePresented = false
    }

    private func presentListTask(_ task: V2Task) {
        if store.engine.duplicateTaskIDs.contains(task.id) {
            presentedTask = V2TaskDetailContext(id: task.id, path: nil, duplicate: task)
        } else {
            presentTaskDetailsByID(task.id)
        }
    }

    private func presentTaskDetailsByID(_ id: String) {
        guard !store.engine.duplicateTaskIDs.contains(id) else {
            taskActionMessage = "任务编号重复，请从列表中选择要查看的那一条。"
            return
        }
        guard store.displayTask(id: id) != nil else {
            taskActionMessage = "此任务已不可用，请重新选择。"
            return
        }
        taskActionMessage = nil
        let path = store.ancestorTitles(of: id)
        if path != nil, let rule = store.engine.snapshot.recurringRules.first(where: { $0.taskID == id }) {
            recurringRuleToEditID = rule.id; showRecurringRules = true
            return
        }
        presentedTask = V2TaskDetailContext(id: id, path: path)
    }

    private func openAssistantSource() {
        guard let id = store.assistantReturnTaskID else { return }
        presentTaskDetailsByID(id)
        store.assistantReturnTaskID = nil
    }

    private func openPendingPlanTask() {
        guard let task = planTaskAfterDetail else { return }
        planTaskAfterDetail = nil
        store.openPlanAgent(for: task)
    }

}

private enum V2TaskLens: String, CaseIterable, Identifiable {
    case list = "列表"
    case structure = "结构"
    case time = "时间"
    case fishbone = "鱼骨"

    var id: String { rawValue }

    var identifierComponent: String {
        switch self {
        case .list: "list"
        case .structure: "structure"
        case .time: "time"
        case .fishbone: "fishbone"
        }
    }
}

enum V2TaskTimeScale: String, CaseIterable, Identifiable {
    case year = "年"
    case month = "月"
    case week = "周"
    case threeDay = "3日"
    case day = "日"

    var id: String { rawValue }

}

struct V2GoalFilter: Identifiable {
    let id: String
    let title: String
    let color: Color
}

private struct V2TaskDetailContext: Identifiable {
    let id: String
    let path: [String]?
    var duplicate: V2Task?
}

struct V2ReadOnlyTaskContent: View {
    let task: V2Task
    let duplicate: Bool

    var body: some View {
        Label(duplicate ? "任务编号重复，暂时只能查看内容。" : "任务的上级关系出现循环，暂时只能查看内容。",
              systemImage: "exclamationmark.triangle")
            .foregroundStyle(V2Theme.secondary)
            .accessibilityIdentifier("tasks.detail.invalidPath")
        Text(task.title).font(V2Theme.TypeRole.headlineSmall).textSelection(.enabled)
        if !task.note.isEmpty { Text(task.note).textSelection(.enabled) }
    }
}

private struct V2TaskDetailSheet: View {
    let context: V2TaskDetailContext
    @ObservedObject var store: V2AppStore
    let onClose: () -> Void
    let onPlan: () -> Void
    let onNavigate: (V2TaskNavigation) -> Void
    @State private var editingTask: V2Task?
    @State private var draftKind: V2Task.Kind?
    @State private var lastReceiptID: String?
    @State private var actionMessage: String?

    private var task: V2Task? { context.duplicate ?? store.displayTask(id: context.id) }
    private var currentTask: V2Task? { store.engine.task(id: context.id) }
    private var canEdit: Bool { store.canWrite && currentTask.map { $0.status != .archived } == true }

    private var classificationSummary: String {
        let kind: String
        switch currentTask?.kind {
        case .goal: kind = "目标"
        case .commitment: kind = "承诺"
        case .maintenance: kind = "维护"
        case nil: kind = "未分类"
        }
        return kind
    }

    private func classificationIsDirty(for task: V2Task) -> Bool {
        draftKind != task.kind
    }

    var body: some View {
        NavigationStack {
            if let editingTask {
                V2TaskEditor(mode: .edit(taskID: editingTask.id), title: editingTask.title, note: editingTask.note,
                    additionalDirty: classificationIsDirty(for: editingTask),
                    onSave: { title, note in
                        let classification = V2TaskClassification(kind: draftKind)
                        if let receipt = store.editTask(editingTask, title: title, note: note, classification: classification) {
                            self.editingTask = nil
                            if !receipt.changes.isEmpty {
                                lastReceiptID = receipt.id
                                actionMessage = "已保存修改"
                            }
                            return nil
                        }
                        return store.errorMessage ?? "保存失败，请重试。"
                    }, onCancel: { self.editingTask = nil }) {
                        V2TaskClassificationFields(
                            kind: $draftKind,
                            identifierPrefix: "tasks.editor.classification"
                        )
                    }
            } else {
                detail
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if editingTask == nil { V2TaskCompletionToast(store: store).padding(.horizontal, 20).padding(.bottom, 140) }
        }
        .interactiveDismissDisabled(editingTask != nil)
        .accessibilityIdentifier("tasks.detail.sheet")
    }

    private func beginEditing() {
        guard store.canWrite,
              let editable = currentTask, editable.status != .archived else { return }
        draftKind = editable.kind
        editingTask = editable
    }

    private func detailScroll(_ scroll: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let task, let path = context.path {
                    if !path.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("路径").font(.caption).foregroundStyle(V2Theme.secondary)
                            Text(path.joined(separator: " / ")).font(.subheadline)
                        }.accessibilityIdentifier("tasks.detail.path")
                    }
                    Button(action: beginEditing) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(task.title)
                                .font(V2Theme.TypeRole.headlineSmall)
                                .fixedSize(horizontal: false, vertical: true)
                            if canEdit {
                                Image(systemName: "pencil")
                                    .font(.body)
                                    .foregroundStyle(V2Theme.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(task.title)
                    .accessibilityHint("点击编辑任务内容")
                    .accessibilityIdentifier("tasks.detail.title")
                    .disabled(!canEdit)
                    Button(action: beginEditing) {
                        Text(task.note.isEmpty ? (canEdit ? "点击编辑内容…" : "暂无正文") : task.note)
                            .foregroundStyle(task.note.isEmpty ? V2Theme.secondary : V2Theme.ColorRole.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("在同一份文档中编辑标题和正文")
                    .accessibilityIdentifier(task.note.isEmpty ? "tasks.detail.emptyBody" : "tasks.detail.note")
                    .disabled(!canEdit)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("分类").font(.caption).foregroundStyle(V2Theme.secondary)
                        Text(classificationSummary)
                            .font(V2Theme.TypeRole.bodySmall)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("tasks.detail.classification")
                    V2ActivityTagPicker(store: store, taskID: context.id)
                    V2ExecutionHistoryButton(store: store, taskID: context.id)
                    if let currentTask {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("添加：" + V2TaskListPresentation.fullTimestamp(currentTask.createdAt))
                            Text("更新：" + V2TaskListPresentation.fullTimestamp(currentTask.updatedAt))
                        }.font(.caption).foregroundStyle(V2Theme.secondary)
                            .accessibilityIdentifier("tasks.detail.timestamps")
                    }
                    V2TaskActionsView(store: store, taskID: task.id, onChange: {
                        DispatchQueue.main.async { scroll.scrollTo(V2TaskActionsView.feedbackID) }
                    }, onNavigate: onNavigate)
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text(task.status == .done ? "已完成" : task.status == .active ? "进行中" : task.status == .paused ? "已暂停" : "未开始")
                            .accessibilityIdentifier("tasks.detail.status")
                        if let running = store.todayRunningSessions.first(where: { $0.taskID == task.id }) {
                            let base = store.lifetimeSeconds(for: running, at: running.sampledAt ?? Date())
                            V2SessionClock(session: running) { delta in
                                Label("累计用时 \((base + delta) / 60) 分钟", systemImage: "clock")
                            }.accessibilityIdentifier("tasks.detail.duration")
                        } else {
                            Label("累计用时 \(Int(store.presentationTotals[task.id, default: 0] / 60)) 分钟", systemImage: "clock")
                                .accessibilityIdentifier("tasks.detail.duration")
                        }
                        if store.state.activeSessions.contains(where: { $0.taskID == task.id }) {
                            Text("完成会结束本任务的计时。撤销保留已记录用时，不会自动重新计时。")
                                .font(.footnote).foregroundStyle(V2Theme.secondary)
                        }
                    }
                } else if let task {
                    V2ReadOnlyTaskContent(task: task, duplicate: context.duplicate != nil)
                } else {
                    Text("此任务已不可用，请关闭后重新查看。")
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var detail: some View {
        ScrollViewReader(content: detailScroll)
        .background(V2Theme.ColorRole.canvas)
        .foregroundStyle(V2Theme.ColorRole.textPrimary)
        .navigationTitle("任务详情")
        .v2InlineNavigationTitle()
        #if os(iOS)
        .toolbarBackground(V2Theme.ColorRole.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭", action: onClose).accessibilityIdentifier("tasks.detail.close")
            }

        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if let actionMessage {
                    HStack {
                        Text(actionMessage).font(.footnote)
                        Spacer()
                        if let lastReceiptID {
                            Button("撤销") {
                                if store.undoTaskChange(receiptID: lastReceiptID) {
                                    self.lastReceiptID = nil
                                    self.actionMessage = "已撤销"
                                } else { self.actionMessage = store.errorMessage }
                            }.accessibilityIdentifier("tasks.detail.undo")
                        }
                    }
                }
                if let task, context.path != nil {
                    Button(task.status == .done ? "恢复为未完成" : "标记完成") {
                        if store.setTaskCompletion(taskID: task.id, completed: task.status != .done) != nil {
                            lastReceiptID = nil
                            actionMessage = nil
                        } else { actionMessage = store.errorMessage; lastReceiptID = nil }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("tasks.detail.complete")
                    if !V2ReleaseScope.isAppStore {
                    Button(action: onPlan) { Label("AI 计划", systemImage: "sparkles").frame(maxWidth: .infinity, minHeight: 44) }
                        .accessibilityIdentifier("tasks.detail.aiPlan")
                    }
                }
            }.padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
        }
    }
}

// Preserve normal scroll targets. Only colliding legacy rows need a local identity.
@MainActor @ViewBuilder
func taskListRows<Content: View>(_ tasks: [V2Task], duplicates: Set<String>,
                                 @ViewBuilder row: @escaping (V2Task) -> Content) -> some View {
    if duplicates.isEmpty {
        ForEach(tasks) { task in row(task).id(task.id) }
    } else {
        ForEach(tasks.indices, id: \.self) { index in
            let task = tasks[index]
            if duplicates.contains(task.id) { row(task) }
            else { row(task).id(task.id) }
        }
    }
}

private struct V2TaskListView: View {
    @ObservedObject var store: V2AppStore
    @Environment(\.scheduleHighlightedIDs) private var highlightedIDs
    let records: [V2Task]
    let startedTaskIDs: Set<String>
    let onOpenDetails: (V2Task) -> Void
    let onToggleCompletion: (V2Task) -> Void
    var highlightedTaskID: String? = nil

    @Binding var sort: V2TaskListSort
    @Binding var filter: V2TaskListFilter
    @Binding var activityFilter: String

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("排序", selection: $sort) {
                    ForEach(V2TaskListSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.menu).accessibilityIdentifier("tasks.list.sort")
                Spacer()
            }.padding(.horizontal, 18)
            V2ActivityTagFilter(store: store, selection: $activityFilter).padding(.horizontal, 18)
            Picker("任务状态", selection: $filter) {
                ForEach(V2TaskListFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal, 18)
                .accessibilityIdentifier("tasks.list.filter")
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                list(at: timeline.date)
            }
        }
    }

    private func list(at now: Date) -> some View {
        let counts = V2TaskListPresentation.childCounts(in: records)
        let visible = activityFilter.isEmpty ? records : records.filter { V2ActivityTagFilter.matches($0, selection: activityFilter) }
        let sections = V2TaskListPresentation.sections(tasks: visible,
            sort: sort, filter: filter, startedTaskIDs: startedTaskIDs, now: now)
        return Group {
            if sections.isEmpty {
                let empty = !records.contains { $0.status != .archived }
                V2EmptyLensView(title: empty ? "还没有任务" : "暂无\(filter.title)的任务",
                    detail: empty ? "记下要做的事，从一件小事开始。" : "试试切换到其他状态。")
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 8) {
                                Text("\(section.id.title) · \(section.tasks.count)")
                                    .font(V2Theme.TypeRole.titleMedium)
                                    .foregroundStyle(V2Theme.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("tasks.list.group.\(section.id.rawValue)")
                                LazyVStack(spacing: 0) {
                                    taskListRows(section.tasks, duplicates: store.engine.duplicateTaskIDs) { record in
                                        taskRow(record, childCount: counts[record.id, default: 0], now: now)
                                            .background(highlightedTaskID == record.id ? V2Theme.ColorRole.primaryContainer : .clear)
                                        if record.id != section.tasks.last?.id {
                                            Rectangle().fill(V2Theme.line.opacity(0.55)).frame(height: 1).padding(.leading, 64)
                                        }
                                    }
                                }.background(V2Theme.ColorRole.surfaceRaised,
                                             in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                        }
                    }.padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 100)
                }.accessibilityIdentifier("tasks.list")
                    .onAppear {
                        if let id = highlightedTaskID { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) } }
                    }
                    .onChange(of: store.taskNavigation) { _, navigation in
                        if let navigation, navigation.destination == .list {
                            DispatchQueue.main.async { proxy.scrollTo(navigation.taskID, anchor: .center) }
                        }
                    }
                }
            }
        }
    }

    private func taskRow(_ task: V2Task, childCount: Int, now: Date) -> some View {
        let plan = store.engine.dailyPlanItem(taskID: task.id, at: store.dailyRulesNow())
        let status = statusLabel(task, plan: plan)
        let stamp = V2TaskListPresentation.timestampSummary(task, now: now)
        return HStack(spacing: 8) {
            if childCount == 0 {
                Button { onToggleCompletion(task) } label: {
                    Image(systemName: plan?.status == .notCompleted ? "minus.circle.fill" : task.status == .done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(V2Theme.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(task.status == .done ? "恢复未完成" : "完成")：\(task.title)")
                .accessibilityValue(plan?.status == .notCompleted ? "今天没做" : task.status == .done ? "已完成" : "未完成")
                .accessibilityIdentifier("tasks.complete.\(task.id)")
            } else {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(V2Theme.secondary).frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
            Button { onOpenDetails(task) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(task.title)
                            .font(V2Theme.TypeRole.titleMedium)
                            .foregroundStyle(task.status == .done ? V2Theme.secondary : V2Theme.ink)
                            .strikethrough(task.status == .done)
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        if task.status.listGroup(hasExecution: startedTaskIDs.contains(task.id)) == .inProgress {
                            Label(status, systemImage: task.status == .active ? "waveform" : task.status == .paused ? "pause.fill" : "arrow.clockwise")
                                .font(V2Theme.TypeRole.labelMedium)
                                .foregroundStyle(task.status == .active ? V2Theme.ColorRole.onTaskActiveContainer : V2Theme.ColorRole.onTaskPausedContainer)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(task.status == .active ? V2Theme.ColorRole.taskActiveContainer : V2Theme.ColorRole.taskPausedContainer,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        Text(stamp)
                            .font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let plan, let occurrence = plan.dailyOccurrence {
                            Text(occurrence.localDay + (plan.status == .notCompleted ? " · 今天没做" : ""))
                                .font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.tertiary)
                            if let note = plan.note, !note.isEmpty {
                                Text(note).font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.secondary).lineLimit(3)
                            }
                        }
                        if childCount > 0 {
                            Text("\(childCount) 个子任务")
                                .font(V2Theme.TypeRole.bodySmall)
                                .foregroundStyle(V2Theme.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(V2Theme.TypeRole.labelSmall)
                        .foregroundStyle(V2Theme.tertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.title)
            .accessibilityIdentifier("tasks.list.open.\(task.id)")
            .accessibilityValue(status)
            .accessibilityHint(stamp)
            if task.status != .done && !store.engine.snapshot.recurringRules.contains(where: { $0.taskID == task.id }) {
                V2TaskActionsView(store: store, taskID: task.id, compact: true,
                    beforeAction: {
                        guard store.ancestorTitles(of: task.id) != nil else { onOpenDetails(task); return false }
                        return true
                    },
                    onNavigate: { store.taskNavigation = $0 })
            }
            }

        }
        .padding(.horizontal, 12)
        .padding(.vertical, task.status == .done ? 6 : 8)
        .background(highlightedIDs.contains(task.id)
                    ? task.status == .done ? V2Theme.ColorRole.surfaceMuted : V2Theme.ColorRole.primaryContainer
                    : .clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func statusLabel(_ task: V2Task, plan: V2PlanItem?) -> String {
        if plan?.status == .notCompleted { return "今天没做" }
        if task.status == .paused { return "已暂停" }
        if task.status == .notStarted && startedTaskIDs.contains(task.id) { return "待继续" }
        return task.status.listGroup?.title ?? "已归档"
    }
}

private struct V2StructureLensView: View {
    let tasks: [V2TaskNode]
    let onOpenDetails: (V2TaskNode) -> Void

    var body: some View {
        if tasks.isEmpty {
            V2EmptyLensView(title: "还没有任务", detail: "记下要做的事，从一件小事开始。")
        } else {
            V2InvertedTaskTreeView(tasks: tasks, onOpenDetails: onOpenDetails)
        }
    }
}

struct V2FishboneLensView: View {
    let goals: [V2GoalFilter]
    let visibleGoalIDs: Set<String>
    let timelineItems: [V2TimelineItem]
    let tasks: [V2TaskNode]
    let onToggleGoal: (String) -> Void
    let onOpenTask: (String) -> Void
    var highlightedTaskID: String? = nil

    private var visibleDoneItems: [V2FishboneItem] {
        let byID = Dictionary(tasks.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return timelineItems.compactMap { item in
            guard item.isDone else { return nil }
            let task = item.taskID.flatMap { byID[$0] }
            let goalID = task?.goal.isEmpty == false ? task?.goal ?? "未归类" : "未归类"
            guard visibleGoalIDs.contains(goalID) else { return nil }
            return V2FishboneItem(
                id: item.id,
                taskID: task?.id,
                timeLabel: item.timeLabel,
                title: item.title,
                detail: item.detail,
                goalID: goalID,
                color: task.map { V2Theme.goalColor($0.colorName) } ?? V2Theme.ColorRole.textSecondary
            )
        }
    }

    var body: some View {
        let visibleDoneItems = self.visibleDoneItems
        VStack(alignment: .leading, spacing: 18) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(goals) { goal in
                        Button {
                            onToggleGoal(goal.id)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: visibleGoalIDs.contains(goal.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 15, weight: .semibold))
                                Text(goal.title)
                                    .font(V2Theme.TypeRole.labelMedium)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(
                                visibleGoalIDs.contains(goal.id)
                                    ? goal.color
                                    : V2Theme.ColorRole.textTertiary
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                (visibleGoalIDs.contains(goal.id)
                                    ? goal.color
                                    : V2Theme.ColorRole.outline).opacity(0.12)
                            )
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(goal.color.opacity(0.22), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.trailing, 18)
            }

            if visibleDoneItems.isEmpty {
                V2EmptyLensView(title: "还没有可见完成节点", detail: "勾选目标后，完成过的任务会沉到同一条轴线上。")
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        V2FishboneAxis(items: visibleDoneItems, onOpenTask: onOpenTask, highlightedTaskID: highlightedTaskID)
                            .frame(width: max(360, CGFloat(visibleDoneItems.count) * 150 + 180), height: 410)
                            .padding(.vertical, 8).padding(.trailing, 18)
                    }
                    .onAppear { if let highlightedTaskID { proxy.scrollTo(highlightedTaskID, anchor: .center) } }
                    .onChange(of: highlightedTaskID) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }
}

private struct V2FishboneItem: Identifiable {
    let id: String
    let taskID: String?
    let timeLabel: String
    let title: String
    let detail: String
    let goalID: String
    let color: Color
}

private struct V2FishboneAxis: View {
    let items: [V2FishboneItem]
    let onOpenTask: (String) -> Void
    var highlightedTaskID: String?

    var body: some View {
        GeometryReader { proxy in
            let axisY = proxy.size.height * 0.52

            ZStack(alignment: .topLeading) {
                Path { path in
                    path.move(to: CGPoint(x: 24, y: axisY))
                    path.addLine(to: CGPoint(x: proxy.size.width - 24, y: axisY))
                }
                .stroke(
                    V2Theme.ColorRole.textPrimary.opacity(0.18),
                    style: StrokeStyle(lineWidth: 4, lineCap: .round)
                )

                // The first and last columns end at the original 45-point insets.
                // Keep one stable scroll target per item and build only nearby cards.
                let step = items.count > 1 ? (proxy.size.width - 90) / CGFloat(items.count - 1) : proxy.size.width
                LazyHStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let edge = index == 0 || index == items.count - 1
                        let column = edge && items.count > 1 ? step / 2 + 45 : step
                        let x = index == 0 && items.count > 1 ? 45 : step / 2
                        event(item, above: index.isMultiple(of: 2), x: x, axisY: axisY)
                            .frame(width: column, height: proxy.size.height)
                            .id(item.taskID ?? item.id)
                    }
                }
            }
        }
        .background(V2Theme.ColorRole.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(V2Theme.ColorRole.outline, lineWidth: 1)
        )
    }

    private func event(_ item: V2FishboneItem, above: Bool, x: CGFloat, axisY: CGFloat) -> some View {
        let nodeY = axisY + (above ? -132 : 38)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: x, y: axisY))
                path.addQuadCurve(
                    to: CGPoint(x: x + (above ? 26 : -26), y: nodeY + 58),
                    control: CGPoint(x: x + (above ? 18 : -18), y: axisY + (above ? -42 : 42))
                )
            }
            .stroke(item.color.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round))

            Circle()
                .fill(item.color)
                .frame(width: 17, height: 17)
                .position(x: x, y: axisY)

            Group {
                if let taskID = item.taskID {
                    Button { onOpenTask(taskID) } label: {
                        V2FishboneEventCard(item: item, isAbove: above)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看详情：\(item.title)")
                    .accessibilityIdentifier("tasks.fishbone.details.\(taskID)")
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(highlightedTaskID == taskID ? V2Theme.blue : .clear, lineWidth: 2))
                } else {
                    V2FishboneEventCard(item: item, isAbove: above)
                }
            }
                .frame(width: 132)
                .position(x: x + (above ? 38 : -38), y: nodeY + 46)
        }
    }
}

private struct V2FishboneEventCard: View {
    let item: V2FishboneItem
    let isAbove: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.timeLabel)
                .font(V2Theme.TypeRole.labelSmall)
                .foregroundStyle(item.color)
                .lineLimit(1)

            Text(item.title)
                .font(V2Theme.TypeRole.labelMedium)
                .foregroundStyle(V2Theme.ColorRole.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.78)

            Text(item.detail)
                .font(V2Theme.TypeRole.labelSmall)
                .foregroundStyle(V2Theme.ColorRole.textTertiary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(item.color.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(item.color.opacity(0.24), lineWidth: 1)
        )
        .rotationEffect(.degrees(isAbove ? -2 : 2))
    }
}

private struct V2EmptyLensView: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(V2Theme.ColorRole.textTertiary)

            Text(title)
                .font(V2Theme.TypeRole.titleLarge)
                .foregroundStyle(V2Theme.ColorRole.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            Text(detail)
                .font(V2Theme.TypeRole.bodyMedium)
                .foregroundStyle(V2Theme.ColorRole.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 320)
        .padding(24)
        .background(V2Theme.ColorRole.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(V2Theme.ColorRole.outline, lineWidth: 1)
        )
    }
}
