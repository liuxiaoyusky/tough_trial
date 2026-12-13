import Foundation
import XCTest
import ToughTrialV2Core

private struct OnboardingOfflineTransport: V2PlanningHTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.notConnectedToInternet)
    }
}

private struct OnboardingTraceTransport: V2PlanningHTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let result = try await V2URLSessionPlanningTransport().data(for: request)
        let payload = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]
        let blob = payload?["content"] as? [String: Any]
        let sha = payload?["sha"] as? String ?? blob?["sha"] as? String ?? "none"
        print("QA_HTTP method=\(request.httpMethod ?? "") status=\(result.1.statusCode) sha=\(sha) request=\(result.1.value(forHTTPHeaderField: "X-GitHub-Request-Id") ?? "none")")
        return result
    }
}

/// Explicit opt-in; use a dedicated private QA repository and synthetic tasks only.
@MainActor
final class V2GitHubOnboardingLiveTests: XCTestCase {
    func testOAuthTwoClientsRestartConflictAndOfflineRetry() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["TOUGH_TRIAL_ONBOARDING_LIVE_TEST"] == "1" else {
            throw XCTSkip("Requires explicit OAuth QA repository opt-in")
        }
        let parts = try XCTUnwrap(env["SCHEDULE_REPOSITORY"]).split(separator: "/")
        guard parts.count == 2, parts[1].hasPrefix("toughtrial-onboarding-qa-") else {
            XCTFail("A dedicated onboarding QA repository is required"); return
        }
        let location = V2GitHubScheduleLocation(owner: String(parts[0]), repository: String(parts[1]),
            branch: "main", path: "acceptance/oauth-\(UUID().uuidString).md")
        let token = try XCTUnwrap(env["SCHEDULE_GITHUB_TOKEN"])
        let client = V2GitHubScheduleClient(location: location, token: token, transport: OnboardingTraceTransport())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storeA = V2JSONSnapshotStore(fileURL: folder.appendingPathComponent("a.json"))
        let storeB = V2JSONSnapshotStore(fileURL: folder.appendingPathComponent("b.json"))
        var a = try V2Engine.load(from: storeA)
        var b = try V2Engine.load(from: storeB)
        let task = try a.createTask(title: "Synthetic OAuth task", note: "Initial note")
        let macTask = try b.createTask(title: "Synthetic pre-existing Mac task", note: "Keep local data")
        for engine in [a, b] {
            _ = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
            try engine.configureScheduleGitHub(location)
        }
        func sync(_ engine: V2Engine) async throws {
            let attempt = try engine.beginScheduleSync()
            let result = try await V2ScheduleSynchronizer.synchronize(attempt, using: client)
            if case let .synced(document, _) = result {
                print("QA_SYNTHETIC_SYNC local=\(attempt.local.tasks.first?.note ?? "empty") remoteResult=\(document.tasks.first?.note ?? "empty")")
            } else { print("QA_SYNTHETIC_SYNC conflict") }
            try engine.acceptScheduleSync(result, attempt: attempt)
            if let proposal = engine.snapshot.scheduleDocumentState?.github?.initialMerge {
                XCTAssertEqual(engine.snapshot.tasks.count, 1, "Preview must not mutate local tasks")
                XCTAssertTrue(proposal.conflict.conflicts.isEmpty)
                try engine.confirmInitialScheduleMerge(id: proposal.id, resolutions: [])
                let upload = try engine.beginScheduleSync()
                let uploaded = try await V2ScheduleSynchronizer.synchronize(upload, using: client)
                try engine.acceptScheduleSync(uploaded, attempt: upload)
                XCTAssertNotNil(engine.snapshot.scheduleDocumentState?.github?.initialMergeBackup)
            }
        }
        func edit(_ engine: V2Engine, note: String) throws {
            _ = try engine.applyScheduleProposal(.init(summary: "Synthetic update", operations: [
                .init(kind: .updateTask, targetID: task.id, note: note)
            ]), requestID: UUID().uuidString)
        }
        try await sync(a); try await sync(b)
        XCTAssertTrue(b.snapshot.tasks.contains { $0.id == task.id })
        XCTAssertTrue(b.snapshot.tasks.contains { $0.id == macTask.id })
        b = try V2Engine.load(from: storeB)
        try edit(b, note: "Second client update after restart")
        XCTAssertEqual(b.snapshot.tasks.first(where: { $0.id == task.id })?.note, "Second client update after restart")
        try await sync(b); try await sync(a)
        XCTAssertEqual(a.snapshot.tasks.first(where: { $0.id == task.id })?.note, "Second client update after restart")
        let stale = try await client.read()
        try edit(a, note: "Client A change"); try edit(b, note: "Client B change")
        try await sync(a)
        do {
            _ = try await client.write(content: stale.content, expectedSHA: stale.sha)
            XCTFail("GitHub must reject a stale revision")
        } catch V2GitHubScheduleError.conflict { }
        try await sync(b)
        let conflict = try XCTUnwrap(b.snapshot.scheduleDocumentState?.github?.conflict)
        XCTAssertFalse(conflict.conflicts.isEmpty)
        XCTAssertEqual(b.snapshot.tasks.first(where: { $0.id == task.id })?.note, "Client B change")
        try b.applyScheduleConflictResolution(conflictID: conflict.id,
            resolutions: conflict.conflicts.map { .init(id: $0.id, choice: .remote) })
        try await sync(b)
        XCTAssertEqual(b.snapshot.tasks.first(where: { $0.id == task.id })?.note, "Client A change")
        let offlineTask = try a.createTask(title: "Synthetic offline task")
        let attempt = try a.beginScheduleSync()
        let offline = V2GitHubScheduleClient(location: location, token: token, transport: OnboardingOfflineTransport())
        do {
            _ = try await V2ScheduleSynchronizer.synchronize(attempt, using: offline)
            XCTFail("Injected network failure must fail")
        } catch is URLError { try a.failScheduleSync(attempt, failure: .network) }
        a = try V2Engine.load(from: storeA)
        XCTAssertEqual(a.snapshot.scheduleDocumentState?.github?.requiresRetry, true)
        XCTAssertTrue(a.snapshot.tasks.contains { $0.id == offlineTask.id })
        try await sync(a); try await sync(b)
        XCTAssertEqual(b.snapshot.tasks.filter { $0.id == offlineTask.id }.count, 1)
        let before = try await client.read()
        try await sync(a); try await sync(b)
        let after = try await client.read()
        XCTAssertEqual(before.sha, after.sha)
        print("OAUTH_LIVE_QA two_clients=true restart=true conflict=true offline_retry=true idempotent=true")
    }
}
