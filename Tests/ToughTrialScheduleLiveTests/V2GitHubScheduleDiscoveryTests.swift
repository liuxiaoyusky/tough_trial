import Foundation
import XCTest
import ToughTrialV2Core

final class V2GitHubScheduleDiscoveryTests: XCTestCase {
    func testFindsRootAndNestedSchedulesAndSkipsNonScheduleMarkdown() async throws {
        let schedules = [
            "schedule.md": try scheduleDocument(id: "root", statuses: [.notStarted, .done, .archived]),
            "personal/schedule.md": try scheduleDocument(id: "personal", statuses: [.active, .paused, .done]),
            "notes.md": Data("ordinary Markdown".utf8)
        ]
        let tree: [Node] = [
            Node(path: "schedule.md", type: "blob", mode: "100644", size: schedules["schedule.md"]!.count),
            Node(path: "personal/schedule.md", type: "blob", mode: "100644", size: schedules["personal/schedule.md"]!.count),
            Node(path: "notes.md", type: "blob", mode: "100644", size: schedules["notes.md"]!.count),
            Node(path: ".github/schedule.md", type: "blob", mode: "100644", size: 10),
            Node(path: "private/schedule.md", type: "blob", mode: "120000", size: 10),
            Node(path: "vendor/schedule.md", type: "commit", mode: "160000", size: 10)
        ]
        let transport = ScriptedTransport { request in
            if request.url?.path.contains("/git/trees/") == true {
                return .json(["truncated": false, "tree": tree.map(\.json)])
            }
            guard let path = Self.contentsPath(for: request), let body = schedules[path] else { return .status(404) }
            return .schedule(body, sha: Self.sha(for: path))
        }

        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "main", path: "")
        let result = try await V2GitHubScheduleDiscoveryClient(transport: transport).discover(location: location, token: "test-token")

        XCTAssertTrue(result.isComplete)
        XCTAssertFalse(result.hasMore)
        XCTAssertEqual(Set(result.candidates.map(\.location.path)), Set(["schedule.md", "personal/schedule.md"]))
        let root = try XCTUnwrap(result.candidates.first { $0.documentID == "root" })
        XCTAssertEqual(root.taskCount, 3)
        XCTAssertEqual(root.unfinishedCount, 1)
        XCTAssertEqual(root.completedCount, 1)
        XCTAssertEqual(root.sha, Self.sha(for: "schedule.md"))
        let requests = await transport.requests
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testPaginatesFileReadsInBatchesOfTwentyAndAtMostThreeConcurrently() async throws {
        let documents = try Dictionary(uniqueKeysWithValues: (0..<23).map { index in
            let path = String(format: "schedules/%02d.md", index)
            return (path, try scheduleDocument(id: "doc-\(index)", statuses: [.notStarted]))
        })
        let nodes = documents.map { path, data in
            Node(path: path, type: "blob", mode: "100644", size: data.count)
        }
        let transport = ScriptedTransport(delayNanoseconds: 5_000_000) { request in
            if request.url?.path.contains("/git/trees/") == true {
                return .json(["truncated": false, "tree": nodes.map(\.json)])
            }
            guard let path = Self.contentsPath(for: request), let data = documents[path] else { return .status(404) }
            return .schedule(data, sha: Self.sha(for: path))
        }
        let client = V2GitHubScheduleDiscoveryClient(transport: transport)
        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "main", path: "")

        let first = try await client.discover(location: location, token: "test-token")
        XCTAssertEqual(first.candidates.count, 20)
        XCTAssertFalse(first.isComplete)
        XCTAssertTrue(first.hasMore)
        let second = try await client.discover(location: location, token: "test-token", continuing: first)
        XCTAssertEqual(second.candidates.count, 23)
        XCTAssertTrue(second.isComplete)
        XCTAssertFalse(second.hasMore)
        let maxConcurrency = await transport.maximumConcurrency
        XCTAssertLessThanOrEqual(maxConcurrency, 3)
        XCTAssertGreaterThan(maxConcurrency, 1)
        let requests = await transport.requests
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })

        let otherBranch = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "release", path: "")
        do {
            _ = try await client.discover(location: otherBranch, token: "test-token", continuing: first)
            XCTFail("A branch change must not reuse the previous continuation")
        } catch V2GitHubScheduleError.invalidLocation { }
    }

    func testTruncatedTreeFallsBackToContentsAndContinuesDirectories() async throws {
        var mutableDocuments = try Dictionary(uniqueKeysWithValues: (0..<21).map { index in
            let path = String(format: "root-%02d.md", index)
            return (path, try scheduleDocument(id: "root-\(index)", statuses: [.notStarted]))
        })
        mutableDocuments["personal/schedule.md"] = try scheduleDocument(id: "personal", statuses: [.done])
        let documents = mutableDocuments
        let transport = ScriptedTransport { request in
            let path = request.url?.path ?? ""
            if path.contains("/git/trees/") { return .json(["truncated": true, "tree": []]) }
            if path.hasSuffix("/contents") {
                let nodes = documents.keys.filter { !$0.contains("/") }.sorted().map {
                    Node(path: $0, type: "file", mode: "100644", size: documents[$0]!.count)
                } + [
                    Node(path: "personal", type: "dir", mode: "040000", size: nil),
                    Node(path: ".github", type: "dir", mode: "040000", size: nil),
                    Node(path: "linked", type: "symlink", mode: "120000", size: nil),
                    Node(path: "vendor", type: "submodule", mode: "160000", size: nil)
                ]
                return .json(nodes.map(\.json))
            }
            if path.hasSuffix("/contents/personal") {
                return .json([Node(path: "personal/schedule.md", type: "file", mode: "100644", size: documents["personal/schedule.md"]!.count).json])
            }
            guard let filePath = Self.contentsPath(for: request), let data = documents[filePath] else { return .status(404) }
            return .schedule(data, sha: Self.sha(for: filePath))
        }
        let client = V2GitHubScheduleDiscoveryClient(transport: transport)
        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "main", path: "")

        let first = try await client.discover(location: location, token: "test-token")
        XCTAssertEqual(first.candidates.count, 20)
        XCTAssertTrue(first.hasMore)
        XCTAssertFalse(first.isComplete)
        let second = try await client.discover(location: location, token: "test-token", continuing: first)
        XCTAssertEqual(second.candidates.count, 22)
        XCTAssertTrue(second.isComplete)
        XCTAssertTrue(second.candidates.contains { $0.location.path == "personal/schedule.md" })
        let requests = await transport.requests
        XCTAssertTrue(requests.contains { $0.url?.path.hasSuffix("/contents/personal") == true })
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testFailedBatchCanBeRetriedWithoutLosingPreviousCandidates() async throws {
        let documents = try Dictionary(uniqueKeysWithValues: (0..<21).map { index in
            let path = String(format: "schedule-%02d.md", index)
            return (path, try scheduleDocument(id: "doc-\(index)", statuses: [.notStarted]))
        })
        let nodes = documents.map { path, data in
            Node(path: path, type: "blob", mode: "100644", size: data.count)
        }
        let transport = ScriptedTransport(failOncePaths: ["/repos/acme/fund/contents/schedule-20.md"]) { request in
            if request.url?.path.contains("/git/trees/") == true {
                return .json(["truncated": false, "tree": nodes.map(\.json)])
            }
            guard let path = Self.contentsPath(for: request), let data = documents[path] else { return .status(404) }
            return .schedule(data, sha: Self.sha(for: path))
        }
        let client = V2GitHubScheduleDiscoveryClient(transport: transport)
        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "main", path: "")
        let first = try await client.discover(location: location, token: "test-token")
        XCTAssertEqual(first.candidates.count, 20)
        do {
            _ = try await client.discover(location: location, token: "test-token", continuing: first)
            XCTFail("Injected server failure must leave the prior result resumable")
        } catch V2GitHubScheduleError.requestFailed(503) { }
        XCTAssertEqual(first.candidates.count, 20)
        XCTAssertFalse(first.isComplete)

        let retried = try await client.discover(location: location, token: "test-token", continuing: first)
        XCTAssertEqual(retried.candidates.count, 21)
        XCTAssertTrue(retried.isComplete)
    }

    func testEmptyRepositoryIsCompleteAndOrdinaryMarkdownIsIgnored() async throws {
        for status in [404, 409] {
            let emptyTransport = ScriptedTransport { request in
                if request.url?.path.contains("/git/trees/") == true { return .status(status) }
                if request.url?.path == "/repos/acme/empty/branches" { return .json([]) }
                return .status(404)
            }
            let location = V2GitHubScheduleLocation(owner: "acme", repository: "empty", branch: "main", path: "")
            let empty = try await V2GitHubScheduleDiscoveryClient(transport: emptyTransport).discover(location: location, token: "test-token")
            XCTAssertTrue(empty.isComplete)
            XCTAssertTrue(empty.candidates.isEmpty)
            let requests = await emptyTransport.requests
            XCTAssertTrue(requests.contains { $0.url?.path == "/repos/acme/empty/branches" })
        }

        for status in [404, 409] {
            let missingBranchTransport = ScriptedTransport { request in
                if request.url?.path.contains("/git/trees/") == true { return .status(status) }
                if request.url?.path == "/repos/acme/fund/branches" { return .json([["name": "main"]]) }
                return .status(404)
            }
            let missingLocation = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "missing", path: "")
            do {
                _ = try await V2GitHubScheduleDiscoveryClient(transport: missingBranchTransport).discover(location: missingLocation, token: "test-token")
                XCTFail("An existing repository with no selected branch must not appear empty")
            } catch V2GitHubScheduleError.notFound { }
        }

        let location = V2GitHubScheduleLocation(owner: "acme", repository: "empty", branch: "main", path: "")
        let invalidMarkdown = Data("plain Markdown without Tough Trial markers".utf8)
        let invalidTransport = ScriptedTransport { request in
            if request.url?.path.contains("/git/trees/") == true {
                return .json(["truncated": false, "tree": [Node(path: "readme.md", type: "blob", mode: "100644", size: invalidMarkdown.count).json]])
            }
            return .schedule(invalidMarkdown, sha: Self.sha(for: "readme.md"))
        }
        let invalid = try await V2GitHubScheduleDiscoveryClient(transport: invalidTransport).discover(location: location, token: "test-token")
        XCTAssertTrue(invalid.isComplete)
        XCTAssertTrue(invalid.candidates.isEmpty)
    }

    func testOversizedMarkdownAndPermissionFailureDoNotLookLikeEmptyResults() async throws {
        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "main", path: "")
        let oversizedTransport = ScriptedTransport { request in
            .json(["truncated": false, "tree": [Node(path: "schedule.md", type: "blob", mode: "100644", size: 1_000_001).json]])
        }
        do {
            _ = try await V2GitHubScheduleDiscoveryClient(transport: oversizedTransport).discover(location: location, token: "test-token")
            XCTFail("Oversized schedule files must fail discovery")
        } catch V2GitHubScheduleError.tooLarge { }

        let forbiddenTransport = ScriptedTransport { _ in .status(403) }
        do {
            _ = try await V2GitHubScheduleDiscoveryClient(transport: forbiddenTransport).discover(location: location, token: "test-token")
            XCTFail("Permission errors must not become an empty complete result")
        } catch V2GitHubScheduleError.unauthorized { }
    }

    func testBoundScheduleUsesTheSameByteLimitOnReadAndWrite() async throws {
        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "main", path: "schedule.md")
        let sha = String(repeating: "d", count: 40)
        let text = String(repeating: "界", count: 333_333) + "x"
        let transport = ScriptedTransport { _ in .schedule(Data(text.utf8), sha: sha) }
        let client = V2GitHubScheduleClient(location: location, token: "test", transport: transport)
        let read = try await client.read()
        XCTAssertEqual(read.content.utf8.count, 1_000_000)
        XCTAssertNoThrow(try client.makeWriteRequest(content: text, expectedSHA: sha))
        XCTAssertThrowsError(try client.makeWriteRequest(content: text + "x", expectedSHA: sha)) {
            XCTAssertEqual($0 as? V2GitHubScheduleError, .tooLarge)
        }
        for response in [
            Reply.schedule(Data((text + "x").utf8), sha: sha),
            .json(["type": "file", "sha": sha, "size": 1_000_001, "encoding": "none", "content": ""])
        ] {
            let oversized = ScriptedTransport { _ in response }
            do {
                _ = try await V2GitHubScheduleClient(location: location, token: "test", transport: oversized).read()
                XCTFail("Oversized content should not look like a transient failure")
            } catch V2GitHubScheduleError.tooLarge {}
            catch { XCTFail("Unexpected failure \(error)") }
        }
    }

    func testContentsDirectoryLimitDoesNotBecomeACompleteSearch() async throws {
        let entries = (0..<1_000).map { index in
            Node(path: "file-\(index).md", type: "file", mode: "100644", size: 1).json
        }
        let entriesJSON = try JSONSerialization.data(withJSONObject: entries)
        let transport = ScriptedTransport { request in
            if request.url?.path.contains("/git/trees/") == true { return .json(["truncated": true, "tree": []]) }
            if request.url?.path == "/repos/acme/fund/contents" { return Reply(status: 200, data: entriesJSON) }
            return .status(404)
        }
        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: "main", path: "")
        do {
            _ = try await V2GitHubScheduleDiscoveryClient(transport: transport).discover(location: location, token: "test-token")
            XCTFail("A directory at the Contents API entry limit must remain incomplete")
        } catch V2GitHubScheduleDiscoveryError.directoryListingLimit("") { }
    }

    func testTreeRequestEncodesBranchAsOnePathComponentAndCancellationPropagates() async throws {
        let branch = "feature/a #1"
        let location = V2GitHubScheduleLocation(owner: "acme", repository: "fund", branch: branch, path: "")
        let transport = ScriptedTransport { request in .json(["truncated": false, "tree": []]) }
        _ = try await V2GitHubScheduleDiscoveryClient(transport: transport).discover(location: location, token: "test-token")
        let requests = await transport.requests
        let treeRequest = try XCTUnwrap(requests.first { $0.url?.path.contains("/git/trees/") == true })
        let treeURL = try XCTUnwrap(treeRequest.url)
        let treeComponents = try XCTUnwrap(URLComponents(url: treeURL, resolvingAgainstBaseURL: false))
        let encodedPath = treeComponents.percentEncodedPath
        XCTAssertTrue(encodedPath.contains("feature%2Fa%20%231"), encodedPath)
        XCTAssertEqual(treeRequest.url?.host, "api.github.com")

        let delayedTransport = ScriptedTransport(delayNanoseconds: 200_000_000) { _ in .json(["truncated": false, "tree": []]) }
        let task = Task {
            try await V2GitHubScheduleDiscoveryClient(transport: delayedTransport).discover(location: location, token: "test-token")
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation must propagate instead of returning a complete empty result")
        } catch is CancellationError { }
    }

    private func scheduleDocument(id: String, statuses: [V2Task.Status]) throws -> Data {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let tasks = statuses.enumerated().map { index, status in
            V2Task(id: "task-\(index)", title: "任务 \(index)", status: status, createdAt: date, updatedAt: date)
        }
        let document = V2ScheduleDocument(id: id, timeZoneIdentifier: "Asia/Hong_Kong", taskContexts: [], tasks: tasks,
            planItems: [], executionSegments: [])
        return Data(try V2ScheduleMarkdown.encode(document).utf8)
    }

    private static func contentsPath(for request: URLRequest) -> String? {
        guard let path = request.url?.path, let range = path.range(of: "/contents/") else { return nil }
        return String(path[range.upperBound...])
    }

    private static func sha(for value: String) -> String {
        let nibble = value.utf8.reduce(0) { ($0 + Int($1)) % 16 }
        return String(repeating: String(nibble, radix: 16), count: 40)
    }

    private struct Node: Sendable {
        let path: String
        let type: String
        let mode: String
        let size: Int?

        var json: [String: Any] {
            var value: [String: Any] = ["path": path, "type": type, "mode": mode, "sha": String(repeating: "a", count: 40)]
            value["size"] = size
            return value
        }
    }

    private struct Reply: Sendable {
        let status: Int
        let data: Data

        static func status(_ status: Int) -> Reply { .init(status: status, data: Data()) }
        static func json(_ value: Any) -> Reply {
            .init(status: 200, data: (try? JSONSerialization.data(withJSONObject: value)) ?? Data())
        }
        static func schedule(_ content: Data, sha: String) -> Reply {
            json(["type": "file", "encoding": "base64", "sha": sha, "content": content.base64EncodedString()])
        }
    }

    private actor ScriptedTransport: V2PlanningHTTPTransport {
        private let delayNanoseconds: UInt64
        private let handler: @Sendable (URLRequest) -> Reply
        private var failOncePaths: Set<String>
        private(set) var requests: [URLRequest] = []
        private(set) var maximumConcurrency = 0
        private var activeRequests = 0

        init(delayNanoseconds: UInt64 = 0, failOncePaths: Set<String> = [], handler: @escaping @Sendable (URLRequest) -> Reply) {
            self.delayNanoseconds = delayNanoseconds
            self.failOncePaths = failOncePaths
            self.handler = handler
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            activeRequests += 1
            maximumConcurrency = max(maximumConcurrency, activeRequests)
            defer { activeRequests -= 1 }
            if delayNanoseconds > 0 { try await Task.sleep(nanoseconds: delayNanoseconds) }
            try Task.checkCancellation()
            let reply: Reply
            if let path = request.url?.path, failOncePaths.remove(path) != nil {
                reply = .status(503)
            } else {
                reply = handler(request)
            }
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil) else {
                throw URLError(.badServerResponse)
            }
            return (reply.data, response)
        }
    }
}
