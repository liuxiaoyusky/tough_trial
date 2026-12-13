import XCTest
@testable import ToughTrialMac

@MainActor
final class V2NavigationTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "navigation-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testFreshNavigationAndLegacyMigration() throws {
        let defaults = defaults()
        let expected: [V2NavigationID] = [.today, .tasks, .assistant, .exploration, .morePlugins]
        XCTAssertEqual(V2NavigationStore(defaults: defaults).orderedTabs, expected)
        let old = V2NavigationPreferences(schemaVersion: 1, orderedTabIDs: ["assistant", "capture", "transcription", "morePlugins"])
        defaults.set(try JSONEncoder().encode(old), forKey: "navigation.preferences.v1")
        let migrated = V2NavigationStore(defaults: defaults)
        XCTAssertEqual(migrated.orderedTabs, expected)
        XCTAssertEqual(migrated.preferences.schemaVersion, 3)
        XCTAssertEqual(V2NavigationStore(defaults: defaults).orderedTabs, expected)
    }

    func testV2DefaultMigratesButCustomOrderRemainsUntouched() throws {
        let defaultIDs = ["today", "tasks", "assistant", "morePlugins"]
        let defaultStore = defaults()
        defaultStore.set(try JSONEncoder().encode(V2NavigationPreferences(schemaVersion: 2, orderedTabIDs: defaultIDs)),
            forKey: "navigation.preferences.v1")
        XCTAssertEqual(V2NavigationStore(defaults: defaultStore).orderedTabs,
            [.today, .tasks, .assistant, .exploration, .morePlugins])

        let customDefaults = defaults()
        let customIDs = ["tasks", "assistant", "transcription", "today", "morePlugins"]
        customDefaults.set(try JSONEncoder().encode(V2NavigationPreferences(schemaVersion: 2, orderedTabIDs: customIDs)),
            forKey: "navigation.preferences.v1")
        XCTAssertEqual(V2NavigationStore(defaults: customDefaults).orderedTabs.compactMap(\.rawValue), customIDs)
    }

    func testNewCustomizationSurvivesRestartAndDisabledModuleIsRemoved() {
        let defaults = defaults()
        let all = Set(V2NavigationID.allCases)
        let store = V2NavigationStore(defaults: defaults)
        XCTAssertTrue(store.remove(.assistant, availableIDs: all))
        XCTAssertTrue(store.add(.transcription, availableIDs: all))
        XCTAssertEqual(V2NavigationStore(defaults: defaults).orderedTabs,
            [.today, .tasks, .exploration, .transcription, .morePlugins])
        store.reconcile(availableIDs: all.subtracting([.transcription]))
        XCTAssertEqual(store.orderedTabs, [.today, .tasks, .exploration, .morePlugins])
        XCTAssertFalse(store.remove(.morePlugins, availableIDs: all))
    }
}
