import Foundation

public struct V2RecurringRuleVersion: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var effectiveDay: String
    public var title: String
    public var note: String
    public var isPaused: Bool
    public var isEnded: Bool

    public init(id: String = UUID().uuidString, effectiveDay: String, title: String, note: String = "", isPaused: Bool = false, isEnded: Bool = false) {
        self.id = id; self.effectiveDay = effectiveDay; self.title = title; self.note = note
        self.isPaused = isPaused; self.isEnded = isEnded
    }
}

public struct V2RecurringRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var taskID: String
    public var timeZoneIdentifier: String
    public var createdAt: Date
    public var versions: [V2RecurringRuleVersion]
    /// Templates referenced by preserved occurrences, excluded from future generation.
    public var historicalVersions: [V2RecurringRuleVersion]?

    public init(id: String, taskID: String, timeZoneIdentifier: String = "Asia/Hong_Kong", createdAt: Date, versions: [V2RecurringRuleVersion], historicalVersions: [V2RecurringRuleVersion]? = nil) {
        self.id = id; self.taskID = taskID; self.timeZoneIdentifier = timeZoneIdentifier
        self.createdAt = createdAt; self.versions = versions; self.historicalVersions = historicalVersions
    }
    public func version(on day: String) -> V2RecurringRuleVersion? {
        versions.filter { $0.effectiveDay <= day }.max {
            $0.effectiveDay == $1.effectiveDay ? $0.id < $1.id : $0.effectiveDay < $1.effectiveDay
        }
    }
}

public struct V2DailyOccurrence: Codable, Equatable, Sendable {
    public var ruleID: String
    public var localDay: String
    public var templateVersionID: String
    public var timeZoneIdentifier: String
    public var originalTitle: String
    public var originalNote: String

    public init(ruleID: String, localDay: String, templateVersionID: String, timeZoneIdentifier: String,
                originalTitle: String, originalNote: String) {
        self.ruleID = ruleID; self.localDay = localDay; self.templateVersionID = templateVersionID
        self.timeZoneIdentifier = timeZoneIdentifier; self.originalTitle = originalTitle; self.originalNote = originalNote
    }
    public var planID: String { "daily:\(ruleID):\(localDay)" }
}
