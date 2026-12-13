import Foundation
import XCTest
@testable import ToughTrialV2Core

private actor ConnectionTransport: V2PlanningHTTPTransport {
    let payload: String
    let status: Int
    var requests: [URLRequest] = []
    init(_ payload: String, status: Int = 200) { self.payload = payload; self.status = status }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func last() -> URLRequest { requests.last! }
}

final class V2GitHubConnectionTests: XCTestCase {
    private let repo = #"{"id":42,"full_name":"tester/ToughTrial-Data","default_branch":"trunk","private":true,"archived":false,"permissions":{"push":true}}"#

    func testDeviceFlowUsesPublicClientIDAndRepoScopeWithoutSecret() async throws {
        let transport = ConnectionTransport(#"{"device_code":"private-code","user_code":"ABCD-EFGH","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#)
        let client = V2GitHubConnectionClient(transport: transport)
        let grant = try await client.beginAuthorization(clientID: "PublicClient123")
        XCTAssertEqual(grant.user_code, "ABCD-EFGH")
        let request = await transport.last()
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String])
        XCTAssertEqual(body, ["client_id": "PublicClient123", "scope": "repo"])
        XCTAssertEqual(request.url?.absoluteString, "https://github.com/login/device/code")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testAuthorizationPendingSlowDownAndSuccess() async throws {
        for (payload, expected) in [
            (#"{"error":"authorization_pending"}"#, V2GitHubAuthorizationResult.pending),
            (#"{"error":"slow_down","interval":10}"#, .slowDown(10)),
            (#"{"access_token":"test-synthetic","scope":"repo,read:user"}"#, .authorized(.init(accessToken: "test-synthetic")))
        ] {
            let client = V2GitHubConnectionClient(transport: ConnectionTransport(payload))
            let result = try await client.poll(clientID: "PublicClient123", deviceCode: "private-code")
            XCTAssertEqual(result, expected)
        }
    }

    func testDeniedExpiredAndInsufficientScopeDoNotAuthorize() async {
        for payload in [#"{"error":"access_denied"}"#, #"{"error":"expired_token"}"#, #"{"access_token":"test-synthetic","scope":"public_repo"}"#] {
            do {
                _ = try await V2GitHubConnectionClient(transport: ConnectionTransport(payload)).poll(clientID: "PublicClient123", deviceCode: "private-code")
                XCTFail("Must not authorize")
            } catch {
                if payload.contains("error") { XCTAssertEqual(error as? V2GitHubCredentialError, .authorizationRequired) }
                else { XCTAssertTrue(error is V2GitHubConnectionError) }
            }
        }
    }

    func testRejectsUnexpectedAuthorizationWebsite() async {
        let payload = #"{"device_code":"x","user_code":"ABCD-EFGH","verification_uri":"https://example.com/login","expires_in":900,"interval":5}"#
        do {
            _ = try await V2GitHubConnectionClient(transport: ConnectionTransport(payload)).beginAuthorization(clientID: "PublicClient123")
            XCTFail("Untrusted authorization destination")
        } catch { XCTAssertEqual(error as? V2GitHubScheduleError, .invalidResponse) }
    }

    func testRepositoryPaginationAndRealDefaultBranch() async throws {
        let transport = ConnectionTransport("[\(repo)]")
        let repos = try await V2GitHubConnectionClient(transport: transport).repositories(token: "test-synthetic", page: 2)
        XCTAssertEqual(repos.first?.location.branch, "trunk")
        XCTAssertEqual(repos.first?.location.path, "schedule.md")
        XCTAssertEqual(repos.first?.canSync, true)
        let request = await transport.last()
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertTrue(query.contains(.init(name: "page", value: "2")))
        XCTAssertTrue(query.contains(.init(name: "visibility", value: "private")))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-synthetic")
        for payload in [repo.replacingOccurrences(of: "\"private\":true", with: "\"private\":false"), repo.replacingOccurrences(of: "\"archived\":false", with: "\"archived\":true"), repo.replacingOccurrences(of: "\"push\":true", with: "\"push\":false")] {
            XCTAssertFalse(try JSONDecoder().decode(V2GitHubRepository.self, from: Data(payload.utf8)).canSync)
        }
    }

    func testCreateAlwaysPrivateAndInitializedWithNoTaskContents() async throws {
        let transport = ConnectionTransport(repo, status: 201)
        _ = try await V2GitHubConnectionClient(transport: transport).createPrivateRepository(name: "ToughTrial-Data", token: "test-synthetic")
        let request = await transport.last()
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/user/repos")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(body["private"] as? Bool, true)
        XCTAssertEqual(body["auto_init"] as? Bool, true)
        XCTAssertEqual(Set(body.keys), Set(["name", "private", "auto_init", "description"]))
    }

    func testForbiddenDoesNotClaimTheCredentialExpired() async {
        let transport = ConnectionTransport("{}", status: 403)
        let location = V2GitHubScheduleLocation(owner: "tester", repository: "private-data", branch: "main", path: "personal/schedule.md")
        do {
            _ = try await V2GitHubScheduleClient(location: location, token: "test-synthetic", transport: transport).read()
            XCTFail("Forbidden must be reported")
        } catch {
            XCTAssertNotEqual(error as? V2GitHubScheduleError, .unauthorized)
        }
    }

    func testCreateConflictIsActionableAndDoesNotLeakResponse() async {
        do {
            _ = try await V2GitHubConnectionClient(transport: ConnectionTransport("sensitive server content", status: 422)).createPrivateRepository(name: "ToughTrial-Data", token: "test-synthetic")
            XCTFail("Must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("刷新"))
            XCTAssertFalse(error.localizedDescription.contains("sensitive"))
        }
    }
}
