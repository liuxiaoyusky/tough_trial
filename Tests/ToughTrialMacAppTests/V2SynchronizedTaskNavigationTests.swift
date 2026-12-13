import XCTest
import ToughTrialV2Core
@testable import ToughTrialMac

@MainActor
final class V2SynchronizedTaskNavigationTests: XCTestCase {
    func testOpenCurrentOrCompletedAfterSyncUsesMatchingTaskAndResetsFilters() throws {
        let engine = V2Engine()
        let active = try engine.createTask(title: "Imported current")
        let completed = try engine.createTask(title: "Imported completed")
        _ = try engine.completeTask(id: completed.id)
        let store = V2AppStore(engine: engine)
        store.openSynchronizedTasks(completed: false)
        XCTAssertEqual(store.taskNavigation?.taskID, active.id)
        XCTAssertEqual(store.taskNavigation?.destination, .list)
        XCTAssertEqual(store.taskNavigation?.listFilter, .current)
        XCTAssertEqual(store.taskNavigation?.clearListFilters, true)
        store.openSynchronizedTasks(completed: true)
        XCTAssertEqual(store.taskNavigation?.taskID, completed.id)
        XCTAssertEqual(store.taskNavigation?.listFilter, .completed)
        XCTAssertFalse(store.taskNavigation?.openDetails ?? true)
        XCTAssertEqual(store.state.flattenTasks().count, 2)
    }

    func testEmptyCompletedListStillProducesNavigationAndNeverChangesTasks() throws {
        let engine = V2Engine()
        _ = try engine.createTask(title: "Still current")
        let original = engine.snapshot.tasks
        let store = V2AppStore(engine: engine)
        store.openSynchronizedTasks(completed: true)
        XCTAssertEqual(store.taskNavigation?.taskID, "")
        XCTAssertEqual(store.taskNavigation?.listFilter, .completed)
        XCTAssertEqual(store.taskNavigation?.clearListFilters, true)
        XCTAssertEqual(engine.snapshot.tasks, original)
    }
}
