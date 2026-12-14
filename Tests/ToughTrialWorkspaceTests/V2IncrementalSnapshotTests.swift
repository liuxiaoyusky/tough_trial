import Darwin
import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2IncrementalSnapshotTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: V2JSONSnapshotStore {
        V2JSONSnapshotStore(fileURL: folder.appendingPathComponent("v2-snapshot.json"))
    }
    private let date = Date(timeIntervalSince1970: 1_795_000_000)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func readWholeFile() throws -> V2AppSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(V2AppSnapshot.self, from: Data(contentsOf: store.fileURL))
    }

    func testOlderWriterCannotOverwriteAReplacedFileOrEmitCommit() throws {
        let first = try V2Engine.load(from: store)
        let task = try first.createTask(title: "同一条", at: date)
        let second = try V2Engine.load(from: store)
        let untouched = first.snapshot
        let revision = first.revision
        var notifications = 0
        first.onCommandCommitted = { _ in notifications += 1 }

        _ = try second.updateTaskDocument(id: task.id, title: "新内容", note: "", expectedTask: task, at: date)
        let bytes = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try first.updateTaskDocument(
            id: task.id, title: "旧窗口", note: "", expectedTask: task, at: date
        ))
        XCTAssertEqual(first.snapshot, untouched)
        XCTAssertEqual(first.revision, revision)
        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes)
        XCTAssertEqual(try readWholeFile().tasks.first?.title, "新内容")
    }

    func testTwoEmptyReadersDoNotOverwriteFirstCreation() throws {
        let a = try V2Engine.load(from: store)
        let b = try V2Engine.load(from: store)
        _ = try a.createTask(title: "已落盘", at: date)
        XCTAssertThrowsError(try b.createTask(title: "不可覆盖", at: date))
        XCTAssertTrue(b.snapshot.tasks.isEmpty)
        XCTAssertEqual(try readWholeFile().tasks, a.snapshot.tasks)
    }

    func testLegacyBytesAndFailedReplacementKeepReceiptsAndAllowRetry() throws {
        let source = V2Engine()
        let task = try source.createTask(title: "旧版内容", at: date)
        _ = try source.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        let legacy = try V2JSONSnapshotStore.encodeForStorage(source.snapshot)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try legacy.write(to: store.fileURL)
        let engine = try V2Engine.load(from: store)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), legacy)
        let receipt = try engine.updateTaskDocument(
            id: task.id, title: "新标题", note: "第一段\n\"\\🙂", expectedTask: task, at: date
        )
        let saved = try Data(contentsOf: store.fileURL)
        let state = engine.snapshot
        try Data("broken".utf8).write(to: store.fileURL, options: .atomic)
        XCTAssertThrowsError(try engine.undoScheduleReceipt(id: receipt.id, at: date))
        XCTAssertEqual(engine.snapshot, state)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), Data("broken".utf8))
        try saved.write(to: store.fileURL, options: .atomic)
        try engine.undoScheduleReceipt(id: receipt.id, at: date)
        XCTAssertEqual(try readWholeFile().tasks, source.snapshot.tasks)
        XCTAssertEqual(try readWholeFile().scheduleReceipts.first?.undoneAt, date)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["v2-snapshot.json"])
    }
}

extension V2IncrementalSnapshotTests {
    private func sample() throws -> V2AppSnapshot {
        var s = V2AppSnapshot.empty
        s.tasks = (0..<97).map { index in
            .init(id: "t\(index)", title: "任务 \(index)", note: "列表\n  \"scheduleDocumentState\" : {},\n  \"scheduleReceipts\" : []",
                  createdAt: date, updatedAt: date)
        }
        s.planItems = [.init(id: "p", date: date, taskID: "t32", title: "原有排期")]
        s.executionSegments = (0..<70).map { i in
            .init(id: "s\(i)", taskID: "t0", titleSnapshot: "执行记录", startAt: date,
                  endAt: date.addingTimeInterval(2), endReason: .stopped, source: .normal)
        }
        let engine = V2Engine(snapshot: s)
        let doc = try engine.prepareScheduleDocument(timeZoneIdentifier: "UTC")
        var state = V2ScheduleDocumentState(document: doc)
        state.fileBaseline = doc
        state.bookmark = Data([0, 128, 255])
        state.fileName = "日程.md"
        state.lastFileReadAt = date
        state.lastFileWriteAt = date.addingTimeInterval(1)
        let location = V2GitHubScheduleLocation(owner: "test", repository: "offline", branch: "main", path: "s.md")
        var github = V2ScheduleGitHubState(location: location)
        github.baseline = doc
        github.lastSyncedAt = date
        github.lastSuccessfulDocument = doc
        state.github = github
        state.versions = [.init(id: "v1", createdAt: date, source: .sync, before: doc, after: doc)]
        s.scheduleDocumentState = state
        s.captureSyncState = .init(enabled: true, location: location, document: .init(datasetID: "fixture"))
        return s
    }

    private func verify(_ image: V2SnapshotImage, _ expected: V2AppSnapshot,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        let bytes = image.data()
        let normal = try V2JSONSnapshotStore.encodeForStorage(expected)
        let a = try JSONSerialization.jsonObject(with: bytes) as? NSDictionary
        let b = try JSONSerialization.jsonObject(with: normal) as? NSDictionary
        XCTAssertNotNil(a, file: file, line: line)
        XCTAssertTrue(a == b, "The incremental file must contain exactly the normal fields", file: file, line: line)
        let read = try V2SnapshotImage.read(bytes)
        XCTAssertTrue(read.snapshot == expected, file: file, line: line)
        XCTAssertEqual(read.data(), bytes, file: file, line: line)
    }

    func testPagesPreserveOrderDuplicatesShrinksAndOptionalFields() throws {
        var s = try sample()
        var previous = try V2SnapshotImage(s, reusing: nil)
        try verify(previous, s)
        for index in [0, 31, 32, 64, 96] {
            s.tasks[index].title = "换行\n\"引号\"\\\t\(index)📓"
            let next = try V2SnapshotImage(s, reusing: previous)
            XCTAssertGreaterThan(next.commonPrefix(with: previous).bytes, 4096)
            try verify(next, s)
            previous = next
        }
        s.tasks.insert(s.tasks[1], at: 0)
        s.executionSegments.swapAt(32, 63)
        s.executionSegments.append(s.executionSegments[0])
        s.captureSyncState?.lastSyncedAt = date
        s.scheduleDocumentState?.github?.requiresRetry = false
        let changed = try V2SnapshotImage(s, reusing: previous)
        try verify(changed, s)
        s.scheduleDocumentState?.versions.removeAll()
        s.tasks.removeLast(66)
        s.executionSegments.removeAll()
        s.captureSyncState = nil
        let shrunk = try V2SnapshotImage(s, reusing: changed)
        try verify(shrunk, s)
        s.scheduleDocumentState = nil
        try verify(V2SnapshotImage(s, reusing: shrunk), s)
        try verify(V2SnapshotImage(.empty, reusing: previous), .empty)
    }

    func testLegacyAndCompactFirstSaveReuseHistoryWithoutSwallowingOtherKeys() throws {
        var s = try sample()
        let legacy = try V2JSONSnapshotStore.encodeForStorage(s)
        let compact = try V2SnapshotImage(s, reusing: nil).data()
        let elsewhere = ",\n  \"scheduleReceipts\" : "
        let reordered = try XCTUnwrap(String(data: legacy, encoding: .utf8)).replacingOccurrences(
            of: elsewhere, with: ",\n  \"extra\" : {\"active\":true}" + elsewhere
        )
        XCTAssertNotEqual(legacy, Data(reordered.utf8))
        for data in [legacy, compact, Data(reordered.utf8)] {
            let original = try V2SnapshotImage.read(data)
            XCTAssertTrue(original.snapshot == s)
            XCTAssertEqual(original.data(), data)
            var next = s
            next.tasks[0].title = "重启后的第一次修改"
            let updated = try V2SnapshotImage(next, reusing: original)
            try verify(updated, next)
            if data == compact {
                XCTAssertGreaterThan(updated.commonPrefix(with: original).bytes, 4096)
            }
        }
        s.scheduleDocumentState?.document.tasks[0].title = "文件变化"
        let newer = try V2SnapshotImage(s, reusing: V2SnapshotImage.read(legacy))
        try verify(newer, s)
    }

    func testAtomicCompletionAndUndoAfterSwitchingRunningTaskAndReopening() throws {
        try store.save(sample())
        let e = try V2Engine.load(from: store)
        let first = try e.startExecution(taskID: "t0", title: "原计时", source: .normal, at: date)
        let second = try e.startExecution(taskID: "t32", title: "新计时", source: .normal, at: date.addingTimeInterval(4))
        let opened = try readWholeFile()
        XCTAssertEqual(opened.executionSegments.first { $0.id == first.id }?.endAt, date.addingTimeInterval(4))
        XCTAssertEqual(opened.executionSegments.filter { $0.endAt == nil }.map(\.id), [second.id])
        let r = try e.setTaskCompletion(taskID: "t32", completed: true, at: date.addingTimeInterval(7))
        let engine = try V2Engine.load(from: store)
        XCTAssertEqual(engine.snapshot.tasks[32].status, .done)
        XCTAssertEqual(engine.snapshot.planItems.first?.status, .completed)
        XCTAssertEqual(engine.snapshot.scheduleReceipts.last?.id, r.id)
        XCTAssertEqual(Set(engine.snapshot.outbox.map(\.kind)), [.taskReminders, .scheduleSync])
        XCTAssertTrue(engine.snapshot.executionSegments.allSatisfy { $0.endAt != nil })
        try engine.undoScheduleReceipt(id: r.id, at: date.addingTimeInterval(9))
        let restored = try readWholeFile()
        XCTAssertEqual(restored.tasks[32].status, .paused)
        XCTAssertEqual(restored.planItems.first?.status, .planned)
        XCTAssertEqual(restored.executionSegments, engine.snapshot.executionSegments)
        XCTAssertEqual(restored.executionSegments.first { $0.id == second.id }?.endAt, date.addingTimeInterval(7))
        XCTAssertEqual(restored.scheduleReceipts.last?.undoneAt, date.addingTimeInterval(9))
        XCTAssertEqual(restored.scheduleDocumentState?.versions.count, 1)
        let job = try XCTUnwrap(restored.outbox.first)
        try engine.finishOutboxJob(id: job.id)
        XCTAssertFalse(try readWholeFile().outbox.contains { $0.id == job.id })
    }
}

extension V2IncrementalSnapshotTests {
    func testPartialLastPagesNeverReintroduceRemovedTasksExecutionsOrReceipts() throws {
        let value = try sample()
        let receipt = V2ScheduleReceipt(id: "r", requestID: "cr", summary: "回执", changes: [], createdAt: date)
        for (from, to) in [(2, 1), (32, 31), (34, 33), (98, 31), (33, 32), (1, 0)] {
            var s = V2AppSnapshot.empty
            s.tasks = Array(repeating: value.tasks[0], count: from)
            s.executionSegments = Array(repeating: value.executionSegments[0], count: from)
            s.scheduleReceipts = Array(repeating: receipt, count: from)
            let before = try V2SnapshotImage(s, reusing: nil)
            s.tasks.removeLast(from - to)
            s.executionSegments.removeLast(from - to)
            s.scheduleReceipts.removeLast(from - to)
            let saved = try V2SnapshotImage.read(V2SnapshotImage(s, reusing: before).data())
            XCTAssertEqual(saved.snapshot.tasks.count, to, "tasks \(from) → \(to)")
            XCTAssertEqual(saved.snapshot.executionSegments.count, to, "executions \(from) → \(to)")
            XCTAssertEqual(saved.snapshot.scheduleReceipts.count, to, "receipts \(from) → \(to)")
        }
    }

    func testUndoneAdditionStaysGoneAfterHostSaveAndRestart() throws {
        let e = try V2Engine.load(from: store)
        let a = try e.createTask(title: "保留 A", at: date)
        let r = try e.applyScheduleProposal(.init(summary: "临时新增", operations: [
            .init(kind: .createTask, title: "撤销 B", note: "")
        ]), requestID: "new-b", at: date)
        XCTAssertEqual(try readWholeFile().tasks.count, 2)
        try e.undoScheduleReceipt(id: r.id, at: date.addingTimeInterval(2))
        XCTAssertEqual(e.snapshot.tasks, [a])
        XCTAssertEqual(try readWholeFile().tasks.map(\.id), [a.id])
        try e.requestSideEffect(.taskReminders, at: date.addingTimeInterval(3))
        let reopened = try V2Engine.load(from: store)
        XCTAssertEqual(reopened.snapshot.tasks.map(\.id), [a.id])
        XCTAssertEqual(reopened.snapshot.planItems, e.snapshot.planItems)
        XCTAssertEqual(reopened.snapshot.outbox, e.snapshot.outbox)
        XCTAssertEqual(reopened.snapshot.scheduleReceipts.last?.undoneAt, date.addingTimeInterval(2))
    }

    func testExplicitSnapshotMustMatchTheFileBeforeFirstCommit() throws {
        try store.save(sample())
        let stale = V2Engine(snapshot: try store.load(), store: store)
        let active = try V2Engine.load(from: store)
        _ = try active.createTask(title: "后来新增", at: date)
        let bytes = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try stale.persist())
        XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes)
        let current = V2Engine(snapshot: try store.load(), store: store)
        _ = try current.createTask(title: "基线一致可写", at: date)
        XCTAssertEqual(try readWholeFile().tasks.count, active.snapshot.tasks.count + 1)
    }

    func testFirstSaveUsesBaselineBeforeReconcilingOpenExecution() throws {
        var original = try sample()
        original.tasks[0].status = .paused
        original.executionSegments[0].endAt = nil
        original.executionSegments[0].endReason = nil
        for injected in [true, false] {
            try store.save(original)
            let engine = try injected ? V2Engine(snapshot: store.load(), store: store) : V2Engine.load(from: store)
            XCTAssertEqual(engine.snapshot.tasks[0].status, .active)
            try engine.persist()
            let saved = try readWholeFile()
            XCTAssertEqual(saved.tasks[0].status, .active)
            XCTAssertEqual(saved.executionSegments, original.executionSegments)
            _ = try engine.createTask(title: "继续修改", at: date)
            XCTAssertEqual(try readWholeFile().tasks.count, original.tasks.count + 1)
        }
        try store.save(original)
        let old = V2Engine(snapshot: try store.load(), store: store)
        try store.save(old.snapshot)
        let external = try Data(contentsOf: store.fileURL)
        XCTAssertThrowsError(try old.createTask(title: "不得覆盖已校正的外部版本", at: date))
        XCTAssertEqual(try Data(contentsOf: store.fileURL), external)
        XCTAssertEqual(old.revision, 0)
    }
}

extension V2IncrementalSnapshotTests {
    func testInPlaceEditWithRestoredModificationTimeCannotContaminateClonedPrefix() throws {
        try store.save(sample())
        let e = try V2Engine.load(from: store)
        try e.persist()
        let url = store.fileURL
        var before = stat()
        XCTAssertEqual(lstat(url.path, &before), 0)
        let old = try Data(contentsOf: url)
        let position = try XCTUnwrap(old.range(of: Data("任务 0".utf8))).lowerBound
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(position))
        try handle.write(contentsOf: Data("任务 X".utf8))
        try handle.close()
        let times = [before.st_atimespec, before.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, url.path, times, 0), 0)
        var after = stat()
        XCTAssertEqual(lstat(url.path, &after), 0)
        XCTAssertEqual(after.st_mtimespec.tv_nsec, before.st_mtimespec.tv_nsec)
        XCTAssertEqual(after.st_mtimespec.tv_sec, before.st_mtimespec.tv_sec)
        XCTAssertEqual(after.st_ino, before.st_ino)
        let external = try Data(contentsOf: url)
        XCTAssertEqual(external.count, old.count)
        XCTAssertNotEqual(external, old)
        XCTAssertThrowsError(try e.createTask(title: "过期提交", at: date))
        XCTAssertEqual(e.revision, 0)
        XCTAssertEqual(try Data(contentsOf: url), external)
    }

    func testOrdinaryOpenCanReadDuringStagingButAllWritersRespectTheLock() throws {
        let original = try sample()
        try store.save(original)
        let fd = open(folder.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        let temporary = folder.appendingPathComponent(".v2-snapshot.json.toughtrial-stage-" + UUID().uuidString)
        let other = folder.appendingPathComponent(".different.json.toughtrial-stage-" + UUID().uuidString)
        let ordinary = folder.appendingPathComponent(".v2-snapshot.json.toughtrial-stage-not-a-uuid")
        let link = folder.appendingPathComponent(".v2-snapshot.json.toughtrial-stage-" + UUID().uuidString)
        for file in [temporary, other, ordinary] { try Data("partial".utf8).write(to: file) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: ordinary)
        let reader = try V2Engine.load(from: store)
        XCTAssertTrue(reader.snapshot == original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertThrowsError(try reader.createTask(title: "并发写入", at: date))
        XCTAssertThrowsError(try store.save(.empty))
        XCTAssertTrue(try readWholeFile() == original)
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        XCTAssertTrue(try store.load() == original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        for url in [other, ordinary, link] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path)) }
        _ = try reader.createTask(title: "可重试", at: date)
        XCTAssertEqual(try readWholeFile().tasks.last?.title, "可重试")
    }

    func testMigrationRespectsWriterLockAndBacksUpOnlyTheActualSource() throws {
        var old = try sample()
        old.schemaVersion = 5
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = try V2JSONSnapshotStore.encodeForStorage(old)
        try source.write(to: store.fileURL)
        let backup = store.fileURL.appendingPathExtension("schema-5.backup")
        let fd = open(folder.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertEqual(try Data(contentsOf: store.fileURL), source)
        old.tasks[0].title = "迁移前的一次更新"
        let latest = try V2JSONSnapshotStore.encodeForStorage(old)
        try latest.write(to: store.fileURL, options: .atomic)
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        let loaded = try V2Engine.load(from: store)
        XCTAssertEqual(loaded.snapshot.tasks[0].title, old.tasks[0].title)
        XCTAssertEqual(try Data(contentsOf: backup), latest)
        _ = try loaded.createTask(title: "迁移后新增", at: date)
        XCTAssertEqual(try store.load().tasks.count, old.tasks.count + 1)
        XCTAssertEqual(try Data(contentsOf: backup), latest)
    }
}

extension V2IncrementalSnapshotTests {
    func testUnexpectedEmptyFileIsNotARecoveryOfAnAbsentFile() throws {
        let engine = try V2Engine.load(from: store)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: store.fileURL)
        XCTAssertThrowsError(try engine.createTask(title: "不可覆盖空文件", at: date))
        XCTAssertTrue(try Data(contentsOf: store.fileURL).isEmpty)
        XCTAssertEqual(engine.revision, 0)
    }

    func testRollingHistoryCachesOnlyMatchingVersionsIncludingWhenIDsRepeat() throws {
        var s = try sample()
        let template = try XCTUnwrap(s.scheduleDocumentState?.versions.first)
        var history = (0..<20).map { i -> V2ScheduleDocumentVersion in
            var v = template
            v.id = "version-\(i)"
            v.after.tasks[0].title = "版本 \(i)"
            return v
        }
        s.scheduleDocumentState?.versions = history
        let before = try V2SnapshotImage(s, reusing: nil)
        history.removeFirst()
        var last = template
        last.id = "version-20"
        s.scheduleDocumentState?.versions = history + [last]
        let rolled = try V2SnapshotImage(s, reusing: before)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let previousVersions = Set(before.blocks.filter {
            (try? decoder.decode(V2ScheduleDocumentVersion.self, from: $0.data)) != nil
        }.map(ObjectIdentifier.init))
        XCTAssertEqual(previousVersions.count, 20)
        XCTAssertEqual(rolled.blocks.filter { previousVersions.contains(ObjectIdentifier($0)) }.count, 19)

        last.id = history[1].id
        last.before.tasks[0].title = "相同标识和不同原文"
        history.append(last)
        s.scheduleDocumentState?.versions = history
        let after = try V2SnapshotImage(s, reusing: before)
        let whole = try decoder.decode(V2AppSnapshot.self, from: after.data())
        XCTAssertTrue(whole.scheduleDocumentState?.versions == history)
        XCTAssertEqual(whole.scheduleDocumentState?.versions.last?.before.tasks[0].title, "相同标识和不同原文")
        let ids = Set(before.blocks.filter { $0.data.count > 4096 }.map(ObjectIdentifier.init))
        XCTAssertGreaterThanOrEqual(after.blocks.filter { ids.contains(ObjectIdentifier($0)) }.count, 19)
    }

    func testRepeatedVersionIDsPreserveDistinctUnicodeSpellings() throws {
        var s = try sample()
        var first = try XCTUnwrap(s.scheduleDocumentState?.versions.first)
        first.before.tasks[0].title = "\u{E9}"
        var second = first
        second.before.tasks[0].title = "e\u{301}"
        let originals = [first, second]
        let spellings = originals.map { Array($0.before.tasks[0].title.utf8) }
        XCTAssertNotEqual(spellings[0], spellings[1])
        s.scheduleDocumentState?.versions = originals
        let initial = try V2SnapshotImage(s, reusing: nil)
        s.tasks[0].title = "无关编辑"
        let next = try V2SnapshotImage(s, reusing: initial)
        let decoded = try XCTUnwrap(V2SnapshotImage.read(next.data()).snapshot.scheduleDocumentState?.versions)
        XCTAssertEqual(decoded.map { Array($0.before.tasks[0].title.utf8) }, spellings)
    }
}
