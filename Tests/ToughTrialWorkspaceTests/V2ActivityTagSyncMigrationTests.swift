import Foundation
import XCTest
import ToughTrialV2Core

private actor ActivityTagScheduleTransport: V2PlanningHTTPTransport {
    let content: String

    init(document: V2ScheduleDocument) throws {
        content = try V2ScheduleMarkdown.encode(document)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body: Data
        if request.httpMethod == "GET" {
            body = try JSONSerialization.data(withJSONObject: [
                "type": "file",
                "sha": String(repeating: "a", count: 40),
                "encoding": "base64",
                "content": Data(content.utf8).base64EncodedString()
            ])
        } else {
            body = try JSONSerialization.data(withJSONObject: [
                "content": ["sha": String(repeating: "b", count: 40)]
            ])
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class V2ActivityTagSyncMigrationTests: XCTestCase {
    private let location = V2GitHubScheduleLocation(
        owner: "fixture",
        repository: "schedule",
        branch: "main",
        path: "schedule.md"
    )

    private func oldDocument(from document: V2ScheduleDocument, version: Int = 2) -> V2ScheduleDocument {
        V2ScheduleDocument(
            version: version,
            id: document.id,
            timeZoneIdentifier: document.timeZoneIdentifier,
            taskContexts: document.taskContexts,
            tasks: document.tasks,
            planItems: document.planItems,
            executionSegments: document.executionSegments,
            remoteRequests: document.remoteRequests,
            preamble: document.preamble,
            postamble: document.postamble,
            activityTags: []
        )
    }

    private func sync(_ engine: V2Engine, remote: V2ScheduleDocument) async throws {
        let attempt = try engine.beginScheduleSync()
        let transport = try ActivityTagScheduleTransport(document: remote)
        let client = V2GitHubScheduleClient(location: location, token: "synthetic", transport: transport)
        let result = try await V2ScheduleSynchronizer.synchronize(attempt, using: client)
        guard case let .synced(document, _) = result else {
            XCTFail("Expected a completed first sync")
            return
        }
        try engine.acceptScheduleSync(result, attempt: attempt)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.document, document)
    }

    func testFirstSyncUpgradesLegacyV2RemoteAndSeedsInitialCatalog() async throws {
        let engine = V2Engine(snapshot: .empty)
        _ = try engine.createTask(title: "保留的本地任务")
        let local = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        try engine.configureScheduleGitHub(location)

        try await sync(engine, remote: oldDocument(from: local))

        XCTAssertEqual(engine.snapshot.activityTags, V2ActivityTag.initial)
        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.document.version, 3)
        XCTAssertEqual(engine.snapshot.tasks.map(\.title), ["保留的本地任务"])
    }

    func testPhoneFirstLegacyDocumentWithDifferentIdentitySeedsInitialCatalog() async throws {
        let engine = V2Engine(snapshot: .empty)
        let local = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        try engine.configureScheduleGitHub(location)
        var remote = oldDocument(from: local)
        remote.id = "phone-first-document"

        try await sync(engine, remote: remote)

        XCTAssertEqual(engine.snapshot.scheduleDocumentState?.document.id, remote.id)
        XCTAssertEqual(engine.snapshot.activityTags, V2ActivityTag.initial)
    }

    func testFirstSyncPreservesExplicitVersionThreeEmptyCatalog() async throws {
        let engine = V2Engine(snapshot: .empty)
        let local = try engine.prepareScheduleDocument(timeZoneIdentifier: "Asia/Hong_Kong")
        try engine.configureScheduleGitHub(location)
        var remote = local
        remote.activityTags = []

        try await sync(engine, remote: remote)

        XCTAssertTrue(engine.snapshot.activityTags.isEmpty)
        XCTAssertTrue(engine.snapshot.scheduleDocumentState?.document.activityTags.isEmpty == true)
    }

    func testLegacyRemoteDoesNotDeleteAnExistingCustomCatalog() throws {
        let custom = V2ActivityTag(
            id: V2ActivityTag.stableID(for: "专属分类"),
            name: "专属分类",
            group: "个人",
            description: "用户自定义目录项"
        )
        var base = V2ScheduleDocument(
            version: 3,
            id: "custom-legacy-merge",
            timeZoneIdentifier: "Asia/Hong_Kong",
            taskContexts: [],
            tasks: [],
            planItems: [],
            executionSegments: [],
            activityTags: V2ActivityTag.initial
        )
        base.activityTags.append(custom)
        let legacyRemote = oldDocument(from: base)

        let merged = try V2ScheduleMerge.merge(base: base, local: base, remote: legacyRemote)

        XCTAssertTrue(merged.conflicts.isEmpty)
        XCTAssertEqual(merged.document.activityTags, base.activityTags)
    }

    func testImportSeedsLegacyV2ButPreservesExplicitVersionThreeEmptyCatalog() throws {
        let legacyEngine = V2Engine(snapshot: .empty)
        let legacy = V2ScheduleDocument(
            version: 2,
            id: "legacy-import",
            timeZoneIdentifier: "Asia/Hong_Kong",
            taskContexts: [],
            tasks: [],
            planItems: [],
            executionSegments: []
        )
        let legacyResult = try legacyEngine.importScheduleDocument(
            legacy,
            expectedSnapshot: legacyEngine.snapshot,
            requestID: "legacy-import-request"
        )
        XCTAssertEqual(legacyResult.version, 5, "Importing older tasks without questions should still work with v5 devices")
        XCTAssertEqual(legacyEngine.snapshot.activityTags, V2ActivityTag.initial)

        let emptyEngine = V2Engine(snapshot: .empty)
        let explicitEmpty = V2ScheduleDocument(
            version: 3,
            id: "empty-import",
            timeZoneIdentifier: "Asia/Hong_Kong",
            taskContexts: [],
            tasks: [],
            planItems: [],
            executionSegments: [],
            activityTags: []
        )
        let emptyResult = try emptyEngine.importScheduleDocument(
            explicitEmpty,
            expectedSnapshot: emptyEngine.snapshot,
            requestID: "empty-import-request"
        )
        XCTAssertTrue(emptyResult.activityTags.isEmpty)
        XCTAssertTrue(emptyEngine.snapshot.activityTags.isEmpty)
    }

    func testDeleteVersusEditCatalogConflictCanResolvePresence() throws {
        let tag = try XCTUnwrap(V2ActivityTag.initial.first)
        let base = V2ScheduleDocument(
            version: 3,
            id: "catalog-conflict",
            timeZoneIdentifier: "Asia/Hong_Kong",
            taskContexts: [],
            tasks: [],
            planItems: [],
            executionSegments: [],
            activityTags: V2ActivityTag.initial
        )
        var local = base
        var remote = base
        local.activityTags[0].description = "本机修改"
        remote.activityTags = []

        let merged = try V2ScheduleMerge.merge(base: base, local: local, remote: remote)
        let presenceConflict = try XCTUnwrap(merged.conflicts.first {
            $0.objectType == .activityTag && $0.objectID == tag.id && $0.field == "presence"
        })
        let conflict = V2ScheduleSyncConflict(
            base: base,
            local: local,
            remote: remote,
            remoteSHA: "sha",
            conflicts: merged.conflicts
        )

        let resolved = try V2ScheduleConflictResolver.resolve(
            conflict,
            using: [.init(id: presenceConflict.id, choice: .remote)]
        )

        XCTAssertTrue(resolved.activityTags.isEmpty)
    }
}
