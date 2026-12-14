import Foundation

// Each published value owns its inputs. Copies can share a calculation, but assigning
// a list replaces the whole projection and never changes an earlier state.
private final class V2ListProjection<Element: Equatable & Sendable>: @unchecked Sendable, Equatable {
    private enum Storage {
        case pending(@Sendable () -> [Element])
        case ready([Element])
    }
    private let lock = NSLock()
    private var storage: Storage

    init(_ list: [Element]) { storage = .ready(list) }
    init(build: @escaping @Sendable () -> [Element]) { storage = .pending(build) }

    var value: [Element] {
        lock.withLock {
            switch storage {
            case .ready(let list): return list
            case .pending(let build):
                let list = build()
                storage = .ready(list)
                return list
            }
        }
    }

    static func == (lhs: V2ListProjection, rhs: V2ListProjection) -> Bool {
        lhs === rhs || lhs.value == rhs.value
    }
}

public struct V2PrototypeState: Equatable, Sendable {
    public static let writingTaskID = "task-writing"
    public static let runningTaskID = "task-running"
    public static let readingTaskID = "task-reading"
    public static let recallEventID = "recall-event-writing"
    public static let recallDeviationID = "recall-deviation-afternoon"
    public static let recallPastID = "recall-past-reading"

    private var taskTree: V2ListProjection<V2TaskNode>
    public var tasks: [V2TaskNode] {
        get { taskTree.value }
        set { taskTree = .init(newValue) }
    }
    public var timelineItems: [V2TimelineItem]
    private var schedule: V2ListProjection<V2ScheduledTask>
    public var scheduledTasks: [V2ScheduledTask] {
        get { schedule.value }
        set { schedule = .init(newValue) }
    }
    public var selectedTaskID: String?
    public var selectedTimelineItemID: String?
    public var activeSessions: [V2ActiveSession]
    public var planMessages: [V2PlanMessage]
    public var planConversationPhase: V2PlanConversationPhase
    public var planScope: String?
    public var currentPlanDraft: V2PlanDraft?
    public var savedPlanDrafts: [V2PlanDraft]
    public var recallReferences: [V2RecallReference]
    public var selectedRecallReferenceIDs: [String]
    public var recallDraft: String
    public var appliedRecallText: String
    public var recallDraftsByDate: [String: String]
    public var selectedRecallReferenceIDsByDate: [String: [String]]
    public var appliedRecallTextsByDate: [String: String]
    public var isRecallFullscreen: Bool

    public init(
        tasks: [V2TaskNode],
        timelineItems: [V2TimelineItem],
        scheduledTasks: [V2ScheduledTask] = [],
        selectedTaskID: String?,
        selectedTimelineItemID: String? = nil,
        activeSessions: [V2ActiveSession],
        planMessages: [V2PlanMessage],
        planConversationPhase: V2PlanConversationPhase = .empty,
        planScope: String? = nil,
        currentPlanDraft: V2PlanDraft?,
        savedPlanDrafts: [V2PlanDraft],
        recallReferences: [V2RecallReference],
        selectedRecallReferenceIDs: [String],
        recallDraft: String,
        appliedRecallText: String,
        recallDraftsByDate: [String: String] = [:],
        selectedRecallReferenceIDsByDate: [String: [String]] = [:],
        appliedRecallTextsByDate: [String: String] = [:],
        isRecallFullscreen: Bool
    ) {
        taskTree = .init(tasks)
        self.timelineItems = timelineItems
        schedule = .init(scheduledTasks)
        self.selectedTaskID = selectedTaskID
        self.selectedTimelineItemID = selectedTimelineItemID
        self.activeSessions = activeSessions
        self.planMessages = planMessages
        self.planConversationPhase = planConversationPhase
        self.planScope = planScope
        self.currentPlanDraft = currentPlanDraft
        self.savedPlanDrafts = savedPlanDrafts
        self.recallReferences = recallReferences
        self.selectedRecallReferenceIDs = selectedRecallReferenceIDs
        self.recallDraft = recallDraft
        self.appliedRecallText = appliedRecallText
        self.recallDraftsByDate = recallDraftsByDate
        self.selectedRecallReferenceIDsByDate = selectedRecallReferenceIDsByDate
        self.appliedRecallTextsByDate = appliedRecallTextsByDate
        self.isRecallFullscreen = isRecallFullscreen
    }

    /// Keep untouched lenses off the path for Today and editor changes.
    public mutating func setTaskProjections(tasks: @escaping @Sendable () -> [V2TaskNode],
                                            scheduledTasks: @escaping @Sendable () -> [V2ScheduledTask]) {
        taskTree = .init(build: tasks)
        schedule = .init(build: scheduledTasks)
    }

    public func flattenTasks() -> [V2TaskNode] {
        var pending = Array(tasks.reversed())
        var result: [V2TaskNode] = []
        while let node = pending.popLast() {
            result.append(node)
            pending.append(contentsOf: node.children.reversed())
        }
        return result
    }

    public func taskTitle(for id: String) -> String? {
        flattenTasks().first { $0.id == id }?.title
    }
}
