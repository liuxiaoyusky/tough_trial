import CryptoKit
import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2CaptureSyncTests: XCTestCase {
    private let location = V2GitHubScheduleLocation(owner: "sky", repository: "private-data", branch: "main", path: "personal/schedule.md")

    private func entry(_ id: String, _ revision: Int, _ text: String) -> V2CaptureEntry {
        .init(id: id, revision: revision, recordedAt: Date(timeIntervalSince1970: TimeInterval(revision)),
              timeZoneIdentifier: "UTC", blocks: [.init(id: "text-\(revision)", kind: .text, text: text)])
    }

    private func node(_ entry: V2CaptureEntry, parents: [String] = []) throws -> V2CaptureSyncNode {
        try .init(entry: entry, parents: parents)
    }

    private func document(_ nodes: [V2CaptureSyncNode], assets: [V2CaptureAsset] = [],
                          imports: [V2ExternalImportReceipt] = []) -> V2CaptureSyncDocument {
        .init(datasetID: V2CaptureSyncDocument.datasetID(for: location), nodes: nodes, assets: assets, imports: imports)
    }

    func testIndependentRecordsMergeAndRepeatedReceiveIsIdempotent() throws {
        let localNode = try node(entry("local", 1, "本机"))
        let remoteNode = try node(entry("remote", 1, "Mac mini"))
        let local = document([localNode]), remote = document([remoteNode])

        let merged = try local.merged(with: remote)
        XCTAssertEqual(merged.nodes.count, 2)
        XCTAssertEqual(try merged.merged(with: remote), merged)
        XCTAssertEqual(try V2CaptureSyncDocument.decode(merged.encoded()), merged)
    }

    func testConcurrentEditsKeepBothHeadsUntilExplicitResolution() throws {
        let base = try node(entry("source", 1, "共同原文"))
        let local = try node(entry("source", 2, "本机修改"), parents: [base.id])
        let remote = try node(entry("source", 2, "远端修改"), parents: [base.id])
        let merged = try document([base, local]).merged(with: document([base, remote]))

        XCTAssertEqual(merged.conflictedRecordIDs, ["source"])
        XCTAssertEqual(merged.heads(recordID: "source").count, 2)
        let resolved = try merged.resolving(recordID: "source", choosing: remote.id,
                                             expectedHeads: merged.heads(recordID: "source").map(\.id))
        XCTAssertTrue(resolved.conflictedRecordIDs.isEmpty)
        XCTAssertEqual(resolved.nodes.count, 4)
        let resolution = try XCTUnwrap(resolved.heads(recordID: "source").first)
        XCTAssertEqual(Set(resolution.parents), Set([local.id, remote.id]))
        XCTAssertEqual(resolution.entry.text, "远端修改")
    }

    func testSameContentWithDifferentLocalRevisionNumbersDoesNotBecomeAConflict() throws {
        let base = try node(entry("source", 1, "共同原文"))
        let leftParent = try node(entry("source", 2, "左侧过渡"), parents: [base.id])
        let rightParent = try node(entry("source", 2, "右侧过渡"), parents: [base.id])
        let changedDate = Date(timeIntervalSince1970: 50)
        let block = V2CaptureBlock(id: "same-block", kind: .text, text: "两边同一正文")
        let leftEntry = V2CaptureEntry(id: "source", revision: 3, recordedAt: changedDate, timeZoneIdentifier: "UTC", blocks: [block])
        let rightEntry = V2CaptureEntry(id: "source", revision: 20, recordedAt: changedDate, timeZoneIdentifier: "UTC", blocks: [block])
        let left = try node(leftEntry, parents: [leftParent.id])
        let right = try node(rightEntry, parents: [rightParent.id])
        let merged = try document([base, leftParent, left]).merged(with: document([base, rightParent, right]))

        XCTAssertFalse(merged.conflictedRecordIDs.contains("source"))
        XCTAssertEqual(merged.heads(recordID: "source").count, 1)
    }

    func testEngineImportsNewRecordWithoutChangingOtherDomainsOrOutbox() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let remote = document([try node(entry("remote", 1, "从另一台设备写入"))])

        _ = try engine.acceptCaptureSync(remote, location: location)

        XCTAssertEqual(engine.snapshot.capture.latestEntries.map(\.text), ["从另一台设备写入"])
        XCTAssertTrue(engine.snapshot.capture.ledger.isEmpty)
        XCTAssertTrue(engine.snapshot.capture.notes.isEmpty)
        XCTAssertTrue(engine.snapshot.tasks.isEmpty)
        XCTAssertTrue(engine.snapshot.outbox.isEmpty)
    }

    func testEditMadeDuringTransferIsIncludedAndNewAttachmentRemainsPending() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let requestSnapshot = try engine.prepareCaptureSync()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let asset = try engine.saveCaptureAsset(Data("attachment fixture".utf8), kind: .document,
            fileExtension: "md", store: V2CaptureAssetStore(directory: directory))
        let source = try engine.saveCapture(text: "有附件的随手记", mediaBlocks: [.init(kind: .document, assetID: asset.id)])

        let accepted = try engine.acceptCaptureSync(requestSnapshot, location: location)

        XCTAssertEqual(accepted.heads(recordID: source.id).count, 1)
        XCTAssertEqual(accepted.assets, [asset])
        XCTAssertEqual(engine.snapshot.capture.latestEntries.first?.id, source.id)
        XCTAssertTrue(engine.hasPendingCaptureChanges)
    }

    func testImportAndItsOriginalFileAssetCommittedDuringTransferStayQueued() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let requestSnapshot = try engine.prepareCaptureSync()
        let data = Data("当天的日记".utf8)
        let preview = try V2ExternalImportParser.recognize(data: data, fileName: "diary.txt")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try engine.importExternalRecords(preview, selectedIDs: Set(preview.records.map(\.id)),
                                             originalData: data, assetStore: .init(directory: directory))

        let accepted = try engine.acceptCaptureSync(requestSnapshot, location: location)

        XCTAssertEqual(accepted.imports.count, 1)
        XCTAssertEqual(accepted.nodes.count, 1)
        XCTAssertEqual(accepted.assets.map(\.id), engine.snapshot.capture.assets.map(\.id))
        XCTAssertTrue(engine.hasPendingCaptureChanges)
    }

    func testSerialRemoteRevisionsAppendOnceAndRetainNetworkHistory() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let base = try node(entry("source", 1, "第一版"))
        let first = document([base])
        _ = try engine.acceptCaptureSync(first, location: location)
        let second = try node(entry("source", 2, "第二版"), parents: [base.id])
        _ = try engine.acceptCaptureSync(document([base, second]), location: location)
        let third = try node(entry("source", 3, "第三版"), parents: [second.id])
        _ = try engine.acceptCaptureSync(document([base, second, third]), location: location)

        XCTAssertEqual(engine.snapshot.capture.entries.map(\.revision), [1, 2, 3])
        XCTAssertEqual(engine.snapshot.capture.latestEntries.first?.text, "第三版")
        XCTAssertEqual(engine.snapshot.captureSyncState?.document.nodes.count, 3)
    }

    func testNewDeviceMaterializesResolvedConcurrentHistoryWithUniqueLocalRevisions() throws {
        let base = try node(entry("source", 1, "共同原文"))
        let local = try node(entry("source", 2, "本机修改"), parents: [base.id])
        let remote = try node(entry("source", 2, "远端修改"), parents: [base.id])
        let conflict = try document([base, local]).merged(with: document([base, remote]))
        let resolved = try conflict.resolving(recordID: "source", choosing: local.id,
            expectedHeads: conflict.heads(recordID: "source").map(\.id))
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)

        _ = try engine.acceptCaptureSync(resolved, location: location)

        XCTAssertEqual(engine.snapshot.capture.entries.map(\.revision), [1, 2, 3])
        XCTAssertEqual(engine.snapshot.capture.latestEntries.first?.text, "本机修改")
        XCTAssertEqual(engine.snapshot.captureSyncState?.document.nodes.count, 4)
    }

    func testStaleConflictChoiceCannotEraseNewLocalRevision() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let base = try engine.saveCapture(text: "共同原文", newSourceID: "source")
        let request = try engine.prepareCaptureSync()
        let local = try engine.saveCapture(text: "本机首次修改", id: base.id, expectedRevision: base.revision)
        let remote = try node(entry("source", 2, "另一端修改"), parents: [request.heads(recordID: "source")[0].id])
        _ = try engine.acceptCaptureSync(document(request.nodes + [remote]), location: location)
        let staleHeads = engine.snapshot.captureSyncState!.document.heads(recordID: "source").map(\.id)
        let latest = try engine.saveCapture(text: "冲突页打开后的新修改", id: local.id, expectedRevision: local.revision)

        XCTAssertThrowsError(try engine.resolveCaptureSync(recordID: "source", choosing: staleHeads[0], expectedHeads: staleHeads))
        XCTAssertEqual(engine.snapshot.capture.latestEntries.first?.text, "冲突页打开后的新修改")
        XCTAssertEqual(engine.snapshot.captureSyncState?.document.heads(recordID: "source").map(\.id), staleHeads)
    }

    func testConflictResolutionWithSubsecondDatesSurvivesEncodeDecodeAndRemerge() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let originalTime = Date()
        let base = try engine.saveCapture(text: "共同原文", newSourceID: "source", at: originalTime)
        let baseDocument = try engine.prepareCaptureSync()
        _ = try engine.saveCapture(text: "本机分支", id: base.id, expectedRevision: base.revision,
                                   at: Date())
        let remoteEntry = V2CaptureEntry(id: "source", revision: 2, recordedAt: Date(),
            timeZoneIdentifier: TimeZone.current.identifier,
            blocks: [.init(id: "remote-block", kind: .text, text: "远端分支")])
        let remoteNode = try node(remoteEntry, parents: [baseDocument.heads(recordID: "source")[0].id])
        let remoteDocument = document(baseDocument.nodes + [remoteNode])
        _ = try engine.acceptCaptureSync(remoteDocument, location: location)
        let conflictState = try XCTUnwrap(engine.snapshot.captureSyncState)
        let chosen = try XCTUnwrap(conflictState.document.conflicts.first?.heads.first)

        let resolved = try engine.resolveCaptureSync(recordID: "source", choosing: chosen.id,
            expectedHeads: conflictState.document.heads(recordID: "source").map(\.id))
        let encodedResolved = try resolved.encoded()
        let decodedResolved = try V2CaptureSyncDocument.decode(encodedResolved)
        let decodedRemote = try V2CaptureSyncDocument.decode(remoteDocument.encoded())

        XCTAssertNoThrow(try decodedResolved.merged(with: decodedRemote))
        XCTAssertEqual(try XCTUnwrap(decodedResolved.heads(recordID: "source").first).entry.text, chosen.entry.text)
    }

    func testEquivalentNetworkNodeWithDateFloatRepresentationDifferenceMerges() throws {
        let referenceSeconds = 816_628_550.1234567
        var candidates = [referenceSeconds]
        var lower = referenceSeconds
        var upper = referenceSeconds
        for _ in 0..<8 {
            lower = lower.nextDown
            upper = upper.nextUp
            candidates.append(lower)
            candidates.append(upper)
        }
        let pair = try XCTUnwrap(candidates.lazy.flatMap { first in
            candidates.lazy.compactMap { second -> (Date, Date)? in
                guard first != second else { return nil }
                let left = Date(timeIntervalSinceReferenceDate: first)
                let right = Date(timeIntervalSinceReferenceDate: second)
                return left != right && left.timeIntervalSince1970 == right.timeIntervalSince1970 ? (left, right) : nil
            }
        }.first)
        let (date, wireDate) = pair
        XCTAssertNotEqual(date, wireDate)
        let blocks = [V2CaptureBlock(id: "same", kind: .text, text: "same")]
        let first = try node(.init(id: "source", revision: 1, recordedAt: date,
            timeZoneIdentifier: "UTC", blocks: blocks))
        let second = try node(.init(id: "source", revision: 1, recordedAt: wireDate,
            timeZoneIdentifier: "UTC", blocks: blocks))
        XCTAssertEqual(first.id, second.id)
        XCTAssertNotEqual(first.entry.recordedAt, second.entry.recordedAt)

        XCTAssertNoThrow(try document([first]).merged(with: document([second])))
    }

    func testMissingAssetAndUnknownSchemaAreRejected() throws {
        let bytes = Data("image fixture".utf8)
        let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let assetID = UUID().uuidString.lowercased()
        let source = V2CaptureEntry(id: "source", revision: 1, recordedAt: .now, timeZoneIdentifier: "UTC",
            blocks: [.init(id: "image", kind: .image, assetID: assetID)])
        let missing = document([try node(source)])
        XCTAssertThrowsError(try missing.validate())

        var future = document([]); future.schemaVersion = 999
        XCTAssertThrowsError(try future.validate()) { error in
            XCTAssertEqual(error as? V2CaptureSyncError, .unsupportedSchema(999))
        }
        XCTAssertEqual(sha.count, 64)
    }

    func testSnapshotWithoutCaptureSyncStateStillLoadsAndSyncStatePersists() throws {
        let encoder = JSONEncoder()
        let old = try encoder.encode(V2AppSnapshot.empty)
        XCTAssertNil(try JSONDecoder().decode(V2AppSnapshot.self, from: old).captureSyncState)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("snapshot.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = V2JSONSnapshotStore(fileURL: file)
        let engine = V2Engine(store: store)
        try engine.setCaptureSyncEnabled(true, location: location)
        _ = try engine.saveCapture(text: "持久化原文", newSourceID: "persisted")
        _ = try engine.prepareCaptureSync()

        let restored = try V2Engine.load(from: store)
        XCTAssertEqual(restored.snapshot.captureSyncState?.document.nodes.map(\.entry.id), ["persisted"])
        XCTAssertEqual(restored.snapshot.capture.latestEntries.map(\.text), ["持久化原文"])
    }
}
