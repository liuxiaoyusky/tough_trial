import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2ActivityTagDomainTests: XCTestCase {
    func testTagClientSendsOnlyScopedTaskContextAndReturnsKnownTag() async throws {
        let work = tag("work-tag", "工作", group: "工作")
        let archived = tag("old-tag", "旧标签", group: "工作", archived: true)
        let task = V2Task(id: "task-1", title: "整理版本验收", note: "检查签名", createdAt: .distantPast, updatedAt: .distantPast)
        let input = V2ActivityTagRequest(task: task, ancestorTitles: ["Tough Trial"], tags: [work, archived])
        let client = V2OpenAICompatibleActivityTagClient(
            configuration: configuration,
            transport: FixedActivityTagTransport(content: #"{"schemaVersion":1,"outcome":"tagged","tagID":"work-tag"}"#)
        )

        let request = try client.makeURLRequest(for: input)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertNil(body["tools"])
        XCTAssertNil(body["tool_choice"])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let userMessage = try XCTUnwrap(messages.first(where: { $0["role"] as? String == "user" }))
        let userContent = try XCTUnwrap(userMessage["content"] as? String)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(userContent.utf8)) as? [String: Any])
        let taskPayload = try XCTUnwrap(payload["task"] as? [String: String])
        XCTAssertEqual(Set(taskPayload.keys), Set(["id", "title", "note"]))
        XCTAssertEqual(payload["ancestor_titles"] as? [String], ["Tough Trial"])
        let catalog = try XCTUnwrap(payload["tag_catalog"] as? [[String: Any]])
        XCTAssertEqual(catalog.count, 1)
        XCTAssertEqual(catalog.first?["id"] as? String, "work-tag")

        let result = try await client.classify(input)
        XCTAssertEqual(result, .tagged(tagID: "work-tag"))
    }

    func testTagClientAcceptsSuggestionAndInsufficientOutcomes() async throws {
        let task = V2Task(id: "task-1", title: "练习力量训练", createdAt: .distantPast, updatedAt: .distantPast)
        let input = V2ActivityTagRequest(task: task, ancestorTitles: [], tags: [])
        let suggestion = V2OpenAICompatibleActivityTagClient(
            configuration: configuration,
            transport: FixedActivityTagTransport(content: #"{"schemaVersion":1,"outcome":"suggestion","name":"健身","group":"个人","reason":"训练活动没有合适的现有标签。"}"#)
        )
        let insufficient = V2OpenAICompatibleActivityTagClient(
            configuration: configuration,
            transport: FixedActivityTagTransport(content: #"{"schemaVersion":1,"outcome":"insufficient","reason":"需要知道这项任务属于哪个项目。"}"#)
        )

        let suggestionResult = try await suggestion.classify(input)
        let insufficientResult = try await insufficient.classify(input)
        XCTAssertEqual(suggestionResult, .suggestion(name: "健身", group: "个人", reason: "训练活动没有合适的现有标签。"))
        XCTAssertEqual(insufficientResult, .insufficient(reason: "需要知道这项任务属于哪个项目。"))
    }

    func testTagClientRejectsUnknownTagIDsAndExtraFields() async throws {
        let work = tag("work-tag", "工作", group: "工作")
        let task = V2Task(id: "task-1", title: "验收", createdAt: .distantPast, updatedAt: .distantPast)
        let input = V2ActivityTagRequest(task: task, ancestorTitles: [], tags: [work])
        let cases = [
            #"{"schemaVersion":1,"outcome":"tagged","tagID":"other-tag"}"#,
            #"{"schemaVersion":1,"outcome":"insufficient","reason":"不确定","extra":true}"#,
        ]

        for content in cases {
            let client = V2OpenAICompatibleActivityTagClient(
                configuration: configuration,
                transport: FixedActivityTagTransport(content: content)
            )
            do {
                _ = try await client.classify(input)
                XCTFail("Expected a strict contract error")
            } catch let error as V2ActivityTagClientError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
    }

    func testDailyTimeReportClipsToDayUsesCurrentTagsAndFlagsOverlap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 22)))
        let work = tag("work-tag", "工作", group: "工作")
        let personal = tag("personal-tag", "个人", group: "个人")
        var workTask = V2Task(id: "work-task", title: "工作", createdAt: start, updatedAt: start)
        workTask.activityTag = .init(tagID: work.id, source: .manual)
        var personalTask = V2Task(id: "personal-task", title: "个人", createdAt: start, updatedAt: start)
        personalTask.activityTag = .init(tagID: personal.id, source: .ai)
        let segments = [
            V2ExecutionSegment(id: "cross-midnight", taskID: workTask.id, titleSnapshot: "工作",
                               startAt: start.addingTimeInterval(-1_800), endAt: start.addingTimeInterval(3_600), source: .normal),
            V2ExecutionSegment(id: "untagged-overlap", taskID: "missing-task", titleSnapshot: "旧任务",
                               startAt: start.addingTimeInterval(1_800), endAt: start.addingTimeInterval(7_200), source: .normal),
            V2ExecutionSegment(id: "running", taskID: personalTask.id, titleSnapshot: "个人",
                               startAt: start.addingTimeInterval(18_000), source: .normal),
        ]

        let report = V2ActivityTimeReport.calculate(
            date: start,
            now: start.addingTimeInterval(21_600),
            calendar: calendar,
            segments: segments,
            tasks: [workTask, personalTask],
            tags: [work, personal]
        )

        XCTAssertEqual(report.totalDuration, 12_600, accuracy: 0.001)
        XCTAssertEqual(report.unclassifiedDuration, 5_400, accuracy: 0.001)
        XCTAssertEqual(report.unclassifiedFractionOfRecordedTime, 5_400.0 / 12_600.0, accuracy: 0.0001)
        XCTAssertTrue(report.hasOverlappingSegments)
        XCTAssertEqual(Set(report.groups.map(\.id)), Set(["工作", "个人"]))
        XCTAssertEqual(report.groups.first(where: { $0.id == "工作" })?.tags.first?.duration, 3_600)
        XCTAssertEqual(report.groups.first(where: { $0.id == "个人" })?.tags.first?.duration, 3_600)
    }

    func testLongTermDirectionTreeIsIdempotentAndUndoable() throws {
        let engine = V2Engine()
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let firstReceipt = try engine.createLongTermDirectionTree(at: date)
        XCTAssertEqual(engine.snapshot.tasks.count, 22)
        XCTAssertEqual(engine.snapshot.tasks.first(where: { $0.title == "长期方向" })?.parentID, nil)
        XCTAssertEqual(V2GrowthTree.children(of: "00000000-0000-4000-8000-000000000001", in: engine.snapshot.tasks).count, 5)

        let secondReceipt = try engine.createLongTermDirectionTree(at: date.addingTimeInterval(60))
        XCTAssertEqual(secondReceipt, firstReceipt)
        XCTAssertEqual(engine.snapshot.tasks.count, 22)
        XCTAssertEqual(engine.snapshot.scheduleReceipts.count, 1)

        _ = try engine.undoScheduleReceipt(id: firstReceipt.id, at: date.addingTimeInterval(120))
        XCTAssertTrue(engine.snapshot.tasks.isEmpty)
        XCTAssertNotNil(engine.snapshot.scheduleReceipts.first?.undoneAt)
    }

    func testLongTermDirectionTreeUsesSyncedStableNodesWithoutOverwritingThem() throws {
        let source = V2Engine()
        _ = try source.createLongTermDirectionTree(at: Date(timeIntervalSince1970: 1_800_000_000))
        let syncedTasks = source.snapshot.tasks
        let replica = V2Engine(snapshot: V2AppSnapshot(tasks: syncedTasks, scheduleReceipts: []))

        let noOpReceipt = try replica.createLongTermDirectionTree(at: Date(timeIntervalSince1970: 1_800_000_060))
        XCTAssertTrue(noOpReceipt.changes.isEmpty)
        XCTAssertEqual(noOpReceipt.summary, "长期方向树已存在，未更改节点")
        XCTAssertEqual(replica.snapshot.tasks, syncedTasks)

        let repeatedReceipt = try replica.createLongTermDirectionTree(at: Date(timeIntervalSince1970: 1_800_000_120))
        XCTAssertEqual(repeatedReceipt, noOpReceipt)
        XCTAssertEqual(replica.snapshot.tasks, syncedTasks)
        XCTAssertEqual(replica.snapshot.scheduleReceipts.count, 1)
    }

    private var configuration: V2OpenAICompatibleAgentConfiguration {
        V2OpenAICompatibleAgentConfiguration(
            endpoint: URL(string: "https://example.invalid/v1/chat/completions")!,
            apiKey: "test-key",
            model: "test-model"
        )
    }

    private func tag(_ id: String, _ name: String, group: String, archived: Bool = false) -> V2ActivityTag {
        V2ActivityTag(id: id, name: name, group: group, description: "测试用途", archived: archived)
    }
}

private struct FixedActivityTagTransport: V2PlanningHTTPTransport {
    var content: String
    var statusCode: Int = 200

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let payload: [String: Any] = ["choices": [["message": ["content": content]]]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: statusCode,
                                                     httpVersion: nil, headerFields: nil))
        return (data, response)
    }
}
