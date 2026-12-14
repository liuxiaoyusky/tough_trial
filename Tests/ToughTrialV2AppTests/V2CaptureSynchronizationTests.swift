import Foundation
import XCTest
import ToughTrialV2Core
#if os(macOS)
@testable import ToughTrialMac
#else
@testable import ToughTrial
#endif

@MainActor
final class V2CaptureSynchronizationTests: XCTestCase {
    private let location = V2GitHubScheduleLocation(owner: "fixture", repository: "private", branch: "main", path: "personal/schedule.md")

    private func app(_ engine: V2Engine, directory: URL) -> V2AppStore {
        V2AppStore(engine: engine, memoryEngine: V2MemoryEngine(),
            transcriptionDirectory: directory.appendingPathComponent("transcriptions"))
    }

    func testLocallyCreatedSourceCanSyncAgainstItsWireCopyAndThenPublishAnEdit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = V2Engine()
        let entry = try engine.saveCapture(text: "原文", at: Date(timeIntervalSinceReferenceDate: 816628550.1234567))
        try engine.setCaptureSyncEnabled(true, location: location)
        let document = try engine.prepareCaptureSync()
        let transport = V2CaptureSyncUITestTransport(manifest: try document.encoded())
        let store = app(engine, directory: directory)
        let client = V2GitHubCaptureClient(location: location, token: "fixture", transport: transport)

        await store.synchronizeCapture(using: client)
        XCTAssertNil(store.captureSyncError)
        XCTAssertEqual(engine.snapshot.capture.entries.count, 1)
        _ = try engine.saveCapture(text: "修改后的原文", id: entry.id, expectedRevision: entry.revision)
        await store.synchronizeCapture(using: client)
        XCTAssertNil(store.captureSyncError)
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        let revision = try await client.readManifest()
        let remote = try XCTUnwrap(revision)
        let received = try V2CaptureSyncDocument.decode(remote.data)
        XCTAssertEqual(received.heads(recordID: entry.id).first?.entry.text, "修改后的原文")
    }

    func testReceivedSourceAndAttachmentAppearWithoutDuplicateRevisionOrWrites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = V2Engine()
        let bytes = Data("original attachment bytes".utf8)
        let asset = try source.saveCaptureAsset(bytes, kind: .document, fileExtension: "txt",
            store: V2CaptureAssetStore(directory: directory.appendingPathComponent("remote")))
        let entry = try source.saveCapture(text: "# 来自另一台设备", mediaBlocks: [.init(kind: .document, assetID: asset.id)])
        try source.setCaptureSyncEnabled(true, location: location)
        let document = try source.prepareCaptureSync()
        let transport = V2CaptureSyncUITestTransport(manifest: try document.encoded(), assets: [asset.sha256: bytes])
        let receiver = V2Engine()
        _ = try receiver.createTask(title: "不能改动的任务")
        let tasks = receiver.snapshot.tasks
        try receiver.setCaptureSyncEnabled(true, location: location)
        let store = app(receiver, directory: directory)
        let capture = V2CaptureStore(appStore: store, assetDirectory: directory.appendingPathComponent("capture-assets"))
        let presentation = store.taskPresentationRevision
        store.updateRecallText("同步期间保留的草稿")
        let client = V2GitHubCaptureClient(location: location, token: "fixture", transport: transport)

        await store.synchronizeCapture(using: client)
        XCTAssertNil(store.captureSyncError)
        XCTAssertEqual(capture.state.latestEntries.first?.id, entry.id)
        XCTAssertEqual(capture.state.latestEntries.first?.text, entry.text)
        XCTAssertEqual(try capture.assets.data(for: asset), bytes)
        XCTAssertEqual(receiver.snapshot.tasks, tasks)
        XCTAssertEqual(store.taskPresentationRevision, presentation)
        XCTAssertEqual(store.recallText, "同步期间保留的草稿")
        XCTAssertTrue(store.isRecallDirty)
        let count = receiver.snapshot.capture.entries.count
        let writes = await transport.writes

        await store.synchronizeCapture(using: client)
        XCTAssertNil(store.captureSyncError)
        XCTAssertEqual(receiver.snapshot.capture.entries.count, count)
        let afterWrites = await transport.writes
        XCTAssertEqual(store.taskPresentationRevision, presentation)
        XCTAssertEqual(store.recallText, "同步期间保留的草稿")
        XCTAssertEqual(afterWrites, writes)
        XCTAssertEqual(store.captureSyncStatus, .synced)
    }

    func testMissingRemoteAssetLeavesCaptureUntouchedAndReportsRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = V2Engine()
        let asset = try source.saveCaptureAsset(Data("asset".utf8), kind: .document, fileExtension: "txt",
            store: V2CaptureAssetStore(directory: directory.appendingPathComponent("remote")))
        _ = try source.saveCapture(text: "引用附件的原文", mediaBlocks: [.init(kind: .document, assetID: asset.id)])
        try source.setCaptureSyncEnabled(true, location: location)
        let document = try source.prepareCaptureSync()
        let receiver = V2Engine()
        try receiver.setCaptureSyncEnabled(true, location: location)
        let store = app(receiver, directory: directory)
        let transport = V2CaptureSyncUITestTransport(manifest: try document.encoded())

        await store.synchronizeCapture(using: .init(location: location, token: "fixture", transport: transport))

        XCTAssertTrue(receiver.snapshot.capture.entries.isEmpty)
        XCTAssertTrue(receiver.snapshot.capture.assets.isEmpty)
        XCTAssertNotNil(store.captureSyncError)
        XCTAssertEqual(store.captureSyncStatus, .failed)
    }

    func testPausingAndReenablingDuringDownloadDoesNotApplyOldResult() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = V2Engine()
        _ = try source.saveCapture(text: "本轮远端记录")
        try source.setCaptureSyncEnabled(true, location: location)
        let remote = try source.prepareCaptureSync()
        let receiver = V2Engine()
        try receiver.setCaptureSyncEnabled(true, location: location)
        let store = app(receiver, directory: directory)
        let transport = V2CaptureSyncUITestTransport(manifest: try remote.encoded(), latencyMilliseconds: 300)
        let work = Task { await store.synchronizeCapture(using: .init(location: location, token: "fixture", transport: transport)) }
        try await Task.sleep(for: .milliseconds(50))
        store.setCaptureSynchronizationEnabled(false)
        store.setCaptureSynchronizationEnabled(true)
        await work.value
        XCTAssertTrue(receiver.snapshot.capture.entries.isEmpty)
        XCTAssertEqual(receiver.snapshot.captureSyncState?.enabled, true)
        XCTAssertNil(receiver.snapshot.captureSyncState?.lastSyncedAt)
    }
}
