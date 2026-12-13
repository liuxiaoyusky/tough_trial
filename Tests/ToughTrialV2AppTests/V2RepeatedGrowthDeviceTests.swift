import XCTest
import ToughTrialV2Core
@testable import ToughTrial

/// Requires a one-use, locally transferred request. No personal IDs are bundled.
@MainActor
final class V2RepeatedGrowthDeviceTests: XCTestCase {
    func testApplyAuthorizedRepeatActions() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Authorized physical phone only")
        #else
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard env["TOUGH_TRIAL_REPEAT_IMPORT"] == "1", env["TOUGH_TRIAL_UI_TESTING"] == "1" else {
            throw XCTSkip("Explicit import and isolated host UI required")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("growth-repeat-request.json")
        guard FileManager.default.fileExists(atPath: file.path) else { throw XCTSkip("One-use request required") }
        let request = try JSONDecoder().decode(Request.self, from: Data(contentsOf: file))
        guard request.apply, !request.requestID.isEmpty, request.trees.count == 4,
              request.trees.allSatisfy({ $0.actions.count == 3 }) else { throw Failure.request }
        let store = V2JSONSnapshotStore(fileURL: try V2JSONSnapshotStore.defaultFileURL())
        let before = try store.load()
        let additions = try request.trees.map { item -> (root: V2Task, drafts: [V2GrowthTaskDraft]) in
            guard let root = before.tasks.first(where: { $0.id == item.id }), root.title == item.title,
                  root.growth?.initialTaskIDs?.count == 6 else { throw Failure.changed }
            return (root, item.actions.map { .init(title: $0.title, note: $0.note) })
        }
        let backup = store.fileURL.appendingPathExtension("repeat-\(request.requestID).backup")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try Data(contentsOf: store.fileURL).write(to: backup, options: .withoutOverwriting)
        }
        let engine = V2Engine(snapshot: before, store: store, reconcileExecutions: false)
        let receipt = try engine.addRepeatableGrowthActions(additions, requestID: request.requestID)
        let saved = try store.load()
        XCTAssertEqual(saved.tasks.count, before.tasks.count + 12)
        for task in before.tasks { XCTAssertEqual(saved.tasks.first { $0.id == task.id }, task) }
        XCTAssertEqual(saved.executionSegments, before.executionSegments)
        XCTAssertEqual(saved.planItems, before.planItems)
        XCTAssertEqual(saved.capture, before.capture)
        XCTAssertEqual(receipt.changes.count, 12)
        try FileManager.default.removeItem(at: file)
        print("REPEAT_ACTIONS_SAVED trees=4 branches=12 originalTasksPreserved=true executionPreserved=true")
        #endif
    }
    private struct Request: Decodable {
        var apply: Bool
        var requestID: String
        var trees: [Tree]
    }
    private struct Tree: Decodable { var id: String; var title: String; var actions: [Action] }
    private struct Action: Decodable { var title: String; var note: String }
    private enum Failure: Error { case request, changed }
}
