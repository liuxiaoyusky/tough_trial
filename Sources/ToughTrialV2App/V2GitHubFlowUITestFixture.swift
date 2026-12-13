#if DEBUG
import Foundation
import ToughTrialV2Core

/// Isolated UI acceptance data. No credentials or external requests are used.
@MainActor
enum V2GitHubFlowUITestFixture {
    nonisolated static var mode: String? {
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1" else { return nil }
        return ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_GITHUB_FLOW"]
    }
    static func record(_ message: String) {
        guard mode != nil else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("github-flow-app-trace.txt")
        let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (previous + "\n" + message).write(to: url, atomically: true, encoding: .utf8)
    }
    static func prepare(_ store: V2AppStore) throws {
        guard mode != nil, store.engine.snapshot.tasks.isEmpty else { return }
        _ = try store.engine.createTask(title: "手机保留任务")
        store.refreshProjection(at: Date())
    }
    static var repositories: [V2GitHubRepository] {
        (1...65).compactMap { number in
            let json: [String: Any] = ["id": number, "full_name": "ui-test/repository-\(number)",
                "default_branch": "main", "private": true, "archived": false, "permissions": ["push": true]]
            return try? JSONDecoder().decode(V2GitHubRepository.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }
    static var account: V2GitHubAccount? {
        try? JSONDecoder().decode(V2GitHubAccount.self, from: Data(#"{"id":1,"login":"ui-test"}"#.utf8))
    }
    static func simpleModel() -> V2GitHubSimpleSetupModel? {
        guard let mode else { return nil }
        let transport = V2GitHubFlowUITestTransport(mode: mode)
        return V2GitHubSimpleSetupModel(repositories: { page in
            page == 1 ? [repositories.last!] : []
        }, discover: { location, continuation in
            try await V2GitHubScheduleDiscoveryClient(transport: transport)
                .discover(location: location, token: "synthetic", continuing: continuation)
        }, create: { repositories.last! })
    }
    static func model(store: V2AppStore, repository: V2GitHubRepository,
                      current: V2GitHubScheduleLocation?) -> V2GitHubSyncFlowModel? {
        guard let mode else { return nil }
        let transport = V2GitHubFlowUITestTransport(mode: mode)
        return V2GitHubSyncFlowModel(store: store, repository: repository, current: current,
            discover: { location, continuation in
                try await V2GitHubScheduleDiscoveryClient(transport: transport)
                    .discover(location: location, token: "synthetic", continuing: continuation)
            }, read: { location in
                try await V2GitHubScheduleClient(location: location, token: "synthetic", transport: transport).read()
            }, configure: { location in
                _ = try store.engine.prepareScheduleDocument(timeZoneIdentifier: store.calendar.timeZone.identifier)
                try store.engine.configureScheduleGitHub(location)
                try store.engine.setScheduleAutomaticSync(false)
                store.refreshAfterScheduleFileChange()
            }, sync: {
                guard let location = store.engine.snapshot.scheduleDocumentState?.github?.location else { return }
                await store.synchronizeSchedule(using: V2GitHubScheduleClient(location: location,
                    token: "synthetic", transport: transport))
                if let error = store.scheduleSyncError { throw NSError(domain: error, code: 1) }
            }, account: { "ui-test" })
    }
}

actor V2GitHubFlowUITestTransport: V2PlanningHTTPTransport {
    private var documents: [String: V2ScheduleDocument] = [:]
    private let mode: String
    private var treeRequests = 0
    init(mode: String) { self.mode = mode }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        if mode == "slow" && treeRequests == 0 { try await Task.sleep(for: .seconds(5)) }
        else { try await Task.sleep(for: .milliseconds(200)) }
        if documents.isEmpty {
            let engine = V2Engine()
            let parent = try engine.createTask(title: "成长树示例")
            _ = try engine.createTask(title: "已同步当前任务", parentID: parent.id)
            let done = try engine.createTask(title: "已同步完成任务", parentID: parent.id)
            _ = try engine.completeTask(id: done.id)
            documents["personal/schedule.md"] = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
            let rootEngine = V2Engine()
            _ = try rootEngine.createTask(title: "根目录任务一")
            _ = try rootEngine.createTask(title: "根目录任务二")
            documents["schedule.md"] = try rootEngine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        }
        if url.path.contains("/git/trees/") {
            treeRequests += 1
            if mode == "retry" && treeRequests == 1 { throw URLError(.notConnectedToInternet) }
            let paths = mode == "empty" ? [] : mode == "single" ? ["personal/schedule.md"] : ["schedule.md", "personal/schedule.md"]
            return try response(request, body: ["truncated": false,
                "tree": paths.map { ["path": $0, "mode": "100644", "type": "blob", "size": 100] as [String: Any] }])
        }
        let path = url.path.components(separatedBy: "/contents/").last ?? ""
        if request.httpMethod == "PUT" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            documents[path] = try V2ScheduleMarkdown.decode(String(decoding: Data(base64Encoded: body["content"] as! String)!, as: UTF8.self))
            return try response(request, body: ["content": ["sha": String(repeating: "b", count: 40)]])
        }
        guard let document = documents[path], mode != "empty" else {
            return try response(request, body: ["message": "Not Found"], status: 404)
        }
        return try response(request, body: ["type": "file", "sha": String(repeating: "a", count: 40),
            "encoding": "base64", "content": Data(try V2ScheduleMarkdown.encode(document).utf8).base64EncodedString()])
    }
    private func response(_ request: URLRequest, body: [String: Any], status: Int = 200) throws -> (Data, HTTPURLResponse) {
        (try JSONSerialization.data(withJSONObject: body),
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
#endif
