import Foundation

/// Versioned task metadata. Identity and execution history remain on the existing task.
public struct V2TaskGrowth: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var initialTaskIDs: [String]?
    public var order: Int
    public var colorKey: String
    public var repeatable: Bool
    public var completedActionID: String?

    public init(initialTaskIDs: [String]? = nil, order: Int = 0, colorKey: String, repeatable: Bool = false, completedActionID: String? = nil) {
        self.initialTaskIDs = initialTaskIDs
        self.order = order
        self.colorKey = colorKey
        self.repeatable = repeatable
        self.completedActionID = completedActionID
        version = repeatable || completedActionID != nil ? 2 : 1
    }

    private enum CodingKeys: String, CodingKey { case version, initialTaskIDs, order, colorKey, repeatable, completedActionID }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        initialTaskIDs = try c.decodeIfPresent([String].self, forKey: .initialTaskIDs)
        order = try c.decode(Int.self, forKey: .order)
        colorKey = try c.decode(String.self, forKey: .colorKey)
        repeatable = try c.decodeIfPresent(Bool.self, forKey: .repeatable) ?? false
        completedActionID = try c.decodeIfPresent(String.self, forKey: .completedActionID)
        try validate()
    }

    public func validate() throws {
        guard (1...2).contains(version),
              version == 2 || (!repeatable && completedActionID == nil),
              !repeatable || (completedActionID == nil && initialTaskIDs == nil),
              completedActionID == nil || (!completedActionID!.isEmpty && initialTaskIDs == nil),
              !colorKey.isEmpty, colorKey.count <= 256,
              initialTaskIDs == nil || (initialTaskIDs!.count == 6
                && Set(initialTaskIDs!).count == 6 && initialTaskIDs!.allSatisfy { !$0.isEmpty }) else {
            throw V2GrowthError.invalidMetadata
        }
    }

    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(data: try! encoder.encode(self), encoding: .utf8)!
    }

    public static func decode(_ json: String?) throws -> Self? {
        guard let json else { return nil }
        let value = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
        try value.validate()
        return value
    }
}

public struct V2GrowthExecutionChange: Codable, Equatable, Sendable {
    public var before: V2ExecutionSegment
    public var after: V2ExecutionSegment
    public init(before: V2ExecutionSegment, after: V2ExecutionSegment) {
        self.before = before; self.after = after
    }
}

public struct V2GrowthTaskDraft: Equatable, Sendable {
    public var title: String
    public var note: String
    public init(title: String = "", note: String = "") { self.title = title; self.note = note }
    public init(document: String, original: V2Task? = nil) {
        if let original, document == V2TaskDocumentContent.join(title: original.title, note: original.note) {
            self.init(title: original.title, note: original.note)
        } else {
            let fields = V2TaskDocumentContent.split(document)
            self.init(title: fields.title, note: fields.note)
        }
    }
    public var document: String { V2TaskDocumentContent.join(title: title, note: note) }

    fileprivate func apply(to snapshot: inout V2AppSnapshot, at index: Int, date: Date) throws {
        let changedTitle = title == snapshot.tasks[index].title ? nil : title
        try snapshot.editTaskDocument(at: index, title: changedTitle, note: note, date: date)
    }
}

public enum V2GrowthError: Error, LocalizedError {
    case invalidMetadata, sixRequired, changed, invalidOrder
    public var errorDescription: String? {
        switch self {
        case .invalidMetadata: "成长树数据版本或格式不受支持，请更新客户端。"
        case .sixRequired: "请先写完整六项任务，每项至少需要一个标题。"
        case .changed: "任务已有更新。你的输入仍保留，请重新打开最新任务再修改。"
        case .invalidOrder: "任务顺序已有变化，请重新打开后调整。"
        }
    }
}

public enum V2GrowthTree {
    public static let unclassifiedID = "growth-unclassified"

    public static func looseTasks(in tasks: [V2Task]) -> [V2Task] {
        let parents = Set(tasks.compactMap(\.parentID))
        return tasks.filter {
            $0.status != .archived && $0.parentID == nil && $0.growth == nil
                && $0.kind != .goal && !parents.contains($0.id)
        }
    }

    /// A navigation level, not a flat search across all descendants.
    public static func destinations(in tasks: [V2Task], moving id: String, under parentID: String?) -> [V2Task] {
        let excluded = descendantIDs(of: id, in: tasks).union([id])
        if let parentID, excluded.contains(parentID) { return [] }
        let level = parentID.map { children(of: $0, in: tasks) } ?? roots(in: tasks)
        return level.filter { !excluded.contains($0.id) }
    }

    public static func children(of id: String, in tasks: [V2Task]) -> [V2Task] {
        tasks.filter { $0.parentID == id && $0.status != .archived }.sorted(by: ordered)
    }
    public static func ordered(_ a: V2Task, _ b: V2Task) -> Bool {
        let x = a.growth?.order ?? 0, y = b.growth?.order ?? 0
        if x != y { return x < y }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id < b.id
    }
    public static func roots(in tasks: [V2Task]) -> [V2Task] {
        let active = tasks.filter { $0.status != .archived }
        let ids = Set(active.map(\.id)), parents = Set(active.compactMap(\.parentID))
        return active.filter {
            ($0.parentID == nil || !ids.contains($0.parentID!))
                && ($0.growth != nil || parents.contains($0.id))
        }.sorted(by: ordered)
    }
    public static func path(to id: String, in tasks: [V2Task]) -> [V2Task] {
        let lookup = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [V2Task] = [], next: String? = id, seen = Set<String>()
        while let key = next, seen.insert(key).inserted, let task = lookup[key] {
            result.append(task); next = task.parentID
        }
        return result.reversed()
    }
    public static func descendantIDs(of id: String, in tasks: [V2Task]) -> Set<String> {
        // Older picker data grouped unparented tasks under the empty ID.
        descendantIDs(of: [id], in: tasks, unparentedID: "").subtracting([id])
    }

    static func descendantIDs(of roots: some Collection<String>, in tasks: [V2Task],
                              unparentedID: String? = nil) -> Set<String> {
        guard !roots.isEmpty else { return [] }
        var children: [String: [String]] = [:]
        for task in tasks {
            guard let parentID = task.parentID ?? unparentedID else { continue }
            children[parentID, default: []].append(task.id)
        }
        var pending = roots.flatMap { children[$0] ?? [] }
        var result = Set<String>()
        while let id = pending.popLast() {
            guard result.insert(id).inserted else { continue }
            pending.append(contentsOf: children[id] ?? [])
        }
        return result
    }
}

public extension V2Engine {
    func migrateExplorationQuestionsFromLegacy(_ questions: [V2ExplorationQuestion]) throws {
        guard !snapshot.explorationLegacyMigrationCompleted else { return }
        try commit(modules: ["core.tasks"], commandID: "core.tasks.exploration.save") { next in
            var byID = Dictionary(uniqueKeysWithValues: next.explorationQuestions.map { ($0.id, $0) })
            for question in questions {
                if let current = byID[question.id], current.updatedAt >= question.updatedAt { continue }
                byID[question.id] = question
            }
            next.explorationQuestions = byID.values.sorted { $0.id < $1.id }
            next.explorationLegacyMigrationCompleted = true
        }
    }

    func saveExplorationQuestion(_ question: V2ExplorationQuestion) throws {
        guard !question.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw V2ExplorationStoreError.invalidDocument
        }
        try commit(modules: ["core.tasks"], commandID: "core.tasks.exploration.save") { next in
            if let index = next.explorationQuestions.firstIndex(where: { $0.id == question.id }) {
                var updated = question
                if updated.treeRootID == nil { updated.treeRootID = next.explorationQuestions[index].treeRootID }
                next.explorationQuestions[index] = updated
            } else {
                next.explorationQuestions.append(question)
            }
            next.explorationQuestions.sort { $0.id < $1.id }
        }
    }

    @discardableResult
    func createGrowthTreeFromExploration(questionID: String, goal: V2GrowthTaskDraft,
                                         seeds: [V2GrowthTaskDraft], rootID: String,
                                         seedIDs: [String], at date: Date = Date()) throws -> String {
        let title = goal.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, seeds.count == 6,
              seeds.allSatisfy({ !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              seedIDs.count == 6, Set([rootID] + seedIDs).count == 7 else {
            throw V2GrowthError.sixRequired
        }

        return try commit(modules: ["core.tasks"], commandID: "core.tasks.exploration.convert") { next in
            guard let questionIndex = next.explorationQuestions.firstIndex(where: { $0.id == questionID }) else {
                throw V2ExplorationStoreError.questionNotFound(questionID)
            }
            let question = next.explorationQuestions[questionIndex]
            if let linkedRootID = question.treeRootID {
                guard let linkedRoot = next.tasks.first(where: { $0.id == linkedRootID && $0.status != .archived }) else {
                    throw V2ExplorationStoreError.linkedTreeUnavailable(linkedRootID)
                }
                return linkedRoot.id
            }

            if let existingRoot = next.tasks.first(where: { $0.id == rootID }) {
                let existingSeeds = seedIDs.compactMap { id in next.tasks.first { $0.id == id } }
                guard existingRoot.status != .archived, existingRoot.kind == .goal,
                      existingRoot.parentID == nil, existingRoot.title == title,
                      existingRoot.growth?.initialTaskIDs == seedIDs, existingSeeds.count == 6,
                      zip(existingSeeds, seeds).allSatisfy({ pair in
                          pair.0.parentID == rootID && pair.0.kind == .commitment
                              && pair.0.title == pair.1.title.trimmingCharacters(in: .whitespacesAndNewlines)
                      }) else {
                    throw V2ExplorationStoreError.linkedTreeUnavailable(rootID)
                }
                next.explorationQuestions[questionIndex].treeRootID = rootID
                next.explorationQuestions[questionIndex].updatedAt = date
                return rootID
            }

            let staged = V2Engine(snapshot: next, reconcileExecutions: false)
            try staged.createGrowthTree(goal: goal, seeds: seeds, rootID: rootID, seedIDs: seedIDs, at: date)
            next.tasks = staged.snapshot.tasks
            next.explorationQuestions[questionIndex].treeRootID = rootID
            next.explorationQuestions[questionIndex].updatedAt = date
            return rootID
        }
    }

    /// Explicit, undoable collection; opening a picker never mutates task data.
    @discardableResult
    func collectLooseGrowthTasks(at date: Date = Date()) throws -> V2ScheduleReceipt {
        try growthChange("已收纳散任务至未分类", at: date) { next in
            let ids = Set(V2GrowthTree.looseTasks(in: next.tasks).map(\.id))
            guard !ids.isEmpty else { return }
            let rootID = V2GrowthTree.unclassifiedID
            if let existing = next.tasks.first(where: { $0.id == rootID }) {
                guard existing.status != .archived, existing.parentID == nil, existing.growth != nil else {
                    throw V2EngineError.invalidScheduleOperation("未分类树已移动或归档，请先恢复它的位置。")
                }
            } else {
                next.tasks.append(.init(id: rootID, title: "未分类", kind: .goal,
                    createdAt: date, updatedAt: date, growth: .init(colorKey: rootID)))
            }
            for index in next.tasks.indices where ids.contains(next.tasks[index].id) {
                // Grouping preserves each task's context, status and execution facts.
                next.tasks[index].parentID = rootID
                next.tasks[index].updatedAt = date
            }
        }
    }

    @discardableResult
    func moveGrowthTask(_ original: V2Task, toNewRoot title: String, at date: Date = Date()) throws -> V2ScheduleReceipt {
        try growthChange("已新建树并移入", expected: [original], at: date) { next in
            let id = UUID().uuidString
            let root = V2Task(id: id, contextID: original.contextID, title: try Self.growthTitle(title), kind: .goal,
                createdAt: date, updatedAt: date, growth: .init(colorKey: id))
            next.tasks.append(root)
            let staged = V2Engine(snapshot: next, reconcileExecutions: false)
            try staged.moveGrowthTask(original, to: root, at: date)
            next.tasks = staged.snapshot.tasks
        }
    }

    @discardableResult
    func createGrowthTree(
        goal: V2GrowthTaskDraft,
        seeds: [V2GrowthTaskDraft],
        groups: [String] = [],
        rootID: String? = nil,
        seedIDs: [String]? = nil,
        at date: Date = Date()
    ) throws -> V2ScheduleReceipt {
        guard seeds.count == 6, seeds.allSatisfy({ !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw V2GrowthError.sixRequired
        }
        let resolvedRootID = rootID ?? UUID().uuidString
        let resolvedSeedIDs = seedIDs ?? seeds.map { _ in UUID().uuidString }
        let stableIDs = Set([resolvedRootID] + resolvedSeedIDs)
        guard resolvedSeedIDs.count == seeds.count,
              stableIDs.count == seeds.count + 1,
              !snapshot.tasks.contains(where: { stableIDs.contains($0.id) }) else {
            throw V2GrowthError.invalidOrder
        }
        return try growthChange("种下成长树", at: date) { next in
            let ids = resolvedSeedIDs
            guard groups.isEmpty || groups.count == 3 else { throw V2GrowthError.invalidOrder }
            let groupIDs = groups.map { _ in UUID().uuidString }
            let root = V2Task(id: resolvedRootID, title: try Self.growthTitle(goal.title), note: goal.note, kind: .goal,
                createdAt: date, updatedAt: date, growth: .init(initialTaskIDs: ids, colorKey: resolvedRootID))
            next.tasks.append(root)
            for (index, title) in groups.enumerated() {
                next.tasks.append(.init(id: groupIDs[index], parentID: resolvedRootID, title: try Self.growthTitle(title), kind: .goal,
                    createdAt: date, updatedAt: date, growth: .init(order: index, colorKey: groupIDs[index])))
            }
            for (index, draft) in seeds.enumerated() {
                let parentID = groupIDs.isEmpty ? resolvedRootID : groupIDs[index / 2]
                next.tasks.append(.init(id: ids[index], parentID: parentID, title: try Self.growthTitle(draft.title), note: draft.note,
                    kind: .commitment, createdAt: date, updatedAt: date,
                    growth: .init(order: index, colorKey: groupIDs.isEmpty ? ids[index] : parentID)))
            }
        }
    }

    @discardableResult
    func addGrowthTask(to original: V2Task, draft: V2GrowthTaskDraft, asParent: Bool = false, repeatable: Bool = false, at date: Date = Date()) throws -> V2ScheduleReceipt {
        guard original.growth?.completedActionID == nil, original.growth?.repeatable != true,
              !asParent || !repeatable else {
            throw V2EngineError.invalidScheduleOperation("重复枝条只通过完成长出叶子，请在所属方向新增任务。")
        }
        return try growthChange(asParent ? "长成更大的树" : "长出新分支", expected: [original], at: date) { next in
            let id = UUID().uuidString
            let siblings = V2GrowthTree.children(of: original.id, in: next.tasks)
            let task = V2Task(id: id, contextID: original.contextID, parentID: asParent ? original.parentID : original.id,
                title: try Self.growthTitle(draft.title), note: draft.note, kind: asParent ? .goal : .commitment,
                createdAt: date, updatedAt: date,
                growth: .init(order: asParent ? (original.growth?.order ?? 0) : (siblings.map { $0.growth?.order ?? 0 }.max() ?? -1) + 1,
                    colorKey: asParent ? id : (original.growth?.colorKey ?? original.id), repeatable: repeatable))
            next.tasks.append(task)
            if asParent, let index = next.tasks.firstIndex(where: { $0.id == original.id }) {
                next.tasks[index].parentID = id
                next.tasks[index].updatedAt = date
            }
        }
    }

    @discardableResult
    func editGrowthTask(_ original: V2Task, draft: V2GrowthTaskDraft, at date: Date = Date()) throws -> V2ScheduleReceipt {
        try growthChange("保存任务", expected: [original], at: date) { next in
            let index = next.tasks.firstIndex { $0.id == original.id }!
            try draft.apply(to: &next, at: index, date: date)
        }
    }

    @discardableResult
    func saveGrowthSeeds(root: V2Task, originals: [V2Task], orderedDrafts: [(id: String, draft: V2GrowthTaskDraft)], at date: Date = Date()) throws -> V2ScheduleReceipt {
        guard let ids = root.growth?.initialTaskIDs, orderedDrafts.count == 6,
              Set(orderedDrafts.map(\.id)) == Set(ids), Set(originals.map(\.id)) == Set(ids) else { throw V2GrowthError.invalidOrder }
        return try growthChange("调整最初六项", expected: [root] + originals, at: date) { next in
            let rootIndex = next.tasks.firstIndex { $0.id == root.id }!
            let order = orderedDrafts.map(\.id)
            if order != ids {
                next.tasks[rootIndex].growth?.initialTaskIDs = order
                next.tasks[rootIndex].updatedAt = date
            }
            for item in orderedDrafts {
                let index = next.tasks.firstIndex { $0.id == item.id }!
                try item.draft.apply(to: &next, at: index, date: date)
            }
        }
    }

    @discardableResult
    func moveGrowthTask(_ original: V2Task, to parent: V2Task?, at date: Date = Date()) throws -> V2ScheduleReceipt {
        try growthChange("移动整枝", expected: [original] + (parent.map { [$0] } ?? []), at: date) { next in
            let staged = V2Engine(snapshot: next, reconcileExecutions: false)
            let context = parent?.contextID ?? (parent == nil ? original.contextID : nil)
            _ = try staged.applyScheduleProposal(.init(summary: "移动整枝", operations: [
                .init(kind: .updateTask, targetID: original.id, parentID: parent?.id, contextID: context,
                    clearParent: parent == nil, clearContext: context == nil)
            ]), requestID: UUID().uuidString, at: date)
            next.tasks = staged.snapshot.tasks
            let index = next.tasks.firstIndex { $0.id == original.id }!
            var growth = original.growth ?? .init(colorKey: original.id)
            growth.order = (next.tasks.filter { $0.parentID == parent?.id && $0.id != original.id }
                .map { $0.growth?.order ?? 0 }.max() ?? -1) + 1
            next.tasks[index].growth = growth
        }
    }

    @discardableResult
    func reorderGrowthTask(_ original: V2Task, offset: Int, at date: Date = Date()) throws -> V2ScheduleReceipt {
        try growthChange("调整枝条顺序", expected: [original], at: date) { next in
            var siblings = original.parentID == nil ? V2GrowthTree.roots(in: next.tasks)
                : next.tasks.filter { $0.parentID == original.parentID && $0.status != .archived }.sorted(by: V2GrowthTree.ordered)
            guard let index = siblings.firstIndex(where: { $0.id == original.id }), siblings.indices.contains(index + offset), abs(offset) == 1 else { throw V2GrowthError.invalidOrder }
            siblings.swapAt(index, index + offset)
            for (order, task) in siblings.enumerated() {
                let i = next.tasks.firstIndex { $0.id == task.id }!
                var growth = task.growth ?? .init(colorKey: task.id)
                growth.order = order
                next.tasks[i].growth = growth; next.tasks[i].updatedAt = date
            }
        }
    }

    @discardableResult
    func setGrowthTaskCompletion(_ original: V2Task, completed: Bool, at date: Date = Date(), calendar: Calendar = .current) throws -> V2ScheduleReceipt {
        let version = revision
        // Refuse ambiguous history before resolving a daily plan or building today's unique-key indexes.
        let positions = schedulePositions
        guard positions.tasks.count == snapshot.tasks.count,
              positions.plans.count == snapshot.planItems.count,
              hasUniqueExecutionIDs() else {
            throw V2EngineError.invalidScheduleOperation("任务、计划或计时记录存在重复标识，未更改完成状态。")
        }
        if let plan = try resolvedDailyPlan(taskID: original.id, at: date) {
            return try setDailyPlanStatus(planItemID: plan.id, status: completed ? .completed : .planned, at: date)
        }
        guard let taskIndex = positions.tasks[original.id],
              snapshot.tasks[taskIndex] == original, original.status != .archived else { throw V2GrowthError.changed }
        guard original.growth?.completedActionID == nil else {
            throw V2EngineError.invalidScheduleOperation("叶子记录一次真实完成；误点请撤销该次操作。")
        }
        let repeating = original.growth?.repeatable == true
        guard !repeating || completed else {
            throw V2EngineError.invalidScheduleOperation("重复枝条一直可以继续做，无需恢复未完成。")
        }
        let prefix = "task-completion:\(original.id):\(completed):"
        let plans = planIndices(forTaskID: original.id).filter {
            snapshot.planItems[$0].status != .canceled && calendar.isDate(snapshot.planItems[$0].date, inSameDayAs: date)
        }
        // Only a possible no-op needs to check whether an active session still needs closing.
        let unchanged = original.status == (completed ? .done : .notStarted)
            && (completed ? original.completedAt != nil : original.completedAt == nil)
            && plans.allSatisfy { snapshot.planItems[$0].status == (completed ? .completed : .planned) }
            && !todaySnapshot(date: date, now: date, calendar: calendar).sessions.contains { $0.taskID == original.id }
        if unchanged,
           let existing = snapshot.scheduleReceipts.last(where: { $0.requestID.hasPrefix(prefix) && $0.undoneAt == nil && $0.changes.isEmpty }) {
            return existing
        }
        let summary = repeating ? "完成一次，长出一片叶子" : (completed ? "完成任务" : "恢复未完成")
        return try commitEdits(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next, edits in
            guard self.revision == version else { throw V2GrowthError.changed }
            if unchanged {
                return try Self.recordGrowthChange(in: &next, summary: summary, requestPrefix: prefix, at: date,
                                                   changes: [], executions: [])
            }
            // Resolve the task and its timers once. An ordinary plan only changes status.
            // An imported occurrence without a rule still uses the daily-plan command.
            var input = V2AppSnapshot.empty
            input.tasks = [original]
            input.planItems = plans.compactMap { next.planItems[$0].dailyOccurrence == nil ? nil : next.planItems[$0] }
            let imported = Set(input.planItems.map(\.id))
            let indices = self.completionRows(taskID: original.id, imported: imported)
            input.executionSegments = indices.map { next.executionSegments[$0] }
            let staged = V2Engine(snapshot: input, reconcileExecutions: false)
            if completed {
                try staged.completeTodayItem(planItemID: nil, taskID: original.id, at: date, finishExecution: true)
                for plan in input.planItems {
                    try staged.completeTodayItem(planItemID: plan.id, taskID: original.id, at: date, finishExecution: false)
                }
            } else {
                try staged.restoreTodayItem(planItemID: nil, taskID: original.id, at: date)
            }
            var updated = staged.snapshot.tasks[0]
            var executions: [V2GrowthExecutionChange] = []
            // Synced closed segments are immutable facts. Only close currently open
            // segments; a paused session gets a zero-duration terminal marker instead.
            if completed {
                let result = staged.snapshot.executionSegments
                for (i, position) in indices.enumerated() where input.executionSegments[i].endAt == nil && result[i].endAt != nil {
                    executions.append(.init(before: input.executionSegments[i], after: result[i]))
                    edits.executions.update(&next.executionSegments, at: position) { $0 = result[i] }
                    input.executionSegments[i] = result[i]
                }
                if result.count > indices.count {
                    let markers = result.dropFirst(indices.count)
                    next.executionSegments.append(contentsOf: markers)
                    input.executionSegments.append(contentsOf: markers)
                }
                let sessions = Dictionary(grouping: input.executionSegments.filter { $0.taskID == original.id }, by: \.logicalSessionID)
                for (sessionID, segments) in sessions {
                    guard let latest = segments.max(by: V2ExecutionSegment.precedes), latest.endReason == .paused else { continue }
                    guard date >= (latest.endAt ?? latest.startAt) else { throw V2EngineError.invalidSegmentEnd }
                    next.executionSegments.append(.init(id: UUID().uuidString, sessionID: sessionID,
                        taskID: original.id, titleSnapshot: latest.titleSnapshot, startAt: date, endAt: date,
                        endReason: .stopped, source: latest.source, createdFromPlanItemID: latest.createdFromPlanItemID))
                }
            }
            if repeating {
                updated.status = .notStarted
                updated.completedAt = nil
            }
            // IDs are unique, the revision still matches, and only the following
            // positions can change. Build the receipt in the original array order.
            var changes: [V2ScheduleChange] = []
            if updated != original {
                edits.tasks.update(&next.tasks, at: taskIndex) { $0 = updated }
                changes.append(.init(taskID: original.id, before: original, after: updated))
            }
            if repeating {
                let leaves = next.tasks.filter { $0.growth?.completedActionID == original.id }
                let leaf = V2Task(id: UUID().uuidString, contextID: original.contextID, parentID: original.id,
                    title: original.title, note: original.note, kind: .commitment, status: .done,
                    createdAt: date, updatedAt: date, completedAt: date,
                    growth: .init(order: (leaves.map { $0.growth?.order ?? 0 }.max() ?? -1) + 1,
                        colorKey: original.growth?.colorKey ?? original.id, completedActionID: original.id))
                edits.tasks.append(leaf, to: &next.tasks)
                changes.append(.init(taskID: leaf.id, before: nil, after: leaf))
            }
            let status: V2PlanItem.Status = completed && !repeating ? .completed : .planned
            for index in plans where next.planItems[index].status != status {
                let before = next.planItems[index]
                edits.plans.update(&next.planItems, at: index) { $0.status = status }
                changes.append(.init(planItemID: before.id, before: before, after: next.planItems[index]))
            }
            return try Self.recordGrowthChange(in: &next, summary: summary, requestPrefix: prefix, at: date,
                                               changes: changes, executions: executions)
        }
    }

    /// One explicit, idempotent batch; all existing task identities and histories stay intact.
    @discardableResult
    func addRepeatableGrowthActions(_ additions: [(root: V2Task, drafts: [V2GrowthTaskDraft])],
                                    requestID: String, at date: Date = Date()) throws -> V2ScheduleReceipt {
        let prefix = "growth-repeat-batch:" + requestID + ":"
        if let receipt = snapshot.scheduleReceipts.first(where: { $0.requestID.hasPrefix(prefix) }) { return receipt }
        return try growthChange("已添加可重复的小行动", expected: additions.map(\.root), at: date, requestPrefix: prefix) { next in
            let staged = V2Engine(snapshot: next, reconcileExecutions: false)
            for addition in additions {
                for draft in addition.drafts {
                    try staged.addGrowthTask(to: addition.root, draft: draft, repeatable: true, at: date)
                }
            }
            next.tasks = staged.snapshot.tasks
        }
    }
}

private extension V2Engine {
    static func growthTitle(_ text: String) throws -> String {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw V2EngineError.blankTitle }
        return title
    }
    func growthChange(_ summary: String, expected: [V2Task] = [], at date: Date, requestPrefix: String = "growth:",
                      _ mutation: (inout V2AppSnapshot) throws -> Void) throws -> V2ScheduleReceipt {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { next in
            let oldTasks = next.tasks.firstValuesByID
            for task in expected {
                guard task.status != .archived, oldTasks[task.id] == task else { throw V2GrowthError.changed }
            }
            let before = next
            try mutation(&next)
            var changes: [V2ScheduleChange] = next.tasks.compactMap { task in
                let old = oldTasks[task.id]
                return old == task ? nil : .init(taskID: task.id, before: old, after: task)
            }
            if before.planItems != next.planItems || Set(before.planItems.lazy.map(\.id)).count != before.planItems.count {
                let oldPlans = before.planItems.firstValuesByID
                changes += next.planItems.compactMap { plan in
                    let old = oldPlans[plan.id]
                    return old == plan ? nil : .init(planItemID: plan.id, before: old, after: plan)
                }
            }
            let executions = Self.executionChanges(from: before.executionSegments, to: next.executionSegments)
            return try Self.recordGrowthChange(in: &next, summary: summary, requestPrefix: requestPrefix, at: date,
                                               changes: changes, executions: executions)
        }
    }

    static func recordGrowthChange(in next: inout V2AppSnapshot, summary: String, requestPrefix: String, at date: Date,
                                   changes: [V2ScheduleChange], executions: [V2GrowthExecutionChange]) throws -> V2ScheduleReceipt {
        for i in next.tasks.indices { try next.tasks[i].growth?.validate() }
        var changes = changes
        let editedExecutionTaskIDs = Set(executions.compactMap { $0.before.taskID })
        for index in changes.indices where changes[index].beforeTask?.status == .active
            && editedExecutionTaskIDs.contains(changes[index].entityID) {
            // Undo returns to a paused task. Time recorded before completion remains final.
            changes[index].beforeTask?.status = .paused
        }
        let id = UUID().uuidString
        let receipt = V2ScheduleReceipt(id: id, requestID: requestPrefix + id, summary: summary, changes: changes,
            createdAt: date, executionChanges: executions.isEmpty ? nil : executions)
        next.scheduleReceipts.append(receipt)
        return receipt
    }
}
