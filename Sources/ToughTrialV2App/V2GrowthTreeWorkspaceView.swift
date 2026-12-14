import SwiftUI
import ToughTrialV2Core

/// Navigation and selection share a single task index. Only the current crown is retained.
@MainActor
final class V2GrowthTreePresentation {
    private weak var source: V2Engine?
    private var revision: UInt64?
    private var requestedRoot: String?
    private var children: [String?: [V2Task]] = [:]
    private var seeds: [V2Task] = []
    private var crown: V2GrowthTreeLayout.Node?
    private var calendar = Calendar.current
    private var locale = Locale.current
    private(set) var tasks: [V2Task] = []
    private(set) var roots: [V2Task] = []
    private(set) var root: V2Task?
    private(set) var seedRoots: [V2Task] = []

    func update(_ engine: V2Engine, rootID: String) {
        if source !== engine || revision != engine.workspaceRevision {
            source = engine
            revision = engine.workspaceRevision
            tasks = engine.snapshot.tasks.filter { $0.status != .archived }
            roots = V2GrowthTree.roots(in: tasks)
            children = Dictionary(grouping: tasks, by: \.parentID)
            seeds = tasks.filter { $0.growth?.initialTaskIDs != nil }
            requestedRoot = nil
        }
        guard requestedRoot != rootID else { return }
        requestedRoot = rootID
        root = roots.first { $0.id == rootID } ?? roots.first
        crown = nil
        guard let root, !seeds.isEmpty else { seedRoots = []; return }
        let ids = V2GrowthTree.descendantIDs(of: root.id, in: tasks).union([root.id])
        seedRoots = seeds.filter { ids.contains($0.id) }.sorted(by: V2GrowthTree.ordered)
    }

    func node(_ task: V2Task) -> V2GrowthTreeLayout.Node {
        if calendar != .current || locale != .current {
            crown = nil
            calendar = .current
            locale = .current
        }
        if let crown, task == root { return crown }
        // Postorder keeps deep imported branches off the call stack. A repeated
        // ancestor remains a terminal node, as in the original recursive view.
        var pending: [(V2Task, Int?)] = [(task, nil)]
        var path = Set<String>()
        var built: [V2GrowthTreeLayout.Node] = []
        while let (item, count) = pending.popLast() {
            if count == nil, let branch = children[item.id], path.insert(item.id).inserted {
                pending.append((item, branch.count))
                for child in branch.sorted(by: V2GrowthTree.ordered).reversed() { pending.append((child, nil)) }
                continue
            }
            let nested = Array(built.suffix(count ?? 0))
            if let count {
                built.removeLast(count)
                path.remove(item.id)
            }
            let title = item.growth?.completedActionID != nil
                ? (item.completedAt ?? item.createdAt).formatted(date: .numeric, time: .shortened)
                : item.title
            built.append(.init(id: item.id, title: title, completed: item.status == .done, executable: item.kind != .goal,
                countsTowardProgress: item.growth?.repeatable != true && item.growth?.completedActionID == nil,
                colorKey: item.growth?.colorKey ?? item.id, children: nested))
        }
        let result = built[0]
        if task == root { crown = result }
        return result
    }
}

/// Shared native workspace: the same crown, task commands and drafts on iPhone and Mac.
struct V2GrowthTreeWorkspaceView: View {
    @ObservedObject var store: V2AppStore
    var onChange: () -> Void = {}
    @SceneStorage("growth.root") private var savedRoot = ""
    @SceneStorage("growth.draft") private var savedDraft = ""
    @State private var selectedID: String?
    @State private var focusID: String?
    @State private var expanded: Set<String> = []
    @State private var fitRequest = 0
    @State private var showDetail = false
    @State private var showEditor = false
    @State private var pendingEditor = false
    @State private var pendingNavigation: V2TaskNavigation?
    @State private var draft = GrowthDraft()
    @State private var receipt: V2ScheduleReceipt?
    @State private var message: String?
    @State private var issue: String?
    private let ink = Color(red: 0.14, green: 0.23, blue: 0.20)
    private let green = Color(red: 0.24, green: 0.45, blue: 0.34)
    private let paper = Color(red: 0.973, green: 0.980, blue: 0.969)

    @State private var projection = V2GrowthTreePresentation()
    private var tree: V2GrowthTreePresentation {
        projection.update(store.engine, rootID: savedRoot)
        return projection
    }
    private var tasks: [V2Task] { tree.tasks }
    private var roots: [V2Task] { tree.roots }
    private var root: V2Task? { tree.root }
    private var selected: V2Task? { tasks.first { $0.id == selectedID } }
    private var seedRoots: [V2Task] { tree.seedRoots }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let root {
                    treeHeader(root)
                    ZStack(alignment: .bottomTrailing) {
                        V2GrowthTreeCanvas(root: tree.node(root), selectedID: $selectedID, expanded: $expanded,
                            focusID: $focusID, fitRequest: fitRequest,
                            onOpen: open, onFocus: focus)
                        Button { begin(.child, task: focusedTask ?? root) } label: {
                            Image(systemName: "plus").font(.system(size: 23, weight: .medium))
                                .foregroundStyle(.white).frame(width: 54, height: 54)
                                .background(green, in: Circle())
                                .shadow(color: green.opacity(0.18), radius: 12, y: 5)
                        }.buttonStyle(.plain).padding(.trailing, 20).padding(.bottom, 76)
                            .accessibilityLabel("新增分支").accessibilityIdentifier("growth.add")
                    }
                } else { empty }
                if !savedDraft.isEmpty && !showEditor {
                    Button { showEditor = true } label: {
                        Label("继续未保存的编辑", systemImage: "pencil.line").frame(maxWidth: .infinity, minHeight: 44)
                    }.accessibilityIdentifier("growth.resumeDraft")
                }
                if let message { receiptBar(message) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(macOS)
            if let selected, showDetail {
                Rectangle().fill(ink.opacity(0.10)).frame(width: 1)
                detail(selected).frame(width: 330)
            }
            #endif
        }
        .foregroundStyle(ink).tint(green).background(paper)
        .preferredColorScheme(.light)
        .onAppear {
            if expanded.isEmpty { expanded = Set(tasks.map(\.id)) }
            revealNavigation()
            if let data = savedDraft.data(using: .utf8), let value = try? JSONDecoder().decode(GrowthDraft.self, from: data) { draft = value }
        }
        .onChange(of: store.taskNavigation) { _, _ in revealNavigation() }
        .onChange(of: draft) { _, value in
            if let data = try? JSONEncoder().encode(value) { savedDraft = String(data: data, encoding: .utf8) ?? "" }
        }
        .onChange(of: roots.map(\.id)) { _, ids in
            if !ids.contains(savedRoot) { savedRoot = ids.first ?? "" }
        }
        .sheet(isPresented: $showEditor) { form }
        #if os(iOS)
        .sheet(item: Binding(get: { showDetail ? selected : nil }, set: { showDetail = $0 != nil }), onDismiss: {
            if pendingEditor { pendingEditor = false; showEditor = true }
            if let pendingNavigation { self.pendingNavigation = nil; store.taskNavigation = pendingNavigation }
        }) { presented in
            detail(tasks.first(where: { $0.id == presented.id }) ?? presented)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        #endif
        .alert("暂未保存", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("知道了", role: .cancel) { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private func revealNavigation() {
        guard let navigation = store.taskNavigation, navigation.destination == .tree,
              let task = tasks.first(where: { $0.id == navigation.taskID }),
              let root = V2GrowthTree.path(to: task.id, in: tasks).first else { return }
        savedRoot = root.id; selectedID = task.id
        expanded.formUnion(V2GrowthTree.path(to: task.id, in: tasks).map(\.id))
        focusID = task.parentID; fitRequest += 1; showDetail = !navigation.showTreeOverview
    }

    private var focusedTask: V2Task? { tasks.first { $0.id == focusID } }

    private func treeHeader(_ task: V2Task) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Menu {
                    ForEach(roots) { item in
                        Button(item.title) {
                            savedRoot = item.id; focusID = nil; selectedID = nil; showDetail = false
                            // The canvas restores this root's own viewport and expansion state.
                        }
                    }
                    Divider()
                    Button("种一棵新树", systemImage: "plus") { begin(.create) }
                    Button("添加长期方向树", systemImage: "tree") { createDirections() }
                } label: {
                    HStack(spacing: 6) {
                        Text(task.title).font(.system(size: 22, weight: .semibold, design: .serif)).lineLimit(2)
                        Image(systemName: "chevron.down").font(.caption)
                    }.frame(minHeight: 44, alignment: .leading)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("growth.roots")
                Spacer(minLength: 8)
                Menu {
                    Button("长成更大的树", systemImage: "arrow.up.forward") { begin(.parent, task: task) }
                    Button("查看根目标", systemImage: "leaf") { open(task.id) }
                    collectLooseButton
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                    .accessibilityLabel("成长树操作").accessibilityIdentifier("growth.menu")
            }
            if seedRoots.count == 1, let seed = seedRoots.first {
                seedButton(seed)
            } else if seedRoots.count > 1 {
                Menu {
                    ForEach(seedRoots) { seed in seedButton(seed) }
                } label: {
                    Label("最初六项 · \(seedRoots.count) 个方向", systemImage: "leaf")
                        .font(.system(size: 13, weight: .medium)).frame(minHeight: 36)
                }.accessibilityIdentifier("growth.sixGroups")
            }
            if let focusID, let focusedTask {
                HStack {
                    Button("上一级", systemImage: "arrow.turn.down.left") {
                        self.focusID = focusedTask.parentID == root?.id ? nil : focusedTask.parentID
                    }.accessibilityIdentifier("growth.up")
                    Text(V2GrowthTree.path(to: focusID, in: tasks).map(\.title).joined(separator: " / ")).lineLimit(1)
                    Spacer()
                    Button("整棵树") { self.focusID = nil; fitRequest += 1 }.accessibilityIdentifier("growth.whole")
                }.font(.caption).frame(minHeight: 32)
            }
        }.padding(.horizontal, 20).padding(.top, 6)
    }

    private func seedButton(_ seed: V2Task) -> some View {
        let ids = seed.growth?.initialTaskIDs ?? []
        let done = tasks.filter { ids.contains($0.id) && $0.status == .done }.count
        return Button { begin(.six, task: seed) } label: {
            HStack(spacing: 7) {
                Text(seedRoots.count == 1 ? "最初六项" : seed.title)
                Text("\(done)/6").monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }.font(.system(size: 13, weight: .medium)).frame(minHeight: 36)
        }.buttonStyle(.plain).accessibilityIdentifier("growth.six.\(seed.id)")
    }

    private func createDirections() {
        do {
            let result = try store.engine.createLongTermDirectionTree()
            store.refreshProjection(at: Date()); onChange()
            receipt = result.changes.isEmpty ? nil : result
            savedRoot = "00000000-0000-4000-8000-000000000001"
            selectedID = nil; focusID = nil; showDetail = false
            expanded = Set(tasks.map(\.id)); fitRequest += 1
            message = result.changes.isEmpty ? "已打开长期方向树" : "已创建长期方向树，可继续调整分支"
        } catch { issue = error.localizedDescription }
    }

    private var collectLooseButton: some View {
        let count = V2GrowthTree.looseTasks(in: tasks).count
        return Button("收纳散任务至未分类（\(count)）") {
            guard perform({ try store.engine.collectLooseGrowthTasks() }) != nil else { return }
            savedRoot = V2GrowthTree.unclassifiedID; selectedID = nil; focusID = nil
            expanded = Set(tasks.map(\.id)); fitRequest += 1
        }.disabled(count == 0 || !store.canWrite).accessibilityIdentifier("growth.collectLoose")
    }

    private var empty: some View {
        VStack(spacing: 18) {
            Button("添加长期方向树", systemImage: "tree") { createDirections() }
                .accessibilityIdentifier("growth.directions.create")
            Image(systemName: "leaf").font(.system(size: 48, weight: .ultraLight)).foregroundStyle(green)
            Text("你想慢慢学会什么？").font(.system(size: 26, weight: .medium, design: .serif))
            Text("从六次小小的成功开始，\n让一个方向慢慢长成一棵树。")
                .font(.body).multilineTextAlignment(.center).foregroundStyle(.secondary)
            collectLooseButton
            Button("从六项开始") { begin(.create) }.buttonStyle(.borderedProminent).controlSize(.large)
                .accessibilityIdentifier("growth.create")
            Text("散碎任务仍在列表里。已有父子关系的任务会直接显示为树。")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 280).padding(.top, 8)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detail(_ task: V2Task) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(task.status == .done ? "已完成" : "成长中的一步").font(.caption.weight(.medium)).foregroundStyle(green)
                    Spacer()
                    if task.growth?.completedActionID == nil {
                        Button { begin(.edit, task: task) } label: {
                            Label("编辑", systemImage: "pencil").frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("编辑任务")
                        .accessibilityIdentifier("growth.edit")
                    }
                    Button { showDetail = false } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel("关闭详情").accessibilityIdentifier("growth.detail.close")
                }
                Text(task.title).font(.system(size: 25, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("growth.detail.title")
                Text(V2GrowthTree.path(to: task.id, in: tasks).dropLast().map(\.title).joined(separator: " / "))
                    .font(.caption).foregroundStyle(.secondary)
                if !task.note.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("成功是什么样子").font(.caption).foregroundStyle(.secondary)
                        Text(task.note).font(.body).textSelection(.enabled)
                    }
                }
                V2ActivityTagPicker(store: store, taskID: task.id)
                V2ExecutionHistoryButton(store: store, taskID: task.id)
                if task.growth?.repeatable != true && !V2GrowthTree.children(of: task.id, in: tasks).isEmpty {
                    let progress = V2GrowthTreeLayout.terminalProgress(tree.node(task))
                    Text(progress.total == 0 ? "还没有可执行的末级任务" : "末级任务 \(progress.completed)/\(progress.total) · 与本节点完成状态分别记录")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if task.growth?.repeatable == true {
                    let leaves = tasks.filter { $0.growth?.completedActionID == task.id }
                    Label("已积累 \(leaves.count) 片叶子", systemImage: "leaf.fill")
                        .font(.headline).foregroundStyle(green).accessibilityIdentifier("growth.leaves.count")
                    Text("状态不好时，做到这一步也算数。可以反复做，每完成一次就留下一片叶子。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let completedAt = task.completedAt, task.growth?.completedActionID != nil {
                    Label(completedAt.formatted(date: .abbreviated, time: .standard), systemImage: "leaf.fill")
                        .accessibilityIdentifier("growth.leaf.date")
                    Text("这片叶子记录了一次完成。继续做同一个小行动，请回到它的枝条。")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                Button {
                    perform { try store.setGrowthTaskCompletion(task, completed: task.status != .done) }
                    expanded.insert(task.id)
                } label: {
                    Label(task.growth?.repeatable == true ? "完成一次，长一片叶子" : (task.status == .done ? "恢复未完成" : "标记完成"), systemImage: task.status == .done ? "arrow.uturn.backward" : "checkmark")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("growth.complete")
                Text("完成会结束本任务的计时。撤销后保留已记录用时，计时不会自动恢复。")
                    .font(.caption).foregroundStyle(.secondary)
                }
                #if os(iOS)
                if let message { receiptBar(message) }
                #endif
                if task.growth?.repeatable == true {
                    ForEach(tasks.filter { $0.growth?.completedActionID == task.id }.sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }) { leaf in
                        Label((leaf.completedAt ?? leaf.createdAt).formatted(date: .abbreviated, time: .standard), systemImage: "leaf.fill")
                            .font(.subheadline).foregroundStyle(green)
                    }
                }
                if task.growth?.completedActionID == nil {
                V2TaskActionsView(store: store, taskID: task.id, onChange: onChange, onNavigate: { navigation in
                    #if os(iOS)
                    pendingNavigation = navigation; showDetail = false
                    #else
                    showDetail = false; store.taskNavigation = navigation
                    #endif
                })
                Divider()
                if task.growth?.repeatable != true {
                    detailAction("继续拆分", icon: "point.3.connected.trianglepath.dotted", id: "growth.child") { begin(.child, task: task) }
                }
                detailAction("调整位置", icon: "arrow.triangle.branch", id: "growth.move") { begin(.move, task: task) }
                }
                detailAction("聚焦分支", icon: "scope", id: "growth.focus") { focus(task.id); showDetail = false }
            }.padding(24)
        }.background(paper).tint(green).buttonStyle(.plain)
    }

    private func detailAction(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }.accessibilityIdentifier(id)
    }

    private func receiptBar(_ text: String) -> some View {
        HStack {
            Text(text).font(.footnote).lineLimit(2).accessibilityIdentifier("growth.receipt")
            Spacer()
            if let receipt {
                Button("撤销") {
                    let stopped = !(receipt.executionChanges ?? []).isEmpty
                    perform { try store.engine.undoScheduleReceipt(id: receipt.id) }
                    if issue == nil { self.receipt = nil; message = stopped ? "已撤销完成，计时保持结束" : "已撤销" }
                }.frame(minHeight: 44).accessibilityIdentifier("growth.undo")
            }
            Button { message = nil; receipt = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel("关闭提示").accessibilityIdentifier("growth.receipt.close")
        }.padding(.leading, 16).background(green.opacity(0.08))
    }

    private var form: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { showEditor = false; savedDraft = "" }.accessibilityIdentifier("growth.form.cancel")
                Spacer()
                Text(draft.kind.title).font(.headline)
                Spacer()
                if draft.kind != .move {
                    Button("保存") { saveDraft() }.fontWeight(.semibold).disabled(!draft.canSave)
                        .keyboardShortcut(.return, modifiers: [.shift]).accessibilityIdentifier("growth.form.save")
                }
            }.frame(minHeight: 54).padding(.horizontal, 20)
            if draft.kind == .move {
                moveOptions.padding(20)
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if draft.kind == .create {
                        Text("先写下想学会的事，再一次列清六项。每一步都可以以后调整。")
                            .font(.subheadline).foregroundStyle(.secondary)
                        documentEditor("目标与现在的状态", text: $draft.document, id: "growth.form.document")
                        Button("填入《爱乐之城》示例") {
                            draft.document = "弹会《爱乐之城》\n会识谱，正在练习双手配合"
                            draft.documents = Self.exampleSix
                            draft.groups = ["读谱与初弹", "打磨难段", "连贯演奏"]
                        }.font(.footnote).frame(minHeight: 44).accessibilityIdentifier("growth.form.example")
                    } else if let original = draft.original {
                        Text(V2GrowthTree.path(to: original.id, in: tasks).map(\.title).joined(separator: " / "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if draft.kind == .create || draft.kind == .six {
                        ForEach(draft.documents.indices, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 4) {
                                if draft.kind == .create, draft.groups.count == 3, index.isMultiple(of: 2) {
                                    TextField("方向名称", text: $draft.groups[index / 2]).font(.headline)
                                        .accessibilityIdentifier("growth.group.\(index / 2)")
                                }
                                HStack {
                                    Text("第 \(index + 1) 项").font(.caption.weight(.semibold)).foregroundStyle(green)
                                    Spacer()
                                    if draft.kind == .six, let id = draft.ids[safe: index], tasks.first(where: { $0.id == id })?.status == .done {
                                        Label("已完成", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(green)
                                    }
                                    Button { draft.swap(index, index - 1) } label: { Image(systemName: "arrow.up").frame(width: 44, height: 44) }
                                        .disabled(index == 0).accessibilityLabel("第\(index + 1)项上移").accessibilityIdentifier("growth.seed.up.\(index)")
                                    Button { draft.swap(index, index + 1) } label: { Image(systemName: "arrow.down").frame(width: 44, height: 44) }
                                        .disabled(index == 5).accessibilityLabel("第\(index + 1)项下移").accessibilityIdentifier("growth.seed.down.\(index)")
                                }
                                documentEditor("任务标题，换行写成功标准", text: $draft.documents[index], id: "growth.seed.\(index)")
                            }
                        }
                        Text("这里调整六项阅读顺序；树上的父子关系通过“调整位置”修改。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        documentEditor(draft.kind == .parent ? "更大的成长方向，换行继续写" : "第一行写任务，换行写成功标准", text: $draft.document, id: "growth.form.document")
                        if draft.kind == .child {
                            Toggle("可重复的小行动", isOn: Binding(get: { draft.repeatable ?? false }, set: { draft.repeatable = $0 }))
                                .accessibilityIdentifier("growth.form.repeatable")
                            Text("开启后，每次完成长一片叶子，枝条保留，可以继续做。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if draft.kind == .child && draft.original?.status == .done {
                            Text("新分支不会改变父任务已完成的状态。").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Button("收起，保留草稿") { showEditor = false }.frame(minHeight: 44)
                        .accessibilityIdentifier("growth.form.keepDraft")
                }.padding(20)
            }
            }
        }
        .background(paper).foregroundStyle(ink).tint(green)
        #if os(macOS)
        .frame(width: 560, height: 680)
        #endif
        .presentationDetents([.large]).presentationDragIndicator(.visible)
    }

    private var moveOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let original = draft.original {
                let siblings = original.parentID == nil ? roots : tasks.filter { $0.parentID == original.parentID }.sorted(by: V2GrowthTree.ordered)
                let index = siblings.firstIndex { $0.id == original.id } ?? 0
                HStack {
                    Button("同级向前") { reorder(original, offset: -1) }.disabled(index == 0)
                        .accessibilityIdentifier("growth.move.earlier")
                    Spacer()
                    Button("同级向后") { reorder(original, offset: 1) }.disabled(index == siblings.count - 1)
                        .accessibilityIdentifier("growth.move.later")
                }.frame(minHeight: 44)
                V2TreeDestinationPicker(tasks: tasks, moving: original.id) { parent, newTitle in
                    let result = perform {
                        if let newTitle { return try store.engine.moveGrowthTask(original, toNewRoot: newTitle) }
                        return try store.engine.moveGrowthTask(original, to: parent)
                    }
                    guard result != nil else { return }
                    if let newRoot = V2GrowthTree.path(to: original.id, in: tasks).first { savedRoot = newRoot.id }
                    selectedID = original.id; focusID = nil
                    expanded.formUnion(V2GrowthTree.path(to: original.id, in: tasks).map(\.id))
                    showEditor = false; savedDraft = ""
                }
            }
        }
    }

    private func documentEditor(_ title: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextEditor(text: text).font(.system(size: 17)).scrollContentBackground(.hidden)
                .frame(minHeight: 88).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(ink.opacity(0.09)))
                .accessibilityLabel(title).accessibilityIdentifier(id)
        }
    }

    private func open(_ id: String) { selectedID = id; showDetail = true }
    private func focus(_ id: String) { focusID = id == root?.id ? nil : id; expanded.insert(id) }

    private func begin(_ kind: GrowthDraft.Kind, task: V2Task? = nil) {
        // An unfinished draft is never silently replaced by a different action.
        if !savedDraft.isEmpty { presentEditor(); return }
        var value = GrowthDraft(kind: kind, original: task)
        if kind == .edit, let task { value.document = V2GrowthTaskDraft(title: task.title, note: task.note).document }
        if kind == .six, let ids = task?.growth?.initialTaskIDs {
            value.ids = ids
            value.originals = ids.compactMap { id in tasks.first { $0.id == id } }
            value.documents = ids.map { id in tasks.first { $0.id == id }.map { V2GrowthTaskDraft(title: $0.title, note: $0.note).document } ?? "" }
        }
        draft = value; presentEditor()
    }

    private func presentEditor() {
        #if os(iOS)
        if showDetail { pendingEditor = true; showDetail = false }
        else { showEditor = true }
        #else
        showDetail = false; showEditor = true
        #endif
    }

    private func saveDraft() {
        V2Platform.endEditing()
        let original = draft.original
        let result = perform {
            switch draft.kind {
            case .create:
                return try store.engine.createGrowthTree(goal: .init(document: draft.document), seeds: draft.documents.map { .init(document: $0) }, groups: draft.groups)
            case .edit:
                guard let original else { throw V2GrowthError.changed }
                return try store.engine.editGrowthTask(original, draft: .init(document: draft.document, original: original))
            case .child, .parent:
                guard let original else { throw V2GrowthError.changed }
                return try store.engine.addGrowthTask(to: original, draft: .init(document: draft.document), asParent: draft.kind == .parent, repeatable: draft.repeatable ?? false)
            case .six:
                guard let original else { throw V2GrowthError.changed }
                return try store.engine.saveGrowthSeeds(root: original, originals: draft.originals,
                    orderedDrafts: zip(draft.ids, draft.documents).map { id, document in
                        (id: id, draft: .init(document: document, original: draft.originals.first { $0.id == id }))
                    })
            case .move:
                guard let original else { throw V2GrowthError.changed }
                return try store.engine.moveGrowthTask(original, to: draft.parent)
            }
        }
        guard let result else { return }
        if draft.kind == .create || draft.kind == .parent,
           let newRoot = result.changes.compactMap(\.afterTask).first(where: { $0.parentID == nil && $0.kind == .goal }) {
            savedRoot = newRoot.id; focusID = nil; selectedID = newRoot.id
            // The canvas restores this root's own viewport and expansion state.
        } else if let original {
            selectedID = original.id; expanded.insert(original.id)
            if draft.kind == .move {
                if let newRoot = V2GrowthTree.path(to: original.id, in: tasks).first { savedRoot = newRoot.id }
                focusID = draft.parent == nil ? nil : original.id
                expanded.formUnion(V2GrowthTree.path(to: original.id, in: tasks).map(\.id))
            }
        }
        showEditor = false; savedDraft = ""
    }
    private func reorder(_ original: V2Task, offset: Int) {
        if perform({ try store.engine.reorderGrowthTask(original, offset: offset) }) != nil {
            showEditor = false; savedDraft = ""
        }
    }
    @discardableResult private func perform(_ action: () throws -> V2ScheduleReceipt) -> V2ScheduleReceipt? {
        guard store.canWrite else { issue = "本地数据当前不可写，请先恢复数据。"; return nil }
        do {
            let value = try action()
            issue = nil; receipt = value; message = value.summary
            store.refreshProjection(at: Date()); store.refreshScheduleReminders(value, at: Date()); onChange()
            return value
        } catch {
            issue = (error as? V2GrowthError)?.errorDescription ?? V2ScheduleUIError(underlying: error).localizedDescription
            return nil
        }
    }
    private static let exampleSix = [
        "看懂主旋律曲谱\n认出旋律、节拍和反复记号，能边听边找到对应小节。",
        "慢速完整弹一遍\n允许停顿，先把整首曲子的结构走通。",
        "难段 10 秒弹原速\n选出最难的 10 秒，从慢速逐步接近原速。",
        "双手配合弹顺难段\n让左右手配合稳定，连续弹顺三次。",
        "跟节拍器连贯弹奏\n在舒服的速度下，保持节拍连贯。",
        "录下完整的一遍\n录下整首曲子，留下这次成功的证据。"
    ]
}

private struct GrowthDraft: Codable, Equatable {
    enum Kind: String, Codable {
        case create, edit, child, parent, six, move
        var title: String {
            switch self {
            case .create: "种一棵成长树"
            case .edit: "编辑任务"
            case .child: "长出新分支"
            case .parent: "长成更大的树"
            case .six: "最初六项"
            case .move: "调整位置"
            }
        }
    }
    var kind: Kind = .create
    var original: V2Task?
    var document = ""
    var documents = Array(repeating: "", count: 6)
    var groups: [String] = []
    var originals: [V2Task] = []
    var ids: [String] = []
    var parent: V2Task?
    var selectedParent = false
    var repeatable: Bool?
    var canSave: Bool {
        switch kind {
        case .move: selectedParent
        case .create: !V2GrowthTaskDraft(document: document).title.isEmpty && documents.allSatisfy { !V2GrowthTaskDraft(document: $0).title.isEmpty } && groups.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        case .six: documents.count == 6 && originals.count == 6 && documents.allSatisfy { !V2GrowthTaskDraft(document: $0).title.isEmpty }
        default: !V2GrowthTaskDraft(document: document).title.isEmpty
        }
    }
    mutating func swap(_ a: Int, _ b: Int) {
        guard documents.indices.contains(a), documents.indices.contains(b) else { return }
        documents.swapAt(a, b)
        if ids.count == documents.count { ids.swapAt(a, b) }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
