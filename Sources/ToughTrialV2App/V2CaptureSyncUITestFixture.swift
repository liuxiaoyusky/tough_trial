#if DEBUG
import CryptoKit
import Foundation
import ToughTrialV2Core

@MainActor
enum V2CaptureSyncUITestFixture {
    static var mode: String? {
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1" else { return nil }
        return ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_CAPTURE_SYNC"]
    }

    static func prepare(_ store: V2AppStore) throws {
        guard let mode else { return }
        guard mode != "unconnected" else { return }
        let location = V2GitHubScheduleLocation(owner: "ui-test", repository: "synthetic", branch: "main", path: "schedule.md")
        let engine = store.engine
        let schedule = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        try engine.configureScheduleGitHub(location)
        let attempt = try engine.beginScheduleSync()
        try engine.acceptScheduleSync(.synced(document: schedule, sha: "fixture"), attempt: attempt)
        try engine.setScheduleAutomaticSync(false)
        try engine.setCaptureSyncEnabled(true, location: location)
        let source = try engine.saveCapture(text: "# 同步测试\n\n共同的原文。", newSourceID: "sync-demo")
        _ = try engine.prepareCaptureSync()
        let remote = V2Engine(snapshot: engine.snapshot)
        _ = try remote.saveCapture(text: "# 同步测试\n\n从另一端同步的记录。", id: source.id, expectedRevision: source.revision)
        var remoteDocument = try remote.prepareCaptureSync()
        if mode == "conflict" {
            _ = try engine.saveCapture(text: "# 同步测试\n\n本机离线修改的版本。", id: source.id, expectedRevision: source.revision)
            remoteDocument = try engine.acceptCaptureSync(remoteDocument, location: location)
        } else if mode == "disabled" {
            try engine.setCaptureSyncEnabled(false, location: location)
        }
        store.captureSyncTestTransport = V2CaptureSyncUITestTransport(manifest: try remoteDocument.encoded(),
            failures: mode == "offline" ? 1 : 0, latencyMilliseconds: 700)
        store.refreshProjection(at: Date())
    }

    static func client(for store: V2AppStore) -> V2GitHubCaptureClient<V2CaptureSyncUITestTransport>? {
        guard let transport = store.captureSyncTestTransport,
              let location = store.engine.snapshot.captureSyncState?.location else { return nil }
        return V2GitHubCaptureClient(location: location, token: "synthetic", transport: transport)
    }
}

/// In-memory GitHub-shaped endpoint. It cannot read Keychain or open a network connection.
actor V2CaptureSyncUITestTransport: V2PlanningHTTPTransport {
    private var files: [String: Data] = [:]
    private var failures: Int
    private let latencyMilliseconds: Int
    private(set) var writes = 0
    init(manifest: Data?, assets: [String: Data] = [:], failures: Int = 0, latencyMilliseconds: Int = 0) {
        self.failures = failures; self.latencyMilliseconds = latencyMilliseconds
        if let manifest { files["manifest.json"] = manifest }
        for (hash, data) in assets { files[hash + ".bin"] = data }
    }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        func reply(_ body: [String: Any], status: Int = 200) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: body),
             HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        if url.path.contains("/branches/") { return try reply([:]) }
        if !url.path.contains("/contents/") && !url.path.contains("/git/blobs/") {
            return try reply(["private": true, "archived": false, "permissions": ["push": true]])
        }
        let key = url.lastPathComponent
        if key == "manifest.json", request.httpMethod == "GET" {
            if latencyMilliseconds > 0 { try await Task.sleep(for: .milliseconds(latencyMilliseconds)) }
            if failures > 0 { failures -= 1; throw URLError(.notConnectedToInternet) }
        }
        if request.httpMethod == "PUT" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            guard body["sha"] as? String == files[key].map(Self.sha) else { return try reply([:], status: 409) }
            let value = Data(base64Encoded: body["content"] as! String)!
            files[key] = value; writes += 1
            return try reply(["content": ["sha": Self.sha(value)]], status: 201)
        }
        guard let value = files[key] else { return try reply([:], status: 404) }
        return try reply(["type": "file", "encoding": "base64", "sha": Self.sha(value),
                          "size": value.count, "content": value.base64EncodedString()])
    }
    private static func sha(_ data: Data) -> String {
        Insecure.SHA1.hash(data: Data("blob \(data.count)\0".utf8) + data).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
