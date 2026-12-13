import CryptoKit
import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2GitHubCaptureClientTests: XCTestCase {
    private let location = V2GitHubScheduleLocation(
        owner: "sky-user", repository: "private-notes", branch: "main",
        path: "personal/schedule.md"
    )

    func testVerifyRequiresPrivateWritableRepositoryAndExistingBranch() async throws {
        let notPrivate = FixtureTransport([.init(status: 200, json: repository(private: false, push: true))])
        do {
            try await makeClient(notPrivate).verifyPrivateRepository()
            XCTFail("Public repositories must be rejected")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .repositoryNotPrivate) }

        let notWritable = FixtureTransport([.init(status: 200, json: repository(private: true, push: false))])
        do {
            try await makeClient(notWritable).verifyPrivateRepository()
            XCTFail("Read-only access must be rejected")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .repositoryNotWritable) }

        let forbidden = FixtureTransport([.init(status: 403)])
        do {
            try await makeClient(forbidden).verifyPrivateRepository()
            XCTFail("A forbidden response must not be treated as an expired token")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .forbidden) }

        let noBranch = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 404)
        ])
        do {
            try await makeClient(noBranch).verifyPrivateRepository()
            XCTFail("Unknown branch must be rejected")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .notFound) }
    }

    func testMissingManifestIsDistinctFromUnauthorizedAndRequiresRepositoryVerification() async throws {
        let fixture = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:]),
            .init(status: 404)
        ])
        let syncClient = makeClient(fixture)
        do {
            _ = try await syncClient.readManifest()
            XCTFail("The repository must be verified before a missing manifest is meaningful")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .invalidResponse) }
        try await syncClient.verifyPrivateRepository()
        let missingManifest = try await syncClient.readManifest()
        XCTAssertNil(missingManifest)

        let denied = FixtureTransport([.init(status: 401)])
        do {
            try await makeClient(denied).verifyPrivateRepository()
            XCTFail("Unauthorized must not be mistaken for a missing manifest")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .unauthorized) }
    }

    func testLargeManifestUsesBlobSHAAndWritesWithExactCASRevision() async throws {
        let manifest = Data("{\"protocolVersion\":1}".utf8)
        let blobSHA = gitBlobSHA(manifest)
        let newSHA = String(repeating: "a", count: 40)
        let fixture = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:]),
            .init(status: 200, json: ["type": "file", "sha": blobSHA, "size": manifest.count,
                                     "encoding": "none", "content": ""]),
            .init(status: 200, json: ["sha": blobSHA, "size": manifest.count,
                                     "encoding": "base64", "content": manifest.base64EncodedString()]),
            .init(status: 200, json: ["content": ["sha": newSHA]])
        ])
        let client = makeClient(fixture)
        try await client.verifyPrivateRepository()
        let revision = try await client.readManifest()
        XCTAssertEqual(revision?.data, manifest)
        XCTAssertEqual(revision?.sha, blobSHA)
        let writtenSHA = try await client.writeManifest(Data("new manifest".utf8), expectedSHA: revision?.sha)
        XCTAssertEqual(writtenSHA, newSHA)

        let requests = await fixture.recordedRequests()
        XCTAssertEqual(requests[3].url?.path, "/repos/sky-user/private-notes/git/blobs/\(blobSHA)")
        XCTAssertEqual(requests[4].url?.path, "/repos/sky-user/private-notes/contents/personal/schedule.md.capture-sync-v1/manifest.json")
        let body = try XCTUnwrap(requests[4].httpBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(object["sha"], blobSHA)
        XCTAssertEqual(object["branch"], "main")
        XCTAssertEqual(requests[4].timeoutInterval, 30)
    }

    func testAssetsAreSHAAddressedAndExistingBytesAreNeverReplaced() async throws {
        let bytes = Data([0, 255, 7, 128, 1])
        let hash = sha256(bytes)
        let path = "/repos/sky-user/private-notes/contents/personal/schedule.md.capture-sync-v1/assets/\(hash).bin"
        let createdSHA = String(repeating: "c", count: 40)
        let fixture = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:]),
            .init(status: 404),
            .init(status: 201, json: ["content": ["sha": createdSHA]])
        ])
        let client = makeClient(fixture)
        try await client.verifyPrivateRepository()
        try await client.ensureAsset(bytes, sha256: hash)
        let requests = await fixture.recordedRequests()
        XCTAssertEqual(requests[2].url?.path, path)
        XCTAssertEqual(requests[3].url?.path, path)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(requests[3].httpBody)) as? [String: Any])
        XCTAssertNil(object["sha"], "An absent immutable asset is created without replacing any blob")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(object["content"] as? String)), bytes)

        let existing = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:]),
            .init(status: 200, json: ["type": "file", "sha": gitBlobSHA(bytes), "size": bytes.count,
                                     "encoding": "base64", "content": bytes.base64EncodedString()]),
            .init(status: 200, json: ["type": "file", "sha": gitBlobSHA(bytes), "size": bytes.count,
                                     "encoding": "base64", "content": bytes.base64EncodedString()])
        ])
        let existingClient = makeClient(existing)
        try await existingClient.verifyPrivateRepository()
        try await existingClient.ensureAsset(bytes, sha256: hash)
        let existingRequests = await existing.recordedRequests()
        XCTAssertEqual(existingRequests.count, 3, "An identical existing asset must not receive a PUT")
        let existingBytes = try await existingClient.readAsset(sha256: hash)
        XCTAssertEqual(existingBytes, bytes)
    }

    func testAssetCreateRaceAcceptsOnlyMatchingImmutableBytes() async throws {
        let bytes = Data("same immutable asset".utf8)
        let hash = sha256(bytes)
        let raced = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:]),
            .init(status: 404),
            .init(status: 422),
            .init(status: 200, json: ["type": "file", "sha": gitBlobSHA(bytes), "size": bytes.count,
                                     "encoding": "base64", "content": bytes.base64EncodedString()])
        ])
        let client = makeClient(raced)
        try await client.verifyPrivateRepository()
        try await client.ensureAsset(bytes, sha256: hash)
        let racedRequests = await raced.recordedRequests()
        XCTAssertEqual(racedRequests.count, 5)

        let mismatch = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:]),
            .init(status: 404),
            .init(status: 409),
            .init(status: 200, json: ["type": "file", "sha": gitBlobSHA(Data("other".utf8)), "size": 5,
                                     "encoding": "base64", "content": Data("other".utf8).base64EncodedString()])
        ])
        let mismatchClient = makeClient(mismatch)
        try await mismatchClient.verifyPrivateRepository()
        do {
            try await mismatchClient.ensureAsset(bytes, sha256: hash)
            XCTFail("A conflicting create race must not overwrite the other object")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError,
                                 .assetHashMismatch(expected: hash, actual: sha256(Data("other".utf8)))) }
    }

    func testCorruptAssetsAndOversizedInputsAreRejected() async throws {
        let bytes = Data([1, 2, 3])
        let expectedHash = sha256(bytes)
        let corrupt = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:]),
            .init(status: 200, json: ["type": "file", "sha": gitBlobSHA(Data([1, 2, 4])), "size": 3,
                                     "encoding": "base64", "content": Data([1, 2, 4]).base64EncodedString()])
        ])
        let syncClient = makeClient(corrupt)
        try await syncClient.verifyPrivateRepository()
        do {
            _ = try await syncClient.readAsset(sha256: expectedHash)
            XCTFail("Corrupt binary bytes must not be accepted")
        } catch {
            guard case .assetHashMismatch = error as? V2GitHubCaptureClientError else {
                return XCTFail("Expected a hash mismatch, received \(error)")
            }
        }

        let oversized = FixtureTransport([
            .init(status: 200, json: repository(private: true, push: true)),
            .init(status: 200, json: [:])
        ])
        let oversizedClient = makeClient(oversized)
        try await oversizedClient.verifyPrivateRepository()
        do {
            try await oversizedClient.ensureAsset(Data(repeating: 1, count: V2GitHubCaptureClient<FixtureTransport>.maximumAssetBytes + 1),
                                                  sha256: String(repeating: "0", count: 64))
            XCTFail("Oversized assets must fail before any request")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .assetTooLarge) }
        let oversizedRequests = await oversized.recordedRequests()
        XCTAssertEqual(oversizedRequests.count, 2)
    }

    func testUnsafeLocationsAndMissingCredentialsAreRejectedBeforeNetwork() async throws {
        let fixture = FixtureTransport([])
        let traversal = V2GitHubScheduleLocation(owner: "sky-user", repository: "private-notes", branch: "main",
                                                 path: "personal/../schedule.md")
        do {
            try await V2GitHubCaptureClient(location: traversal, token: "test", transport: fixture).verifyPrivateRepository()
            XCTFail("Path traversal must be rejected")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .invalidLocation) }
        do {
            try await V2GitHubCaptureClient(location: location, token: " \n", transport: fixture).verifyPrivateRepository()
            XCTFail("An empty credential must be rejected")
        } catch { XCTAssertEqual(error as? V2GitHubCaptureClientError, .missingCredential) }
        let recorded = await fixture.recordedRequests()
        XCTAssertTrue(recorded.isEmpty)
    }

    func testAssetStoreInstallsOriginalIdentityAtomicallyAndNeverOverwritesDifferentBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-install-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2CaptureAssetStore(directory: directory)
        let source = try store.save(Data("source bytes".utf8), kind: .document, fileExtension: "md")
        let destination = V2CaptureAssetStore(directory: directory.appendingPathComponent("other", isDirectory: true))
        XCTAssertEqual(try destination.install(data: Data("source bytes".utf8), for: source), source)
        XCTAssertEqual(try destination.data(for: source), Data("source bytes".utf8))
        XCTAssertEqual(try destination.install(data: Data("source bytes".utf8), for: source), source)
        XCTAssertThrowsError(try destination.install(data: Data("other bytes".utf8), for: source))
        XCTAssertEqual(try destination.data(for: source), Data("source bytes".utf8))
    }

    func testVerifiedRemoteCopyRepairsCorruptLocalAssetAndPreservesDamagedBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-repair-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = V2CaptureAssetStore(directory: directory)
        let correct = Data("original attachment".utf8)
        let asset = try store.save(correct, kind: .document, fileExtension: "md")
        let damaged = Data("damaged".utf8)
        try damaged.write(to: store.url(for: asset))
        _ = try store.install(data: correct, for: asset)
        XCTAssertEqual(try store.data(for: asset), correct)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".damaged-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), damaged)
        XCTAssertThrowsError(try store.install(data: damaged, for: asset))
        XCTAssertEqual(try store.data(for: asset), correct)
    }

    private func makeClient(_ transport: FixtureTransport) -> V2GitHubCaptureClient<FixtureTransport> {
        V2GitHubCaptureClient(location: location, token: "synthetic-token", transport: transport)
    }

    private func repository(private isPrivate: Bool, push: Bool) -> [String: Any] {
        ["private": isPrivate, "archived": false, "permissions": ["push": push]]
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func gitBlobSHA(_ data: Data) -> String {
        var input = Data("blob \(data.count)\0".utf8)
        input.append(data)
        return Insecure.SHA1.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }
}

private actor FixtureTransport: V2PlanningHTTPTransport {
    struct Fixture {
        let status: Int
        let bytes: Data
        init(status: Int, bytes: Data = Data()) { self.status = status; self.bytes = bytes }
        init(status: Int, json: [String: Any]) {
            self.status = status
            self.bytes = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        }
    }
    private var fixtures: [Fixture]
    private var requests: [URLRequest] = []
    init(_ fixtures: [Fixture]) { self.fixtures = fixtures }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !fixtures.isEmpty else { throw V2GitHubScheduleError.invalidResponse }
        let fixture = fixtures.removeFirst()
        return (fixture.bytes, HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: fixture.status,
                                               httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!)
    }
    func recordedRequests() -> [URLRequest] { requests }
}
