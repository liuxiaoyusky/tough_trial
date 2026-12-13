import Foundation
import XCTest
@testable import ToughTrialV2Core

/// Exercises the current single-file protocol, including the limit of phone-first ordering.
/// All data and HTTP responses are synthetic; no credentials or network are used.
private actor PhoneFirstTrialRemote: V2PlanningHTTPTransport {
    private var content: String?
    private var revision = 0
    private var writes = 0
    private var sha: String { String(format: "%040x", revision) }

    func writeCount() -> Int { writes }

    func scheduleDocument() throws -> V2ScheduleDocument? {
        guard let content else { return nil }
        return try V2ScheduleMarkdown.decode(content)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var status = 200
        var payload: [String: Any]
        if request.httpMethod == "PUT" {
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! [String: Any]
            guard body["sha"] as? String == (content == nil ? nil : sha) else {
                return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 409,
                    httpVersion: nil, headerFields: nil)!)
            }
            let encoded = try XCTUnwrap(body["content"] as? String)
            let bytes = try XCTUnwrap(Data(base64Encoded: encoded))
            status = content == nil ? 201 : 200
            content = try XCTUnwrap(String(data: bytes, encoding: .utf8))
            revision += 1
            writes += 1
            payload = ["content": ["sha": sha]]
        } else if let content {
            payload = ["type": "file", "sha": sha, "encoding": "base64",
                       "content": Data(content.utf8).base64EncodedString()]
        } else {
            status = 404
            payload = [:]
        }
        return (try JSONSerialization.data(withJSONObject: payload),
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class V2PhoneFirstSyncTrialTests: XCTestCase {
    private let location = V2GitHubScheduleLocation(owner: "synthetic", repository: "phone-first-trial",
        branch: "main", path: "schedule.md")
    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    func testNestedMarkdownLocationBuildsReadAndWriteRequests() throws {
        let location = V2GitHubScheduleLocation(owner: "tester", repository: "toughtrial-onboarding-qa-20261014",
            branch: "main", path: "personal/schedule.md")
        let client = V2GitHubScheduleClient(location: location, token: "synthetic")
        let read = try client.makeReadRequest()
        XCTAssertEqual(read.url?.path, "/repos/tester/toughtrial-onboarding-qa-20261014/contents/personal/schedule.md")
        XCTAssertEqual(URLComponents(url: read.url!, resolvingAgainstBaseURL: false)?.queryItems,
            [URLQueryItem(name: "ref", value: "main")])
        let write = try client.makeWriteRequest(content: "Synthetic", expectedSHA: nil)
        XCTAssertEqual(write.httpMethod, "PUT")
    }

    func testLocationRejectsControlCharactersInBranchAndPath() throws {
        for control in ["\u{0000}", "\n", "\r", "\t", "\u{007f}", "\u{0085}", "\u{200b}"] {
            for location in [
                V2GitHubScheduleLocation(owner: "tester", repository: "sync", branch: "ma\(control)in", path: "schedule.md"),
                V2GitHubScheduleLocation(owner: "tester", repository: "sync", branch: "main", path: "personal/\(control)schedule.md")
            ] {
                let client = V2GitHubScheduleClient(location: location, token: "synthetic")
                XCTAssertThrowsError(try client.makeReadRequest()) {
                    XCTAssertEqual($0 as? V2GitHubScheduleError, .invalidLocation)
                }
            }
        }
    }

    func testLocationRejectsInvalidRepositoryNames() throws {
        for name in ["", ".", "..", "a/b", "a b", "a%2fb", "测试"] {
            for location in [
                V2GitHubScheduleLocation(owner: name, repository: "sync", branch: "main", path: "schedule.md"),
                V2GitHubScheduleLocation(owner: "tester", repository: name, branch: "main", path: "schedule.md")
            ] {
                XCTAssertThrowsError(try V2GitHubScheduleClient(location: location, token: "synthetic").makeReadRequest()) {
                    XCTAssertEqual($0 as? V2GitHubScheduleError, .invalidLocation)
                }
            }
        }
    }

    private func configure(_ engine: V2Engine) throws {
        _ = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        try engine.configureScheduleGitHub(location)
    }

    private func sync(_ engine: V2Engine, _ remote: PhoneFirstTrialRemote) async throws {
        let attempt = try engine.beginScheduleSync()
        let result = try await V2ScheduleSynchronizer.synchronize(attempt,
            using: V2GitHubScheduleClient(location: location, token: "synthetic", transport: remote))
        try engine.acceptScheduleSync(result, attempt: attempt, at: date)
    }

    private func edit(_ engine: V2Engine, taskID: String, title: String? = nil, note: String? = nil) throws {
        _ = try engine.applyScheduleProposal(.init(summary: "Synthetic trial edit", operations: [
            .init(kind: .updateTask, targetID: taskID, title: title, note: note)
        ]), requestID: UUID().uuidString, at: date.addingTimeInterval(60))
    }

    private func paired(_ remote: PhoneFirstTrialRemote) async throws -> (V2Engine, V2Engine, String) {
        let phone = V2Engine(), mac = V2Engine()
        let task = try phone.createTask(title: "Original", note: "Original note", at: date)
        try configure(phone)
        try configure(mac)
        try await sync(phone, remote)
        try await sync(mac, remote)
        XCTAssertEqual(phone.snapshot.tasks, mac.snapshot.tasks)
        return (phone, mac, task.id)
    }

    private func choosePhone(_ mac: V2Engine) throws {
        let conflict = try XCTUnwrap(mac.snapshot.scheduleDocumentState?.github?.conflict)
        try mac.applyScheduleConflictResolution(conflictID: conflict.id,
            resolutions: conflict.conflicts.map { .init(id: $0.id, choice: .remote) }, at: date)
    }

    func testPhoneSeedsFirstAndMacPreviewsThenPreservesBothLibraries() async throws {
        let remote = PhoneFirstTrialRemote()
        let phone = V2Engine(), mac = V2Engine()
        let phoneTask = try phone.createTask(title: "Same name", note: "Phone task", at: date)
        let macTask = try mac.createTask(title: "Same name", note: "Mac task", at: date)
        try configure(phone)
        try configure(mac)
        let originalMac = try XCTUnwrap(mac.snapshot.scheduleDocumentState?.document)
        try await sync(phone, remote)
        let writesBeforePreview = await remote.writeCount()
        try await sync(mac, remote)
        let proposal = try XCTUnwrap(mac.snapshot.scheduleDocumentState?.github?.initialMerge)
        let writesAfterPreview = await remote.writeCount()
        XCTAssertEqual(writesBeforePreview, writesAfterPreview)
        XCTAssertEqual(mac.snapshot.tasks.map(\.id), [macTask.id])
        try mac.confirmInitialScheduleMerge(id: proposal.id, resolutions: [], at: date)
        XCTAssertEqual(mac.snapshot.scheduleDocumentState?.github?.initialMergeBackup, originalMac)
        XCTAssertEqual(mac.snapshot.scheduleDocumentState?.document.id, phone.snapshot.scheduleDocumentState?.document.id)
        try await sync(mac, remote)
        try await sync(phone, remote)
        XCTAssertEqual(Set(phone.snapshot.tasks.map(\.id)), [phoneTask.id, macTask.id])
        XCTAssertEqual(phone.snapshot.tasks, mac.snapshot.tasks)
    }

    func testMacConflictSurvivesDiskRestartWhilePhoneKeepsUploading() async throws {
        let remote = PhoneFirstTrialRemote()
        let (phone, mac, taskID) = try await paired(remote)
        try edit(phone, taskID: taskID, title: "Phone first")
        try edit(mac, taskID: taskID, title: "Mac alternative", note: "Mac independent note")
        let macOnly = try mac.createTask(title: "Mac only", at: date)
        try await sync(phone, remote)
        let writesBeforeConflict = await remote.writeCount()
        try await sync(mac, remote)
        let conflict = try XCTUnwrap(mac.snapshot.scheduleDocumentState?.github?.conflict)
        XCTAssertEqual(conflict.conflicts.map(\.field), ["title"])
        let writesAfterConflict = await remote.writeCount()
        XCTAssertEqual(writesBeforeConflict, writesAfterConflict)
        XCTAssertNil(phone.snapshot.scheduleDocumentState?.github?.conflict)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phone-first-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = V2JSONSnapshotStore(fileURL: folder.appendingPathComponent("mac.json"))
        try store.save(mac.snapshot)
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.snapshot.scheduleDocumentState?.github?.conflict, conflict)
        XCTAssertThrowsError(try reopened.beginScheduleSync())
        try edit(phone, taskID: taskID, title: "Phone latest")
        let phoneOnly = try phone.createTask(title: "Phone during pending merge", at: date)
        try await sync(phone, remote)
        XCTAssertNil(phone.snapshot.scheduleDocumentState?.github?.conflict)
        XCTAssertEqual(phone.snapshot.scheduleDocumentState?.github?.requiresRetry, false)

        // Resolving the saved conflict must still re-read the later phone revision before upload.
        try choosePhone(reopened)
        try await sync(reopened, remote)
        XCTAssertNil(reopened.snapshot.scheduleDocumentState?.github?.conflict)
        try await sync(phone, remote)
        XCTAssertEqual(phone.snapshot.tasks, reopened.snapshot.tasks)
        XCTAssertEqual(phone.snapshot.tasks.first { $0.id == taskID }?.title, "Phone latest")
        XCTAssertEqual(phone.snapshot.tasks.first { $0.id == taskID }?.note, "Mac independent note")
        XCTAssertEqual(Set(phone.snapshot.tasks.map(\.id)), [taskID, macOnly.id, phoneOnly.id])
        let completedWrites = await remote.writeCount()
        try await sync(phone, remote)
        try await sync(reopened, remote)
        let repeatedWrites = await remote.writeCount()
        XCTAssertEqual(completedWrites, repeatedWrites, "Repeated sync must not publish duplicate changes")
    }

    func testMacPublishingFirstCanStillBlockPhoneUnderCurrentProtocol() async throws {
        let remote = PhoneFirstTrialRemote()
        let (phone, mac, taskID) = try await paired(remote)
        try edit(phone, taskID: taskID, title: "Phone offline edit")
        try edit(mac, taskID: taskID, title: "Mac publishes first")
        try await sync(mac, remote)
        let writesBeforePhone = await remote.writeCount()
        try await sync(phone, remote)
        let writesAfterPhone = await remote.writeCount()
        XCTAssertEqual(writesBeforePhone, writesAfterPhone)
        let conflict = try XCTUnwrap(phone.snapshot.scheduleDocumentState?.github?.conflict)
        XCTAssertEqual(conflict.local.tasks.first?.title, "Phone offline edit")
        XCTAssertEqual(conflict.remote.tasks.first?.title, "Mac publishes first")
        XCTAssertThrowsError(try phone.beginScheduleSync(), "Current protocol has no preferred-device guarantee")
    }

    func testPhoneEditAfterMacResolutionCanBringConflictBackToPhone() async throws {
        let remote = PhoneFirstTrialRemote()
        let (phone, mac, taskID) = try await paired(remote)
        try edit(phone, taskID: taskID, title: "Phone first")
        try edit(mac, taskID: taskID, title: "Mac alternative")
        try await sync(phone, remote)
        try await sync(mac, remote)
        let conflict = try XCTUnwrap(mac.snapshot.scheduleDocumentState?.github?.conflict)
        try mac.applyScheduleConflictResolution(conflictID: conflict.id,
            resolutions: conflict.conflicts.map { .init(id: $0.id, choice: .mergeText, text: "Reviewed on Mac") }, at: date)
        try await sync(mac, remote)
        // The phone has not pulled the resolution yet, and the user continues editing.
        try edit(phone, taskID: taskID, title: "New phone edit")
        try await sync(phone, remote)
        XCTAssertNotNil(phone.snapshot.scheduleDocumentState?.github?.conflict)
        XCTAssertEqual(phone.snapshot.tasks.first?.title, "New phone edit")
        XCTAssertEqual(phone.snapshot.scheduleDocumentState?.github?.conflict?.remote.tasks.first?.title, "Reviewed on Mac")
    }

    func testPhoneExplorationQuestionSurvivesInitialMergeAndReturnsWithItsGrowthTree() async throws {
        let remote = PhoneFirstTrialRemote()
        let questionID = "exploration-etf-nav-\(UUID().uuidString)"
        let question = V2ExplorationQuestion(id: questionID, title: "ETF 的 NAV 怎么计算？",
            note: "先从估值日的持仓和应收应付开始。", updatedAt: date)
        let phone = V2Engine()
        try phone.saveExplorationQuestion(question)
        try configure(phone)
        try await sync(phone, remote)

        let phoneOnlyContent = try await remote.scheduleDocument()
        let phoneOnlyDocument = try XCTUnwrap(phoneOnlyContent)
        XCTAssertEqual(phoneOnlyDocument.explorationQuestions, [question])
        XCTAssertTrue(phoneOnlyDocument.tasks.isEmpty, "The phone should seed only its exploration question")

        let mac = V2Engine()
        let macTask = try mac.createTask(title: "Mac 本地任务", note: "保留此任务", at: date)
        try configure(mac)
        let writesBeforePreview = await remote.writeCount()
        try await sync(mac, remote)
        let proposal = try XCTUnwrap(mac.snapshot.scheduleDocumentState?.github?.initialMerge)
        XCTAssertEqual(proposal.original.tasks.map(\.id), [macTask.id])
        XCTAssertEqual(proposal.conflict.remote.explorationQuestions.map(\.id), [questionID])
        XCTAssertEqual(mac.snapshot.tasks.map(\.id), [macTask.id], "Preview must not replace the Mac task")
        XCTAssertTrue(mac.snapshot.explorationQuestions.isEmpty, "Preview must not import the phone question before confirmation")
        let writesAfterPreview = await remote.writeCount()
        XCTAssertEqual(writesAfterPreview, writesBeforePreview, "Preview must not write to the remote file")
        let remoteAfterPreview = try await remote.scheduleDocument()
        XCTAssertEqual(remoteAfterPreview, phoneOnlyDocument, "The phone's original file must remain intact while Mac awaits confirmation")

        try mac.confirmInitialScheduleMerge(id: proposal.id, resolutions: [], at: date)
        XCTAssertEqual(mac.snapshot.tasks.map(\.id), [macTask.id])
        XCTAssertEqual(mac.snapshot.explorationQuestions.map(\.id), [questionID])
        try await sync(mac, remote)

        let updatedQuestion = V2ExplorationQuestion(id: questionID, title: question.title,
            note: "Mac 补充：NAV 要把应收应付也考虑进去。", updatedAt: date.addingTimeInterval(120))
        try mac.saveExplorationQuestion(updatedQuestion)
        let rootID = "growth-etf-nav-\(UUID().uuidString)"
        let seedIDs = (1...6).map { "growth-seed-\($0)-\(UUID().uuidString)" }
        let seedDrafts = (1...6).map { V2GrowthTaskDraft(title: "六步任务 \($0)") }
        let linkedRootID = try mac.createGrowthTreeFromExploration(questionID: questionID,
            goal: .init(title: "独立核对 ETF 的 NAV"), seeds: seedDrafts,
            rootID: rootID, seedIDs: seedIDs, at: date.addingTimeInterval(180))
        XCTAssertEqual(linkedRootID, rootID)
        try await sync(mac, remote)
        try await sync(phone, remote)

        let phoneQuestion = try XCTUnwrap(phone.snapshot.explorationQuestions.first { $0.id == questionID })
        XCTAssertEqual(phoneQuestion.note, updatedQuestion.note)
        XCTAssertEqual(phoneQuestion.treeRootID, rootID)
        let phoneRoot = try XCTUnwrap(phone.snapshot.tasks.first { $0.id == rootID })
        XCTAssertEqual(phoneRoot.growth?.initialTaskIDs, seedIDs)
        XCTAssertTrue(seedIDs.allSatisfy { seedID in phone.snapshot.tasks.contains { $0.id == seedID && $0.parentID == rootID } })
        XCTAssertEqual(Set(phone.snapshot.tasks.map(\.id)), Set([macTask.id, rootID] + seedIDs))
        XCTAssertEqual(phone.snapshot.explorationQuestions.filter { $0.id == questionID }.count, 1)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("exploration-sync-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = V2JSONSnapshotStore(fileURL: folder.appendingPathComponent("phone.json"))
        try store.save(phone.snapshot)
        let reopenedPhone = try V2Engine.load(from: store)
        let reopenedQuestion = try XCTUnwrap(reopenedPhone.snapshot.explorationQuestions.first { $0.id == questionID })
        XCTAssertEqual(reopenedQuestion.treeRootID, rootID)
        XCTAssertEqual(reopenedPhone.snapshot.tasks.first { $0.id == reopenedQuestion.treeRootID }?.growth?.initialTaskIDs, seedIDs)
        XCTAssertEqual(try reopenedPhone.createGrowthTreeFromExploration(questionID: questionID,
            goal: .init(title: "独立核对 ETF 的 NAV"), seeds: seedDrafts,
            rootID: rootID, seedIDs: seedIDs, at: date.addingTimeInterval(240)), rootID,
            "Opening a linked exploration question again must return the same tree")

        let writesBeforeNoOp = await remote.writeCount()
        try await sync(reopenedPhone, remote)
        try await sync(mac, remote)
        let writesAfterNoOp = await remote.writeCount()
        XCTAssertEqual(writesAfterNoOp, writesBeforeNoOp, "A second sync must not create another question, tree, or remote write")
        XCTAssertEqual(reopenedPhone.snapshot.explorationQuestions.filter { $0.id == questionID }.count, 1)
        XCTAssertEqual(reopenedPhone.snapshot.tasks.filter { $0.id == rootID }.count, 1)
        XCTAssertEqual(reopenedPhone.snapshot.tasks.filter { $0.parentID == rootID }.count, 6)
    }

    func testQuestionOnlyPhoneMustPreviewMergeWhenMacAlreadySeededRemote() async throws {
        let remote = PhoneFirstTrialRemote()
        let mac = V2Engine()
        let macTask = try mac.createTask(title: "Mac 先建的远端任务", note: "保留远端内容", at: date)
        try configure(mac)
        try await sync(mac, remote)
        let originalRemote = try await remote.scheduleDocument()
        XCTAssertEqual(originalRemote?.tasks.map(\.id), [macTask.id])

        let phone = V2Engine()
        let question = V2ExplorationQuestion(id: "phone-only-question-\(UUID().uuidString)",
            title: "手机上只有这一条探索问题", note: "没有其他手机日程。", updatedAt: date)
        try phone.saveExplorationQuestion(question)
        try configure(phone)
        XCTAssertTrue(phone.snapshot.taskContexts.isEmpty)
        XCTAssertTrue(phone.snapshot.tasks.isEmpty)
        XCTAssertTrue(phone.snapshot.planItems.isEmpty)
        let writesBeforePreview = await remote.writeCount()

        try await sync(phone, remote)

        let proposal = try XCTUnwrap(phone.snapshot.scheduleDocumentState?.github?.initialMerge)
        XCTAssertTrue(proposal.original.taskContexts.isEmpty)
        XCTAssertTrue(proposal.original.tasks.isEmpty)
        XCTAssertTrue(proposal.original.planItems.isEmpty)
        XCTAssertEqual(proposal.original.explorationQuestions, [question])
        XCTAssertEqual(proposal.conflict.remote.tasks.map(\.id), [macTask.id])
        XCTAssertEqual(phone.snapshot.tasks, [], "Reading the Mac remote must not clear or invent phone tasks before confirmation")
        XCTAssertEqual(phone.snapshot.explorationQuestions, [question], "The local question must remain available in merge preview")
        let writesAfterPreview = await remote.writeCount()
        XCTAssertEqual(writesAfterPreview, writesBeforePreview, "The phone must not replace the Mac file before merge confirmation")
        let remoteAfterPreview = try await remote.scheduleDocument()
        XCTAssertEqual(remoteAfterPreview, originalRemote)

        try phone.confirmInitialScheduleMerge(id: proposal.id, resolutions: [], at: date)
        XCTAssertEqual(Set(phone.snapshot.tasks.map(\.id)), Set([macTask.id]))
        XCTAssertEqual(phone.snapshot.explorationQuestions, [question])
        try await sync(phone, remote)
        try await sync(mac, remote)

        let finalRemote = try await remote.scheduleDocument()
        XCTAssertEqual(finalRemote?.explorationQuestions, [question])
        XCTAssertEqual(finalRemote?.tasks.map(\.id), [macTask.id])
        XCTAssertEqual(phone.snapshot.tasks, mac.snapshot.tasks)
        XCTAssertEqual(phone.snapshot.explorationQuestions, mac.snapshot.explorationQuestions)
    }
}
