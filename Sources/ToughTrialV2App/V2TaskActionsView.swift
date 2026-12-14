import SwiftUI
import ToughTrialV2Core

/// Shared by the visible quick actions. Commands still resolve the current document on tap.
@MainActor
final class V2TaskRowIndex {
    let revision: UInt64
    let day: DateInterval
    var planned = Set<String>()
    private let tasks: [V2Task]
    private(set) lazy var inTree: Set<String> = {
        var ids = Set<String>()
        ids.reserveCapacity(tasks.count)
        tasks.withUnsafeBufferPointer { rows in
            for i in rows.indices {
                if rows[i].parentID != nil || rows[i].growth != nil { ids.insert(rows[i].id) }
                if rows[i].status != .archived, let parent = rows[i].parentID { ids.insert(parent) }
            }
        }
        return ids
    }()
    var done = Set<String>()
    var reminders: [V2PlanItem] = []

    init(snapshot: V2AppSnapshot, revision: UInt64, day: DateInterval, runningPlans: Set<String>) {
        self.revision = revision
        self.day = day
        tasks = snapshot.tasks
        var archived = Set<String>()
        done.reserveCapacity(tasks.count)
        snapshot.tasks.withUnsafeBufferPointer { rows in
            for i in rows.indices {
                if rows[i].status == .done { done.insert(rows[i].id) }
                if rows[i].status == .archived { archived.insert(rows[i].id) }
            }
        }
        snapshot.planItems.withUnsafeBufferPointer { plans in
            for i in plans.indices where plans[i].date >= day.start {
                let plan = plans[i]
                guard plan.status != .canceled else { continue }
                if let id = plan.taskID {
                    if plan.date < day.end { planned.insert(id) }
                    if done.contains(id) || archived.contains(id) { continue }
                }
                if plan.status == .planned, !runningPlans.contains(plan.id) { reminders.append(plan) }
            }
        }
        reminders.sort {
            if $0.date != $1.date { return $0.date < $1.date }
            return ($0.startAt ?? .distantFuture) < ($1.startAt ?? .distantFuture)
        }
    }
}

extension V2AppStore {
    func taskRows(at now: Date = Date()) -> V2TaskRowIndex {
        if let index = taskRowIndex, index.revision == engine.workspaceRevision,
           now >= index.day.start, now < index.day.end { return index }
        let index = V2TaskRowIndex(snapshot: engine.snapshot, revision: engine.workspaceRevision,
            day: calendar.dateInterval(of: .day, for: now) ?? DateInterval(start: calendar.startOfDay(for: now), duration: 0),
            runningPlans: Set(engine.openExecutionSegments().compactMap(\.createdFromPlanItemID)))
        taskRowIndex = index
        return index
    }
}

struct V2TaskNavigation: Equatable {
    enum Destination: String, CaseIterable { case list = "列表", tree = "结构", time = "时间", fishbone = "鱼骨", today = "今天" }
    let id = UUID()
    let taskID: String
    let destination: Destination
    var planID: String?
    var openDetails = false
    var showTreeOverview = false
    var listFilter: V2TaskListFilter?
    var clearListFilters = false
}

/// Shared actions act on the current task, regardless of the lens that opened it.
struct V2TaskActionsView: View {
    static let feedbackID = "task.actions.feedback"
    @ObservedObject var store: V2AppStore
    let taskID: String
    @State private var focusTask: V2Task?
    var compact = false
    var showsCompletion = false
    var beforeAction: () -> Bool = { true }
    var onChange: () -> Void = {}
    var onNavigate: (V2TaskNavigation) -> Void
    @State private var sheet: ActionSheet?
    @State private var selectedPlan: V2PlanItem?
    @State private var reminderPlan: V2PlanItem?
    @State private var plannedDate = Date()
    @State private var search = ""
    @State private var selectedChildren: Set<String> = []
    @State private var receiptID: String?
    @State private var feedback: String?
    enum ActionSheet: String, Identifiable { case date, parent, children, newChild; var id: String { rawValue } }
    private var task: V2Task? { store.engine.task(id: taskID) }
    private var plans: [V2PlanItem] {
        store.engine.planItems(forTaskID: taskID).filter { $0.status != .canceled }.sorted { $0.date < $1.date }
    }

    var body: some View {
        Group {
            if compact { quickActions } else { fullActions }
        }
        .disabled(!store.canWrite)
        .sheet(item: $sheet) { mode in
            NavigationStack {
                sheetContent(mode)
                    .toolbar {
                        if mode != .newChild {
                            ToolbarItem(placement: .cancellationAction) { Button("取消") { sheet = nil }.accessibilityIdentifier("task.actions.cancel") }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 440, idealWidth: 500, minHeight: 450, idealHeight: 570)
            #else
            .presentationDetents([.large])
            #endif
        }
        .v2Sheet(item: $focusTask) { task in
            V2TaskFocusEditor(store: store, task: task, onSave: onChange)
        }
        .sheet(item: $reminderPlan) { plan in
            NavigationStack {
                V2PlanReminderEditor(store: store, item: plan) { receipt, _ in
                    finished(receipt); reminderPlan = nil
                }
            }
        }
        .onChange(of: taskID) { _, _ in sheet = nil; reminderPlan = nil; feedback = nil; receiptID = nil }
    }

    private var quickActions: some View {
        let rows = store.taskRows()
        let planned = rows.planned.contains(taskID)
        let inTree = rows.inTree.contains(taskID)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                Button {
                    guard beforeAction(), let task else { return }
                    perform { try store.engine.planTask(task, on: Date(), calendar: store.calendar) }
                } label: {
                    Label(planned ? "已在今日" : "加入今日", systemImage: planned ? "checkmark" : "sun.max")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(planned || rows.done.contains(taskID))
                    .accessibilityIdentifier("tasks.quick.today.\(taskID)")
                Button { open(.parent) } label: {
                    Label(inTree ? "调整树位置" : "加入成长树", systemImage: "arrow.triangle.branch")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("tasks.quick.tree.\(taskID)")
            }.buttonStyle(.plain).font(.caption).foregroundStyle(V2Theme.blue).frame(minHeight: 44)
            if let feedback {
                HStack {
                    Text(feedback).font(.caption).foregroundStyle(V2Theme.secondary)
                    if let receiptID {
                        Button("撤销") {
                            guard beforeAction() else { return }
                            if store.undoTaskChange(receiptID: receiptID) { self.receiptID = nil; self.feedback = nil; onChange() }
                            else { self.feedback = store.errorMessage }
                        }.accessibilityIdentifier("tasks.quick.undo.\(taskID)")
                    }
                    if inTree { Button("查看树") { navigate(.tree) }.accessibilityIdentifier("tasks.quick.showTree.\(taskID)") }
                }.font(.caption)
            }
        }
    }

    private var fullActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let task {
                Button("精力档与第一步", systemImage: "scope") {
                    if beforeAction() { focusTask = self.task }
                }.buttonStyle(.bordered).accessibilityIdentifier("task.actions.focus")
                V2TaskMaterialSources(store: store, taskID: task.id)
                let plans = self.plans
                let todayPlan = plans.first { store.calendar.isDateInToday($0.date) }
                let inTree = store.taskRows().inTree.contains(taskID)
                let reminderIDs = plans.isEmpty ? [] : Set(store.planReminderItems().map(\.id))
                HStack {
                    Button(todayPlan == nil ? "加入今天" : "已在今天", systemImage: "sun.max") {
                        guard beforeAction(), let current = self.task else { return }
                        perform { try store.engine.planTask(current, on: Date(), calendar: store.calendar) }
                    }.disabled(todayPlan != nil || task.status == .done)
                        .accessibilityIdentifier("task.actions.today")
                    if todayPlan != nil {
                        Button("查看") { navigate(.today, planID: todayPlan?.id) }.accessibilityIdentifier("task.actions.showToday")
                    }
                    Button("安排日期", systemImage: "calendar") { openDate(nil) }.disabled(task.status == .done)
                        .accessibilityIdentifier("task.actions.schedule")
                }.buttonStyle(.bordered).controlSize(.large)
                if task.status == .done { Text("恢复为未完成后，可以再次安排日期。").font(.caption).foregroundStyle(.secondary) }
                #if os(macOS)
                actionFeedback
                #endif
                ForEach(plans) { plan in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button { navigate(.time, planID: plan.id) } label: {
                                Text(planDateLabel(plan))
                            }.accessibilityIdentifier("task.actions.plan.\(plan.id)")
                            Spacer()
                            if plan.status == .planned {
                                Button("改期") { openDate(plan) }.disabled(task.status == .done)
                                    .accessibilityIdentifier("task.actions.reschedule.\(plan.id)")
                                Button("取消安排") {
                                    guard beforeAction() else { return }
                                    perform { try store.engine.applyScheduleProposal(.init(summary: "已取消安排", operations: [
                                        .init(kind: .cancelPlanItem, targetID: plan.id)
                                    ]), requestID: UUID().uuidString, calendar: store.calendar, expectedSnapshot: store.engine.snapshot) }
                                }.accessibilityIdentifier("task.actions.cancelPlan.\(plan.id)")
                            }
                        }.font(.subheadline).frame(minHeight: 44)
                        if reminderIDs.contains(plan.id) {
                            V2PlanReminderStatusView(store: store, item: plan)
                            Button(plan.startAt == nil ? "设置提醒" : "修改提醒", systemImage: "bell") {
                                guard beforeAction() else { return }
                                reminderPlan = plan
                            }.frame(minHeight: 44)
                                .accessibilityIdentifier("task.reminder.edit.\(plan.id)")
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.ColorRole.surfaceRaised, in: RoundedRectangle(cornerRadius: 16))
                }
                HStack {
                    Button(inTree ? "调整树位置" : "加入成长树", systemImage: "arrow.triangle.branch") { open(.parent) }
                        .accessibilityIdentifier("task.actions.parent")
                    Button("添加子任务", systemImage: "plus") { open(.children) }
                        .accessibilityIdentifier("task.actions.children")
                }.buttonStyle(.bordered).controlSize(.large)
                if showsCompletion {
                    Button(task.status == .done ? "恢复未完成" : "标记完成") {
                        guard beforeAction(), let current = self.task else { return }
                        if store.setTaskCompletion(taskID: taskID, completed: current.status != .done) != nil { receiptID = nil; feedback = nil; onChange() }
                        else { feedback = store.errorMessage }
                    }.accessibilityIdentifier("task.actions.complete")
                }
                Menu("定位到…", systemImage: "arrow.up.right.square") {
                    Button("列表") { navigate(.list) }
                    Button("树中位置") { navigate(.tree) }.disabled(!inTree)
                    Button("时间安排") { navigate(.time, planID: (todayPlan ?? plans.first)?.id) }.disabled(plans.isEmpty)
                    Button("鱼骨记录") { navigate(.fishbone) }.disabled(task.status != .done || task.completedAt == nil)
                }.accessibilityIdentifier("task.actions.locate")
                #if !os(macOS)
                actionFeedback
                #endif
            }
        }
    }

    @ViewBuilder private var actionFeedback: some View {
        if let feedback {
            HStack {
                Text(feedback).font(.caption).accessibilityIdentifier(Self.feedbackID)
                if let receiptID {
                    Button {
                        guard beforeAction() else { return }
                        if store.undoTaskChange(receiptID: receiptID) { self.receiptID = nil; self.feedback = "已撤销"; onChange() }
                        else { self.feedback = store.errorMessage }
                    } label: {
                        Text("撤销").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("task.actions.undo")
                }
            }.id(Self.feedbackID)
        }
    }

    private func planDateLabel(_ plan: V2PlanItem) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = store.calendar.timeZone
        formatter.dateFormat = plan.startAt == nil ? "M月d日" : "M月d日 HH:mm"
        return formatter.string(from: plan.startAt ?? plan.date) + (plan.status == .completed ? " · 已完成" : "")
    }

    private func open(_ mode: ActionSheet) {
        guard beforeAction() else { return }
        search = ""; selectedChildren = []; sheet = mode
    }
    private func openDate(_ plan: V2PlanItem?) {
        guard beforeAction() else { return }
        selectedPlan = plan; plannedDate = plan?.date ?? Date(); sheet = .date
    }
    private func navigate(_ destination: V2TaskNavigation.Destination, planID: String? = nil) {
        guard beforeAction() else { return }
        onNavigate(.init(taskID: taskID, destination: destination, planID: planID))
    }
    @discardableResult private func perform(_ action: () throws -> V2ScheduleReceipt) -> Bool {
        do {
            let receipt = try action()
            store.refreshProjection(at: Date()); store.refreshScheduleReminders(receipt, at: Date())
            finished(receipt); return true
        } catch { feedback = error.localizedDescription; return false }
    }
    private func finished(_ receipt: V2ScheduleReceipt) {
        receiptID = receipt.changes.isEmpty ? nil : receipt.id; feedback = receipt.summary; onChange()
    }

    @ViewBuilder private func sheetContent(_ mode: ActionSheet) -> some View {
        if mode == .date {
            VStack(alignment: .leading, spacing: 20) {
                Text(task?.title ?? "任务").font(.headline)
                DatePicker("计划日期", selection: $plannedDate, displayedComponents: .date)
                    .accessibilityIdentifier("task.actions.date")
                HStack {
                    Button("今天") { plannedDate = Date() }.accessibilityIdentifier("task.actions.dateToday")
                    Button("明天") { plannedDate = store.calendar.date(byAdding: .day, value: 1, to: Date())! }
                        .accessibilityIdentifier("task.actions.dateTomorrow")
                }
                Text(selectedPlan == nil ? "加入当天待办，不自动开始计时。" : "修改这条安排的日期，保留原来的时段。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("保存日期") {
                    guard let task else { return }
                    if perform({ try store.engine.planTask(task, on: plannedDate, replacing: selectedPlan, calendar: store.calendar) }) { sheet = nil }
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("task.actions.saveDate")
                if let feedback { Text(feedback).font(.caption) }
                Spacer()
            }.padding(24).navigationTitle(selectedPlan == nil ? "安排日期" : "修改计划日期")
        } else if mode == .newChild {
            V2TaskEditor(mode: .create(location: "添加子任务", identifier: "task.actions.new"), onSave: { title, note in
                guard let task else { return "任务已不可用" }
                if perform({ try store.engine.addGrowthTask(to: task, draft: .init(title: title, note: note), asParent: false) }) {
                    sheet = nil; return nil
                }
                return feedback
            }, onCancel: { sheet = nil })
        } else if mode == .parent {
            VStack(alignment: .leading, spacing: 12) {
                V2TreeDestinationPicker(tasks: store.engine.snapshot.tasks, moving: taskID) { parent, newTitle in
                    guard let task else { return }
                    if perform({
                        if let newTitle { return try store.engine.moveGrowthTask(task, toNewRoot: newTitle) }
                        return try store.engine.moveGrowthTask(task, to: parent)
                    }) { sheet = nil }
                }
                if let feedback { Text(feedback).font(.caption).foregroundStyle(V2Theme.secondary) }
            }.padding(24).navigationTitle("选择树中位置")
        } else {
            childrenPicker
        }
    }

    private var childrenPicker: some View {
        let tasks = store.engine.snapshot.tasks.filter { $0.status != .archived }
        let excluded = Set(V2GrowthTree.path(to: taskID, in: tasks).map(\.id))
        let candidates = tasks.filter { !excluded.contains($0.id) && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
        return VStack(alignment: .leading, spacing: 12) {
            Text("选择已有任务作为子任务，已有安排与用时保留。").font(.caption).foregroundStyle(.secondary)
            TextField("搜索任务", text: $search).textFieldStyle(.roundedBorder).accessibilityIdentifier("task.actions.search")
            Button("新建子任务") { sheet = .newChild }.accessibilityIdentifier("task.actions.createRelated")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(candidates) { candidate in
                        Button {
                            if !selectedChildren.insert(candidate.id).inserted { selectedChildren.remove(candidate.id) }
                        } label: {
                            HStack {
                                Image(systemName: selectedChildren.contains(candidate.id) ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading) {
                                    Text(candidate.title)
                                    Text(V2GrowthTree.path(to: candidate.id, in: tasks).dropLast().map(\.title).joined(separator: " / "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if candidate.parentID == taskID { Text("已添加").font(.caption) }
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(candidate.parentID == taskID)
                            .accessibilityIdentifier("task.actions.candidate.\(candidate.id)")
                    }
                    if candidates.isEmpty { Text("没有可选任务，可新建一项。").foregroundStyle(.secondary) }
                }
            }
            Button("添加所选任务（\(selectedChildren.count)）") {
                guard let task else { return }
                let selected = tasks.filter { selectedChildren.contains($0.id) }
                if perform({ try store.engine.attachTasks(selected, to: task) }) { sheet = nil }
            }.buttonStyle(.borderedProminent).disabled(selectedChildren.isEmpty).accessibilityIdentifier("task.actions.attach")
            if let feedback { Text(feedback).font(.caption) }
        }.padding(24).navigationTitle("添加已有子任务")
    }

}


/// Browsing never writes. Both task-list and canvas moves commit through the final button.
struct V2TreeDestinationPicker: View {
    let tasks: [V2Task]
    let moving: String
    var onMove: (V2Task?, String?) -> Void
    @State private var locationID: String?
    @State private var search = ""
    @State private var creating = false
    @State private var title = ""

    private var excluded: Set<String> { V2GrowthTree.descendantIDs(of: moving, in: tasks).union([moving]) }
    private var current: V2Task? {
        tasks.first { $0.id == locationID && $0.status != .archived && !excluded.contains($0.id) }
    }
    private var source: V2Task? { tasks.first { $0.id == moving && $0.status != .archived } }
    private var candidates: [V2Task] {
        V2GrowthTree.destinations(in: tasks, moving: moving, under: locationID)
            .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("先选一棵树，再逐层选择位置。浏览不会移动任务。").font(.caption).foregroundStyle(V2Theme.secondary)
            if locationID != nil {
                HStack {
                    Button("上一级", systemImage: "chevron.left") {
                        locationID = current?.parentID; search = ""
                    }.accessibilityIdentifier("tree.destination.back")
                    Spacer()
                    Button("所有树") { locationID = nil; search = "" }
                        .accessibilityIdentifier("tree.destination.roots")
                }.frame(minHeight: 44)
                Text(current.map { V2GrowthTree.path(to: $0.id, in: tasks).map(\.title).joined(separator: " / ") } ?? "此位置已变更，请返回选择")
                    .font(.subheadline).accessibilityIdentifier("tree.destination.path")
            } else {
                Text("所有树").font(.headline)
                Button { creating = true } label: {
                    Label("新建树", systemImage: "plus").frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("tree.destination.new")
            }
            if creating {
                TextField("新树名称", text: $title).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("tree.destination.title")
                HStack {
                    Button("取消新建") { creating = false; title = "" }
                        .accessibilityIdentifier("tree.destination.cancelNew")
                    Spacer()
                    Button("新建并移入") { onMove(nil, title.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        .buttonStyle(.borderedProminent)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || source == nil)
                        .accessibilityIdentifier("tree.destination.create")
                }.frame(minHeight: 44)
            } else {
                TextField("搜索当前层", text: $search).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("tree.destination.search")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(candidates) { candidate in
                            Button { locationID = candidate.id; search = "" } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: locationID == nil ? "tree" : "arrow.triangle.branch")
                                        .foregroundStyle(V2Theme.blue)
                                    Text(candidate.title).multilineTextAlignment(.leading)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(V2Theme.secondary)
                                }.frame(minHeight: 44).padding(8).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("tree.destination.node.\(candidate.id)")
                        }
                        if candidates.isEmpty {
                            Text(!search.isEmpty ? "当前层没有匹配项" : (locationID == nil ? "还没有可选树，可以先新建一棵。" : "没有更深的分支，可以放在这里。"))
                                .font(.subheadline).foregroundStyle(V2Theme.secondary).padding(.vertical, 12)
                        }
                    }
                }.frame(minHeight: 100)
                if let current {
                    Button(source?.parentID == current.id ? "已在此位置" : "移到『\(current.title)』下") { onMove(current, nil) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(source == nil || source?.parentID == current.id)
                        .accessibilityIdentifier("tree.destination.move")
                } else if locationID == nil, source?.parentID != nil {
                    Button("独立成为一棵树") { onMove(nil, nil) }.frame(minHeight: 44)
                        .accessibilityIdentifier("tree.destination.detach")
                }
            }
            if creating { Spacer(minLength: 0) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct V2TaskCompletionNotice: Identifiable {
    let id: String
    let title: String
    let expiresAt: Date
    var message: String? = nil
}

/// A completion receipt is shared by the list and its detail panel; only the latest is actionable.
struct V2TaskCompletionToast: View {
    @ObservedObject var store: V2AppStore
    var beforeUndo: () -> Bool = { true }
    var onUndo: () -> Void = {}
    @State private var undoError: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let undoError { Text(undoError).font(.caption).foregroundStyle(.red).frame(maxWidth: 340) }
            if let notice = store.completionUndoNotice {
                HStack(spacing: 12) {
                    Label(notice.message ?? "已完成：" + notice.title, systemImage: "checkmark.circle.fill")
                        .lineLimit(2).font(.subheadline)
                    Button {
                        guard store.completionUndoNotice?.id == notice.id,
                              Date() < notice.expiresAt, beforeUndo() else { return }
                        if store.undoTaskChange(receiptID: notice.id) { undoError = nil; onUndo() }
                        else { undoError = store.errorMessage ?? "任务已有新变化，请在已完成列表中恢复。" }
                    } label: {
                        Text("撤回").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("tasks.completion.undo")
                }
                .padding(.leading, 14).padding(.trailing, 8)
                .frame(maxWidth: 340).fixedSize(horizontal: false, vertical: true)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(V2Theme.line, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
            }
        }
        .accessibilityElement(children: .contain)
        .onChange(of: store.completionUndoNotice?.id) { _, id in
            if id != nil { undoError = nil }
        }
    }
}

@MainActor
extension V2AppStore {
    func openSynchronizedTasks(completed: Bool) {
        let task = engine.snapshot.tasks.first { $0.status != .archived && ($0.status == .done) == completed }
        taskNavigation = V2TaskNavigation(taskID: task?.id ?? "", destination: .list,
            listFilter: completed ? .completed : .current, clearListFilters: true)
    }
}
