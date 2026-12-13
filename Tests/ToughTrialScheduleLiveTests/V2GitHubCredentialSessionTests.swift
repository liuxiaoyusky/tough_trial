import Foundation
import XCTest
@testable import ToughTrialV2Core

private actor CredentialTransport: V2PlanningHTTPTransport {
    enum Reply: Sendable { case json(String, Int = 200), held(String), offline }
    var replies: [Reply]
    var requests: [URLRequest] = []
    var releaseResponse: CheckedContinuation<Void, Never>?
    var heldObserver: CheckedContinuation<Void, Never>?
    init(_ replies: [Reply]) { self.replies = replies }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.badServerResponse) }
        switch replies.removeFirst() {
        case .offline: throw URLError(.notConnectedToInternet)
        case let .held(body):
            await withCheckedContinuation { releaseResponse = $0; heldObserver?.resume(); heldObserver = nil }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        case let .json(body, status):
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
    func captured() -> [URLRequest] { requests }
    func waitUntilHeld() async {
        if releaseResponse == nil { await withCheckedContinuation { heldObserver = $0 } }
    }
    func release() { releaseResponse?.resume(); releaseResponse = nil }
}

@MainActor
final class V2GitHubCredentialSessionTests: XCTestCase {
    private final class Memory: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: String] = [:]
        var values: [String: String] {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
        func load(_ key: String) -> String { lock.withLock { stored[key] ?? "" } }
        func save(_ value: String, _ key: String) { lock.withLock { stored[key] = value } }
    }
    private let user = #"{"id":42,"login":"tester"}"#
    private let location = V2GitHubScheduleLocation(owner: "tester", repository: "private-data", branch: "work", path: "personal/schedule.md")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func manager(_ transport: CredentialTransport, _ memory: Memory) -> V2GitHubCredentialSession<CredentialTransport> {
        .init(clientID: "PublicClient123", transport: transport, load: memory.load, save: memory.save)
    }

    func testReauthorizationImmediatelyUpdatesBoundRepositoryAfterRestart() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user), .json(user)])
        let first = manager(http, memory)
        _ = try await first.accept(.init(accessToken: "old"))
        try await first.bindOAuth(to: location)
        _ = try await first.accept(.init(accessToken: "new"))
        let restored = manager(http, memory)
        let token = try await restored.credential(for: location, now: now)
        XCTAssertEqual(token, "new")
        XCTAssertEqual(memory.load(V2GitHubCredentialSession<CredentialTransport>.repositoryKey(location)), "")
    }

    func testSwitchingAccountDoesNotRebindExistingRepository() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user), .json(#"{"id":99,"login":"other"}"#)])
        let session = manager(http, memory)
        _ = try await session.accept(.init(accessToken: "first")); try await session.bindOAuth(to: location)
        _ = try await session.accept(.init(accessToken: "test-other-account"))
        do { _ = try await session.credential(for: location, now: now); XCTFail("Must not silently use a different account") }
        catch { XCTAssertEqual(error as? V2GitHubCredentialError, .accountMismatch) }
    }

    func testBindingRejectsAccountChangedAfterConfirmation() async throws {
        let memory = Memory()
        let session = manager(CredentialTransport([.json(user), .json(#"{"id":99,"login":"other"}"#)]), memory)
        _ = try await session.accept(.init(accessToken: "test-first-account"))
        _ = try await session.accept(.init(accessToken: "test-second-account"))
        let before = memory.values
        do { try await session.bindOAuth(to: location, expectedAccountID: 42); XCTFail("Must reject changed account") }
        catch { XCTAssertEqual(error as? V2GitHubCredentialError, .accountMismatch) }
        XCTAssertEqual(memory.values, before)
    }

    func testManualTokenSurvivesLoginAndIsUsedBySync() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user)])
        let session = manager(http, memory)
        try await session.saveManual("manual", for: location)
        _ = try await session.accept(.init(accessToken: "oauth"))
        let token = try await session.credential(for: location, now: now)
        XCTAssertEqual(token, "manual")
        XCTAssertEqual(memory.load(V2GitHubCredentialSession<CredentialTransport>.repositoryKey(location)), "manual")
    }

    func testRefreshRotatesBothTokensAndConcurrentReadsRefreshOnlyOnce() async throws {
        let location = self.location; let now = self.now
        let memory = Memory()
        let http = CredentialTransport([.json(user), .json(#"{"access_token":"renewed","refresh_token":"test-next-refresh","expires_in":28800,"refresh_token_expires_in":15897600,"scope":"repo"}"#)])
        let session = manager(http, memory)
        _ = try await session.accept(.init(accessToken: "expired", refreshToken: "refresh", expiresAt: now, refreshExpiresAt: now.addingTimeInterval(1000)))
        try await session.bindOAuth(to: location)
        async let a = session.credential(for: location, now: now)
        async let b = session.credential(for: location, now: now)
        let tokens = try await [a, b]
        XCTAssertEqual(tokens, ["renewed", "renewed"])
        let requests = await http.captured()
        XCTAssertEqual(requests.count, 2)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[1].httpBody!) as? [String: String])
        XCTAssertEqual(body, ["client_id":"PublicClient123", "grant_type":"refresh_token", "refresh_token":"refresh"])
        let restored = manager(http, memory)
        let token = try await restored.credential(for: location, now: now.addingTimeInterval(60))
        XCTAssertEqual(token, "renewed")
        XCTAssertTrue(memory.values.values.contains { $0.contains("test-next-refresh") })
    }

    func testAccountLookupFailurePreservesReceivedTokenForRestart() async throws {
        let memory = Memory(); let http = CredentialTransport([.offline, .json(user)])
        do { _ = try await manager(http, memory).accept(.init(accessToken: "test-received")); XCTFail("Network failure") }
        catch is URLError { }
        let restarted = manager(http, memory)
        let identity = try await restarted.restore(now: now)
        XCTAssertEqual(identity?.id, 42)
        try await restarted.bindOAuth(to: location)
        let token = try await restarted.credential(for: location, now: now)
        XCTAssertEqual(token, "test-received")
        let requests = await http.captured()
        XCTAssertEqual(requests.map { $0.url!.path }, ["/user", "/user"])
    }

    func testInterruptedDeviceFlowReusesUnexpiredGrantAndExplicitCancelClearsIt() async throws {
        let grant = #"{"device_code":"private-device-code","user_code":"ABCD-EFGH","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
        let memory = Memory(); let http = CredentialTransport([.json(grant), .offline])
        let first = manager(http, memory)
        let before = try await first.beginAuthorization(now: now)
        do { _ = try await first.pollAuthorization(now: now); XCTFail("Network failure") } catch is URLError { }
        let restarted = manager(http, memory)
        let after = try await restarted.beginAuthorization(now: now.addingTimeInterval(20))
        XCTAssertEqual(after.user_code, before.user_code)
        let requests = await http.captured(); XCTAssertEqual(requests.count, 2)
        try await restarted.cancelAuthorization()
        let cancelled = try await restarted.pendingAuthorization(now: now)
        XCTAssertNil(cancelled)
    }

    func testLegacyMatchingCopyMigratesButUnrelatedManualTokenDoesNot() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user), .json(user)])
        memory.values["github-schedule.oauth"] = "legacy"
        memory.values[V2GitHubCredentialSession<CredentialTransport>.repositoryKey(location)] = "legacy"
        let session = manager(http, memory)
        _ = try await session.restore(now: now)
        _ = try await session.accept(.init(accessToken: "test-replacement"))
        let latest = try await session.credential(for: location, now: now)
        XCTAssertEqual(latest, "test-replacement")
    }

    func testFailedRefreshNeverReturnsExpiredCredentialOrStartsDeviceFlow() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user), .json(#"{"error":"bad_refresh_token"}"#)])
        let session = manager(http, memory)
        _ = try await session.accept(.init(accessToken: "expired", refreshToken: "invalid", expiresAt: now))
        try await session.bindOAuth(to: location)
        do { _ = try await session.credential(for: location, now: now); XCTFail("Must not use expired credential") }
        catch { XCTAssertEqual(error as? V2GitHubCredentialError, .authorizationRequired) }
        let requests = await http.captured()
        XCTAssertFalse(requests.contains { $0.url?.path == "/login/device/code" })
    }

    func testSyncRenewsRejectedOAuthOnceAndDoesNotRefreshForForbidden() async throws {
        let memory = Memory()
        let http = CredentialTransport([.json(user), .json("{}", 401),
            .json(#"{"access_token":"renewed","refresh_token":"next","scope":"repo"}"#), .json("{}"), .json("{}", 403)])
        let session = manager(http, memory)
        _ = try await session.accept(.init(accessToken: "revoked", refreshToken: "refresh"))
        try await session.bindOAuth(to: location)
        let transport = V2GitHubAuthenticatedTransport(transport: http, credentials: session, location: location)
        let request = URLRequest(url: URL(string: "https://api.github.com/repos/test/data/contents/schedule.md")!)
        let recovered = try await transport.data(for: request)
        XCTAssertEqual(recovered.1.statusCode, 200)
        let forbidden = try await transport.data(for: request)
        XCTAssertEqual(forbidden.1.statusCode, 403)
        let requests = await http.captured()
        XCTAssertEqual(requests.count, 5)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer revoked")
        XCTAssertEqual(requests[3].value(forHTTPHeaderField: "Authorization"), "Bearer renewed")
    }

    func testCancelledPendingIdentityCannotReplaceVerifiedSession() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user), .offline])
        let session = manager(http, memory)
        _ = try await session.accept(.init(accessToken: "test-verified")); try await session.bindOAuth(to: location)
        do { _ = try await session.accept(.init(accessToken: "pending")); XCTFail("Network failure") } catch is URLError { }
        try await session.cancelAuthorization()
        let restored = manager(http, memory)
        let token = try await restored.credential(for: location, now: now)
        XCTAssertEqual(token, "test-verified")
        let received = try await restored.resumeReceivedAuthorization()
        XCTAssertNil(received)
    }

    func testDeviceFlowPersistsExpiryAndRefreshWithoutAnotherDeviceCode() async throws {
        let grant = #"{"device_code":"private-code","user_code":"ABCD-EFGH","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
        let memory = Memory()
        let http = CredentialTransport([.json(grant),
            .json(#"{"access_token":"first","refresh_token":"refresh","expires_in":100,"refresh_token_expires_in":1000,"scope":"repo"}"#),
            .offline, .json(user), .json(#"{"access_token":"renewed","refresh_token":"rotated","expires_in":100,"scope":"repo"}"#)])
        let first = manager(http, memory)
        _ = try await first.beginAuthorization(now: now)
        do { _ = try await first.pollAuthorization(now: now); XCTFail("Network failure") } catch is URLError { }
        let restored = manager(http, memory)
        _ = try await restored.resumeReceivedAuthorization()
        try await restored.bindOAuth(to: location)
        let token = try await restored.credential(for: location, now: now.addingTimeInterval(100))
        XCTAssertEqual(token, "renewed")
        let requests = await http.captured()
        XCTAssertEqual(requests.filter { $0.url?.path == "/login/device/code" }.count, 1)
        let pending = try await restored.pendingAuthorization(now: now)
        XCTAssertNil(pending)
    }

    func testClosingPageWhileTokenArrivesDoesNotLoseAuthorization() async throws {
        let grant = #"{"device_code":"private-code","user_code":"ABCD-EFGH","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
        let memory = Memory(); let http = CredentialTransport([.json(grant), .held(#"{"access_token":"test-received","scope":"repo"}"#), .json(user)])
        let session = manager(http, memory)
        _ = try await session.beginAuthorization(now: now)
        let now = self.now
        let page = Task { try await session.pollAuthorization(now: now) }
        await http.waitUntilHeld()
        page.cancel() // View disappearance cancels its task, not the user's authorization.
        await http.release()
        _ = try? await page.value
        let restored = manager(http, memory)
        let identity = try await restored.verifiedAccount()
        XCTAssertEqual(identity?.id, 42)
        try await restored.bindOAuth(to: location)
        let token = try await restored.credential(for: location, now: now)
        XCTAssertEqual(token, "test-received")
    }

    func testVerifiedSessionCanRecoverAfterTemporaryOfflineWithoutDeviceFlow() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user), .offline, .json(user)])
        _ = try await manager(http, memory).accept(.init(accessToken: "saved"))
        let restored = manager(http, memory)
        do { _ = try await restored.restore(now: now); XCTFail("Network failure") } catch is URLError { }
        let identity = try await restored.restore(now: now)
        XCTAssertEqual(identity?.id, 42)
        let requests = await http.captured()
        XCTAssertTrue(requests.allSatisfy { $0.url?.path == "/user" })
    }

    func testCredentialStorageRunsAwayFromUIThread() async throws {
        let memory = Memory(); let http = CredentialTransport([.json(user)])
        let session = V2GitHubCredentialSession(clientID: "PublicClient123", transport: http, load: { key in
            XCTAssertFalse(Thread.isMainThread, "Keychain can wait for system authentication; keep the UI responsive")
            return memory.load(key)
        }, save: { value, key in
            XCTAssertFalse(Thread.isMainThread)
            memory.save(value, key)
        })
        _ = try await session.accept(.init(accessToken: "saved"))
        try await session.bindOAuth(to: location)
        let token = try await session.credential(for: location, now: now)
        XCTAssertEqual(token, "saved")
    }
}
