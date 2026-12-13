import SwiftUI

private struct V2ScheduleHighlightKey: EnvironmentKey {
    static let defaultValue: Set<String> = []
}

extension EnvironmentValues {
    var scheduleHighlightedIDs: Set<String> {
        get { self[V2ScheduleHighlightKey.self] }
        set { self[V2ScheduleHighlightKey.self] = newValue }
    }
}
