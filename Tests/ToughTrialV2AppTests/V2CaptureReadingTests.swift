import Foundation
import XCTest
import ToughTrialV2Core
#if os(macOS)
@testable import ToughTrialMac
#else
@testable import ToughTrial
#endif

@MainActor
final class V2CaptureReadingTests: XCTestCase {
    func testUnchangedReaderTextDoesNotCreateRevisionOrReplaceComposerDraft() throws {
        let engine = V2Engine()
        let source = try engine.saveCapture(text: "# 原文\n\n保留内容。")
        let store = V2CaptureStore(appStore: V2AppStore(engine: engine))
        store.draft = "另一条尚未保存的草稿"

        let saved = try XCTUnwrap(store.saveEditedEntry(source, text: source.text))

        XCTAssertEqual(saved, source)
        XCTAssertEqual(engine.snapshot.capture.latestEntries.first { $0.id == source.id }, source)
        XCTAssertEqual(engine.snapshot.capture.entries.filter { $0.id == source.id }.count, 1)
        XCTAssertEqual(store.draft, "另一条尚未保存的草稿")
        XCTAssertNil(store.editingID)
        XCTAssertNil(store.editingRevision)
    }

    func testReaderEditAdvancesRevisionAndPreservesMediaAndMatchingComposer() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-reading-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let engine = V2Engine()
        let appStore = V2AppStore(engine: engine)
        let store = V2CaptureStore(appStore: appStore, assetDirectory: directory)
        let source = try engine.saveCapture(text: "原始正文")
        store.open(source)

        let bytes = Data("fixture attachment bytes".utf8)
        store.attach(data: bytes, kind: .document, fileExtension: "txt")
        XCTAssertNil(store.issue)
        let attached = try XCTUnwrap(engine.snapshot.capture.latestEntries.first { $0.id == source.id })
        let mediaBefore = attached.blocks.filter { $0.kind != .text }
        let originalTextBlockID = try XCTUnwrap(attached.blocks.first { $0.kind == .text }).id
        XCTAssertFalse(mediaBefore.isEmpty)

        let saved = try XCTUnwrap(store.saveEditedEntry(attached, text: "# 更新后的正文"))

        XCTAssertEqual(saved.id, attached.id)
        XCTAssertEqual(saved.revision, attached.revision + 1)
        XCTAssertEqual(saved.text, "# 更新后的正文")
        XCTAssertEqual(saved.blocks.first { $0.kind == .text }?.id, originalTextBlockID)
        XCTAssertEqual(saved.blocks.filter { $0.kind != .text }, mediaBefore)
        XCTAssertEqual(store.mediaBlocks, mediaBefore)
        XCTAssertEqual(store.draft, "# 更新后的正文")
        XCTAssertEqual(store.editingID, saved.id)
        XCTAssertEqual(store.editingRevision, saved.revision)

        let assetID = try XCTUnwrap(mediaBefore.first?.assetID)
        let asset = try XCTUnwrap(engine.snapshot.capture.assets.first { $0.id == assetID })
        XCTAssertEqual(try store.assets.data(for: asset), bytes)
    }

    func testStaleReaderEditDoesNotOverwriteCurrentSourceOrAnotherComposerDraft() throws {
        let engine = V2Engine()
        let source = try engine.saveCapture(text: "阅读器打开时的正文")
        let otherSource = try engine.saveCapture(text: "另一条记录")
        let store = V2CaptureStore(appStore: V2AppStore(engine: engine))
        store.open(otherSource)
        store.draft = "另一条记录尚未保存的修改"

        _ = try engine.saveCapture(
            text: "其他入口刚保存的更新",
            id: source.id,
            expectedRevision: source.revision
        )
        let beforeStaleSave = engine.snapshot

        XCTAssertNil(store.saveEditedEntry(source, text: "过期阅读器内容"))

        XCTAssertEqual(engine.snapshot, beforeStaleSave)
        XCTAssertEqual(engine.snapshot.capture.latestEntries.first { $0.id == source.id }?.text, "其他入口刚保存的更新")
        XCTAssertEqual(store.draft, "另一条记录尚未保存的修改")
        XCTAssertEqual(store.editingID, otherSource.id)
        XCTAssertEqual(store.editingRevision, otherSource.revision)
        XCTAssertNotNil(store.issue)
    }
}
