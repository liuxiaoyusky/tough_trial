#if DEBUG
import Foundation
import ToughTrialV2Core

/// Synthetic data and transport only; UI acceptance never touches Keychain or GitHub.
@MainActor
enum V2SyncStatusUITestFixture {
    static var mode: String? {
        guard ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1" else { return nil }
        return ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_SYNC_STATUS"]
    }
    static func prepare(_ store: V2AppStore) throws {
        guard let mode, mode != "unconnected" else { return }
        let engine = store.engine
        if engine.snapshot.scheduleDocumentState?.github == nil {
            let task = try engine.createTask(title: "同步演示任务")
            let explorationQuestionID = "ui-exploration-question"
            let growthRootID = "ui-exploration-growth-root"
            let growthSeedIDs = (1...6).map { "ui-exploration-growth-seed-\($0)" }
            if mode == "exploration-conflict" {
                try engine.saveExplorationQuestion(.init(id: explorationQuestionID, title: "学习探索同步"))
                _ = try engine.createGrowthTreeFromExploration(
                    questionID: explorationQuestionID,
                    goal: .init(title: "探索关联成长树"),
                    seeds: (1...6).map { .init(title: "探索步骤 \($0)") },
                    rootID: growthRootID,
                    seedIDs: growthSeedIDs
                )
            }
            let base = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
            try engine.configureScheduleGitHub(.init(owner: "ui-test", repository: "synthetic", branch: "main", path: "schedule.md"))
            let initial = try engine.beginScheduleSync()
            try engine.acceptScheduleSync(.synced(document: base, sha: "first"), attempt: initial)
            _ = try engine.applyScheduleProposal(.init(summary: "合成修改", operations: [
                .init(kind: .updateTask, targetID: task.id, title: "已修改的同步演示任务")
            ]), requestID: "sync-status-edit")
            _ = try engine.createTask(title: "待同步的新任务")
            if mode == "exploration-conflict",
               let question = engine.snapshot.explorationQuestions.first(where: { $0.id == explorationQuestionID }),
               let root = engine.snapshot.tasks.first(where: { $0.id == growthRootID }) {
                try engine.saveExplorationQuestion(.init(id: question.id, title: "本机探索问题",
                    note: question.note, updatedAt: Date(), treeRootID: question.treeRootID))
                _ = try engine.updateTask(id: root.id, title: "本机探索树", note: root.note,
                    parentID: root.parentID, contextID: root.contextID, kind: root.kind)
            }
            if mode == "conflict" {
                var remote = base; remote.tasks[0].title = "另一端的标题"
                let attempt = try engine.beginScheduleSync()
                let merged = try V2ScheduleMerge.merge(base: base, local: attempt.local, remote: remote)
                try engine.acceptScheduleSync(.conflict(.init(base: base, local: attempt.local, remote: remote,
                    remoteSHA: "remote", conflicts: merged.conflicts)), attempt: attempt)
            }
            if mode == "oversized" {
                let attempt = try engine.beginScheduleSync()
                try engine.failScheduleSync(attempt, failure: V2AppStore.scheduleSyncFailure(V2GitHubScheduleError.tooLarge))
            }
        }
        let state = engine.snapshot.scheduleDocumentState!
        try engine.setScheduleAutomaticSync(false)
        var remote = state.github!.baseline!
        if mode == "exploration-conflict" {
            if let index = remote.explorationQuestions.firstIndex(where: { $0.id == "ui-exploration-question" }) {
                remote.explorationQuestions[index].title = "远端探索问题"
            }
            if let index = remote.tasks.firstIndex(where: { $0.id == "ui-exploration-growth-root" }) {
                remote.tasks[index].title = "远端探索树"
            }
        }
        store.syncStatusTestTransport = V2SyncStatusUITestTransport(document: remote, failures: mode == "offline" ? 1 : 0)
        store.refreshProjection(at: Date())
    }
    static func client(for store: V2AppStore) -> V2GitHubScheduleClient<V2SyncStatusUITestTransport>? {
        guard mode != nil, let transport = store.syncStatusTestTransport,
              let location = store.engine.snapshot.scheduleDocumentState?.github?.location else { return nil }
        return .init(location: location, token: "ui-test", transport: transport)
    }
}

actor V2SyncStatusUITestTransport: V2PlanningHTTPTransport {
    private var document: V2ScheduleDocument
    private var failures: Int
    init(document: V2ScheduleDocument, failures: Int) { self.document = document; self.failures = failures }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.httpMethod != "PUT" {
            try await Task.sleep(for: .seconds(4))
            if failures > 0 { failures -= 1; throw URLError(.notConnectedToInternet) }
        }
        let body: [String: Any]
        if request.httpMethod == "PUT" {
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let data = Data(base64Encoded: json["content"] as! String)!
            document = try V2ScheduleMarkdown.decode(String(decoding: data, as: UTF8.self))
            body = ["content": ["sha": String(repeating: "b", count: 40)]]
        } else {
            body = ["type": "file", "sha": String(repeating: "a", count: 40), "encoding": "base64",
                    "content": Data(try V2ScheduleMarkdown.encode(document).utf8).base64EncodedString()]
        }
        return (try JSONSerialization.data(withJSONObject: body),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
#endif
