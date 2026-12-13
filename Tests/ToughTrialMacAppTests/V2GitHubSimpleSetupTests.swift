import Foundation
import XCTest
import ToughTrialV2Core
@testable import ToughTrialMac

@MainActor
final class V2GitHubSimpleSetupTests: XCTestCase {
    func testUniqueScheduleIsSelectedWithoutRepositoryOrFileSteps() async throws {
        let model = makeModel(mode: "single")
        model.start(account: "ui-test")
        await wait { !model.busy }
        XCTAssertTrue(model.complete)
        XCTAssertEqual(model.selection?.location.path, "personal/schedule.md")
    }
    func testMultipleSchedulesAreNeverChosenBySize() async throws {
        let model = makeModel(mode: "multiple")
        model.start(account: "ui-test")
        await wait { !model.busy }
        XCTAssertEqual(model.targets.count, 2)
        XCTAssertNil(model.selection)
        model.select(model.targets[0])
        XCTAssertEqual(model.selection, model.targets[0])
    }
    func testRepositoryPaginationContinuesEvenWhenFirstPageIsUnusable() async throws {
        var pages: [Int] = []
        let repos = (1...100).map { repo($0, writable: false) }
        let chosen = repo(101)
        let transport = V2GitHubFlowUITestTransport(mode: "single")
        let model = V2GitHubSimpleSetupModel(repositories: { page in
            pages.append(page); return page == 1 ? repos : [chosen]
        }, discover: { location, continuation in
            try await V2GitHubScheduleDiscoveryClient(transport: transport).discover(location: location, token: "synthetic", continuing: continuation)
        })
        model.start(account: "ui-test")
        await wait { !model.busy }
        XCTAssertEqual(pages, [1, 2])
        XCTAssertEqual(model.selection?.repository.id, 101)
    }
    func testFailedDiscoveryCannotCreateStorage() async throws {
        var creates = 0
        let repository = repo(1)
        let model = V2GitHubSimpleSetupModel(repositories: { _ in [repository] }, discover: { _, _ in
            throw URLError(.notConnectedToInternet)
        }, create: { creates += 1; return repository })
        model.start(account: "ui-test")
        await wait { !model.busy }
        model.createStorage()
        XCTAssertFalse(model.complete)
        XCTAssertNotNil(model.issue)
        XCTAssertEqual(creates, 0)
    }
    func testCreationNeedsExplicitActionAndUnknownOutcomeMustBeSearchedAgain() async throws {
        var creates = 0
        let model = V2GitHubSimpleSetupModel(repositories: { _ in [] }, create: {
            creates += 1; throw URLError(.timedOut)
        })
        model.start(account: "ui-test")
        await wait { !model.busy }
        XCTAssertEqual(creates, 0)
        model.createStorage(); model.createStorage()
        await wait { !model.busy }
        XCTAssertEqual(creates, 1)
        XCTAssertTrue(model.creationUncertain)
        model.createStorage()
        XCTAssertEqual(creates, 1)
    }
    func testExistingDefaultStorageIsReusedWithoutPost() async throws {
        var creates = 0
        let repository = repo(1, name: "ToughTrial-Data")
        let transport = V2GitHubFlowUITestTransport(mode: "empty")
        let model = V2GitHubSimpleSetupModel(repositories: { _ in [repository] }, discover: { location, continuation in
            try await V2GitHubScheduleDiscoveryClient(transport: transport).discover(location: location, token: "synthetic", continuing: continuation)
        }, create: { creates += 1; return repository })
        model.start(account: "ui-test")
        await wait { !model.busy }
        XCTAssertTrue(model.complete)
        model.createStorage()
        await wait { !model.busy }
        XCTAssertEqual(creates, 0)
        XCTAssertEqual(model.selection?.repository.id, 1)
        XCTAssertNil(model.selection?.schedule)
    }
    func testCancellationRejectsLateSearchAndClearsOldAccountOptions() async throws {
        let repository = repo(1)
        var release: CheckedContinuation<[V2GitHubRepository], Never>?
        let model = V2GitHubSimpleSetupModel(repositories: { _ in
            await withCheckedContinuation { release = $0 }
        })
        model.start(account: "old-account")
        await wait { release != nil }
        model.cancel()
        release?.resume(returning: [repository])
        await Task.yield()
        XCTAssertFalse(model.complete)
        XCTAssertTrue(model.targets.isEmpty)
        XCTAssertNil(model.selection)
    }
    func testUnwritableDefaultRepositoryDoesNotLoopThroughCreation() async throws {
        var creates = 0
        let repository = repo(1, name: "ToughTrial-Data", writable: false)
        let model = V2GitHubSimpleSetupModel(repositories: { _ in [repository] }, create: { creates += 1; return repository })
        model.start(account: "ui-test")
        await wait { !model.busy }
        model.createStorage()
        XCTAssertTrue(model.complete)
        XCTAssertTrue(model.defaultStorageUnavailable)
        XCTAssertEqual(creates, 0)
    }
    private func makeModel(mode: String) -> V2GitHubSimpleSetupModel {
        let repository = repo(1)
        let transport = V2GitHubFlowUITestTransport(mode: mode)
        return V2GitHubSimpleSetupModel(repositories: { _ in [repository] }, discover: { location, continuation in
            try await V2GitHubScheduleDiscoveryClient(transport: transport).discover(location: location, token: "synthetic", continuing: continuation)
        })
    }
    private func repo(_ id: Int, name: String = "data", writable: Bool = true) -> V2GitHubRepository {
        let value: [String: Any] = ["id": id, "full_name": "ui-test/\(name)", "default_branch": "main", "private": true, "archived": false, "permissions": ["push": writable]]
        return try! JSONDecoder().decode(V2GitHubRepository.self, from: JSONSerialization.data(withJSONObject: value))
    }
    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<1200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for discovery")
    }
}
