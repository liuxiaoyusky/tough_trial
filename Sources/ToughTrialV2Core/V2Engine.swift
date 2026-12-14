import Foundation

public enum V2EngineError: Error, Equatable, Sendable {
    case blankTitle
    case contextNotFound(String)
    case taskNotFound(String)
    case parentContextMismatch
    case taskHierarchyCycle
    case taskArchived(String)
    case taskCompleted(String)
    case taskAlreadyRunning(String)
    case multipleRunningExecutions
    case taskNotPaused(String)
    case segmentNotFound(String)
    case segmentAlreadyClosed(String)
    case invalidSegmentEnd
    case planDraftNotFound(String)
    case planDraftNotEditable(String)
    case unsupportedPlanMode(V2PlanDraftRecord.Mode)
    case invalidPlanDraft(String)
    case duplicateProposalID(String)
    case invalidPlanTimeRange(String)
    case planItemNotFound(String)
    case planExecutionMismatch(String)
    case recallEntryNotFound(String)
    case blankRecallText
    case invalidScheduleRequestID
    case invalidScheduleOperation(String)
    case duplicateScheduleLocalID(String)
    case scheduleTooManyOperations(Int)
    case scheduleReceiptNotFound(String)
    case scheduleReceiptAlreadyUndone(String)
    case scheduleReceiptConflict(String)
    case scheduleReceiptDanglingReference(String)
    case staleScheduleProposal(String)
}

public final class V2Engine {
    public private(set) var snapshot: V2AppSnapshot

    private func saveAndPublish(
        _ next: V2AppSnapshot, tasksOrPlansChanged: Bool, prepared: V2SnapshotImage? = nil,
        edits: V2SnapshotEdits? = nil
    ) throws {
        let priorImage = savedFile?.image
        try save(next, prepared: prepared, edits: edits)
        revision &+= 1
        // A sync can replace only the baseline. Its result is independent of workspaceRevision.
        scheduleChanges = nil
        if captureSummary != nil && !next.sharesCaptureSyncInputs(with: snapshot) { captureSummary = nil }
        // Retain offsets only. Titles, times and completion states come from the new rows.
        let samePlanRows: Bool
        if snapshot.planItems.sharesStorage(with: next.planItems) {
            samePlanRows = true
        } else if let priorImage, let current = savedFile?.image,
                  priorImage.snapshot.planItems.sharesStorage(with: snapshot.planItems),
                  current.snapshot.planItems.sharesStorage(with: next.planItems) {
            samePlanRows = current.hasSamePlanSelection(as: priorImage)
        } else {
            samePlanRows = false
        }
        if !samePlanRows {
            plansByTask = nil
            dayPlans = nil
            dailyTaskPlans = nil
        }
        if tasksOrPlansChanged {
            let sameTaskIDs: Bool
            if let priorImage, let current = savedFile?.image,
               priorImage.snapshot.tasks.sharesStorage(with: snapshot.tasks),
               current.snapshot.tasks.sharesStorage(with: next.tasks) {
                sameTaskIDs = current.hasSameTaskIDs(as: priorImage)
            } else {
                sameTaskIDs = snapshot.tasks.sameOrderedIDs(as: next.tasks, idAt: { $0[$1].id })
            }
            if !sameTaskIDs {
                taskIdentityRevision &+= 1
                positions = nil
            } else if !samePlanRows, positions != nil, !snapshot.planItems.sameOrderedIDs(as: next.planItems, idAt: { $0[$1].id }) {
                positions = nil
            }
        }
        // Receipts, outbox acknowledgements and sync bookkeeping are commits,
        // but they do not change the task, timer or schedule projection.
        // Stopping the current timer usually changes the final segment.
        let executionChanged = snapshot.executionSegments.last != next.executionSegments.last
            || snapshot.executionSegments != next.executionSegments
        if positions == nil || !samePlanRows || executionChanged {
            undoLinksValidated = false
        }
        if executionChanged {
            dayExecutions = nil
            uniqueExecutionIDs = nil
        }
        let workspaceChanged = executionChanged || tasksOrPlansChanged || snapshot.recurringRules != next.recurringRules
            || snapshot.taskContexts != next.taskContexts || snapshot.planDrafts != next.planDrafts
            || snapshot.activityTags != next.activityTags || snapshot.explorationQuestions != next.explorationQuestions
            || snapshot.explorationLegacyMigrationCompleted != next.explorationLegacyMigrationCompleted
        if workspaceChanged { workspaceRevision &+= 1 }
        // Outbox receipts can arrive without a view refresh. Only invalidate the deck
        // and its search when the workspace, active document or card sources change.
        if workspaceChanged || snapshot.scheduleDocumentState?.document.id != next.scheduleDocumentState?.document.id
            || snapshot.focusDeckPreferences != next.focusDeckPreferences
            || !snapshot.capture.entries.sharesStorage(with: next.capture.entries)
            || !snapshot.capture.assets.sharesStorage(with: next.capture.assets)
            || snapshot.capture.materials != next.capture.materials {
            focusDeckRevision &+= 1
        }
        let previous = snapshot.scheduleDocumentState?.github
        let current = next.scheduleDocumentState?.github
        scheduleComparison.baselineChanged(from: previous?.baseline, to: current?.baseline)
        if previous?.location != current?.location || previous?.activeAttemptID != current?.activeAttemptID {
            scheduleSyncRevision &+= 1
        }
        if snapshot.captureSyncState?.enabled != next.captureSyncState?.enabled
            || snapshot.captureSyncState?.location != next.captureSyncState?.location {
            captureBindingRevision &+= 1
        }
        snapshot = next
    }
    private var captureBindingRevision: UInt64 = 0
    // Detect a changed binding (A -> B -> A) or a completed attempt (idle -> active -> idle).
    private var scheduleSyncRevision: UInt64 = 0
    /// Local invalidation token. Only changes after a successful commit.
    public private(set) var revision: UInt64 = 0
    public private(set) var workspaceRevision: UInt64 = 0
    public private(set) var focusDeckRevision: UInt64 = 0
    public private(set) var taskIdentityRevision: UInt64 = 0

    private let store: V2JSONSnapshotStore?
    private var savedFile: V2JSONSnapshotStore.SavedFile?
    private var injectedBaseline: V2AppSnapshot?
    private let commitLock = NSRecursiveLock()
    private var dayExecutions: V2DayExecutions?
    private var dayPlans: V2DayPlans?
    private var dailyTaskPlans: V2DailyTaskPlans?
    private var uniqueExecutionIDs: Bool?
    private var positions: V2SchedulePositions?
    // Protected by commitLock. Only a full undo check can establish this for
    // the current task/plan IDs, plan owners and execution references.
    var undoLinksValidated = false
    private var plansByTask: [String: [Int]]?

    private var scheduleComparison = V2SnapshotImage.ScheduleComparison()
    private var scheduleChanges: Bool?
    private var captureSummary: V2CaptureSyncSummary?

    public var hasLocalScheduleChanges: Bool {
        commitLock.withLock {
            if let scheduleChanges { return scheduleChanges }
            guard let state = snapshot.scheduleDocumentState, let baseline = state.github?.baseline else { return true }
            let changed = !scheduleComparison.matches(snapshot.scheduleDocument(using: state.document),
                                                      baseline: baseline, image: savedFile?.image)
            scheduleChanges = changed
            return changed
        }
    }

    private var currentCaptureSummary: V2CaptureSyncSummary {
        commitLock.withLock {
            if let captureSummary { return captureSummary }
            let summary = V2CaptureSyncSummary(snapshot)
            if snapshot.captureSyncState?.enabled == true { captureSummary = summary }
            return summary
        }
    }

    public var hasPendingCaptureChanges: Bool { currentCaptureSummary.pending }
    public var captureSyncConflictCount: Int { currentCaptureSummary.conflictCount }

    var schedulePositions: V2SchedulePositions {
        commitLock.withLock {
            if let positions { return positions }
            let index = V2SchedulePositions(tasks: snapshot.tasks, plans: snapshot.planItems)
            positions = index
            return index
        }
    }

    public func task(id: String) -> V2Task? {
        commitLock.withLock { schedulePositions.tasks[id].map { snapshot.tasks[$0] } }
    }

    public var duplicateTaskIDs: Set<String> { schedulePositions.duplicateTasks }

    func requireUnambiguousTaskID(_ id: String) throws {
        if duplicateTaskIDs.contains(id) {
            throw V2EngineError.invalidScheduleOperation("任务编号重复，无法确定要修改的任务，已保留原有数据。")
        }
    }

    func planIndices(forTaskID id: String) -> [Int] {
        commitLock.withLock {
            if plansByTask == nil {
                var index: [String: [Int]] = [:]
                snapshot.planItems.withUnsafeBufferPointer { plans in
                    for i in plans.indices {
                        if let taskID = plans[i].taskID { index[taskID, default: []].append(i) }
                    }
                }
                plansByTask = index
            }
            return plansByTask?[id] ?? []
        }
    }

    /// Keep source order and include canceled plans so their reminders can be removed.
    public func planItems(forTaskID id: String) -> [V2PlanItem] {
        commitLock.withLock {
            planIndices(forTaskID: id).map { snapshot.planItems[$0] }
        }
    }

    public func dailyPlanItem(id: String) -> V2PlanItem? {
        guard let plan = try? planItemForAction(id: id), plan.dailyOccurrence != nil else { return nil }
        return plan
    }

    /// A row and its undo receipt must identify the same plan, even in a legacy file.
    public func planItemForAction(id: String) throws -> V2PlanItem {
        try commitLock.withLock {
            let positions = schedulePositions
            guard let index = positions.plans[id] else { throw V2EngineError.planItemNotFound(id) }
            if positions.duplicatePlans.contains(id) {
                throw V2EngineError.invalidScheduleOperation("计划编号重复，无法确定要修改的记录，已保留原有数据。")
            }
            return snapshot.planItems[index]
        }
    }

    static func uniquePlanIndex(in plans: [V2PlanItem], id: String) throws -> Int {
        guard let index = plans.firstIndex(where: { $0.id == id }) else { throw V2EngineError.planItemNotFound(id) }
        guard !plans[(index + 1)...].contains(where: { $0.id == id }) else {
            throw V2EngineError.invalidScheduleOperation("计划编号重复，无法确定要修改的记录，已保留原有数据。")
        }
        return index
    }

    // Called under the commit lock before changing any plans. Old documents
    // with repeated IDs still use the first non-canceled occurrence.
    private func executionPlan(id: String) throws -> V2PlanItem {
        let plans = schedulePositions.plans
        if plans.count == snapshot.planItems.count {
            if let i = plans[id], snapshot.planItems[i].status != .canceled { return snapshot.planItems[i] }
        } else if let plan = snapshot.planItems.first(where: { $0.id == id && $0.status != .canceled }) {
            return plan
        }
        throw V2EngineError.planItemNotFound(id)
    }

    private func executionIndex(id: String) throws -> Int {
        if let index = dayExecutions?.firstRow[id] ?? snapshot.executionSegments.firstIndex(where: { $0.id == id }) {
            return index
        }
        throw V2EngineError.segmentNotFound(id)
    }

    public func lifetimeDuration(taskID: String?, sessionID: String, through now: Date) -> TimeInterval {
        commitLock.withLock {
            if let history = dayExecutions {
                if let taskID {
                    return history.open.reduce(history.closedTotals[taskID] ?? 0) {
                        $0 + ($1.taskID == taskID ? $1.duration(through: now) : 0)
                    }
                }
                if let rows = history.sessionRows[sessionID] {
                    return rows.reduce(0) { total, index in
                        total + snapshot.executionSegments[index].duration(through: now)
                    }
                }
            }
            return snapshot.executionSegments.reduce(0) { total, segment in
                let matches = taskID.map { segment.taskID == $0 } ?? (segment.logicalSessionID == sessionID)
                return total + (matches ? segment.duration(through: now) : 0)
            }
        }
    }

    // A completion needs open and paused sessions, including any terminal records
    // belonging to those sessions. Imported daily plans can also reference other rows.
    func completionRows(taskID: String, imported: Set<String>) -> [Int] {
        commitLock.withLock {
            let segments = snapshot.executionSegments
            if imported.isEmpty, let dayExecutions {
                return dayExecutions.rowsByTask[taskID] ?? []
            }
            return segments.indices.filter {
                segments[$0].taskID == taskID ||
                    (!imported.isEmpty && segments[$0].createdFromPlanItemID.map(imported.contains) == true)
            }
        }
    }

    func hasUniqueExecutionIDs() -> Bool {
        commitLock.withLock {
            if let uniqueExecutionIDs { return uniqueExecutionIDs }
            let segments = snapshot.executionSegments
            if let dayExecutions { return dayExecutions.firstRow.count == segments.count }
            let unique = Set(segments.indices.lazy.map { segments[$0].id }).count == segments.count
            uniqueExecutionIDs = unique
            return unique
        }
    }

    func executionsForDay(_ day: Range<Date>) -> V2DayExecutions {
        commitLock.withLock {
            if let cached = dayExecutions, cached.day == day { return cached }
            let result = V2DayExecutions(day: day, segments: snapshot.executionSegments)
            dayExecutions = result
            return result
        }
    }

    func plansForDay(_ day: Range<Date>, date: Date, fallbackZone: TimeZone, sessionPlans: Set<String>) -> V2DayPlans {
        commitLock.withLock {
            if let cached = dayPlans, cached.day == day, cached.fallbackZone == fallbackZone,
               cached.sessionPlans == sessionPlans,
               cached.localDays.values.allSatisfy({ $0.start <= date && date < $0.end }) {
                return cached
            }
            let result = V2DayPlans(day: day, date: date, fallbackZone: fallbackZone,
                                    sessionPlans: sessionPlans, plans: snapshot.planItems)
            dayPlans = result
            return result
        }
    }

    public func dailyTaskPresentation(at date: Date) -> [V2Task] {
        commitLock.withLock {
            snapshot.dailyTaskPresentation(at: date, segmentsByPlan: dayExecutions?.byPlan,
                                           positions: positions, selection: &dailyTaskPlans)
        }
    }
    public var moduleRuntime: V2ModuleRuntime
    /// Host integration hook for trace projection. It is called only after a
    /// successful business snapshot save, so staged engines and failed writes
    /// never emit a committed operation event.
    public var onCommandCommitted: ((V2NativeCommandDescriptor) -> Void)?

    public init(
        snapshot: V2AppSnapshot = .empty,
        store: V2JSONSnapshotStore? = nil,
        moduleRuntime: V2ModuleRuntime = .init(),
        onCommandCommitted: ((V2NativeCommandDescriptor) -> Void)? = nil,
        reconcileExecutions: Bool = true
    ) {
        self.moduleRuntime = moduleRuntime
        self.snapshot = reconcileExecutions ? Self.reconcilingOpenExecutions(in: snapshot) : snapshot
        self.store = store
        self.injectedBaseline = store == nil ? nil : snapshot
        self.onCommandCommitted = onCommandCommitted
    }

    public static func load(from store: V2JSONSnapshotStore) throws -> V2Engine {
        let file = try store.openForEditing()
        let engine = V2Engine(snapshot: file.image.snapshot, store: store)
        engine.savedFile = file
        engine.injectedBaseline = nil
        return engine
    }

    /// Build the history indexes before transferring the new engine to its UI owner.
    #if compiler(>=6.2)
    @concurrent
    #endif
    public static func open(from store: V2JSONSnapshotStore) async throws -> sending V2Engine {
        try Task.checkCancellation()
        let engine = try load(from: store)
        try Task.checkCancellation()
        engine.savedFile?.image.prepareForFirstEdit()
        try Task.checkCancellation()
        let now = Date()
        _ = engine.todayPresentation(date: now, now: now, calendar: .current)
        _ = engine.dailyTaskPresentation(at: now)
        try Task.checkCancellation()
        _ = engine.hasLocalScheduleChanges
        _ = engine.currentCaptureSummary
        try Task.checkCancellation()
        return engine
    }

    @discardableResult
    public func createTaskContext(
        title: String,
        note: String = "",
        colorName: String,
        at date: Date = Date()
    ) throws -> V2TaskContext {
        let title = try normalizedTitle(title)
        let context = V2TaskContext(
            id: UUID().uuidString,
            title: title,
            note: note,
            colorName: colorName,
            createdAt: date,
            updatedAt: date
        )

        return try commit(modules: ["core.tasks"], commandID: "core.tasks.createContext") { snapshot in
            snapshot.taskContexts.append(context)
            return context
        }
    }

    @discardableResult
    public func createTask(
        title: String,
        parentID: String? = nil,
        contextID: String? = nil,
        kind: V2Task.Kind? = nil,
        note: String = "",
        sourceReference: V2TaskSourceReference? = nil,
        at date: Date = Date()
    ) throws -> V2Task {
        let title = try normalizedTitle(title)

        return try commit(modules: ["core.tasks"], commandID: "core.tasks.create") { snapshot in
            if let parentID { try self.requireUnambiguousTaskID(parentID) }
            let effectiveContextID = try Self.validatePlacement(
                parentID: parentID,
                contextID: contextID,
                tasks: snapshot.tasks,
                contexts: snapshot.taskContexts
            )
            let task = V2Task(
                id: UUID().uuidString,
                contextID: effectiveContextID,
                parentID: parentID,
                title: title,
                note: note,
                kind: kind,
                createdAt: date,
                updatedAt: date,
                sourceReference: sourceReference
            )
            snapshot.tasks.append(task)
            return task
        }
    }

    @discardableResult
    public func updateTask(
        id: String,
        title: String,
        note: String,
        parentID: String?,
        contextID: String?,
        kind: V2Task.Kind?,
        at date: Date = Date()
    ) throws -> V2Task {
        let title = try normalizedTitle(title)

        return try commit(modules: ["core.tasks"], commandID: "core.tasks.update") { snapshot in
            try self.requireUnambiguousTaskID(id)
            if let parentID { try self.requireUnambiguousTaskID(parentID) }
            guard let index = snapshot.tasks.firstIndex(where: { $0.id == id }) else {
                throw V2EngineError.taskNotFound(id)
            }
            guard snapshot.tasks[index].status != .archived else {
                throw V2EngineError.taskArchived(id)
            }

            var descendantIDs = V2GrowthTree.descendantIDs(of: [id], in: snapshot.tasks)
            if parentID == id || parentID.map(descendantIDs.contains) == true {
                throw V2EngineError.taskHierarchyCycle
            }

            let effectiveContextID = try Self.validatePlacement(
                parentID: parentID,
                contextID: contextID,
                tasks: snapshot.tasks,
                contexts: snapshot.taskContexts
            )

            try snapshot.editTaskDocument(at: index, title: title, note: note,
                                          classification: .init(kind: kind), date: date)
            if snapshot.tasks[index].parentID != parentID || snapshot.tasks[index].contextID != effectiveContextID {
                snapshot.tasks[index].parentID = parentID
                snapshot.tasks[index].contextID = effectiveContextID
                snapshot.tasks[index].updatedAt = date
            }

            for descendantIndex in snapshot.tasks.indices {
                if descendantIDs.isEmpty { break }
                guard descendantIDs.remove(snapshot.tasks[descendantIndex].id) != nil,
                      snapshot.tasks[descendantIndex].contextID != effectiveContextID else { continue }
                snapshot.tasks[descendantIndex].contextID = effectiveContextID
                snapshot.tasks[descendantIndex].updatedAt = date
            }

            return snapshot.tasks[index]
        }
    }

    @discardableResult
    public func completeTask(id: String, at date: Date = Date()) throws -> V2Task {
        if let plan = try resolvedDailyPlan(taskID: id, at: date) {
            _ = try setDailyPlanStatus(planItemID: plan.id, status: .completed, at: date)
            guard let task = snapshot.tasks.first(where: { $0.id == id }) else { throw V2EngineError.taskNotFound(id) }
            return task
        }
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.complete") { snapshot in
            guard let index = snapshot.tasks.firstIndex(where: { $0.id == id }) else {
                throw V2EngineError.taskNotFound(id)
            }
            guard snapshot.tasks[index].status != .archived else { throw V2EngineError.taskArchived(id) }
            for i in snapshot.executionSegments.indices where snapshot.executionSegments[i].taskID == id && snapshot.executionSegments[i].endAt == nil {
                guard date >= snapshot.executionSegments[i].startAt else { throw V2EngineError.invalidSegmentEnd }
                snapshot.executionSegments[i].endAt = date
                snapshot.executionSegments[i].endReason = .stopped
            }
            snapshot.tasks[index].status = .done
            snapshot.tasks[index].completedAt = date
            snapshot.tasks[index].updatedAt = date
            return snapshot.tasks[index]
        }
    }

    @discardableResult
    public func restoreTask(id: String, at date: Date = Date()) throws -> V2Task {
        if let plan = try resolvedDailyPlan(taskID: id, at: date) {
            _ = try setDailyPlanStatus(planItemID: plan.id, status: .planned, at: date)
            guard let task = snapshot.tasks.first(where: { $0.id == id }) else { throw V2EngineError.taskNotFound(id) }
            return task
        }
        let hasOpenExecution = snapshot.executionSegments.contains { $0.taskID == id && $0.endAt == nil }
        return try updateTaskStatus(
            id: id,
            status: hasOpenExecution ? .active : .notStarted,
            completedAt: nil,
            archivedAt: nil,
            at: date
        )
    }

    public func archiveTask(id: String, at date: Date = Date()) throws {
        try commit(modules: ["core.tasks"], commandID: "core.tasks.archive") { snapshot in
            try self.requireUnambiguousTaskID(id)
            guard let task = snapshot.tasks.first(where: { $0.id == id }) else {
                throw V2EngineError.taskNotFound(id)
            }
            guard task.status != .archived else {
                return
            }

            let affectedIDs = V2GrowthTree.descendantIDs(of: [id], in: snapshot.tasks).union([id])
            for index in snapshot.tasks.indices where affectedIDs.contains(snapshot.tasks[index].id) {
                snapshot.tasks[index].status = .archived
                snapshot.tasks[index].archivedAt = date
                snapshot.tasks[index].updatedAt = date
            }
        }
    }

    public func taskTree(contextID: String?) -> [V2TaskTreeNode] {
        let tasks = snapshot.tasks.filter {
            $0.status != .archived && $0.contextID == contextID
        }
        let includedIDs = Set(tasks.map(\.id))
        let roots = tasks.filter { task in
            guard let parentID = task.parentID else { return true }
            return !includedIDs.contains(parentID)
        }

        return Self.sorted(roots).map { Self.makeTreeNode(task: $0, tasks: tasks, visited: []) }
    }

    public func completionSignal(taskID: String) throws -> Double {
        guard let task = snapshot.tasks.first(where: { $0.id == taskID && $0.status != .archived }) else {
            throw V2EngineError.taskNotFound(taskID)
        }
        return Self.completionSignal(for: task, tasks: snapshot.tasks, visited: [])
    }

    @discardableResult
    public func addTaskToToday(
        taskID: String,
        date: Date,
        calendar: Calendar = .current
    ) throws -> V2PlanItem {
        if let plan = try resolvedDailyPlan(taskID: taskID, at: date) { return plan }
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { snapshot in
            guard let task = snapshot.tasks.first(where: { $0.id == taskID }) else {
                throw V2EngineError.taskNotFound(taskID)
            }
            guard task.status != .archived else {
                throw V2EngineError.taskArchived(taskID)
            }
            let day = calendar.startOfDay(for: date)
            if let existing = snapshot.planItems.first(where: {
                $0.taskID == taskID && calendar.isDate($0.date, inSameDayAs: day) && $0.status != .canceled
            }) {
                return existing
            }

            let item = V2PlanItem(
                id: UUID().uuidString,
                date: day,
                taskID: taskID,
                title: task.title
            )
            snapshot.planItems.append(item)
            return item
        }
    }

    @discardableResult
    public func completePlanItem(id: String) throws -> V2PlanItem {
        if try planItemForAction(id: id).dailyOccurrence != nil {
            _ = try setDailyPlanStatus(planItemID: id, status: .completed)
            return try planItemForAction(id: id)
        }
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.complete") { snapshot in
            let index = try Self.uniquePlanIndex(in: snapshot.planItems, id: id)
            guard snapshot.planItems[index].status != .canceled else {
                throw V2EngineError.planItemNotFound(id)
            }
            snapshot.planItems[index].status = .completed
            return snapshot.planItems[index]
        }
    }

    @discardableResult
    public func restorePlanItem(id: String) throws -> V2PlanItem {
        if try planItemForAction(id: id).dailyOccurrence != nil {
            _ = try setDailyPlanStatus(planItemID: id, status: .planned)
            return try planItemForAction(id: id)
        }
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.restore") { snapshot in
            let index = try Self.uniquePlanIndex(in: snapshot.planItems, id: id)
            guard snapshot.planItems[index].status != .canceled else {
                throw V2EngineError.planItemNotFound(id)
            }
            snapshot.planItems[index].status = .planned
            return snapshot.planItems[index]
        }
    }

    public func completeTodayItem(
        planItemID: String?,
        taskID: String?,
        at date: Date = Date(),
        finishExecution: Bool = true
    ) throws {
        if let planItemID { _ = try planItemForAction(id: planItemID) }
        if let taskID, let plan = try resolvedDailyPlan(taskID: taskID, suppliedPlanID: planItemID, at: date) {
            _ = try setDailyPlanStatus(planItemID: plan.id, status: .completed, at: date)
            return
        }
        if let planItemID, let plan = snapshot.planItems.first(where: { $0.id == planItemID && $0.dailyOccurrence != nil }) {
            guard plan.taskID == taskID else { throw V2EngineError.planExecutionMismatch(planItemID) }
            _ = try setDailyPlanStatus(planItemID: planItemID, status: .completed, at: date)
            return
        }
        try commit(modules: ["core.tasks"], commandID: "core.tasks.complete") { snapshot in
            if let planItemID {
                let index = try Self.uniquePlanIndex(in: snapshot.planItems, id: planItemID)
                guard snapshot.planItems[index].status != .canceled else {
                    throw V2EngineError.planItemNotFound(planItemID)
                }
                guard snapshot.planItems[index].taskID == taskID else {
                    throw V2EngineError.planExecutionMismatch(planItemID)
                }
                snapshot.planItems[index].status = .completed
            }

            if finishExecution {
                for index in snapshot.executionSegments.indices {
                    let segment = snapshot.executionSegments[index]
                    let matches = taskID.map { segment.taskID == $0 }
                        ?? (planItemID != nil && segment.createdFromPlanItemID == planItemID)
                    guard matches, segment.endAt == nil || segment.endReason == .paused else { continue }
                    if segment.endAt == nil {
                        guard date >= segment.startAt else { throw V2EngineError.invalidSegmentEnd }
                        snapshot.executionSegments[index].endAt = date
                    }
                    snapshot.executionSegments[index].endReason = .stopped
                }
            }

            if let taskID {
                guard let index = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
                    throw V2EngineError.taskNotFound(taskID)
                }
                snapshot.tasks[index].status = .done
                snapshot.tasks[index].completedAt = date
                snapshot.tasks[index].updatedAt = date
            }
        }
    }

    public func restoreTodayItem(
        planItemID: String?,
        taskID: String?,
        at date: Date = Date()
    ) throws {
        if let planItemID { _ = try planItemForAction(id: planItemID) }
        if let taskID, let plan = try resolvedDailyPlan(taskID: taskID, suppliedPlanID: planItemID, at: date) {
            _ = try setDailyPlanStatus(planItemID: plan.id, status: .planned, at: date)
            return
        }
        try commit(modules: ["core.tasks"], commandID: "core.tasks.restore") { snapshot in
            if let planItemID {
                let index = try Self.uniquePlanIndex(in: snapshot.planItems, id: planItemID)
                guard snapshot.planItems[index].status != .canceled else {
                    throw V2EngineError.planItemNotFound(planItemID)
                }
                guard snapshot.planItems[index].taskID == taskID else {
                    throw V2EngineError.planExecutionMismatch(planItemID)
                }
                snapshot.planItems[index].status = .planned
            }

            if let taskID {
                guard let index = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
                    throw V2EngineError.taskNotFound(taskID)
                }
                let hasOpenExecution = snapshot.executionSegments.contains {
                    $0.taskID == taskID && $0.endAt == nil
                }
                snapshot.tasks[index].status = hasOpenExecution ? .active : .notStarted
                snapshot.tasks[index].completedAt = nil
                snapshot.tasks[index].updatedAt = date
            }
        }
    }

    @discardableResult
    public func quickInsertTodayTask(
        title: String,
        note: String = "",
        at date: Date = Date(),
        calendar: Calendar = .current
    ) throws -> (task: V2Task, planItem: V2PlanItem) {
        let title = try normalizedTitle(title)
        let startAt = Self.explicitTodayStartAt(in: title, on: date, calendar: calendar)
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.create") { snapshot in
            let task = V2Task(
                id: UUID().uuidString,
                title: title,
                note: note,
                createdAt: date,
                updatedAt: date
            )
            let item = V2PlanItem(
                id: UUID().uuidString,
                date: calendar.startOfDay(for: date),
                startAt: startAt,
                taskID: task.id,
                title: title
            )
            snapshot.tasks.append(task)
            snapshot.planItems.append(item)
            return (task, item)
        }
    }

    @discardableResult
    public func quickInsertScheduledTask(
        title: String,
        note: String = "",
        on date: Date,
        calendar: Calendar = .current
    ) throws -> (task: V2Task, planItem: V2PlanItem) {
        let title = try normalizedTitle(title)
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.schedule") { snapshot in
            let createdAt = Date()
            let task = V2Task(
                id: UUID().uuidString,
                title: title,
                note: note,
                createdAt: createdAt,
                updatedAt: createdAt
            )
            let item = V2PlanItem(
                id: UUID().uuidString,
                date: calendar.startOfDay(for: date),
                taskID: task.id,
                title: title
            )
            snapshot.tasks.append(task)
            snapshot.planItems.append(item)
            return (task, item)
        }
    }

    @discardableResult
    public func startExecution(
        taskID: String?,
        title: String,
        source: V2ExecutionSegment.Source,
        at date: Date = Date(),
        createdFromPlanItemID: String? = nil,
        note: String = ""
    ) throws -> V2ExecutionSegment {
        let dailyPlan = try taskID.flatMap { try resolvedDailyPlan(taskID: $0, suppliedPlanID: createdFromPlanItemID, at: date) }
        if let dailyPlan, dailyPlan.status == .completed || dailyPlan.status == .notCompleted {
            throw V2EngineError.taskCompleted(taskID!)
        }
        let createdFromPlanItemID = dailyPlan?.id ?? createdFromPlanItemID
        return try commitTimer("core.tasks.startExecution") { snapshot, edits in
            if let createdFromPlanItemID {
                let planItem = try self.executionPlan(id: createdFromPlanItemID)
                guard planItem.taskID == taskID else {
                    throw V2EngineError.planExecutionMismatch(createdFromPlanItemID)
                }
            }
            let linkedTaskIndex = try Self.executableTaskIndex(taskID: taskID, snapshot: snapshot)
            let current = try self.singleRunningExecution()
            if let running = current?.segment,
               taskID != nil ? running.taskID == taskID : running.taskID == nil && running.titleSnapshot == title && running.source == source,
               dailyPlan == nil || running.createdFromPlanItemID == dailyPlan?.id {
                return running
            }

            let fallbackTitle = linkedTaskIndex.map { snapshot.tasks[$0].title } ?? ""
            let titleSnapshot = try normalizedTitle(dailyPlan?.title ?? (title.isEmpty ? fallbackTitle : title))
            let segmentID = UUID().uuidString
            let segment = V2ExecutionSegment(
                id: segmentID,
                sessionID: segmentID,
                taskID: taskID,
                titleSnapshot: titleSnapshot,
                startAt: date,
                source: source,
                createdFromPlanItemID: createdFromPlanItemID,
                note: note
            )
            if let current { try Self.pauseOpenExecution(in: &snapshot, at: date, index: current.index, edits: edits) }
            edits.executions.append(segment, to: &snapshot.executionSegments)

            if let linkedTaskIndex, dailyPlan == nil {
                edits.tasks.update(&snapshot.tasks, at: linkedTaskIndex) {
                    $0.status = .active
                    $0.updatedAt = date
                }
            }
            return segment
        }
    }

    @discardableResult
    public func pauseExecution(segmentID: String, at date: Date = Date()) throws -> V2ExecutionSegment {
        try closeExecution(
            segmentID: segmentID,
            at: date,
            endReason: .paused,
            taskStatus: .paused
        )
    }

    @discardableResult
    public func endExecution(segmentID: String, at date: Date = Date()) throws -> V2ExecutionSegment {
        try closeExecution(
            segmentID: segmentID,
            at: date,
            endReason: .stopped,
            taskStatus: .notStarted
        )
    }

    @discardableResult
    public func pauseExecutionSession(
        sessionID: String,
        at date: Date = Date()
    ) throws -> V2ExecutionSegment {
        commitLock.lock(); defer { commitLock.unlock() }
        guard let segment = (dayExecutions?.open ?? snapshot.executionSegments).first(where: {
            $0.logicalSessionID == sessionID && $0.endAt == nil
        }) else {
            throw V2EngineError.segmentNotFound(sessionID)
        }
        return try pauseExecution(segmentID: segment.id, at: date)
    }

    @discardableResult
    public func resumeExecution(
        after segmentID: String,
        at date: Date = Date()
    ) throws -> V2ExecutionSegment {
        try commitTimer("core.tasks.resumeExecution") { snapshot, edits in
            let previous = snapshot.executionSegments[try self.executionIndex(id: segmentID)]
            if let id = previous.taskID { try self.requireUnambiguousTaskID(id) }
            let current = try self.singleRunningExecution()
            if let running = current?.segment,
               running.logicalSessionID == previous.logicalSessionID ||
                (previous.taskID != nil && running.taskID == previous.taskID && running.createdFromPlanItemID == previous.createdFromPlanItemID) {
                return running
            }
            guard previous.endAt != nil, previous.endReason == .paused else {
                throw V2EngineError.taskNotPaused(previous.taskID ?? previous.logicalSessionID)
            }
            let taskIndex = try Self.executableTaskIndex(taskID: previous.taskID, snapshot: snapshot)
            if let planID = previous.createdFromPlanItemID {
                let plan = try self.executionPlan(id: planID)
                guard plan.taskID == previous.taskID else { throw V2EngineError.planExecutionMismatch(planID) }
                if plan.dailyOccurrence != nil, plan.status == .completed || plan.status == .notCompleted {
                    throw V2EngineError.taskCompleted(previous.taskID ?? planID)
                }
            }
            let segment = V2ExecutionSegment(
                id: UUID().uuidString,
                sessionID: previous.logicalSessionID,
                taskID: previous.taskID,
                titleSnapshot: previous.createdFromPlanItemID.flatMap { self.dailyPlanItem(id: $0)?.title }
                    ?? taskIndex.map { snapshot.tasks[$0].title } ?? previous.titleSnapshot,
                startAt: date,
                source: previous.source,
                createdFromPlanItemID: previous.createdFromPlanItemID,
                note: previous.note
            )
            if let current { try Self.pauseOpenExecution(in: &snapshot, at: date, index: current.index, edits: edits) }
            edits.executions.append(segment, to: &snapshot.executionSegments)
            if let taskIndex, !snapshot.recurringRules.contains(where: { $0.taskID == snapshot.tasks[taskIndex].id }) {
                edits.tasks.update(&snapshot.tasks, at: taskIndex) {
                    $0.status = .active
                    $0.updatedAt = date
                }
            }
            return segment
        }
    }

    @discardableResult
    public func resumeExecutionSession(
        sessionID: String,
        at date: Date = Date()
    ) throws -> V2ExecutionSegment {
        commitLock.lock(); defer { commitLock.unlock() }
        guard let latest = dayExecutions?.latest[sessionID]?.segment ?? snapshot.executionSegments
            .filter({ $0.logicalSessionID == sessionID })
            .max(by: V2ExecutionSegment.precedes) else {
            throw V2EngineError.segmentNotFound(sessionID)
        }
        return try resumeExecution(after: latest.id, at: date)
    }

    public func stopExecutionSession(sessionID: String, at date: Date = Date()) throws {
        try commitTimer("core.tasks.stopExecution") { snapshot, edits in
            guard let index = self.dayExecutions?.latest[sessionID]?.index ?? snapshot.executionSegments.indices
                .filter({ snapshot.executionSegments[$0].logicalSessionID == sessionID })
                .max(by: {
                    V2ExecutionSegment.precedes(snapshot.executionSegments[$0], snapshot.executionSegments[$1])
                }) else {
                throw V2EngineError.segmentNotFound(sessionID)
            }

            if snapshot.executionSegments[index].endAt == nil {
                guard date >= snapshot.executionSegments[index].startAt else {
                    throw V2EngineError.invalidSegmentEnd
                }
                edits.executions.update(&snapshot.executionSegments, at: index) { $0.endAt = date }
            } else if snapshot.executionSegments[index].endReason != .paused {
                throw V2EngineError.segmentAlreadyClosed(snapshot.executionSegments[index].id)
            }
            let isDaily = snapshot.executionSegments[index].createdFromPlanItemID.flatMap { self.dailyPlanItem(id: $0) } != nil
            if (snapshot.executionSegments[index].timeCorrections != nil || isDaily) && snapshot.executionSegments[index].endReason == .paused {
                let previous = snapshot.executionSegments[index]
                guard date >= (previous.endAt ?? previous.startAt) else { throw V2EngineError.invalidSegmentEnd }
                snapshot.executionSegments.append(.init(id: UUID().uuidString, sessionID: previous.logicalSessionID,
                    taskID: previous.taskID, titleSnapshot: previous.titleSnapshot, startAt: date, endAt: date,
                    endReason: .stopped, source: previous.source, createdFromPlanItemID: previous.createdFromPlanItemID))
            } else {
                edits.executions.update(&snapshot.executionSegments, at: index) { $0.endReason = .stopped }
            }

            if let taskID = snapshot.executionSegments[index].taskID,
               let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }),
               !snapshot.recurringRules.contains(where: { $0.taskID == taskID }),
               snapshot.tasks[taskIndex].status != .done,
               snapshot.tasks[taskIndex].status != .archived {
                edits.tasks.update(&snapshot.tasks, at: taskIndex) {
                    $0.status = .notStarted
                    $0.updatedAt = date
                }
            }
        }
    }

    @discardableResult
    public func resumeTaskExecution(taskID: String, at date: Date = Date()) throws -> V2ExecutionSegment {
        if let plan = try resolvedDailyPlan(taskID: taskID, at: date) {
            guard plan.status != .completed && plan.status != .notCompleted else { throw V2EngineError.taskCompleted(taskID) }
            if let running = try singleRunningExecution()?.segment, running.createdFromPlanItemID == plan.id { return running }
            if let latest = snapshot.executionSegments.filter({ $0.createdFromPlanItemID == plan.id }).max(by: V2ExecutionSegment.precedes),
               latest.endReason == .paused {
                return try resumeExecution(after: latest.id, at: date)
            }
            return try startExecution(taskID: taskID, title: plan.title, source: .normal, at: date, createdFromPlanItemID: plan.id)
        }
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }) else {
            throw V2EngineError.taskNotFound(taskID)
        }
        if let running = try singleRunningExecution()?.segment, running.taskID == taskID { return running }
        guard task.status == .paused else {
            throw V2EngineError.taskNotPaused(taskID)
        }
        guard let latest = snapshot.executionSegments
            .filter({ $0.taskID == taskID })
            .max(by: V2ExecutionSegment.precedes) else {
            throw V2EngineError.taskNotPaused(taskID)
        }
        if latest.endReason == .stopped {
            return try startExecution(taskID: taskID, title: task.title, source: latest.source, at: date)
        }
        return try resumeExecution(after: latest.id, at: date)
    }

    public func openExecutionSegments() -> [V2ExecutionSegment] {
        commitLock.withLock {
            let open = dayExecutions?.open ?? snapshot.executionSegments.filter { $0.endAt == nil }
            return open.sorted { $0.startAt < $1.startAt }
        }
    }

    public func executionSegments(on date: Date, calendar: Calendar = .current) -> [V2ExecutionSegment] {
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.dateInterval(of: .day, for: date)?.end else {
            return []
        }

        return snapshot.executionSegments.filter { segment in
            segment.startAt < dayEnd && (segment.endAt ?? .distantFuture) >= dayStart
        }
    }

    public func spentDuration(taskID: String, through date: Date = Date()) -> TimeInterval {
        snapshot.executionSegments
            .filter { $0.taskID == taskID }
            .reduce(0) { $0 + $1.duration(through: date) }
    }

    public func persist() throws {
        try commitLock.withLock { try save(snapshot) }
    }

    private func save(_ next: V2AppSnapshot, prepared: V2SnapshotImage? = nil, edits: V2SnapshotEdits? = nil) throws {
        guard let store else { return }
        let image = try prepared ?? V2SnapshotImage(next, reusing: savedFile?.image, edits: edits)
        // Reconciliation can change task status before the first disk write.
        savedFile = try store.commit(image, replacing: savedFile, expected: injectedBaseline ?? snapshot)
        injectedBaseline = nil
    }

    /// Execute a registered, bounded read projection for host and assistant
    /// adapters.  The returned JSON is the encoding of one of the typed
    /// `V2Native*Read` values; callers select the type from the query
    /// descriptor's stable ID rather than inspecting arbitrary snapshot keys.
    public func nativeQueryData(
        _ request: V2NativeQueryRequest,
        traceEvents: [V2UsageEvent] = [],
        fieldDefinitions: [V2NativeFieldDefinition] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> Data {
        let descriptor = try moduleRuntime.requireQuery(request, now: now)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        func encode<Projection: Encodable>(_ projection: Projection) throws -> Data {
            try encoder.encode(projection)
        }

        let anchor = request.to ?? now
        if let from = request.from {
            guard from <= anchor else { throw V2NativeQueryError.invalidDateRange }
            if let days = descriptor.maxDays, anchor.timeIntervalSince(from) > Double(days) * 86_400 { throw V2NativeQueryError.invalidDateRange }
        }
        let lowerBound: Date? = {
            if let from = request.from { return from }
            guard let maxDays = descriptor.maxDays else { return nil }
            return anchor.addingTimeInterval(-Double(maxDays) * 86_400)
        }()
        let upperBound = request.to ?? now
        let matchesDate: (Date) -> Bool = { date in
            if let lowerBound, date < lowerBound { return false }
            if date > upperBound { return false }
            return true
        }
        let limit = request.limit

        switch request.id {
        case "core.tasks.today":
            let dayStart = calendar.startOfDay(for: request.from ?? anchor)
            guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
                throw V2NativeQueryError.invalidDateRange
            }
            let items = snapshot.planItems
                .filter { $0.date >= dayStart && $0.date < dayEnd && $0.status != .canceled }
                .sorted { ($0.startAt ?? $0.date, $0.id) < ($1.startAt ?? $1.date, $1.id) }
            let boundedItems = Array(items.prefix(limit))
            let taskIDs = Set(boundedItems.compactMap(\.taskID))
            let tasks = snapshot.tasks.filter { taskIDs.contains($0.id) }
            return try encode(V2NativeTasksTodayRead(date: dayStart, planItems: boundedItems, tasks: tasks))

        case "core.tasks.workspace":
            let contexts = Array(snapshot.taskContexts
                .filter { $0.archivedAt == nil }
                .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
                .prefix(limit))
            let tasks = Array(snapshot.tasks
                .filter { $0.status != .archived }
                .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
                .prefix(limit))
            let drafts = Array(snapshot.planDrafts
                .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
                .prefix(limit))
            let items = Array(snapshot.planItems
                .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
                .prefix(limit))
            return try encode(V2NativeTasksWorkspaceRead(contexts: contexts, tasks: tasks, planDrafts: drafts, planItems: items))

        case "core.tasks.execution":
            let segments = Array(snapshot.executionSegments
                .filter { segment in
                    if let lowerBound, segment.startAt < lowerBound,
                       let endAt = segment.endAt, endAt < lowerBound { return false }
                    if segment.startAt > upperBound { return false }
                    return true
                }
                .sorted { ($0.startAt, $0.id) > ($1.startAt, $1.id) }
                .prefix(limit))
            return try encode(V2NativeExecutionRead(segments: segments))

        case "core.capture.recent":
            let entries = Array(snapshot.capture.latestEntries
                .filter { matchesDate($0.recordedAt) }
                .sorted { ($0.recordedAt, $0.id) > ($1.recordedAt, $1.id) }
                .prefix(limit))
            let entryIDs = Set(entries.map(\.id))
            let batches = Array(snapshot.capture.batches
                .filter { matchesDate($0.createdAt) }
                .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
                .prefix(limit))
            let batchIDs = Set(batches.map(\.id))
            let receipts = Array(snapshot.capture.receipts
                .filter { receipt in
                    batchIDs.contains(receipt.batchID) || entryIDs.contains(receipt.targetID ?? "")
                }
                .prefix(limit))
            return try encode(V2NativeCaptureRead(entries: entries, batches: batches, receipts: receipts))

        case "core.ledger.recent":
            let entries = Array(snapshot.capture.ledger
                .filter { matchesDate($0.recordedAt) }
                .sorted { ($0.recordedAt, $0.id) > ($1.recordedAt, $1.id) }
                .prefix(limit))
            let categories = Array(snapshot.capture.categories
                .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
                .prefix(limit))
            return try encode(V2NativeLedgerRead(entries: entries, categories: categories))

        case "core.finance.plans":
            let finance = snapshot.capture.finance ?? V2FinanceState()
            let plans = Array(finance.plans
                .sorted { ($0.dueDate, $0.id) < ($1.dueDate, $1.id) }
                .prefix(limit))
            let payments = Array(finance.payments
                .filter { matchesDate($0.paidAt) }
                .sorted { ($0.paidAt, $0.id) > ($1.paidAt, $1.id) }
                .prefix(limit))
            return try encode(V2NativeFinanceRead(plans: plans, payments: payments))

        case "core.budget.queryProgress":
            let budgets = Array((snapshot.capture.finance?.budgets ?? []).prefix(limit))
            let progress = budgets.map { budgetProgress(for: $0) }
            return try encode(V2NativeBudgetProgressRead(budgets: budgets, progress: Array(progress.prefix(limit))))

        case "core.recall.recent":
            let entries = Array(snapshot.recallEntries
                .filter { matchesDate($0.date) }
                .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
                .prefix(limit))
            return try encode(V2NativeRecallRead(entries: entries))

        case "core.notes.recent":
            let entries = Array(snapshot.capture.notes
                .filter { matchesDate($0.recordedAt) }
                .sorted { ($0.recordedAt, $0.id) > ($1.recordedAt, $1.id) }
                .prefix(limit))
            return try encode(V2NativeNotesRead(entries: entries))

        case "core.imports.recent":
            let receipts = Array((snapshot.capture.imports ?? [])
                .filter { matchesDate($0.importedAt) }
                .sorted { ($0.importedAt, $0.id) > ($1.importedAt, $1.id) }
                .prefix(limit))
            return try encode(V2NativeImportRead(receipts: receipts))

        case "core.attachments.recent":
            let assets = Array(snapshot.capture.assets.prefix(limit))
            return try encode(V2NativeAssetRead(assets: assets))

        case "core.trace.recent":
            let events = Array(traceEvents
                .filter { matchesDate($0.at) }
                .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
                .prefix(limit))
            return try encode(V2NativeTraceRead(events: events))

        case let id where id.hasSuffix(".fields"):
            let moduleID = String(id.dropLast(".fields".count))
            let definitions = Array(fieldDefinitions
                .filter { $0.domainID == moduleID }
                .sorted { ($0.id, $0.revision) < ($1.id, $1.revision) }
                .prefix(limit))
            return try encode(V2NativeFieldRead(definitions: definitions))

        default:
            throw V2NativeQueryError.unsupportedProjection(request.id)
        }
    }

    public func nativeQueryData(
        id: String,
        limit: Int = 100,
        from: Date? = nil,
        to: Date? = nil,
        fields: Set<String> = [],
        traceEvents: [V2UsageEvent] = [],
        fieldDefinitions: [V2NativeFieldDefinition] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> Data {
        try nativeQueryData(
            V2NativeQueryRequest(id: id, limit: limit, from: from, to: to, fields: fields),
            traceEvents: traceEvents,
            fieldDefinitions: fieldDefinitions,
            now: now,
            calendar: calendar
        )
    }

    public func nativeQuery<Projection: Decodable>(
        _ type: Projection.Type,
        request: V2NativeQueryRequest,
        traceEvents: [V2UsageEvent] = [],
        fieldDefinitions: [V2NativeFieldDefinition] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> Projection {
        try JSONDecoder().decode(
            Projection.self,
            from: nativeQueryData(
                request,
                traceEvents: traceEvents,
                fieldDefinitions: fieldDefinitions,
                now: now,
                calendar: calendar
            )
        )
    }

    @discardableResult
    private func closeExecution(
        segmentID: String,
        at date: Date,
        endReason: V2ExecutionSegment.EndReason,
        taskStatus: V2Task.Status
    ) throws -> V2ExecutionSegment {
        try commitTimer(endReason == .paused ? "core.tasks.pauseExecution" : "core.tasks.endExecution") { snapshot, edits in
            let segmentIndex = try self.executionIndex(id: segmentID)
            guard snapshot.executionSegments[segmentIndex].endAt == nil else {
                throw V2EngineError.segmentAlreadyClosed(segmentID)
            }
            guard date >= snapshot.executionSegments[segmentIndex].startAt else {
                throw V2EngineError.invalidSegmentEnd
            }

            edits.executions.update(&snapshot.executionSegments, at: segmentIndex) {
                $0.endAt = date
                $0.endReason = endReason
            }
            let taskID = snapshot.executionSegments[segmentIndex].taskID
            if let taskID,
               let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }),
               !snapshot.recurringRules.contains(where: { $0.taskID == taskID }),
               snapshot.tasks[taskIndex].status != .done,
               snapshot.tasks[taskIndex].status != .archived {
                edits.tasks.update(&snapshot.tasks, at: taskIndex) {
                    $0.status = taskStatus
                    $0.updatedAt = date
                }
            }
            return snapshot.executionSegments[segmentIndex]
        }
    }

    @discardableResult
    private func updateTaskStatus(
        id: String,
        status: V2Task.Status,
        completedAt: Date?,
        archivedAt: Date?,
        at date: Date
    ) throws -> V2Task {
        try commit(modules: ["core.tasks"], commandID: status == .done ? "core.tasks.complete" : "core.tasks.restore") { snapshot in
            guard let index = snapshot.tasks.firstIndex(where: { $0.id == id }) else {
                throw V2EngineError.taskNotFound(id)
            }
            guard snapshot.tasks[index].status != .archived else {
                throw V2EngineError.taskArchived(id)
            }
            snapshot.tasks[index].status = status
            snapshot.tasks[index].completedAt = completedAt
            snapshot.tasks[index].archivedAt = archivedAt
            snapshot.tasks[index].updatedAt = date
            return snapshot.tasks[index]
        }
    }

    @discardableResult
    func commit<Result>(
        modules: [String],
        commandID: String,
        _ mutation: (inout V2AppSnapshot) throws -> Result
    ) throws -> Result {
        try commitEdits(modules: modules, commandID: commandID) { snapshot, _ in try mutation(&snapshot) }
    }

    @discardableResult
    func commitEdits<Result>(
        modules: [String], commandID: String,
        _ mutation: (inout V2AppSnapshot, V2SnapshotEdits) throws -> Result
    ) throws -> Result {
        commitLock.lock(); defer { commitLock.unlock() }
        try moduleRuntime.requireCommand(commandID, modules: modules)
        guard let descriptor = moduleRuntime.commandDescriptor(commandID) else {
            throw V2ModuleRuntimeError.commandNotRegistered(commandID)
        }
        var next = snapshot
        let edits = V2SnapshotEdits()
        let result = try mutation(&next, edits)
        try moduleRuntime.requireCommand(commandID, modules: modules)
        let changed = V2OutboxPolicy.enqueueChanges(from: snapshot, into: &next, at: Date())
        try saveAndPublish(next, tasksOrPlansChanged: changed, edits: edits)
        onCommandCommitted?(descriptor)
        return result
    }

    /// Prepare from immutable values on the concurrent executor. Only the owner publishes
    /// the candidate, after rechecking the permissions and revision under the commit lock.
    @MainActor
    func commitScheduleSync<Value: Sendable>(
        commandID: String, finishIfCancelled: Bool = false, validate: @MainActor () throws -> Void,
        _ mutation: @Sendable (inout V2AppSnapshot) throws -> Value
    ) async throws -> Value {
        let runtime = moduleRuntime
        try runtime.requireCommand(commandID, modules: ["core.sync"])
        let ticket = try runtime.ticket(forCommand: commandID)
        let syncRevision = commitLock.withLock { scheduleSyncRevision }
        while true {
            // A confirmed upload or failure still needs local bookkeeping after polling stops.
            // The module, binding and attempt guards apply even in that case.
            if !finishIfCancelled { try Task.checkCancellation() }
            let (initial, version, previous) = commitLock.withLock { (snapshot, revision, savedFile?.image) }
            let prepared = await Self.prepareSync(initial, persist: store != nil, previous: previous,
                                                  finishIfCancelled: finishIfCancelled, mutation)
            try validate()
            if !finishIfCancelled { try Task.checkCancellation() }
            let published = try commitLock.withLock { () throws -> Value? in
                guard runtime === moduleRuntime, scheduleSyncRevision == syncRevision else {
                    throw V2ScheduleSyncError.staleAttempt
                }
                try runtime.validate(ticket)
                try runtime.requireCommand(commandID, modules: ["core.sync"])
                // Discard stale errors as well as stale data. Reuse the network response.
                guard revision == version else { return nil }
                let (next, value, image, changed) = try prepared.get()
                guard let descriptor = runtime.commandDescriptor(commandID) else {
                    throw V2ModuleRuntimeError.commandNotRegistered(commandID)
                }
                try saveAndPublish(next, tasksOrPlansChanged: changed, prepared: image)
                onCommandCommitted?(descriptor)
                return .some(value)
            }
            if let published { return published }
        }
    }

    #if compiler(>=6.2)
    @concurrent
    #endif
    private static func prepareSync<Value: Sendable>(
        _ initial: V2AppSnapshot, persist: Bool, previous: V2SnapshotImage?, finishIfCancelled: Bool,
        _ mutation: @Sendable (inout V2AppSnapshot) throws -> Value
    ) async -> Result<(V2AppSnapshot, Value, V2SnapshotImage?, Bool), Error> {
        Result {
            var next = initial
            let value = try mutation(&next)
            if !finishIfCancelled { try Task.checkCancellation() }
            let changed = V2OutboxPolicy.enqueueChanges(from: initial, into: &next, at: Date())
            return (next, value, persist ? try V2SnapshotImage(next, reusing: previous) : nil, changed)
        }
    }

    /// Capture synchronization is host maintenance. Retry only the local projection after
    /// an edit, without repeating the network request or emitting new business commands.
    @MainActor
    func commitCaptureSync(
        validate: @MainActor () throws -> Void,
        _ mutation: @Sendable (inout V2AppSnapshot) throws -> V2CaptureSyncDocument
    ) async throws -> V2CaptureSyncDocument {
        let binding = commitLock.withLock { captureBindingRevision }
        while true {
            try Task.checkCancellation()
            let (initial, version, previous) = commitLock.withLock { (snapshot, revision, savedFile?.image) }
            let prepared = await Self.prepareCaptureCommit(initial, persist: store != nil, previous: previous, mutation)
            try validate()
            try Task.checkCancellation()
            let published = try commitLock.withLock { () throws -> V2CaptureSyncDocument? in
                guard binding == captureBindingRevision else { throw V2CaptureSyncError.staleLocation }
                guard revision == version else { return nil }
                let (next, document, image, summary) = try prepared.get()
                try saveAndPublish(next, tasksOrPlansChanged: false, prepared: image)
                captureSummary = summary
                return document
            }
            if let published { return published }
        }
    }

    #if compiler(>=6.2)
    @concurrent
    #endif
    private static func prepareCaptureCommit(
        _ initial: V2AppSnapshot, persist: Bool, previous: V2SnapshotImage?,
        _ mutation: @Sendable (inout V2AppSnapshot) throws -> V2CaptureSyncDocument
    ) async -> Result<(V2AppSnapshot, V2CaptureSyncDocument, V2SnapshotImage?, V2CaptureSyncSummary), Error> {
        Result {
            var next = initial
            let document = try mutation(&next)
            try Task.checkCancellation()
            let image = persist ? try V2SnapshotImage(next, reusing: previous) : nil
            return (next, document, image, V2CaptureSyncSummary(next))
        }
    }

    /// Host-only maintenance commits are allowed to finish durable cleanup
    /// after a module has been stopped. They never enter a plugin/module
    /// context and are intentionally unavailable to the public module client.
    @discardableResult
    func commitHost<Result>(
        _ mutation: (inout V2AppSnapshot) throws -> Result
    ) throws -> Result {
        commitLock.lock(); defer { commitLock.unlock() }
        var next = snapshot
        let result = try mutation(&next)
        try saveAndPublish(next, tasksOrPlansChanged: next.tasksOrPlansDiffer(from: snapshot))
        return result
    }

    private func normalizedTitle(_ title: String) throws -> String {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw V2EngineError.blankTitle
        }
        return normalized
    }

    private static func explicitTodayStartAt(
        in title: String,
        on date: Date,
        calendar: Calendar
    ) -> Date? {
        let futureMarkers = [
            "明天", "后天", "大后天", "下周", "下星期", "下礼拜",
            "下个月", "下月", "明年", "未来",
        ]
        guard !futureMarkers.contains(where: { title.contains($0) }) else {
            return nil
        }

        if let time = explicit24HourTime(in: title) {
            return calendar.date(
                bySettingHour: time.hour,
                minute: time.minute,
                second: 0,
                of: date
            )
        }
        if title.contains("下午三点半") {
            return calendar.date(bySettingHour: 15, minute: 30, second: 0, of: date)
        }
        if title.contains("下午三点") {
            return calendar.date(bySettingHour: 15, minute: 0, second: 0, of: date)
        }
        return nil
    }

    private static func explicit24HourTime(in title: String) -> (hour: Int, minute: Int)? {
        let candidates = title.split { character in
            !character.isNumber && character != ":"
        }
        for candidate in candidates {
            let components = candidate.split(separator: ":", omittingEmptySubsequences: false)
            guard components.count == 2,
                  (1...2).contains(components[0].count),
                  components[1].count == 2,
                  let hour = Int(components[0]),
                  let minute = Int(components[1]),
                  (0...23).contains(hour),
                  (0...59).contains(minute) else {
                continue
            }
            return (hour, minute)
        }
        return nil
    }

    private static func executableTaskIndex(
        taskID: String?,
        snapshot: V2AppSnapshot
    ) throws -> Int? {
        guard let taskID else { return nil }
        guard let index = snapshot.tasks.firstIndex(where: { $0.id == taskID }) else {
            throw V2EngineError.taskNotFound(taskID)
        }
        switch snapshot.tasks[index].status {
        case .archived:
            throw V2EngineError.taskArchived(taskID)
        case .done:
            throw V2EngineError.taskCompleted(taskID)
        case .notStarted, .active, .paused:
            return index
        }
    }

    static func validatePlacement(
        parentID: String?,
        contextID: String?,
        tasks: [V2Task],
        contexts: [V2TaskContext]
    ) throws -> String? {
        let parent: V2Task?
        if let parentID {
            guard let found = tasks.first(where: { $0.id == parentID && $0.status != .archived }) else {
                throw V2EngineError.taskNotFound(parentID)
            }
            parent = found
        } else {
            parent = nil
        }

        let effectiveContextID = contextID ?? parent?.contextID
        if let effectiveContextID,
           !contexts.contains(where: { $0.id == effectiveContextID && $0.archivedAt == nil }) {
            throw V2EngineError.contextNotFound(effectiveContextID)
        }
        if let parent, parent.contextID != effectiveContextID {
            throw V2EngineError.parentContextMismatch
        }
        return effectiveContextID
    }

    private static func sorted(_ tasks: [V2Task]) -> [V2Task] {
        tasks.sorted {
            if $0.createdAt == $1.createdAt {
                return $0.id < $1.id
            }
            return $0.createdAt < $1.createdAt
        }
    }

    private static func makeTreeNode(
        task: V2Task,
        tasks: [V2Task],
        visited: Set<String>
    ) -> V2TaskTreeNode {
        guard !visited.contains(task.id) else {
            return V2TaskTreeNode(task: task)
        }
        let nextVisited = visited.union([task.id])
        let children = sorted(tasks.filter { $0.parentID == task.id }).map {
            makeTreeNode(task: $0, tasks: tasks, visited: nextVisited)
        }
        return V2TaskTreeNode(task: task, children: children)
    }

    private static func completionSignal(
        for task: V2Task,
        tasks: [V2Task],
        visited: Set<String>
    ) -> Double {
        guard !visited.contains(task.id) else { return 0 }
        let children = tasks.filter { $0.parentID == task.id && $0.status != .archived }
        guard !children.isEmpty else {
            return task.status == .done ? 1 : 0
        }
        let nextVisited = visited.union([task.id])
        return children.reduce(0) {
            $0 + completionSignal(for: $1, tasks: tasks, visited: nextVisited)
        } / Double(children.count)
    }

    private func commitTimer<Result>(
        _ commandID: String,
        _ mutation: (inout V2AppSnapshot, V2SnapshotEdits) throws -> Result
    ) throws -> Result {
        commitLock.lock(); defer { commitLock.unlock() }
        let version = revision
        let count = snapshot.executionSegments.count
        var history = dayExecutions
        let result = try commitEdits(modules: ["core.tasks"], commandID: commandID, mutation)
        // A commit callback can read or change the engine again. Never replace its view.
        guard revision == version &+ 1, dayExecutions == nil, let rows = history?.openRows else { return result }
        let segments = snapshot.executionSegments
        let appended = segments.count == count + 1 && segments.last?.endAt == nil
        let closedLast = rows == [count - 1] && segments[count - 1].endAt != nil
        // A stop on a previously paused session can change an older row or
        // append a closed marker. Neither is a simple change to the active tail.
        guard appended ? (rows.isEmpty || closedLast) : (segments.count == count && closedLast) else { return result }
        history?.recordTimerChange(segments, appended: appended)
        dayExecutions = history
        return result
    }

    private func singleRunningExecution() throws -> (index: Int, segment: V2ExecutionSegment)? {
        try commitLock.withLock {
            let segments = snapshot.executionSegments
            let rows = dayExecutions?.openRows ?? segments.indices.filter { segments[$0].endAt == nil }
            guard rows.count <= 1 else { throw V2EngineError.multipleRunningExecutions }
            return rows.first.map { ($0, segments[$0]) }
        }
    }

    private static func pauseOpenExecution(in snapshot: inout V2AppSnapshot, at date: Date, index: Int,
                                           edits: V2SnapshotEdits) throws {
        guard date >= snapshot.executionSegments[index].startAt else { throw V2EngineError.invalidSegmentEnd }
        edits.executions.update(&snapshot.executionSegments, at: index) {
            $0.endAt = date
            $0.endReason = .paused
        }
        if let taskID = snapshot.executionSegments[index].taskID,
           let taskIndex = snapshot.tasks.firstIndex(where: { $0.id == taskID }),
           !snapshot.recurringRules.contains(where: { $0.taskID == taskID }),
           snapshot.tasks[taskIndex].status != .done && snapshot.tasks[taskIndex].status != .archived {
            edits.tasks.update(&snapshot.tasks, at: taskIndex) {
                $0.status = .paused
                $0.updatedAt = date
            }
        }
    }

    /// An explicit user decision closes conflicting live segments from now onward.
    /// Their earlier overlap remains intact for review in the time report.
    public func resolveRunningExecutions(keeping segmentID: String?, expectedOpenIDs: Set<String>, at date: Date = Date()) throws {
        try commitEdits(modules: ["core.tasks"], commandID: "core.tasks.resolveRunning") { snapshot, edits in
            let open = snapshot.executionSegments.filter { $0.endAt == nil }
            guard Set(open.map(\.id)) == expectedOpenIDs,
                  segmentID == nil || open.contains(where: { $0.id == segmentID }) else {
                throw V2EngineError.staleScheduleProposal("计时记录已经变化，请重新选择")
            }
            if let kept = open.first(where: { $0.id == segmentID }) {
                _ = try Self.executableTaskIndex(taskID: kept.taskID, snapshot: snapshot)
                guard date >= kept.startAt else { throw V2EngineError.invalidSegmentEnd }
            }
            for i in snapshot.executionSegments.indices
                where snapshot.executionSegments[i].endAt == nil && snapshot.executionSegments[i].id != segmentID {
                try Self.pauseOpenExecution(in: &snapshot, at: date, index: i, edits: edits)
            }
            if let kept = open.first(where: { $0.id == segmentID }),
               let index = snapshot.tasks.firstIndex(where: { $0.id == kept.taskID }),
               !snapshot.recurringRules.contains(where: { $0.taskID == kept.taskID }),
               snapshot.tasks[index].status != .done && snapshot.tasks[index].status != .archived {
                snapshot.tasks[index].status = .active
            }
        }
    }

    private static func reconcilingOpenExecutions(in snapshot: V2AppSnapshot) -> V2AppSnapshot {
        var reconciled = snapshot
        let activeTaskIDs = Set(
            reconciled.executionSegments.compactMap { segment in
                segment.endAt == nil ? segment.taskID : nil
            }
        )
        let dailyTaskIDs = Set(reconciled.recurringRules.map(\.taskID))
        for index in reconciled.tasks.indices where activeTaskIDs.contains(reconciled.tasks[index].id) && !dailyTaskIDs.contains(reconciled.tasks[index].id) {
            guard reconciled.tasks[index].status != .archived,
                  reconciled.tasks[index].status != .done else {
                continue
            }
            reconciled.tasks[index].status = .active
            reconciled.tasks[index].completedAt = nil
        }
        return reconciled
    }
}
