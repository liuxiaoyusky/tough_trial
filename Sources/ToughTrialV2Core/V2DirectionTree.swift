import Foundation

public enum V2DirectionTreeError: Error, Equatable, Sendable, LocalizedError {
    case identityConflict

    public var errorDescription: String? {
        "长期方向树的稳定标识与现有任务冲突，未更改任何任务。"
    }
}

public extension V2Engine {
    /// Creates the approved long-term direction skeleton as one undoable task
    /// command. Stable, namespaced IDs make repeat calls idempotent.
    @discardableResult
    func createLongTermDirectionTree(at date: Date = Date()) throws -> V2ScheduleReceipt {
        let requestPrefix = "direction-tree:long-term:"
        return try commit(modules: ["core.tasks"], commandID: "core.tasks.create") { next in
            if let existingReceipt = next.scheduleReceipts.last(where: {
                $0.requestID.hasPrefix(requestPrefix) && $0.undoneAt == nil
            }) {
                return existingReceipt
            }

            let nodes = V2DirectionTreeDefinition.nodes
            let ids = Set(nodes.map(\.id))
            let existingTasks = next.tasks.filter { ids.contains($0.id) }
            if existingTasks.count == nodes.count,
               Set(existingTasks.map(\.id)) == ids {
                let id = UUID().uuidString
                let receipt = V2ScheduleReceipt(
                    id: id,
                    requestID: requestPrefix + "existing:" + id,
                    summary: "长期方向树已存在，未更改节点",
                    changes: [],
                    createdAt: date
                )
                next.scheduleReceipts.append(receipt)
                return receipt
            }
            guard existingTasks.isEmpty else {
                throw V2DirectionTreeError.identityConflict
            }

            let tasks = nodes.map { node in
                V2Task(
                    id: node.id,
                    parentID: node.parentID,
                    title: node.title,
                    kind: .goal,
                    createdAt: date,
                    updatedAt: date,
                    growth: .init(order: node.order, colorKey: node.colorKey)
                )
            }
            next.tasks.append(contentsOf: tasks)
            let changes = tasks.map { V2ScheduleChange(taskID: $0.id, before: nil, after: $0) }
            let id = UUID().uuidString
            let receipt = V2ScheduleReceipt(
                id: id,
                requestID: requestPrefix + id,
                summary: "创建长期方向树",
                changes: changes,
                createdAt: date
            )
            next.scheduleReceipts.append(receipt)
            return receipt
        }
    }
}

private struct V2DirectionTreeNodeDefinition {
    var id: String
    var parentID: String?
    var title: String
    var order: Int
    var colorKey: String
}

private enum V2DirectionTreeDefinition {
    private static let root = "00000000-0000-4000-8000-000000000001"
    private static let career = "00000000-0000-4000-8000-000000000002"
    private static let careerInvestment = "00000000-0000-4000-8000-000000000003"
    private static let careerBusiness = "00000000-0000-4000-8000-000000000004"
    private static let careerAINative = "00000000-0000-4000-8000-000000000005"
    private static let personal = "00000000-0000-4000-8000-000000000006"
    private static let toughTrial = "00000000-0000-4000-8000-000000000007"
    private static let taskTime = "00000000-0000-4000-8000-000000000008"
    private static let growthReview = "00000000-0000-4000-8000-000000000009"
    private static let assistantWorkbench = "00000000-0000-4000-8000-000000000010"
    private static let creation = "00000000-0000-4000-8000-000000000011"
    private static let mangaVideo = "00000000-0000-4000-8000-000000000012"
    private static let craft = "00000000-0000-4000-8000-000000000013"
    private static let parentEducation = "00000000-0000-4000-8000-000000000014"
    private static let investorEducation = "00000000-0000-4000-8000-000000000015"
    private static let educationProduct = "00000000-0000-4000-8000-000000000016"
    private static let fundGame = "00000000-0000-4000-8000-000000000017"
    private static let professionalKnowledge = "00000000-0000-4000-8000-000000000018"
    private static let toolMechanics = "00000000-0000-4000-8000-000000000019"
    private static let aiExperience = "00000000-0000-4000-8000-000000000020"
    private static let leisure = "00000000-0000-4000-8000-000000000021"
    private static let retro = "00000000-0000-4000-8000-000000000022"

    static let nodes: [V2DirectionTreeNodeDefinition] = [
        .init(id: root, parentID: nil, title: "长期方向", order: 0, colorKey: root),
        .init(id: career, parentID: root, title: "职业竞争力", order: 0, colorKey: career),
        .init(id: careerInvestment, parentID: career, title: "投资与基金管理", order: 0, colorKey: career),
        .init(id: careerBusiness, parentID: career, title: "业务理解", order: 1, colorKey: career),
        .init(id: careerAINative, parentID: career, title: "AI Native 系统能力", order: 2, colorKey: career),
        .init(id: personal, parentID: root, title: "个人系统", order: 1, colorKey: personal),
        .init(id: toughTrial, parentID: personal, title: "Tough Trial", order: 0, colorKey: personal),
        .init(id: taskTime, parentID: toughTrial, title: "任务与时间管理", order: 0, colorKey: personal),
        .init(id: growthReview, parentID: toughTrial, title: "成长与复盘", order: 1, colorKey: personal),
        .init(id: assistantWorkbench, parentID: toughTrial, title: "AI 助手与开发工作台联动", order: 2, colorKey: personal),
        .init(id: creation, parentID: root, title: "创造与表达", order: 2, colorKey: creation),
        .init(id: mangaVideo, parentID: creation, title: "AI 漫画与视频", order: 0, colorKey: creation),
        .init(id: craft, parentID: mangaVideo, title: "创作能力与作品积累", order: 0, colorKey: creation),
        .init(id: parentEducation, parentID: mangaVideo, title: "父母教育内容", order: 1, colorKey: creation),
        .init(id: investorEducation, parentID: mangaVideo, title: "投资者教育内容", order: 2, colorKey: creation),
        .init(id: educationProduct, parentID: root, title: "投教产品探索", order: 3, colorKey: educationProduct),
        .init(id: fundGame, parentID: educationProduct, title: "基金学习游戏", order: 0, colorKey: educationProduct),
        .init(id: professionalKnowledge, parentID: fundGame, title: "专业知识逐步解锁", order: 0, colorKey: educationProduct),
        .init(id: toolMechanics, parentID: fundGame, title: "工具与风险收益机制", order: 1, colorKey: educationProduct),
        .init(id: aiExperience, parentID: fundGame, title: "AI 文字与视频体验", order: 2, colorKey: educationProduct),
        .init(id: leisure, parentID: root, title: "兴趣与休息", order: 4, colorKey: leisure),
        .init(id: retro, parentID: leisure, title: "游戏与复古体验", order: 0, colorKey: leisure),
    ]
}
