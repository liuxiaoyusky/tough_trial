import Foundation
import XCTest
import ToughTrialV2Core
@testable import ToughTrialMac

@MainActor
final class V2GitHubSyncFlowTests: XCTestCase {
    func testExistingBranchIsRetainedAndSingleScheduleIsAutoSelectedOnlyAfterCompleteScan() async throws {
        let docs = Dictionary(uniqueKeysWithValues: (0..<24).map { (String(format: "a%02d.md", $0), "not a schedule") })
            .merging(["z-schedule.md": try markdown(documentID: "chosen")]) { _, newer in newer }
        let current = location(branch: "feature")
        let model = makeModel(files: docs, current: current)

        model.beginIfNeeded()
        await wait { !model.isDiscovering }

        XCTAssertEqual(model.branch, "feature")
        XCTAssertFalse(model.scanIsComplete)
        XCTAssertNil(model.selectedCandidateID)

        model.continueSearch()
        await wait { !model.isDiscovering }

        XCTAssertTrue(model.scanIsComplete)
        XCTAssertEqual(model.candidates.count, 1)
        XCTAssertEqual(model.selectedCandidate?.location.path, "z-schedule.md")
        XCTAssertEqual(model.selectedCandidate?.location.branch, "feature")
    }

    func testMultipleSchedulesRequireAnExplicitSelection() async throws {
        let docs = [
            "schedule.md": try markdown(documentID: "root"),
            "personal/schedule.md": try markdown(documentID: "personal")
        ]
        let model = makeModel(files: docs, current: nil)
        model.beginIfNeeded()
        await wait { !model.isDiscovering }

        XCTAssertEqual(model.candidates.count, 2)
        XCTAssertNil(model.selectedCandidateID)
        XCTAssertNil(model.confirmationLocation)

        let chosen = try XCTUnwrap(model.candidates.first { $0.location.path == "personal/schedule.md" })
        model.selectCandidate(chosen.id)
        XCTAssertEqual(model.confirmationLocation?.path, "personal/schedule.md")
    }

    func testPartialSearchCannotOfferOrCreateANewSchedule() async throws {
        let docs = Dictionary(uniqueKeysWithValues: (0..<25).map { (String(format: "a%02d.md", $0), "not a schedule") })
        var readCount = 0
        let model = makeModel(files: docs, current: nil, read: { location in
            readCount += 1
            guard let content = docs[location.path] else { throw V2GitHubScheduleError.notFound }
            return .init(content: content, sha: Self.sha)
        })
        model.beginIfNeeded()
        await wait { !model.isDiscovering }

        XCTAssertFalse(model.scanIsComplete)
        XCTAssertFalse(model.noValidFilesFound)
        model.reviewNewFile()
        await Task.yield()
        XCTAssertEqual(model.phase, .files)
        XCTAssertEqual(readCount, 0)
    }

    func testEmptyRepositoryAllowsExplicitNewPathOnlyAfterCompleteSearch() async throws {
        let model = makeModel(files: [:], current: nil)
        model.beginIfNeeded()
        await wait { !model.isDiscovering }

        XCTAssertTrue(model.scanIsComplete)
        XCTAssertTrue(model.noValidFilesFound)
        model.newFilePath = "personal/schedule.md"
        model.reviewNewFile()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.phase, .confirmation)
        XCTAssertTrue(model.confirmationIsNewFile)
        XCTAssertEqual(model.confirmationLocation?.path, "personal/schedule.md")
    }

    func testManualPathCanBeVerifiedWhenRepositorySearchFails() async throws {
        let schedule = try markdown(documentID: "manual")
        let model = makeModel(files: [:], current: nil, manualDocuments: ["personal/schedule.md": schedule],
                              discover: { _, _ in throw V2GitHubScheduleError.requestFailed(503) })
        model.beginIfNeeded()
        await wait { !model.isDiscovering }

        XCTAssertFalse(model.scanIsComplete)
        XCTAssertNotNil(model.issue)
        model.manualPath = "personal/schedule.md"
        model.reviewManualPath()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.phase, .confirmation)
        XCTAssertEqual(model.confirmationLocation?.path, "personal/schedule.md")
        XCTAssertEqual(model.confirmationTaskCount, 0)
    }

    func testExistingInvalidMarkdownIsNeverOverwrittenAsANewSchedule() async throws {
        let model = makeModel(files: ["schedule.md": "some unrelated markdown"], current: nil)
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        XCTAssertTrue(model.noValidFilesFound)
        model.reviewNewFile()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.phase, .files)
        XCTAssertTrue(model.issue?.contains("schedule.md") == true)
    }

    func testLateBranchSearchResultCannotReplaceCurrentBranch() async throws {
        let files = ["schedule.md": try markdown(documentID: "branch")]
        let transport = FlowDiscoveryTransport(files: files)
        let mainResult = try await V2GitHubScheduleDiscoveryClient(transport: transport)
            .discover(location: location(branch: "main"), token: "synthetic")
        let featureResult = try await V2GitHubScheduleDiscoveryClient(transport: transport)
            .discover(location: location(branch: "feature"), token: "synthetic")
        let gate = DiscoveryGate()
        let model = makeModel(files: files, current: nil, discover: { location, _ in
            if location.branch == "main" { return await gate.hold(mainResult) }
            return featureResult
        })

        model.beginIfNeeded()
        await gate.waitUntilHolding()
        model.branch = "feature"
        model.scanBranch()
        await wait { !model.isDiscovering }
        XCTAssertEqual(model.candidates.first?.location.branch, "feature")

        await gate.release()
        await Task.yield()
        XCTAssertEqual(model.candidates.first?.location.branch, "feature")
    }

    func testChangingBranchClearsOldSelectionAndDiscoversNewBranch() async throws {
        let files = ["schedule.md": try markdown(documentID: "branch")]
        let model = makeModel(files: files, current: nil)
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        XCTAssertEqual(model.selectedCandidate?.location.branch, "main")

        model.branch = "release"
        model.scanBranch()
        XCTAssertNil(model.selectedCandidateID)
        await wait { !model.isDiscovering }

        XCTAssertEqual(model.selectedCandidate?.location.branch, "release")
        XCTAssertEqual(model.confirmationLocation?.branch, "release")
    }

    func testCancelBeforeConnectDoesNotSaveBindingOrStartSync() async throws {
        var configureCount = 0
        var syncCount = 0
        let model = makeModel(files: ["schedule.md": try markdown(documentID: "single")], current: nil,
                              configure: { _ in configureCount += 1 },
                              sync: { syncCount += 1 })
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        model.reviewSelectedCandidate()
        await wait { !model.isConnecting }
        model.cancelBeforeWrite()

        XCTAssertFalse(model.bindingIsSaved)
        XCTAssertFalse(model.mutationStarted)
        XCTAssertEqual(configureCount, 0)
        XCTAssertEqual(syncCount, 0)
    }

    func testDuplicateConnectStartsOnlyOneConfigurationAndSync() async throws {
        let docs = ["schedule.md": try markdown(documentID: "single")]
        var configureCount = 0
        var syncCount = 0
        let model = makeModel(files: docs, current: nil,
                              configure: { _ in configureCount += 1 },
                              sync: { syncCount += 1 })
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        model.reviewSelectedCandidate()
        await wait { !model.isConnecting }
        model.connectAndSync()
        model.connectAndSync()
        await wait { !model.isConnecting }

        XCTAssertEqual(configureCount, 1)
        XCTAssertEqual(syncCount, 1)
        XCTAssertEqual(model.phase, .result)
    }

    func testInitialMergeIsOnlyAppliedAfterConfirmationAndResultSurvivesRetry() async throws {
        let localTask = task("local-task", title: "本机任务")
        let remoteTask = task("remote-task", title: "远端任务")
        let local = document(documentID: "local-doc", tasks: [localTask])
        let remote = document(documentID: "remote-doc", tasks: [remoteTask])
        let proposal = try V2ScheduleInitialMerge(local: local, remote: remote, sha: sha)
        let state = V2ScheduleDocumentState(document: local)
        var connectedState = state
        var github = V2ScheduleGitHubState(location: location())
        github.initialMerge = proposal
        connectedState.github = github
        let snapshot = V2AppSnapshot(tasks: local.tasks, scheduleDocumentState: connectedState)
        let store = V2AppStore(engine: V2Engine(snapshot: snapshot, reconcileExecutions: false))
        let remoteText = try markdown(documentID: remote.id, tasks: remote.tasks)
        let model = makeModel(store: store, files: ["schedule.md": remoteText], current: nil,
                              configure: { _ in }, sync: {})
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        model.reviewSelectedCandidate()
        await wait { !model.isConnecting }
        model.connectAndSync()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.phase, .merge)
        XCTAssertEqual(Set(store.engine.snapshot.tasks.map(\.id)), Set([localTask.id]))
        XCTAssertNotNil(model.initialMerge)

        model.confirmMerge()
        await wait { !model.isConnecting }
        XCTAssertEqual(model.phase, .result)
        XCTAssertEqual(Set(store.engine.snapshot.tasks.map(\.id)), Set([localTask.id, remoteTask.id]))
        XCTAssertEqual(model.result?.importedTaskCount, 1)
    }

    func testCancelInitialMergeRetainsBothTaskSetsAndShowsResult() async throws {
        let localTask = task("local-task", title: "本机任务")
        let remoteTask = task("remote-task", title: "远端任务")
        let local = document(documentID: "local-doc", tasks: [localTask])
        let remote = document(documentID: "remote-doc", tasks: [remoteTask])
        let proposal = try V2ScheduleInitialMerge(local: local, remote: remote, sha: sha)
        var state = V2ScheduleDocumentState(document: local)
        var github = V2ScheduleGitHubState(location: location())
        github.initialMerge = proposal
        state.github = github
        let store = V2AppStore(engine: V2Engine(snapshot: V2AppSnapshot(tasks: local.tasks, scheduleDocumentState: state),
                                                reconcileExecutions: false))
        let remoteText = try markdown(documentID: remote.id, tasks: remote.tasks)
        let model = makeModel(store: store, files: ["schedule.md": remoteText], current: nil,
                              configure: { _ in }, sync: {})
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        model.reviewSelectedCandidate()
        await wait { !model.isConnecting }
        model.connectAndSync()
        await wait { !model.isConnecting }
        XCTAssertEqual(model.phase, .merge)

        model.cancelMerge()

        XCTAssertEqual(model.phase, .result)
        XCTAssertEqual(model.result?.outcome, .mergeCancelled)
        XCTAssertEqual(Set(store.engine.snapshot.tasks.map(\.id)), Set([localTask.id]))
        XCTAssertNil(store.engine.snapshot.scheduleDocumentState?.github?.initialMerge)
        XCTAssertEqual(store.engine.snapshot.scheduleDocumentState?.github?.location, location())
    }

    func testRetriedNoOpSyncKeepsTheOriginalImportSummary() async throws {
        let localTask = task("local-task", title: "本机任务")
        let remoteTask = task("remote-task", title: "远端任务")
        let local = document(documentID: "local-doc", tasks: [localTask])
        let remote = document(documentID: "remote-doc", tasks: [remoteTask])
        let proposal = try V2ScheduleInitialMerge(local: local, remote: remote, sha: sha)
        var state = V2ScheduleDocumentState(document: local)
        var github = V2ScheduleGitHubState(location: location())
        github.initialMerge = proposal
        state.github = github
        let store = V2AppStore(engine: V2Engine(snapshot: V2AppSnapshot(tasks: local.tasks, scheduleDocumentState: state),
                                                reconcileExecutions: false))
        let remoteText = try markdown(documentID: remote.id, tasks: remote.tasks)
        var syncCount = 0
        let model = makeModel(store: store, files: ["schedule.md": remoteText], current: nil,
                              configure: { _ in }, sync: {
                                  syncCount += 1
                                  if syncCount == 2 { throw SyntheticFailure.upload }
                              })
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        model.reviewSelectedCandidate()
        await wait { !model.isConnecting }
        model.connectAndSync()
        await wait { !model.isConnecting }
        model.confirmMerge()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.result?.outcome, .mergedButUploadPending)
        XCTAssertEqual(model.result?.importedTaskCount, 1)
        model.retrySync()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.result?.outcome, .synced)
        XCTAssertEqual(model.result?.importedTaskCount, 1)
        XCTAssertEqual(model.result?.activeTaskCount, 2)
    }

    func testRetryIncludingNewRemoteTaskRefreshesCumulativeCounts() async throws {
        let localTask = task("local-task", title: "本机任务")
        let remoteTask = task("remote-task", title: "远端任务")
        let local = document(documentID: "local-doc", tasks: [localTask])
        let remote = document(documentID: "remote-doc", tasks: [remoteTask])
        let proposal = try V2ScheduleInitialMerge(local: local, remote: remote, sha: sha)
        var state = V2ScheduleDocumentState(document: local)
        var github = V2ScheduleGitHubState(location: location())
        github.initialMerge = proposal
        state.github = github
        let store = V2AppStore(engine: V2Engine(snapshot: V2AppSnapshot(tasks: local.tasks, scheduleDocumentState: state),
                                                reconcileExecutions: false))
        let remoteText = try markdown(documentID: remote.id, tasks: remote.tasks)
        var syncCount = 0
        let model = makeModel(store: store, files: ["schedule.md": remoteText], current: nil,
                              configure: { _ in }, sync: {
                                  syncCount += 1
                                  if syncCount == 2 { throw SyntheticFailure.upload }
                                  if syncCount == 3 { _ = try store.engine.createTask(title: "重试时新增的远端任务") }
                              })
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        model.reviewSelectedCandidate()
        await wait { !model.isConnecting }
        model.connectAndSync()
        await wait { !model.isConnecting }
        model.confirmMerge()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.result?.outcome, .mergedButUploadPending)
        XCTAssertEqual(model.result?.importedTaskCount, 1)
        model.retrySync()
        await wait { !model.isConnecting }

        XCTAssertEqual(model.result?.outcome, .synced)
        XCTAssertEqual(model.result?.importedTaskCount, 2)
        XCTAssertEqual(model.result?.activeTaskCount, 3)
    }

    func testBranchChangeDuringFileValidationCannotConfirmOldBranch() async throws {
        let content = try markdown(documentID: "remote")
        var configurations = 0
        let model = makeModel(files: ["schedule.md": content], current: nil, read: { _ in
            try await Task.sleep(for: .milliseconds(80))
            return .init(content: content, sha: Self.sha)
        }, configure: { _ in configurations += 1 }, sync: {})
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        model.reviewSelectedCandidate()
        model.branch = "new-branch"
        model.scanBranch()
        await wait { !model.isConnecting }
        XCTAssertEqual(model.phase, .files)
        XCTAssertTrue(model.branchNeedsScan)
        model.connectAndSync()
        await Task.yield()
        XCTAssertEqual(configurations, 0)
    }

    func testBackgroundChangesBeforeConnectionAreNotCountedAsThisImport() async throws {
        let store = V2AppStore(engine: V2Engine())
        let model = makeModel(store: store, files: ["schedule.md": try markdown(documentID: "remote")],
            current: nil, configure: { _ in }, sync: {})
        model.beginIfNeeded()
        await wait { !model.isDiscovering }
        _ = try store.engine.createTask(title: "背景同步刚导入的任务")
        model.reviewSelectedCandidate()
        await wait { !model.isConnecting }
        model.connectAndSync()
        await wait { !model.isConnecting }
        XCTAssertEqual(model.result?.importedTaskCount, 0)
    }

    func testOldSuccessfulTimestampDoesNotProveThisSyncCompleted() throws {
        var github = V2ScheduleGitHubState(location: location())
        let previous = Date(timeIntervalSince1970: 100)
        github.lastSyncedAt = previous
        XCTAssertThrowsError(try V2GitHubSyncFlowModel.verifyCompletedSync(previous: previous, github: github))
        github.lastSyncedAt = previous.addingTimeInterval(1)
        XCTAssertNoThrow(try V2GitHubSyncFlowModel.verifyCompletedSync(previous: previous, github: github))
    }

    func testSimplePreviewKeepsBothSidesWithOneConfirmationAndBackup() async throws {
        let local = document(documentID: "local-doc", tasks: [task("local", title: "本机")])
        let remote = document(documentID: "remote-doc", tasks: [task("remote", title: "远端")])
        var state = V2ScheduleDocumentState(document: local)
        var github = V2ScheduleGitHubState(location: location())
        github.initialMerge = try V2ScheduleInitialMerge(local: local, remote: remote, sha: sha)
        state.github = github
        let store = V2AppStore(engine: V2Engine(snapshot: V2AppSnapshot(tasks: local.tasks, scheduleDocumentState: state), reconcileExecutions: false))
        let model = makeModel(store: store, files: ["schedule.md": try V2ScheduleMarkdown.encode(remote)], current: nil)
        model.beginSimple(location: location(), expectedSHA: sha)
        await wait { !model.isConnecting && model.accountName != nil }
        XCTAssertEqual(model.phase, .confirmation)
        XCTAssertEqual(model.previewMerge?.addedTaskCount, 1)
        XCTAssertEqual(store.engine.snapshot.tasks.count, 1)
        model.connectAndSync(); model.connectAndSync()
        await wait { !model.isConnecting }
        XCTAssertEqual(model.phase, .result)
        XCTAssertEqual(Set(store.engine.snapshot.tasks.map(\.id)), ["local", "remote"])
        XCTAssertEqual(store.engine.snapshot.scheduleDocumentState?.github?.initialMergeBackup?.tasks.count, 1)
        XCTAssertEqual(model.result?.importedTaskCount, 1)
    }

    func testSimplePreviewDoesNotAutoAcceptLocalChangesOrConflicts() async throws {
        let local = document(documentID: "local-doc", tasks: [task("same", title: "本机")])
        let remote = document(documentID: "remote-doc", tasks: [task("same", title: "远端不同内容")])
        var state = V2ScheduleDocumentState(document: local)
        var github = V2ScheduleGitHubState(location: location())
        github.initialMerge = try V2ScheduleInitialMerge(local: local, remote: remote, sha: sha)
        state.github = github
        let store = V2AppStore(engine: V2Engine(snapshot: V2AppSnapshot(tasks: local.tasks, scheduleDocumentState: state), reconcileExecutions: false))
        let model = makeModel(store: store, files: ["schedule.md": try V2ScheduleMarkdown.encode(remote)], current: nil)
        model.beginSimple(location: location(), expectedSHA: sha)
        await wait { !model.isConnecting && model.accountName != nil }
        model.connectAndSync()
        await wait { !model.isConnecting }
        XCTAssertEqual(model.phase, .merge)
        XCTAssertEqual(store.engine.snapshot.tasks.first?.title, "本机")
    }

    func testSimpleFirstEverConnectionUsesOneConfirmation() async throws {
        let store = V2AppStore(engine: V2Engine(reconcileExecutions: false))
        _ = try store.engine.createTask(title: "本机保留")
        store.refreshProjection(at: Date())
        let repository = V2GitHubFlowUITestFixture.repositories.last!
        // Fixture factory needs an environment flag, so inject the same real synchronizer here.
        let transport = V2GitHubFlowUITestTransport(mode: "single")
        let location = repository.location
        let chosen = V2GitHubScheduleLocation(owner: location.owner, repository: location.repository, branch: location.branch, path: "personal/schedule.md")
        let model = V2GitHubSyncFlowModel(store: store, repository: repository, current: nil,
            read: { whereAt in try await V2GitHubScheduleClient(location: whereAt, token: "synthetic", transport: transport).read() },
            configure: { whereAt in
                _ = try store.engine.prepareScheduleDocument(timeZoneIdentifier: store.calendar.timeZone.identifier)
                try store.engine.configureScheduleGitHub(whereAt)
            }, sync: {
                await store.synchronizeSchedule(using: V2GitHubScheduleClient(location: chosen, token: "synthetic", transport: transport))
            }, account: { "ui-test" })
        model.beginSimple(location: chosen, expectedSHA: sha)
        await wait { !model.isConnecting && model.accountName != nil }
        model.connectAndSync()
        for _ in 0..<1500 where model.isConnecting { try? await Task.sleep(for: .milliseconds(5)) }
        if model.phase == .merge, var preview = model.previewMerge?.original, let actual = model.initialMerge?.original {
            preview.id = actual.id
            XCTAssertEqual(preview.timeZoneIdentifier, actual.timeZoneIdentifier)
            XCTAssertEqual(preview.version, actual.version)
            XCTAssertEqual(preview.preamble, actual.preamble)
            XCTAssertEqual(preview.tasks, actual.tasks)
            XCTAssertEqual(preview.activityTags, actual.activityTags)
        }
        XCTAssertEqual(model.phase, .result)
        XCTAssertEqual(store.engine.snapshot.tasks.count, 4)
    }

    private func makeModel(
        store: V2AppStore? = nil,
        files: [String: String],
        current: V2GitHubScheduleLocation?,
        manualDocuments: [String: String] = [:],
        discover: V2GitHubSyncFlowModel.DiscoverAction? = nil,
        read: V2GitHubSyncFlowModel.ReadAction? = nil,
        configure: V2GitHubSyncFlowModel.ConfigureAction? = nil,
        sync: V2GitHubSyncFlowModel.SyncAction? = nil
    ) -> V2GitHubSyncFlowModel {
        let repository = repository()
        let selectedStore = store ?? V2AppStore(engine: V2Engine(snapshot: .empty, reconcileExecutions: false))
        let transport = FlowDiscoveryTransport(files: files)
        let readDocuments = files.merging(manualDocuments) { _, manual in manual }
        return V2GitHubSyncFlowModel(
            store: selectedStore,
            repository: repository,
            current: current,
            discover: discover ?? { location, continuation in
                try await V2GitHubScheduleDiscoveryClient(transport: transport)
                    .discover(location: location, token: "synthetic-token", continuing: continuation)
            },
            read: read ?? { location in
                guard let content = readDocuments[location.path] else { throw V2GitHubScheduleError.notFound }
                return .init(content: content, sha: Self.sha)
            },
            configure: configure ?? { _ in },
            sync: sync ?? {},
            account: { "synthetic-account" }
        )
    }

    private func repository() -> V2GitHubRepository {
        let data = Data(#"{"id":1,"full_name":"example/synthetic","default_branch":"main","private":true,"archived":false,"permissions":{"push":true}}"#.utf8)
        return try! JSONDecoder().decode(V2GitHubRepository.self, from: data)
    }

    private func location(branch: String = "main", path: String = "schedule.md") -> V2GitHubScheduleLocation {
        .init(owner: "example", repository: "synthetic", branch: branch, path: path)
    }

    private func task(_ id: String, title: String, status: V2Task.Status = .notStarted) -> V2Task {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        return .init(id: id, title: title, status: status, createdAt: date, updatedAt: date)
    }

    private func document(documentID: String, tasks: [V2Task]) -> V2ScheduleDocument {
        .init(id: documentID, timeZoneIdentifier: "UTC", taskContexts: [], tasks: tasks,
              planItems: [], executionSegments: [], activityTags: V2ActivityTag.initial)
    }

    private func markdown(documentID: String, tasks: [V2Task] = []) throws -> String {
        try V2ScheduleMarkdown.encode(document(documentID: documentID, tasks: tasks))
    }

    private func wait(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<300 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out while waiting for the synthetic flow")
    }

    nonisolated private static let sha = String(repeating: "a", count: 40)
    private var sha: String { Self.sha }

    private enum SyntheticFailure: Error { case upload }

    private struct FlowDiscoveryTransport: V2PlanningHTTPTransport {
        let files: [String: String]

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url else { throw V2GitHubScheduleError.invalidResponse }
            let json: Any
            if url.path.contains("/git/trees/") {
                let tree = files.keys.sorted().map { path in
                    ["path": path, "mode": "100644", "type": "blob"] as [String: Any]
                }
                json = ["truncated": false, "tree": tree]
            } else if let range = url.path.range(of: "/contents/") {
                let path = String(url.path[range.upperBound...])
                guard let content = files[path] else { throw V2GitHubScheduleError.notFound }
                json = ["type": "file", "encoding": "base64", "sha": V2GitHubSyncFlowTests.sha,
                        "content": Data(content.utf8).base64EncodedString()]
            } else {
                throw V2GitHubScheduleError.invalidResponse
            }
            let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
    }

    private actor DiscoveryGate {
        private var continuation: CheckedContinuation<V2GitHubScheduleDiscovery, Never>?
        private var waitingContinuation: CheckedContinuation<Void, Never>?
        private var heldValue: V2GitHubScheduleDiscovery?
        private(set) var isHolding = false

        func hold(_ discovery: V2GitHubScheduleDiscovery) async -> V2GitHubScheduleDiscovery {
            heldValue = discovery
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                self.isHolding = true
                self.waitingContinuation?.resume()
                self.waitingContinuation = nil
            }
        }

        func waitUntilHolding() async {
            if isHolding { return }
            await withCheckedContinuation { waitingContinuation = $0 }
        }

        func release() {
            guard let heldValue else { return }
            continuation?.resume(returning: heldValue)
            continuation = nil
        }
    }
}
