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

    func testExistingWireIDsAndDigestRemainByteExact() throws {
        let revision = try node(entry("stable", 1, "同步 / e\u{301}"))
        let manifest = document([revision])
        XCTAssertEqual(manifest.datasetID, "4667cbcf71146cd0299b01ecf6104ad98b7f9eba727f3521f1ad75a8a01644c3")
        XCTAssertEqual(revision.id, "e114cb2b100177339d4318689307fae22916452b7000ec173fdba138a8a8b9c2")
        XCTAssertEqual(manifest.digest, "35a36dae00e6e387e4da92a7bb27268fdcbd4601138f28f0db818a75fb3b02c7")
        let bytes = try manifest.encoded()
        XCTAssertEqual(try V2CaptureSyncDocument.decode(bytes).encoded(), bytes)
    }

    func testDuplicateLocalAssetAndReceiptAreRejectedWithoutDroppingHistory() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let data = Data("2026-11-18\n测试记录".utf8)
        let preview = try V2ExternalImportParser.recognize(data: data, fileName: "diary.txt")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try engine.importExternalRecords(preview, selectedIDs: Set(preview.records.map(\.id)),
                                             originalData: data, assetStore: .init(directory: directory))
        let manifest = try engine.prepareCaptureSync()
        let asset = try XCTUnwrap(engine.snapshot.capture.assets.first)
        let receipt = try XCTUnwrap(engine.snapshot.capture.imports?.first)
        try engine.commitHost { $0.capture.assets.append(asset) }
        let duplicateAssets = engine.snapshot
        XCTAssertThrowsError(try engine.acceptCaptureSync(manifest, location: location)) {
            XCTAssertEqual($0 as? V2CaptureSyncError, .assetCollision)
        }
        XCTAssertEqual(engine.snapshot, duplicateAssets)
        try engine.commitHost {
            $0.capture.assets.removeLast()
            $0.capture.imports?.append(receipt)
        }
        let duplicateReceipts = engine.snapshot
        XCTAssertThrowsError(try engine.acceptCaptureSync(manifest, location: location)) {
            XCTAssertEqual($0 as? V2CaptureSyncError, .importCollision)
        }
        XCTAssertEqual(engine.snapshot, duplicateReceipts)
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

    func testInterleavedHistoriesKeepEveryHeadAndOnlyReportDivergingContent() throws {
        var nodes: [V2CaptureSyncNode] = []
        var expected: [String: [String]] = [:]
        for i in 0..<40 {
            let id = "record-\(i)"
            let first = try node(entry(id, 1, "初稿"))
            let second = try node(entry(id, 2, "第二稿"), parents: [first.id])
            let third = try node(entry(id, 3, "第三稿"), parents: [second.id])
            nodes += [third, first, second]
            if i.isMultiple(of: 3) {
                let branch = try node(entry(id, 3, "另一份原文"), parents: [first.id])
                nodes.append(branch)
                expected[id] = [third.id, branch.id].sorted()
            } else if i.isMultiple(of: 2) {
                nodes.append(try node(third.entry, parents: [first.id]))
            }
        }
        let all = document(nodes.reversed())
        try all.validate()
        XCTAssertEqual(all.conflictedRecordIDs, Set(expected.keys))
        XCTAssertEqual(all.conflicts.map(\.recordID), expected.keys.sorted())
        for conflict in all.conflicts {
            XCTAssertEqual(conflict.heads.map(\.id), expected[conflict.recordID])
            XCTAssertEqual(conflict.heads, all.heads(recordID: conflict.recordID))
        }
        let merged = try all.merged(with: all)
        XCTAssertEqual(merged.conflictedRecordIDs, all.conflictedRecordIDs)
        XCTAssertEqual(merged.heads(recordID: "record-2").count, 1)
        // Serialization orders the merge nodes by ID. Independent records can merge in any order.
        XCTAssertEqual(try merged.encoded(), try merged.merged(with: all).encoded())
    }

    func testReceivingManySourcesPreservesUnchangedRowsAndAppendsRevisionsInOrder() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let old = try node(entry("b", 1, "原文"))
        let same = try node(entry("z", 1, "保留"))
        try engine.acceptCaptureSync(document([old, same]), location: location)
        let a = try node(entry("a", 1, "旧稿"))
        let a2 = try node(entry("a", 2, "新稿"), parents: [a.id])
        let b = try node(entry("b", 2, "改写"), parents: [old.id])
        let c = try node(entry("c", 1, "新增"))
        let incoming = document([c, a2, b, same, old, a])
        try engine.acceptCaptureSync(incoming, location: location)
        let after = engine.snapshot.capture.entries
        XCTAssertEqual(after.map(\.id), ["z", "a", "a", "b", "b", "c"])
        XCTAssertEqual(after.map(\.revision), [1, 1, 2, 1, 2, 1])
        XCTAssertEqual(after.map(\.text), ["保留", "旧稿", "新稿", "原文", "改写", "新增"])
        try engine.acceptCaptureSync(incoming, location: location)
        XCTAssertEqual(engine.snapshot.capture.entries, after)
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        XCTAssertTrue(engine.snapshot.outbox.isEmpty)
    }

    func testPendingCaptureStateRechecksEqualLengthChangesAndLocalExportProgress() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let row = try node(entry("record", 1, "资料"))
        let remote = document([row])
        try engine.acceptCaptureSync(remote, location: location)
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        _ = try engine.createTask(title: "独立任务")
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        try engine.commitHost { $0.captureSyncState?.exportedRevisions["record"] = 0 }
        XCTAssertTrue(engine.hasPendingCaptureChanges)
        try engine.commitHost { $0.captureSyncState?.exportedRevisions["record"] = 1 }
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        let other = try node(entry("record", 1, "不同资料"))
        try engine.commitHost { $0.captureSyncState?.document.nodes[0] = other }
        XCTAssertTrue(engine.hasPendingCaptureChanges)
        try engine.commitHost { $0.captureSyncState?.document.nodes[0] = row }
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        try engine.commitHost { $0.captureSyncState?.lastSyncedDocumentDigest = nil }
        XCTAssertTrue(engine.hasPendingCaptureChanges)
        try engine.commitHost { $0.captureSyncState?.lastSyncedDocumentDigest = remote.digest }
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        _ = try engine.saveCapture(text: "本机改写", id: "record", expectedRevision: 1)
        XCTAssertTrue(engine.hasPendingCaptureChanges)
        try engine.setCaptureSyncEnabled(false, location: location)
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        try engine.setCaptureSyncEnabled(true, location: location)
        XCTAssertTrue(engine.hasPendingCaptureChanges)
    }

    func testConflictCountTracksTheDocumentEvenWhenOnlyTheBranchContentsChange() throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let a = try node(entry("x", 1, "甲"))
        let b = try node(entry("x", 1, "乙"))
        let separate = try node(entry("y", 1, "乙"))
        try engine.acceptCaptureSync(document([a, b]), location: location)
        XCTAssertEqual(engine.captureSyncConflictCount, 1)
        try engine.commitHost { $0.captureSyncState?.document.nodes = [a, separate] }
        XCTAssertEqual(engine.captureSyncConflictCount, 0)
        XCTAssertTrue(engine.hasPendingCaptureChanges)
        try engine.commitHost { $0.captureSyncState?.document.nodes = [a, b] }
        XCTAssertEqual(engine.captureSyncConflictCount, 1)
        XCTAssertFalse(engine.hasPendingCaptureChanges)
        try engine.setCaptureSyncEnabled(false, location: location)
        XCTAssertEqual(engine.captureSyncConflictCount, 0)
    }

    @MainActor
    func testBackgroundPreparationAndReceiveKeepEditsAndPersistWithoutBusinessCommands() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = V2JSONSnapshotStore(fileURL: directory.appendingPathComponent("capture.json"))
        let engine = try V2Engine.load(from: file)
        try engine.setCaptureSyncEnabled(true, location: location)
        var prepares = 0
        let prepared = try await engine.prepareCaptureSync {
            XCTAssertTrue(Thread.isMainThread)
            prepares += 1
            if prepares == 1 { _ = try engine.saveCapture(text: "准备期间新增", newSourceID: "first") }
        }
        XCTAssertEqual(prepares, 2)
        XCTAssertEqual(prepared.nodes.map(\.entry.id), ["first"])
        let incoming = try prepared.merged(with: document([node(entry("remote", 1, "远端原文"))]))
        var receives = 0
        var commands = [String]()
        engine.onCommandCommitted = { commands.append($0.id) }
        let merged = try await engine.acceptCaptureSync(incoming, location: location) {
            receives += 1
            if receives == 1 {
                _ = try engine.saveCapture(text: "接收期间修改", id: "first", expectedRevision: 1)
                _ = try engine.createTask(title: "接收期间新增")
                commands.removeAll()
            }
        }
        XCTAssertEqual(receives, 2)
        XCTAssertTrue(commands.isEmpty)
        XCTAssertEqual(merged.heads(recordID: "first").first?.entry.text, "接收期间修改")
        XCTAssertEqual(engine.snapshot.captureSyncState?.lastSyncedDocumentDigest, incoming.digest)
        XCTAssertTrue(engine.hasPendingCaptureChanges)
        let reloaded = try V2Engine.load(from: file)
        XCTAssertEqual(reloaded.snapshot.tasks.map(\.title), ["接收期间新增"])
        XCTAssertEqual(reloaded.snapshot.capture.entries.count, 3)
        XCTAssertEqual(Set(reloaded.snapshot.capture.latestEntries.map(\.text)), ["接收期间修改", "远端原文"])
        XCTAssertTrue(reloaded.hasPendingCaptureChanges)
        XCTAssertEqual(reloaded.snapshot.outbox.count, engine.snapshot.outbox.count)
        let outbox = reloaded.snapshot.outbox
        _ = try await reloaded.acceptCaptureSync(merged, location: location, validate: {})
        XCTAssertFalse(reloaded.hasPendingCaptureChanges)
        XCTAssertEqual(reloaded.snapshot.outbox, outbox)
        XCTAssertFalse(try V2Engine.load(from: file).hasPendingCaptureChanges)
    }

    @MainActor
    func testBackgroundCaptureDropsStaleFailuresAndRunsOffMain() async throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        var attempts = 0
        let result = try await engine.commitCaptureSync(validate: {
            attempts += 1
            if attempts == 1 { _ = try engine.saveCapture(text: "已更新", newSourceID: "new") }
        }) { snapshot in
            XCTAssertFalse(Thread.isMainThread)
            guard !snapshot.capture.entries.isEmpty, let state = snapshot.captureSyncState else {
                throw V2CaptureSyncError.invalidDocument
            }
            return state.document
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertTrue(result.nodes.isEmpty)
        XCTAssertTrue(engine.hasPendingCaptureChanges)
    }

    @MainActor
    func testBackgroundReceiveRejectsAReopenedBindingEvenAtTheSameAddress() async throws {
        let engine = V2Engine()
        try engine.setCaptureSyncEnabled(true, location: location)
        let incoming = try document([node(entry("remote", 1, "旧请求"))])
        let version = engine.revision
        do {
            _ = try await engine.acceptCaptureSync(incoming, location: location) {
                if engine.revision == version {
                    try engine.setCaptureSyncEnabled(false, location: self.location)
                    try engine.setCaptureSyncEnabled(true, location: self.location)
                }
            }
            XCTFail("A closed binding must reject its old result")
        } catch V2CaptureSyncError.staleLocation {}
        XCTAssertEqual(engine.revision, version + 2)
        XCTAssertTrue(engine.snapshot.capture.entries.isEmpty)
        XCTAssertNil(engine.snapshot.captureSyncState?.lastSyncedDocumentDigest)
    }

    @MainActor
    func testBackgroundCaptureCancellationAndRevokedAccessLeaveDiskUnchanged() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("capture.json")
        let engine = try V2Engine.load(from: .init(fileURL: url))
        try engine.setCaptureSyncEnabled(true, location: location)
        _ = try engine.saveCapture(text: "保留", newSourceID: "local")
        let before = try Data(contentsOf: url)
        let revision = engine.revision
        let request = Task { @MainActor in
            try await engine.prepareCaptureSync {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await request.value
            XCTFail("Cancellation must stop the prepared write")
        } catch is CancellationError {}
        do {
            _ = try await engine.acceptCaptureSync(document([]), location: location) {
                throw V2CaptureSyncError.disabled
            }
            XCTFail("No write after revocation")
        } catch V2CaptureSyncError.disabled {}
        XCTAssertEqual(engine.revision, revision)
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertTrue(engine.hasPendingCaptureChanges)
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
