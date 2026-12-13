import Foundation

public struct V2GitHubScheduleDiscoveredSchedule: Identifiable, Equatable, Sendable {
    public let location: V2GitHubScheduleLocation
    public let documentID: String
    public let sha: String
    public let taskCount: Int
    public let unfinishedCount: Int
    public let completedCount: Int

    public var id: String {
        "\(location.owner)/\(location.repository)@\(location.branch):\(location.path)"
    }

    fileprivate init(location: V2GitHubScheduleLocation, documentID: String, sha: String,
                     taskCount: Int, unfinishedCount: Int, completedCount: Int) {
        self.location = location
        self.documentID = documentID
        self.sha = sha
        self.taskCount = taskCount
        self.unfinishedCount = unfinishedCount
        self.completedCount = completedCount
    }
}

/// A result is also an opaque continuation token. Pass it back to `discover` to load the next batch.
public struct V2GitHubScheduleDiscovery: Equatable, Sendable {
    public let candidates: [V2GitHubScheduleDiscoveredSchedule]
    public let isComplete: Bool
    public let hasMore: Bool

    fileprivate let repository: RepositoryIdentity
    fileprivate let cursor: DiscoveryCursor?

    fileprivate init(candidates: [V2GitHubScheduleDiscoveredSchedule], repository: RepositoryIdentity,
                     cursor: DiscoveryCursor?) {
        self.candidates = candidates
        self.isComplete = cursor == nil
        self.hasMore = cursor != nil
        self.repository = repository
        self.cursor = cursor
    }
}

public enum V2GitHubScheduleDiscoveryError: Error, Equatable, LocalizedError, Sendable {
    case directoryListingLimit(String)

    public var errorDescription: String? {
        switch self {
        case .directoryListingLimit(let path):
            let label = path.isEmpty ? "仓库根目录" : path
            return "GitHub 无法完整列出目录“\(label)”中的文件。可重试查找或手动输入日程路径。"
        }
    }
}

/// Searches repository Markdown files using Git Trees, then Contents when the recursive tree is truncated.
/// Every remote call made by this type is an authenticated GET request.
public struct V2GitHubScheduleDiscoveryClient<Transport: V2PlanningHTTPTransport>: Sendable {
    private static var batchSize: Int { 20 }
    private static var maximumConcurrentReads: Int { 3 }
    private static var maximumFileBytes: Int { 1_000_000 }
    private static var maximumResponseBytes: Int { 2_000_000 }
    private static var maximumContentsEntriesPerDirectory: Int { 1_000 }

    private let transport: Transport

    public init(transport: Transport) {
        self.transport = transport
    }

    public func discover(
        location: V2GitHubScheduleLocation,
        token: String,
        continuing previous: V2GitHubScheduleDiscovery? = nil
    ) async throws -> V2GitHubScheduleDiscovery {
        try Task.checkCancellation()
        let credential = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !credential.isEmpty else { throw V2GitHubScheduleError.missingCredential }
        try Self.validateRepository(owner: location.owner, repository: location.repository)
        guard location.branch.rangeOfCharacter(from: .controlCharacters) == nil,
              location.branch == location.branch.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw V2GitHubScheduleError.invalidLocation
        }

        let repository = RepositoryIdentity(owner: location.owner, name: location.repository, branch: location.branch)
        if let previous {
            guard previous.repository == repository else { throw V2GitHubScheduleError.invalidLocation }
            guard let cursor = previous.cursor else { return previous }
            let (files, nextCursor) = try await Self.nextFileBatch(cursor: cursor, location: location,
                token: credential, transport: transport)
            let found = try await Self.readSchedules(files, location: location, token: credential, transport: transport)
            let candidates = Self.merging(previous.candidates, found)
            return .init(candidates: candidates, repository: repository, cursor: nextCursor)
        }

        if location.branch.isEmpty {
            let metadata = try await Self.readRepository(location: location, token: credential, transport: transport)
            guard metadata.defaultBranch == nil else { throw V2GitHubScheduleError.invalidLocation }
            return .init(candidates: [], repository: repository, cursor: nil)
        }

        let initialCursor: DiscoveryCursor
        do {
            let tree = try await Self.readTree(location: location, token: credential, transport: transport)
            if tree.truncated {
                initialCursor = .contents(files: [], directories: [.init(path: "")])
            } else {
                initialCursor = .files(Self.scheduleFiles(in: tree.nodes))
            }
        } catch V2GitHubScheduleError.notFound {
            return try await Self.confirmEmptyRepository(location: location, repository: repository,
                token: credential, transport: transport, unresolvedTreeError: .notFound)
        } catch V2GitHubScheduleError.conflict {
            return try await Self.confirmEmptyRepository(location: location, repository: repository,
                token: credential, transport: transport, unresolvedTreeError: .conflict)
        }

        let (files, nextCursor) = try await Self.nextFileBatch(cursor: initialCursor, location: location,
            token: credential, transport: transport)
        let candidates = try await Self.readSchedules(files, location: location, token: credential, transport: transport)
        return .init(candidates: candidates, repository: repository, cursor: nextCursor)
    }

    private static func readTree(
        location: V2GitHubScheduleLocation, token: String, transport: Transport
    ) async throws -> TreeResponse {
        let request = try makeRequest(segments: ["repos", location.owner, location.repository, "git", "trees", location.branch],
            query: [URLQueryItem(name: "recursive", value: "1")], token: token)
        let data = try await get(request, using: transport)
        guard let response = try? JSONDecoder().decode(TreeResponse.self, from: data) else {
            throw V2GitHubScheduleError.invalidResponse
        }
        return response
    }

    private static func readRepository(
        location: V2GitHubScheduleLocation, token: String, transport: Transport
    ) async throws -> RepositoryResponse {
        let request = try makeRequest(segments: ["repos", location.owner, location.repository], query: [], token: token)
        let data = try await get(request, using: transport)
        guard let response = try? JSONDecoder().decode(RepositoryResponse.self, from: data) else {
            throw V2GitHubScheduleError.invalidResponse
        }
        return response
    }

    private static func confirmEmptyRepository(
        location: V2GitHubScheduleLocation, repository: RepositoryIdentity, token: String,
        transport: Transport, unresolvedTreeError: V2GitHubScheduleError
    ) async throws -> V2GitHubScheduleDiscovery {
        let branches = try await readBranches(location: location, token: token, transport: transport)
        guard !branches.isEmpty else {
            return .init(candidates: [], repository: repository, cursor: nil)
        }
        guard !branches.contains(where: { $0.name == location.branch }) else { throw unresolvedTreeError }
        throw V2GitHubScheduleError.notFound
    }

    private static func readBranches(
        location: V2GitHubScheduleLocation, token: String, transport: Transport
    ) async throws -> [BranchResponse] {
        let request = try makeRequest(segments: ["repos", location.owner, location.repository, "branches"],
            query: [URLQueryItem(name: "per_page", value: "1")], token: token)
        let data = try await get(request, using: transport)
        guard let branches = try? JSONDecoder().decode([BranchResponse].self, from: data) else {
            throw V2GitHubScheduleError.invalidResponse
        }
        return branches
    }

    private static func nextFileBatch(
        cursor: DiscoveryCursor, location: V2GitHubScheduleLocation, token: String, transport: Transport
    ) async throws -> ([ScheduleFileReference], DiscoveryCursor?) {
        try Task.checkCancellation()
        switch cursor {
        case let .files(files):
            let batch = Array(files.prefix(batchSize))
            let remaining = Array(files.dropFirst(batch.count))
            return (batch, remaining.isEmpty ? nil : .files(remaining))

        case let .contents(savedFiles, savedDirectories):
            var files = savedFiles
            var directories = savedDirectories
            while files.count < batchSize, !directories.isEmpty {
                try Task.checkCancellation()
                let directory = directories.removeFirst()
                let contents = try await readContents(directory: directory, location: location, token: token, transport: transport)
                let nodes = contents.nodes
                guard nodes.count < maximumContentsEntriesPerDirectory else {
                    throw V2GitHubScheduleDiscoveryError.directoryListingLimit(directory.path)
                }
                for node in nodes {
                    guard let path = Self.validRepositoryPath(node.path), !Self.isExcluded(path) else {
                        if Self.validRepositoryPath(node.path) == nil { throw V2GitHubScheduleError.invalidResponse }
                        continue
                    }
                    switch node.type {
                    case "dir":
                        directories.append(.init(path: path))
                    case "file":
                        guard node.mode != "120000", node.mode != "160000", Self.isMarkdown(path) else { continue }
                        files.append(.init(path: path, size: node.size))
                    default:
                        // Symlinks, submodules and any unrecognized Contents entries are not followed.
                        continue
                    }
                }
            }

            let batch = Array(files.prefix(batchSize))
            let remainingFiles = Array(files.dropFirst(batch.count))
            let next: DiscoveryCursor?
            if remainingFiles.isEmpty && directories.isEmpty {
                next = nil
            } else {
                next = .contents(files: remainingFiles, directories: directories)
            }
            return (batch, next)
        }
    }

    private static func readContents(
        directory: DirectoryCursor, location: V2GitHubScheduleLocation, token: String, transport: Transport
    ) async throws -> ContentsResponse {
        let directoryParts = directory.path.isEmpty ? [] : directory.path.split(separator: "/").map(String.init)
        let request = try makeRequest(
            segments: ["repos", location.owner, location.repository, "contents"] + directoryParts,
            query: [URLQueryItem(name: "ref", value: location.branch)], token: token)
        let data = try await get(request, using: transport)
        guard let nodes = try? JSONDecoder().decode([ContentsNode].self, from: data) else {
            throw V2GitHubScheduleError.invalidResponse
        }
        return .init(nodes: nodes)
    }

    private static func readSchedules(
        _ files: [ScheduleFileReference], location: V2GitHubScheduleLocation, token: String, transport: Transport
    ) async throws -> [V2GitHubScheduleDiscoveredSchedule] {
        guard !files.isEmpty else { return [] }
        return try await withThrowingTaskGroup(of: V2GitHubScheduleDiscoveredSchedule?.self) { group in
            var nextIndex = 0
            var candidates: [V2GitHubScheduleDiscoveredSchedule] = []
            for _ in 0..<min(maximumConcurrentReads, files.count) {
                let file = files[nextIndex]
                nextIndex += 1
                group.addTask {
                    try await readSchedule(file, location: location, token: token, transport: transport)
                }
            }
            while let candidate = try await group.next() {
                if let candidate { candidates.append(candidate) }
                if nextIndex < files.count {
                    let file = files[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        try await readSchedule(file, location: location, token: token, transport: transport)
                    }
                }
            }
            return candidates.sorted { $0.location.path.localizedStandardCompare($1.location.path) == .orderedAscending }
        }
    }

    private static func readSchedule(
        _ file: ScheduleFileReference, location: V2GitHubScheduleLocation, token: String, transport: Transport
    ) async throws -> V2GitHubScheduleDiscoveredSchedule? {
        try Task.checkCancellation()
        if let size = file.size, size > maximumFileBytes { throw V2GitHubScheduleError.tooLarge }
        let fileLocation = V2GitHubScheduleLocation(owner: location.owner, repository: location.repository,
            branch: location.branch, path: file.path)
        let revision: V2GitHubScheduleRevision
        do {
            revision = try await V2GitHubScheduleClient(location: fileLocation, token: token, transport: transport).read()
        } catch V2GitHubScheduleError.requestFailed(403) {
            throw V2GitHubScheduleError.unauthorized
        }
        let document: V2ScheduleDocument
        do {
            document = try V2ScheduleMarkdown.decode(revision.content)
        } catch is V2ScheduleMarkdownError {
            return nil
        }
        let unfinished = document.tasks.filter { $0.status != .done && $0.status != .archived }.count
        let completed = document.tasks.filter { $0.status == .done }.count
        return .init(location: fileLocation, documentID: document.id, sha: revision.sha,
            taskCount: document.tasks.count, unfinishedCount: unfinished, completedCount: completed)
    }

    private static func scheduleFiles(in nodes: [TreeNode]) -> [ScheduleFileReference] {
        nodes.compactMap { node in
            guard node.type == "blob", node.mode == "100644" || node.mode == "100755",
                  let path = validRepositoryPath(node.path), !isExcluded(path), isMarkdown(path) else { return nil }
            return .init(path: path, size: node.size)
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func merging(
        _ previous: [V2GitHubScheduleDiscoveredSchedule], _ additional: [V2GitHubScheduleDiscoveredSchedule]
    ) -> [V2GitHubScheduleDiscoveredSchedule] {
        var byID = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        for candidate in additional { byID[candidate.id] = candidate }
        return byID.values.sorted { $0.location.path.localizedStandardCompare($1.location.path) == .orderedAscending }
    }

    private static func get(
        _ request: URLRequest, using transport: Transport
    ) async throws -> Data {
        let (data, response) = try await transport.data(for: request)
        guard response.url?.scheme == "https", response.url?.host == "api.github.com" else {
            throw V2GitHubScheduleError.invalidResponse
        }
        switch response.statusCode {
        case 200: break
        case 401, 403: throw V2GitHubScheduleError.unauthorized
        case 404: throw V2GitHubScheduleError.notFound
        case 409: throw V2GitHubScheduleError.conflict
        default: throw V2GitHubScheduleError.requestFailed(response.statusCode)
        }
        guard data.count <= maximumResponseBytes else { throw V2GitHubScheduleError.tooLarge }
        return data
    }

    private static func makeRequest(
        segments: [String], query: [URLQueryItem], token: String
    ) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/" + segments.map(encodePathSegment).joined(separator: "/")
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw V2GitHubScheduleError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private static func encodePathSegment(_ segment: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func validateRepository(owner: String, repository: String) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        func valid(_ value: String) -> Bool {
            !value.isEmpty && value != "." && value != ".." && value.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
        guard valid(owner), valid(repository) else { throw V2GitHubScheduleError.invalidLocation }
    }

    private static func validRepositoryPath(_ path: String) -> String? {
        guard !path.isEmpty, !path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.contains("\\") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return path
    }

    private static func isExcluded(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == ".git" || $0 == ".github" }
    }

    private static func isMarkdown(_ path: String) -> Bool {
        ["md", "markdown"].contains((path as NSString).pathExtension.lowercased())
    }
}

private struct RepositoryIdentity: Equatable, Sendable {
    let owner: String
    let name: String
    let branch: String
}

private struct ScheduleFileReference: Equatable, Sendable {
    let path: String
    let size: Int?
}

private struct DirectoryCursor: Equatable, Sendable {
    let path: String
}

private enum DiscoveryCursor: Equatable, Sendable {
    case files([ScheduleFileReference])
    case contents(files: [ScheduleFileReference], directories: [DirectoryCursor])
}

private struct TreeResponse: Decodable, Sendable {
    let truncated: Bool
    let tree: [TreeNode]
    var nodes: [TreeNode] { tree }
}

private struct TreeNode: Decodable, Sendable {
    let path: String
    let mode: String
    let type: String
    let size: Int?
}

private struct RepositoryResponse: Decodable, Sendable {
    let defaultBranch: String?
    enum CodingKeys: String, CodingKey { case defaultBranch = "default_branch" }
}

private struct BranchResponse: Decodable, Sendable {
    let name: String
}

private struct ContentsResponse: Sendable {
    let nodes: [ContentsNode]
}

private struct ContentsNode: Decodable, Sendable {
    let path: String
    let type: String
    let mode: String?
    let size: Int?
}
