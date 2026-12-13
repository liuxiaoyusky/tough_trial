import Foundation

/// The same permanent feature scope applies to reviewers and App Store users.
enum V2ReleaseScope {
    static var isAppStore: Bool {
#if os(iOS) && TOUGH_TRIAL_APP_STORE
        true
#else
        false
#endif
    }

    static func allows(moduleID: String) -> Bool {
        !isAppStore || ["core.tasks", "core.sync"].contains(moduleID)
    }

    static func allows(navigationID: V2NavigationID) -> Bool {
        !isAppStore || [.today, .tasks, .morePlugins].contains(navigationID)
    }
}
