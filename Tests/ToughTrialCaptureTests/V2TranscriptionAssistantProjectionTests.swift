import XCTest
@testable import ToughTrialV2Core

final class V2TranscriptionAssistantProjectionTests: XCTestCase {
    func testNewestSavedOrderSearchBoundsAndNoEagerTranscript() throws {
        var records = (0..<9).map { index in
            V2TranscriptionRecord(title: "合成\(index)", createdAt: Date(timeIntervalSince1970: Double(index)),
                source: .audio, mediaFileName: "private.m4a", status: .complete, transcript: "完整逐字稿\(index)")
        }
        records[0].updatedAt = Date(timeIntervalSince1970: 100)
        let result = V2TranscriptionAssistant.search(records)
        XCTAssertEqual(result.totalMatches, 9)
        XCTAssertEqual(result.records.count, 5)
        XCTAssertEqual(result.records.first?.title, "合成0")
        XCTAssertNil(result.records.first?.transcript)
        XCTAssertFalse(try result.json().contains("private.m4a"))
        XCTAssertEqual(V2TranscriptionAssistant.search(records, query: "逐字稿3").records.first?.title, "合成3")
    }

    func testLongTranscriptCanBeReadWithoutSilentTruncationOrAmbiguousTitles() throws {
        let body = String(repeating: "中文👩🏽‍💻\n", count: 900)
        let record = V2TranscriptionRecord(title: "同名", source: .video, mediaFileName: "private.mov",
            status: .complete, transcript: body, summary: String(repeating: "摘要", count: 400))
        var full = "", offset = 0
        repeat {
            let result = try V2TranscriptionAssistant.read([record], reference: record.id.uuidString, offset: offset)
            let chunk = try XCTUnwrap(result.records.first)
            XCTAssertLessThanOrEqual(chunk.transcript!.count, 2_000)
            XCTAssertEqual(chunk.summaryTruncated, true)
            XCTAssertFalse(chunk.partial)
            full += chunk.transcript!
            offset = chunk.nextOffset ?? body.count
        } while offset < body.count
        XCTAssertEqual(full, body)
        XCTAssertThrowsError(try V2TranscriptionAssistant.read([record], reference: record.id.uuidString, offset: -1))
        let second = V2TranscriptionRecord(title: "同名", source: .audio, mediaFileName: "other.m4a")
        XCTAssertTrue(try V2TranscriptionAssistant.read([record, second], reference: "同名").records.isEmpty)
        XCTAssertEqual(try V2TranscriptionAssistant.read([record, second], reference: record.id.uuidString).records.count, 1)
    }

    func testEscapedTextRemainsValidWithinHostWireLimit() throws {
        let record = V2TranscriptionRecord(title: String(repeating: "\u{0001}", count: 240), source: .audio,
            mediaFileName: "unused", status: .complete, transcript: String(repeating: "\u{0002}", count: 2_000),
            summary: String(repeating: "\u{0003}", count: 600))
        let result = try V2TranscriptionAssistant.read([record], reference: record.id.uuidString)
        XCTAssertLessThanOrEqual(try result.json().count, 7_500)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(result.json().utf8)))
        XCTAssertEqual(result.records.first?.nextOffset, result.records.first?.transcript?.count)
        var records = (0..<5).map { _ in record }
        for index in records.indices { records[index].id = UUID() }
        XCTAssertLessThan(try V2TranscriptionAssistant.search(records).json().count, 8_000)
    }

    func testOldRecordsDecodeWithoutUpdatedAtAndWorkflowRequiresBothTools() throws {
        let record = V2TranscriptionRecord(title: "旧记录", createdAt: Date(timeIntervalSince1970: 20), source: .audio, mediaFileName: "old.m4a")
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        raw.removeValue(forKey: "updatedAt")
        let decoded = try JSONDecoder().decode(V2TranscriptionRecord.self, from: JSONSerialization.data(withJSONObject: raw))
        XCTAssertEqual(V2TranscriptionAssistant.search([decoded]).records.first?.savedAt, record.createdAt)
        let catalog = V2ToolCatalogBuilder.make(runtime: V2ModuleRuntime(), additional: V2TranscriptionAssistant.descriptors)
        XCTAssertTrue(V2AssistantWorkflows.available(in: catalog).contains { $0.id == "transcription.retrieve" })
        XCTAssertFalse(V2AssistantWorkflows.available(in: .empty).contains { $0.id == "transcription.retrieve" })
    }
}
