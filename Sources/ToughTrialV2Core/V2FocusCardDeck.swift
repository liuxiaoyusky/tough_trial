import Foundation

public struct V2RestCard: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String

    public init?(title: String, id: String = UUID().uuidString) {
        guard let title = title.trimmedIfNotEmpty, !id.isEmpty else { return nil }
        self.id = id
        self.title = title
    }

    private init(builtin id: String, title: String) {
        self.id = id
        self.title = title
    }

    public static let defaults: [Self] = [
        .init(builtin: "window", title: "看着窗外发一会儿呆"),
        .init(builtin: "water", title: "喝一杯水"),
        .init(builtin: "stretch", title: "舒展一下身体"),
        .init(builtin: "walk", title: "随意走一走"),
        .init(builtin: "eyes", title: "闭一会儿眼睛")
    ]
}

public struct V2FocusDeckPreferences: Codable, Equatable, Sendable {
    public let scheduleDocumentID: String
    public var focusThemeIDs: [String]
    public var customRestCards: [V2RestCard]

    public init(scheduleDocumentID: String, focusThemeIDs: [String] = [], customRestCards: [V2RestCard] = []) {
        self.scheduleDocumentID = scheduleDocumentID
        self.focusThemeIDs = focusThemeIDs
        self.customRestCards = customRestCards
    }
}

public enum V2FocusCardMode: String, Codable, CaseIterable, Sendable { case deep, light, rest }
public enum V2FocusCardMixFilter: String, Codable, CaseIterable, Sendable { case all, tasksOnly, materialsOnly }
public enum V2FocusCardSearchScope: String, Codable, CaseIterable, Sendable { case currentPool, library }

public struct V2FocusThemeNode: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let path: [String]
}

public struct V2FocusThemeValidation: Codable, Equatable, Sendable {
    public let themeIDs: [String]
    public let unavailableIDs: [String]
    public let availableCount: Int
    public var missingCount: Int { max(0, 2 - themeIDs.count) }
    public var isValid: Bool { (2...4).contains(themeIDs.count) && unavailableIDs.isEmpty }

    public var message: String? {
        if availableCount < 2 { return "可选方向不足两个，请先在任务结构中维护方向。" }
        if !unavailableIDs.isEmpty { return "有 \(unavailableIDs.count) 个方向已失效，请重新选择。" }
        if missingCount > 0 { return "还需要选择 \(missingCount) 个方向。" }
        if themeIDs.count > 4 { return "最多选择四个方向，请先取消或替换。" }
        return nil
    }
}

public struct V2FocusCard: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case task, material, rest }

    public let kind: Kind
    public let targetID: String
    public let title: String
    public let firstStep: String?
    public var id: String { "\(kind.rawValue):\(targetID)" }
}

public struct V2FocusCardSearchResult: Codable, Equatable, Identifiable, Sendable {
    public let card: V2FocusCard
    public let context: String?
    public var id: String { card.id }
}

public enum V2FocusCardEngine {
    public static func eligibleThemeNodes(in tasks: [V2Task]) -> [V2FocusThemeNode] {
        let tree = FocusTree(tasks)
        return tree.themeNodes(in: tasks)
    }

    public static func validateFocusThemes(_ ids: [String], in tasks: [V2Task]) -> V2FocusThemeValidation {
        validateFocusThemes(ids, nodes: eligibleThemeNodes(in: tasks))
    }

    private static func validateFocusThemes(_ ids: [String], nodes: [V2FocusThemeNode]) -> V2FocusThemeValidation {
        let available = Set(nodes.map(\.id))
        var seen = Set<String>()
        let distinct = ids.filter { seen.insert($0).inserted }
        return .init(themeIDs: distinct.filter(available.contains),
                     unavailableIDs: distinct.filter { !available.contains($0) }, availableCount: available.count)
    }

    public static func isDescendantOrSelf(taskID: String, of ancestorID: String, in tasks: [V2Task]) -> Bool {
        FocusTree(tasks).path(to: taskID)?.contains(where: { $0.id == ancestorID }) == true
    }

    public static func deepPool(in snapshot: V2AppSnapshot, preferences: V2FocusDeckPreferences) -> [V2FocusCard] {
        pool(mode: .deep, in: snapshot, preferences: preferences)
    }

    public static func lightPool(mixFilter: V2FocusCardMixFilter = .all, in snapshot: V2AppSnapshot,
                                 preferences: V2FocusDeckPreferences, transcriptions: [V2TranscriptionRecord] = []) -> [V2FocusCard] {
        pool(mode: .light, mixFilter: mixFilter, in: snapshot, preferences: preferences, transcriptions: transcriptions)
    }

    public static func restPool(preferences: V2FocusDeckPreferences) -> [V2FocusCard] {
        var seen = Set<String>()
        return (V2RestCard.defaults + preferences.customRestCards).compactMap { card in
            guard card.title.trimmedIfNotEmpty != nil, seen.insert(card.id).inserted else { return nil }
            return .init(kind: .rest, targetID: card.id, title: card.title, firstStep: nil)
        }
    }

    public static func drawNext(from cards: [V2FocusCard], excluding previousID: String?, seed: UInt64) -> V2FocusCard? {
        var seen = Set<String>()
        let distinct = cards.filter { seen.insert($0.id).inserted }
        guard distinct.count > 1 else { return distinct.first }
        let candidates = distinct.filter { $0.id != previousID }
        var generator = FocusRandom(seed: seed)
        return candidates.randomElement(using: &generator)
    }

    public static func search(query: String, scope: V2FocusCardSearchScope, mode: V2FocusCardMode,
                              mixFilter: V2FocusCardMixFilter = .all, in snapshot: V2AppSnapshot,
                              preferences: V2FocusDeckPreferences, transcriptions: [V2TranscriptionRecord] = []) -> [V2FocusCardSearchResult] {
        let materials = MaterialSearchIndex(snapshot, transcriptions: transcriptions)
        let cards = scope == .currentPool
            ? pool(mode: mode, mixFilter: mixFilter, in: snapshot, preferences: preferences, transcriptions: transcriptions)
            : executableTasks(in: snapshot).map(taskCard) + materials.cards
        let tasks = snapshot.tasks.firstValuesByID
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return cards.compactMap { card in
            if query.isEmpty || card.title.localizedStandardContains(query) { return .init(card: card, context: nil) }
            switch card.kind {
            case .task:
                guard let task = tasks[card.targetID] else { return nil }
                let match = [task.firstStep, task.note].compactMap { $0 }.first { $0.localizedStandardContains(query) }
                return match.map { .init(card: card, context: $0) }
            case .material:
                return materials.match(card: card, query: query)
            case .rest:
                return nil
            }
        }
    }

    /// Filters intersect. Passing no themes browses all local materials, including unassigned ones.
    public static func searchMaterials(query: String, themeIDs: [String]? = nil, status: V2CaptureDigestStatus? = nil,
                                       in snapshot: V2AppSnapshot,
                                       transcriptions: [V2TranscriptionRecord] = []) -> [V2FocusCardSearchResult] {
        let index = MaterialSearchIndex(snapshot, transcriptions: transcriptions)
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let themes = themeIDs.map(Set.init)
        return index.allCards.compactMap { card in
            guard let meta = index.metadata[card.targetID],
                  status == nil || status == index.status(of: meta),
                  themes?.isDisjoint(with: meta.focusThemeIDs) != true else { return nil }
            if query.isEmpty || card.title.localizedStandardContains(query) { return .init(card: card, context: nil) }
            return index.match(card: card, query: query)
        }
    }

    private static func pool(mode: V2FocusCardMode, mixFilter: V2FocusCardMixFilter = .all, in snapshot: V2AppSnapshot,
                             preferences: V2FocusDeckPreferences, transcriptions: [V2TranscriptionRecord] = []) -> [V2FocusCard] {
        if let documentID = snapshot.scheduleDocumentState?.document.id, documentID != preferences.scheduleDocumentID {
            return mode == .rest ? restPool(preferences: .init(scheduleDocumentID: documentID)) : []
        }
        if mode == .rest { return restPool(preferences: preferences) }
        let tree = FocusTree(snapshot.tasks)
        let validation = validateFocusThemes(preferences.focusThemeIDs, nodes: tree.themeNodes(in: snapshot.tasks))
        guard (2...4).contains(validation.themeIDs.count) else { return [] }
        let themes = Set(validation.themeIDs)
        let energy: V2TaskEnergyLevel = mode == .deep ? .deep : .light
        let tasks = mode == .light && mixFilter == .materialsOnly ? [] : executableTasks(in: snapshot).filter { task in
            task.energyLevel == energy && tree.path(to: task.id)?.contains(where: { themes.contains($0.id) }) == true
        }.map(taskCard)
        guard mode == .light, mixFilter != .tasksOnly else { return tasks }
        let index = MaterialSearchIndex(snapshot, transcriptions: transcriptions)
        return tasks + index.cards.filter { card in
            guard let meta = index.metadata[card.targetID], index.status(of: meta) == .unread else { return false }
            return !themes.isDisjoint(with: meta.focusThemeIDs)
        }
    }

    private static func executableTasks(in snapshot: V2AppSnapshot) -> [V2Task] {
        let containers = Set(snapshot.tasks.filter { $0.status != .archived }.compactMap(\.parentID))
        let running = Set(snapshot.executionSegments.filter { $0.endAt == nil }.compactMap(\.taskID))
        let templates = Set(snapshot.recurringRules.map(\.taskID))
        let positions = V2SchedulePositions(tasks: snapshot.tasks, plans: [])
        return snapshot.tasks.filter { task in
            (task.status == .notStarted || task.status == .paused) && task.kind != .goal
                && !containers.contains(task.id) && !running.contains(task.id) && !templates.contains(task.id)
                && !positions.duplicateTasks.contains(task.id)
        }
    }

    private static func taskCard(_ task: V2Task) -> V2FocusCard {
        let noteStep = task.note.split(whereSeparator: \.isNewline).lazy.compactMap { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#") || text.hasPrefix("<!--") || text.hasPrefix("```") || text.hasPrefix("![")
                || text.hasPrefix(">") || text.allSatisfy({ "-*_ ".contains($0) }) { return nil as String? }
            let action = ["- [ ] ", "- ", "* ", "+ "].first { text.hasPrefix($0) }
            return (action.map { String(text.dropFirst($0.count)) } ?? text).trimmedIfNotEmpty
        }.first
        return .init(kind: .task, targetID: task.id, title: task.title,
                     firstStep: task.firstStep?.trimmedIfNotEmpty ?? noteStep ?? "先打开任务，写下第一步")
    }
}

private struct FocusTree {
    let byID: [String: V2Task]
    let duplicateIDs: Set<String>

    init(_ tasks: [V2Task]) {
        byID = tasks.firstValuesByID
        duplicateIDs = Set(Dictionary(grouping: tasks.map(\.id), by: { $0 }).filter { $0.value.count > 1 }.keys)
    }

    func path(to id: String) -> [V2Task]? {
        var seen = Set<String>()
        var result: [V2Task] = []
        var cursor: String? = id
        while let current = cursor {
            guard seen.insert(current).inserted, !duplicateIDs.contains(current),
                  let task = byID[current], task.status != .archived else { return nil }
            result.append(task)
            cursor = task.parentID
        }
        return result.reversed()
    }

    func themeNodes(in tasks: [V2Task]) -> [V2FocusThemeNode] {
        tasks.compactMap { task in
            guard task.id != V2DirectionTreeDefinition.root, task.growth != nil,
                  let path = path(to: task.id) else { return nil }
            return .init(id: task.id, path: path.map(\.title))
        }
    }
}

private struct MaterialSearchIndex {
    let metadata: [String: V2CaptureMaterialMeta]
    let entries: [V2CaptureEntry]
    let entriesByID: [String: V2CaptureEntry]
    let transcriptions: [String: V2TranscriptionRecord]
    let availableAssets: Set<String>
    let liveActionIDs: Set<String>

    init(_ snapshot: V2AppSnapshot, transcriptions: [V2TranscriptionRecord]) {
        metadata = snapshot.captureMaterials
        entries = snapshot.capture.latestEntries.sorted { lhs, rhs in
            lhs.recordedAt == rhs.recordedAt ? lhs.id < rhs.id : lhs.recordedAt > rhs.recordedAt
        }
        entriesByID = entries.firstValuesByID
        self.transcriptions = Dictionary(transcriptions.filter { $0.status == .complete }.map { ($0.id.uuidString, $0) },
                                         uniquingKeysWith: { first, _ in first })
        availableAssets = Set(snapshot.capture.assets.map(\.id))
        liveActionIDs = Set(metadata.values.flatMap(\.derivedActions).filter(snapshot.isLiveMaterialAction).map(\.id))
    }

    var cards: [V2FocusCard] { materialCards(requireReadable: true) }
    var allCards: [V2FocusCard] { materialCards(requireReadable: false) }

    func status(of meta: V2CaptureMaterialMeta) -> V2CaptureDigestStatus {
        if meta.derivedActions.contains(where: { liveActionIDs.contains($0.id) }) { return .converted }
        return meta.openedAt == nil ? .unread : .reading
    }

    private func materialCards(requireReadable: Bool) -> [V2FocusCard] {
        entries.compactMap { entry in
            guard let meta = metadata[entry.id] else { return nil }
            let transcript = meta.transcriptionID.flatMap { transcriptions[$0] }
            let original = entry.text.trimmedIfNotEmpty
            let readable = original != nil || meta.sourceURL != nil || transcript?.transcript.trimmedIfNotEmpty != nil
                || entry.blocks.contains { $0.assetID.map(availableAssets.contains) == true }
            guard !requireReadable || readable else { return nil }
            let title = meta.titleOverride ?? transcript?.title ?? original.map { V2TaskDocumentContent.split($0).title }
                ?? meta.sourceURL ?? "随手记资料"
            return .init(kind: .material, targetID: entry.id, title: title, firstStep: nil)
        }
    }

    func match(card: V2FocusCard, query: String) -> V2FocusCardSearchResult? {
        guard let meta = metadata[card.targetID], let entry = entriesByID[card.targetID] else { return nil }
        let transcript = meta.transcriptionID.flatMap { transcriptions[$0] }
        if let thought = meta.thoughts.first(where: { $0.text.localizedStandardContains(query) }) {
            return .init(card: card, context: "我的想法 · " + thought.text)
        }
        let content = [entry.text, meta.summary, meta.sourceURL, transcript?.title, transcript?.transcript].compactMap { $0 }
        return content.first(where: { $0.localizedStandardContains(query) }).map { .init(card: card, context: $0) }
    }
}

private struct FocusRandom: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
        seed &+= 0x9e3779b97f4a7c15
        var value = seed
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return value ^ (value >> 31)
    }
}

public extension V2Engine {
    func focusPreferences(scheduleDocumentID: String) -> V2FocusDeckPreferences {
        snapshot.focusDeckPreferences?[scheduleDocumentID] ?? .init(scheduleDocumentID: scheduleDocumentID)
    }

    @discardableResult
    func saveFocusThemes(_ ids: [String], scheduleDocumentID: String) throws -> V2FocusDeckPreferences {
        try commitHost { next in
            let validation = V2FocusCardEngine.validateFocusThemes(ids, in: next.tasks)
            guard validation.isValid else {
                throw V2EngineError.invalidScheduleOperation(validation.message ?? "请选择两个到四个方向。")
            }
            var all = next.focusDeckPreferences ?? [:]
            var preferences = all[scheduleDocumentID] ?? .init(scheduleDocumentID: scheduleDocumentID)
            preferences.focusThemeIDs = validation.themeIDs
            all[scheduleDocumentID] = preferences
            next.focusDeckPreferences = all
            return preferences
        }
    }

    @discardableResult
    func addCustomRestCard(title: String, scheduleDocumentID: String) throws -> V2RestCard {
        guard let card = V2RestCard(title: title) else { throw V2EngineError.blankTitle }
        return try commitHost { next in
            var all = next.focusDeckPreferences ?? [:]
            var preferences = all[scheduleDocumentID] ?? .init(scheduleDocumentID: scheduleDocumentID)
            preferences.customRestCards.append(card)
            all[scheduleDocumentID] = preferences
            next.focusDeckPreferences = all
            return card
        }
    }
}
