import Foundation

public struct V2ActivityTimeReport: Equatable, Sendable {
    public struct TagTotal: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var duration: TimeInterval
        public var archived: Bool
        public var fractionOfRecordedTime: Double

        fileprivate init(id: String, name: String, duration: TimeInterval, archived: Bool, totalDuration: TimeInterval) {
            self.id = id
            self.name = name
            self.duration = duration
            self.archived = archived
            fractionOfRecordedTime = totalDuration > 0 ? duration / totalDuration : 0
        }
    }

    public struct GroupTotal: Equatable, Identifiable, Sendable {
        public var id: String
        public var duration: TimeInterval
        public var tags: [TagTotal]
        public var fractionOfRecordedTime: Double

        fileprivate init(id: String, duration: TimeInterval, tags: [TagTotal], totalDuration: TimeInterval) {
            self.id = id
            self.duration = duration
            self.tags = tags
            fractionOfRecordedTime = totalDuration > 0 ? duration / totalDuration : 0
        }
    }

    public var dayStart: Date
    public var totalDuration: TimeInterval
    public var unclassifiedDuration: TimeInterval
    public var groups: [GroupTotal]
    public var hasOverlappingSegments: Bool

    public var unclassifiedFractionOfRecordedTime: Double {
        totalDuration > 0 ? unclassifiedDuration / totalDuration : 0
    }

    private init(
        dayStart: Date,
        totalDuration: TimeInterval,
        unclassifiedDuration: TimeInterval,
        groups: [GroupTotal],
        hasOverlappingSegments: Bool
    ) {
        self.dayStart = dayStart
        self.totalDuration = totalDuration
        self.unclassifiedDuration = unclassifiedDuration
        self.groups = groups
        self.hasOverlappingSegments = hasOverlappingSegments
    }

    /// Sums real execution-segment intersections with a local calendar day.
    /// Overlaps remain additive and are surfaced as a review flag.
    public static func calculate(
        date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        segments: [V2ExecutionSegment],
        tasks: [V2Task],
        tags: [V2ActivityTag]
    ) -> V2ActivityTimeReport {
        guard let day = calendar.dateInterval(of: .day, for: date) else {
            return .init(dayStart: date, totalDuration: 0, unclassifiedDuration: 0,
                         groups: [], hasOverlappingSegments: false)
        }

        let tasksByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tagsByID = Dictionary(tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var durationByTag: [String: TimeInterval] = [:]
        var durationByGroup: [String: TimeInterval] = [:]
        var unclassifiedDuration: TimeInterval = 0
        var totalDuration: TimeInterval = 0
        var clipped: [(start: Date, end: Date)] = []

        for segment in segments {
            let start = max(segment.startAt, day.start)
            let segmentEnd = min(segment.endAt ?? now, now)
            let end = min(segmentEnd, day.end)
            guard end > start else { continue }

            let duration = end.timeIntervalSince(start)
            totalDuration += duration
            clipped.append((start, end))

            if let taskID = segment.taskID,
               let assignment = tasksByID[taskID]?.activityTag,
               let tag = tagsByID[assignment.tagID] {
                durationByTag[tag.id, default: 0] += duration
                durationByGroup[tag.group, default: 0] += duration
            } else {
                unclassifiedDuration += duration
            }
        }

        let groupedTagTotals = Dictionary(grouping: durationByTag.keys.compactMap { id -> (String, TagTotal)? in
            guard let tag = tagsByID[id], let duration = durationByTag[id] else { return nil }
            return (tag.group, TagTotal(id: tag.id, name: tag.name, duration: duration,
                                        archived: tag.archived, totalDuration: totalDuration))
        }, by: { $0.0 })
        let groups = durationByGroup.keys.sorted().map { groupID in
            let groupTags = (groupedTagTotals[groupID] ?? []).map { $0.1 }.sorted {
                if $0.duration != $1.duration { return $0.duration > $1.duration }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return GroupTotal(id: groupID, duration: durationByGroup[groupID] ?? 0,
                              tags: groupTags, totalDuration: totalDuration)
        }
        let orderedIntervals = clipped.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.end < $1.end
        }
        var latestEnd: Date?
        var hasOverlap = false
        for interval in orderedIntervals {
            if let latestEnd, interval.start < latestEnd { hasOverlap = true }
            if latestEnd == nil || interval.end > latestEnd! { latestEnd = interval.end }
        }

        return .init(dayStart: day.start, totalDuration: totalDuration,
                     unclassifiedDuration: unclassifiedDuration, groups: groups,
                     hasOverlappingSegments: hasOverlap)
    }
}
