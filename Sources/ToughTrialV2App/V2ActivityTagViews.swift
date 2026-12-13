import SwiftUI
import ToughTrialV2Core

struct V2ActivityTagPicker: View {
    @ObservedObject var store: V2AppStore
    let taskID: String
    var beforeChange: () -> Bool = { true }
    @State private var issue: String?
    @State private var showManager = false
    @State private var suggestionTask: V2Task?
    private var task: V2Task? { store.engine.snapshot.tasks.first { $0.id == taskID } }
    var body: some View {
        if let task {
            VStack(alignment: .leading, spacing: 8) {
                Menu {
                    Button("待分类") { assign(nil, task: task) }
                    #if os(iOS)
                    let active = store.engine.snapshot.activityTags.filter { !$0.archived }
                    ForEach(Array(Set(active.map(\.group))).sorted(), id: \.self) { group in
                        Menu(group) {
                            ForEach(active.filter { $0.group == group }) { tag in
                                Button(tag.name) { assign(tag.id, task: task) }
                            }
                        }
                    }
                    #else
                    ForEach(store.engine.snapshot.activityTags.filter { !$0.archived }) { tag in
                        Button(tag.name) { assign(tag.id, task: task) }
                    }
                    #endif
                    Divider()
                    if !V2ReleaseScope.isAppStore {
                        Button("AI 重新分类") { if beforeChange() { store.activityClassifier.start(ids: [taskID]) } }
                    }
                    Button("管理活动标签") { showManager = true }
                } label: {
                    Label(store.engine.snapshot.activityTags.first { $0.id == task.activityTag?.tagID }?.name ?? "活动标签 · 待分类", systemImage: "tag")
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("activityTag.picker.\(taskID)").disabled(!store.canWrite)
                if task.activityTag == nil && !V2ReleaseScope.isAppStore { V2ActivityClassificationStatus(model: store.activityClassifier) }
                if let suggestion = task.activityTagSuggestion, suggestion.status == .pending {
                    Button("建议新增：\(suggestion.name)") { suggestionTask = task }
                        .accessibilityIdentifier("activityTag.suggestion.\(taskID)")
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(.red) }
            }
            .sheet(isPresented: $showManager) { V2ActivityTagManager(store: store, model: store.activityClassifier) }
            .sheet(item: $suggestionTask) { task in V2ActivityTagEditor(store: store, suggestionTask: task) }
        }
    }
    private func assign(_ id: String?, task: V2Task) {
        guard beforeChange() else { return }
        do {
            // Saving an editor may update the task. Read the committed version only after save.
            guard let latest = store.engine.snapshot.tasks.first(where: { $0.id == taskID }) else { return }
            _ = try store.engine.setTaskActivityTag(taskID: taskID, tagID: id, expectedTask: latest)
            store.refreshProjection(at: Date()); issue = nil
        } catch { issue = error.localizedDescription }
    }
}

struct V2ActivityTagFilter: View {
    @ObservedObject var store: V2AppStore
    @Binding var selection: String
    @State private var showManager = false
    var body: some View {
        HStack {
            Picker("活动标签", selection: $selection) {
                Text("全部活动").tag("")
                Text("待分类").tag("__pending")
                ForEach(store.engine.snapshot.activityTags) { tag in
                    Text(tag.name + (tag.archived ? " · 已停用" : "")).tag(tag.id)
                }
            }.pickerStyle(.menu).accessibilityIdentifier("activityTag.filter")
            Spacer()
            Button("标签管理", systemImage: "tag") { showManager = true }
                .accessibilityIdentifier("activityTag.manage")
        }.sheet(isPresented: $showManager) { V2ActivityTagManager(store: store, model: store.activityClassifier) }
    }
    static func matches(_ task: V2Task, selection: String) -> Bool {
        selection.isEmpty || (selection == "__pending" ? task.activityTag == nil : task.activityTag?.tagID == selection)
    }
}

struct V2ActivityTagManager: View {
    @ObservedObject var store: V2AppStore
    @ObservedObject var model: V2ActivityClassificationModel
    @Environment(\.dismiss) private var dismiss
    @State private var showNew = false
    @State private var editing: V2ActivityTag?
    @State private var suggestionTask: V2Task?
    @State private var confirmAll = false
    private var pending: [V2Task] {
        var names = Set<String>()
        return store.engine.snapshot.tasks.filter { task in
            guard let s = task.activityTagSuggestion, s.status == .pending else { return false }
            return names.insert(V2ActivityTag.normalizedName(s.name)).inserted
        }
    }
    var body: some View {
        NavigationStack {
            List {
                if !V2ReleaseScope.isAppStore {
                Section("自动分类") {
                    Text("新任务保存后自动分类。任务内容及父目标会发送到你已配置的 AI 服务。")
                        .font(.footnote).foregroundStyle(.secondary)
                    let tasks = store.engine.snapshot.tasks
                    Text("已分类 \(tasks.filter { $0.activityTag != nil }.count) · 待分类 \(tasks.filter { $0.activityTag == nil }.count)")
                    if model.automaticPendingCount > 0 {
                        Button("重试新任务分类 · \(model.automaticPendingCount) 项") { model.resumeAutomatic() }
                            .disabled(model.isRunning)
                    }
                    if model.isRunning && model.batch == nil {
                        Button("暂停分类") { model.cancel() }.accessibilityIdentifier("activityTag.cancel")
                    }
                    if !model.history.isEmpty {
                        Menu("历史分类批次") {
                            ForEach(model.history) { batch in
                                Button("\(batch.processed.count)/\(batch.ids.count) 项 · \(batch.id.prefix(6))") { model.selectBatch(batch.id) }
                            }
                        }
                    }
                    if let batch = model.batch {
                        Text("本批已处理 \(batch.processed.count)/\(batch.ids.count) · 失败 \(batch.failures.count)")
                            .accessibilityIdentifier("activityTag.progress")
                        if model.isRunning {
                            Button("暂停分类") { model.cancel() }.accessibilityIdentifier("activityTag.cancel")
                        } else if batch.processed.count < batch.ids.count {
                            Button("继续未完成项") { model.resume() }.accessibilityIdentifier("activityTag.resume")
                        }
                        if !batch.receipts.isEmpty {
                            Button("撤销本批标签变更") { model.undoBatch() }.accessibilityIdentifier("activityTag.undoBatch")
                        }
                        ForEach(batch.failures.keys.sorted(), id: \.self) { id in
                            Text((tasks.first { $0.id == id }?.title ?? "任务") + "：" + (batch.failures[id] ?? "待重试"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("全部重新分类（含完成与归档任务）") { confirmAll = true }
                        .disabled(model.isRunning || !store.canWrite || tasks.isEmpty)
                        .accessibilityIdentifier("activityTag.reclassifyAll")
                    if let message = model.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
                }
                if !pending.isEmpty {
                    Section("新标签建议") {
                        ForEach(pending) { task in
                            Button {
                                suggestionTask = task
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(task.activityTagSuggestion?.name ?? "")
                                    Text(task.activityTagSuggestion?.reason ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("标签目录") {
                    ForEach(store.engine.snapshot.activityTags) { tag in
                        Button { editing = tag } label: {
                            HStack {
                                VStack(alignment: .leading) { Text(tag.name); Text(tag.group).font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                if tag.archived { Text("已停用").foregroundStyle(.secondary) }
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("新增标签", systemImage: "plus") { showNew = true }.accessibilityIdentifier("activityTag.new")
                }
            }
            .navigationTitle("活动标签")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(isPresented: $showNew) { V2ActivityTagEditor(store: store) }
            .sheet(item: $editing) { V2ActivityTagEditor(store: store, original: $0) }
            .sheet(item: $suggestionTask) { V2ActivityTagEditor(store: store, suggestionTask: $0) }
            .confirmationDialog("重新评估全部任务的活动标签？", isPresented: $confirmAll) {
                Button("开始重新分类") { model.startAll() }
                Button("取消", role: .cancel) { }
            } message: { Text("包含已完成及归档任务，只修改活动标签。已有手动标签也会重新评估，成功结果可撤销。") }
        }
        #if os(macOS)
        .frame(minWidth: 580, minHeight: 580)
        #endif
    }
}

struct V2ActivityTagEditor: View {
    @ObservedObject var store: V2AppStore
    var original: V2ActivityTag?
    var suggestionTask: V2Task?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var group = ""
    @State private var explanation = ""
    @State private var archived = false
    @State private var revision = ""
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            Form {
                if let suggestion = suggestionTask?.activityTagSuggestion {
                    Text(suggestion.reason).foregroundStyle(.secondary)
                    Text("可以改名后接受，或返回任务选择已有标签。") .font(.footnote)
                }
                TextField("名称", text: $name).accessibilityIdentifier("activityTag.name")
                TextField("分组", text: $group).accessibilityIdentifier("activityTag.group")
                TextField("说明", text: $explanation, axis: .vertical)
                if original != nil { Toggle("停用（保留历史统计）", isOn: $archived) }
                if let issue { Text(issue).foregroundStyle(.red) }
                if let task = suggestionTask, let suggestion = task.activityTagSuggestion {
                    Button("忽略这条建议") {
                        do {
                            _ = try store.engine.ignoreActivityTagSuggestion(taskID: task.id, expectedInputFingerprint: suggestion.taskFingerprint,
                                expectedSuggestion: suggestion)
                            store.refreshProjection(at: Date()); dismiss()
                        } catch { issue = error.localizedDescription }
                    }.accessibilityIdentifier("activityTag.ignore")
                }
            }
            .navigationTitle(suggestionTask != nil ? "确认新标签" : original == nil ? "新增活动标签" : "编辑活动标签")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.canWrite)
                        .accessibilityIdentifier("activityTag.save")
                }
            }
        }.onAppear {
            name = original?.name ?? suggestionTask?.activityTagSuggestion?.name ?? ""
            group = original?.group ?? suggestionTask?.activityTagSuggestion?.group ?? ""
            explanation = original?.description ?? suggestionTask?.activityTagSuggestion?.reason ?? ""
            archived = original?.archived ?? false; revision = store.engine.snapshot.activityTagCatalogRevision
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 340)
        #endif
    }
    private func save() {
        do {
            if let task = suggestionTask, let suggestion = task.activityTagSuggestion {
                _ = try store.engine.acceptActivityTagSuggestion(taskID: task.id, expectedInputFingerprint: suggestion.taskFingerprint,
                    expectedCatalogRevision: revision, name: name, group: group, description: explanation)
            } else if let original {
                _ = try store.engine.updateActivityTag(id: original.id, name: name, group: group, description: explanation,
                    archived: archived, expectedCatalogRevision: revision)
            } else {
                _ = try store.engine.createActivityTag(name: name, group: group, description: explanation, expectedCatalogRevision: revision)
            }
            store.refreshProjection(at: Date()); dismiss()
        } catch { issue = error.localizedDescription }
    }
}

private struct V2ActivityClassificationStatus: View {
    @ObservedObject var model: V2ActivityClassificationModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.isRunning { Text("分类队列正在处理…").font(.caption).foregroundStyle(.secondary) }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if model.automaticPendingCount > 0 && !model.isRunning {
                Button("继续自动分类") { model.resumeAutomatic() }.font(.caption)
            }
        }
    }
}
