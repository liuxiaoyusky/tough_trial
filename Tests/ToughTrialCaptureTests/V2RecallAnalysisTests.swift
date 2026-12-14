import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2RecallAnalysisTests: XCTestCase {
    func testLookbackPreservesSessionOrderAndNaturalDaysAcrossClockChanges() throws {
        for (zone, year, month, day) in [
            ("America/New_York", 2026, 3, 9), ("America/New_York", 2026, 11, 2),
            ("America/Sao_Paulo", 2018, 11, 5), ("Asia/Hong_Kong", 2026, 12, 14)
        ] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let date = try XCTUnwrap(calendar.date(from: .init(year: year, month: month, day: day, hour: 12)))
            let today = calendar.startOfDay(for: date)
            let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: date))
            let start = calendar.startOfDay(for: yesterday)
            var snapshot = V2AppSnapshot.empty
            snapshot.executionSegments = [
                .init(id: "early", titleSnapshot: "边界以前", startAt: start.addingTimeInterval(-100), endAt: start, source: .normal),
                .init(id: "a", sessionID: "work", titleSnapshot: "工作", startAt: start, endAt: start.addingTimeInterval(30), source: .normal),
                .init(id: "b", sessionID: "work", titleSnapshot: "继续工作", startAt: yesterday, endAt: yesterday.addingTimeInterval(180), source: .normal),
                .init(id: "bridge", titleSnapshot: "跨日", startAt: today.addingTimeInterval(-60), endAt: today.addingTimeInterval(60), source: .normal)
            ]
            snapshot.planItems = [
                .init(id: "previous", date: start, title: "昨天"),
                .init(id: "today", date: today, title: "今天"),
                .init(id: "canceled", date: today, title: "取消", status: .canceled)
            ]
            let engine = V2Engine(snapshot: snapshot)
            let evidence = engine.recallEvidence(date: yesterday, now: date, calendar: calendar)
            XCTAssertEqual(evidence.planItems.map(\.id), ["previous"], zone)
            let refs = engine.recallReferenceCandidates(date: date, now: date, lookbackDays: 1, calendar: calendar)
            let past = refs.filter { $0.kind == .past }
            XCTAssertEqual(past.map(\.references.segmentIDs), evidence.executionEvents.map(\.segmentIDs), zone)
            XCTAssertEqual(Set(past.flatMap(\.references.segmentIDs)), ["a", "b", "bridge"], zone)
            XCTAssertEqual(refs.filter { $0.kind != .past },
                           engine.recallReferenceCandidates(date: date, now: date, lookbackDays: 0, calendar: calendar))
            XCTAssertEqual(engine.snapshot, snapshot)
        }
    }

    func testDayBoundaryAndProjectionNeverMutateRecords() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let day = calendar.date(from: .init(year: 2026, month: 10, day: 19))!
        var snapshot = V2AppSnapshot.empty
        snapshot.executionSegments = [
            .init(id: "crossing", titleSnapshot: "跨日执行", startAt: day.addingTimeInterval(-600), endAt: day.addingTimeInterval(600), source: .normal),
            .init(id: "outside", titleSnapshot: "不应泄漏的其他日期", startAt: day.addingTimeInterval(-3600), endAt: day.addingTimeInterval(-3000), source: .normal)
        ]
        let engine = V2Engine(snapshot: snapshot)
        let before = engine.snapshot
        let input = V2RecallAnalysisInput(evidence: engine.recallEvidence(date: day, now: day.addingTimeInterval(86400), calendar: calendar), calendar: calendar)
        XCTAssertEqual(input.day, "2026-10-19")
        XCTAssertTrue(input.hasRecords)
        XCTAssertEqual(input.sources.count, 2)
        XCTAssertTrue(input.sources.last!.detail.contains("600 秒"))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(input), as: UTF8.self).contains("不应泄漏"))
        XCTAssertEqual(engine.snapshot, before)
    }

    func testRejectsUntraceableOrEmptyClaims() throws {
        let engine = V2Engine()
        _ = try engine.saveRecallEntry(date: Date(), text: "完成了一次整理")
        let input = V2RecallAnalysisInput(evidence: engine.recallEvidence(date: Date()))
        let valid = "{\"observations\":[{\"text\":\"目前仅有自述记录\",\"sourceIDs\":[\"coverage\"]}],\"suggestions\":[]}"
        XCTAssertEqual(try V2RecallAnalysis.decode(valid, input: input).observations.count, 1)
        XCTAssertThrowsError(try V2RecallAnalysis.decode(valid.replacingOccurrences(of: "coverage", with: "invented"), input: input))
        XCTAssertThrowsError(try V2RecallAnalysis.decode("{\"observations\":[],\"suggestions\":[]}", input: input))
        XCTAssertThrowsError(try V2RecallAnalysis.decode(valid, input: .init(evidence: V2Engine().recallEvidence(date: Date()))))
    }

    func testBoundsInputAndDoesNotReadHandwriting() throws {
        let engine = V2Engine()
        _ = try engine.saveRecallEntry(date: Date(), text: String(repeating: "文", count: 5000), hasHandwriting: true)
        let input = V2RecallAnalysisInput(evidence: engine.recallEvidence(date: Date()))
        XCTAssertEqual(input.sources.last!.detail.count, 4000)
        XCTAssertTrue(input.coverage.contains("5000"))
        XCTAssertTrue(input.coverage.contains("手写和未保存草稿未读取"))
    }

    func testNoToolsAndNoNetworkOnEmptyInput() async throws {
        let engine = V2Engine()
        do {
            _ = try await V2RecallAnalysis.generate(input: .init(evidence: engine.recallEvidence(date: Date())), client: AnalysisClient())
            XCTFail("Empty data must not generate a summary")
        } catch {}
        _ = try engine.saveRecallEntry(date: Date(), text: "真实文字")
        let result = try await V2RecallAnalysis.generate(input: .init(evidence: engine.recallEvidence(date: Date())), client: AnalysisClient())
        XCTAssertEqual(result.observations.count, 1)
    }
}

private struct AnalysisClient: V2AgentClient {
    let providerLabel = "fixture"
    func respond(_ request: V2AgentRequest) async throws -> V2AgentModelResult {
        XCTAssertFalse(request.webAvailable)
        XCTAssertTrue(request.toolCatalog.tools.isEmpty)
        XCTAssertTrue(request.userText.contains("真实文字"))
        return .init(action: .answer(text: "{\"observations\":[{\"text\":\"仅有文字记录\",\"sourceIDs\":[\"coverage\"]}],\"suggestions\":[]}"), providerLabel: providerLabel, model: "fixture")
    }
}
