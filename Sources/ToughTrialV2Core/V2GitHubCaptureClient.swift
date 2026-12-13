import CryptoKit
import Foundation

public enum V2GitHubCaptureClientError: Error, Equatable, LocalizedError, Sendable {
    case invalidLocation
    case missingCredential
    case repositoryNotPrivate
    case repositoryNotWritable
    case unauthorized
    case forbidden
    case notFound
    case conflict
    case invalidResponse
    case manifestTooLarge
    case assetTooLarge
    case assetHashMismatch(expected: String, actual: String)
    case requestFailed(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidLocation: "请检查同步仓库、分支和日程文件路径。"
        case .missingCredential: "请先配置 GitHub 访问凭据。"
        case .repositoryNotPrivate: "随手记只能写入私有 GitHub 仓库。"
        case .repositoryNotWritable: "当前 GitHub 账号没有此仓库的写入权限。"
        case .unauthorized: "GitHub 授权失效，请重新连接。"
        case .forbidden: "GitHub 拒绝了此次请求，请检查仓库权限或 API 限流。"
        case .notFound: "没有找到指定的仓库、分支或文件。"
        case .conflict: "GitHub 文件已有新版本，请重新读取并合并后再上传。"
        case .invalidResponse: "GitHub 返回的文件信息无法使用。"
        case .manifestTooLarge: "随手记同步清单超过 8 MB，已保留本机内容。"
        case .assetTooLarge: "随手记附件超过 30 MB，已保留本机内容。"
        case let .assetHashMismatch(expected, actual): "随手记附件校验失败（预期 \(expected)，实际 \(actual)）。"
        case let .requestFailed(status): "GitHub 随手记同步失败（\(status)），本机内容已保留。"
        }
    }
}

public struct V2GitHubCaptureRevision: Equatable, Sendable {
    public let data: Data
    /// Git's blob SHA. It must be supplied unchanged to the next write.
    public let sha: String

    public init(data: Data, sha: String) {
        self.data = data
        self.sha = sha
    }
}

/// Binary-safe transfer for the Capture protocol. Call `verifyPrivateRepository`
/// before file operations so a missing manifest cannot hide a bad repository or branch.
public actor V2GitHubCaptureClient<Transport: V2PlanningHTTPTransport> {
    public static var maximumAssetBytes: Int { 30 * 1_024 * 1_024 }
    public static var maximumManifestBytes: Int { 8 * 1_024 * 1_024 }

    public let location: V2GitHubScheduleLocation
    private let token: String
    private let transport: Transport
    private var repositoryVerified = false

    public init(location: V2GitHubScheduleLocation, token: String, transport: Transport) {
        self.location = location
        self.token = token
        self.transport = transport
    }

    public func verifyPrivateRepository() async throws {
        repositoryVerified = false
        _ = try baseRequest()
        let repositoryRequest = try request(path: ["repos", location.owner, location.repository], method: "GET")
        let (repositoryData, repositoryResponse) = try await transport.data(for: repositoryRequest)
        try check(repositoryResponse, bodyBytes: repositoryData.count, maximum: 2_000_000)
        let metadata: RepositoryPayload
        do { metadata = try JSONDecoder().decode(RepositoryPayload.self, from: repositoryData) }
        catch { throw V2GitHubCaptureClientError.invalidResponse }
        guard metadata.isPrivate else { throw V2GitHubCaptureClientError.repositoryNotPrivate }
        guard !metadata.archived, metadata.permissions?.push == true else {
            throw V2GitHubCaptureClientError.repositoryNotWritable
        }

        let branchRequest = try request(path: ["repos", location.owner, location.repository,
                                              "branches", location.branch], method: "GET")
        let (branchData, branchResponse) = try await transport.data(for: branchRequest)
        try check(branchResponse, bodyBytes: branchData.count, maximum: 2_000_000)
        repositoryVerified = true
    }

    /// Returns nil only after the configured private repository and branch have been verified.
    public func readManifest() async throws -> V2GitHubCaptureRevision? {
        try requireVerified()
        let path = Self.manifestPath(for: location)
        let request = try contentsRequest(path: path, method: "GET", query: [URLQueryItem(name: "ref", value: location.branch)])
        let (data, response) = try await transport.data(for: request)
        if response.statusCode == 404 {
            try validateResponseHost(response)
            return nil
        }
        try check(response, bodyBytes: data.count, maximum: 60 * 1_024 * 1_024)
        guard let payload = try? JSONDecoder().decode(ContentPayload.self, from: data),
              payload.type == "file", Self.isGitSHA(payload.sha) else {
            throw V2GitHubCaptureClientError.invalidResponse
        }
        guard payload.size <= Self.maximumManifestBytes else { throw V2GitHubCaptureClientError.manifestTooLarge }
        let bytes: Data
        if payload.encoding == "base64", let encoded = payload.content,
           let decoded = Data(base64Encoded: encoded.filter { !$0.isWhitespace }) {
            bytes = decoded
        } else {
            bytes = try await readGitBlob(sha: payload.sha)
        }
        guard bytes.count <= Self.maximumManifestBytes else { throw V2GitHubCaptureClientError.manifestTooLarge }
        guard payload.size == bytes.count else { throw V2GitHubCaptureClientError.invalidResponse }
        guard Self.gitBlobSHA(bytes) == payload.sha else { throw V2GitHubCaptureClientError.invalidResponse }
        return V2GitHubCaptureRevision(data: bytes, sha: payload.sha)
    }

    /// Writes with the exact blob SHA returned by `readManifest`; nil creates only.
    @discardableResult
    public func writeManifest(_ bytes: Data, expectedSHA: String?) async throws -> String {
        try requireVerified()
        guard bytes.count <= Self.maximumManifestBytes else { throw V2GitHubCaptureClientError.manifestTooLarge }
        if let expectedSHA, !Self.isGitSHA(expectedSHA) { throw V2GitHubCaptureClientError.invalidResponse }
        let path = Self.manifestPath(for: location)
        return try await writeContents(bytes, path: path, expectedSHA: expectedSHA,
                                       message: "Update Tough Trial Capture sync manifest")
    }

    /// Reads immutable binary content by SHA256. A missing asset is distinct from authorization failure.
    public func readAsset(sha256: String) async throws -> Data? {
        try requireVerified()
        guard Self.isSHA256(sha256) else { throw V2GitHubCaptureClientError.invalidLocation }
        let path = Self.assetPath(for: location, sha256: sha256.lowercased())
        let request = try contentsRequest(path: path, method: "GET", query: [URLQueryItem(name: "ref", value: location.branch)])
        let (data, response) = try await transport.data(for: request)
        if response.statusCode == 404 {
            try validateResponseHost(response)
            return nil
        }
        try check(response, bodyBytes: data.count, maximum: 60 * 1_024 * 1_024)
        guard let payload = try? JSONDecoder().decode(ContentPayload.self, from: data),
              payload.type == "file", Self.isGitSHA(payload.sha), payload.size <= Self.maximumAssetBytes else {
            if let payload = try? JSONDecoder().decode(ContentPayload.self, from: data), payload.size > Self.maximumAssetBytes {
                throw V2GitHubCaptureClientError.assetTooLarge
            }
            throw V2GitHubCaptureClientError.invalidResponse
        }
        let bytes: Data
        if payload.encoding == "base64", let encoded = payload.content,
           let decoded = Data(base64Encoded: encoded.filter { !$0.isWhitespace }) {
            bytes = decoded
        } else {
            bytes = try await readGitBlob(sha: payload.sha, maxBytes: Self.maximumAssetBytes)
        }
        guard payload.size == bytes.count else { throw V2GitHubCaptureClientError.invalidResponse }
        try validateAsset(bytes, expectedSHA: sha256)
        return bytes
    }

    /// Creates the SHA-addressed asset if absent. Existing content is checked and never overwritten.
    public func ensureAsset(_ bytes: Data, sha256: String) async throws {
        try requireVerified()
        try validateAsset(bytes, expectedSHA: sha256)
        let normalizedSHA = sha256.lowercased()
        if let existing = try await readAsset(sha256: normalizedSHA) {
            guard existing == bytes else { throw V2GitHubCaptureClientError.assetHashMismatch(expected: normalizedSHA, actual: Self.sha256(existing)) }
            return
        }

        let path = Self.assetPath(for: location, sha256: normalizedSHA)
        do {
            _ = try await writeContents(bytes, path: path, expectedSHA: nil,
                                        message: "Add Tough Trial Capture asset \(normalizedSHA)")
        } catch V2GitHubCaptureClientError.conflict {
            // Another device may have created this immutable path. Accept only an identical payload.
            guard let raced = try await readAsset(sha256: normalizedSHA), raced == bytes else {
                throw V2GitHubCaptureClientError.conflict
            }
        }
    }

    public static func manifestPath(for location: V2GitHubScheduleLocation) -> String {
        "\(location.path).capture-sync-v1/manifest.json"
    }

    public static func assetPath(for location: V2GitHubScheduleLocation, sha256: String) -> String {
        "\(location.path).capture-sync-v1/assets/\(sha256).bin"
    }

    private func readGitBlob(sha: String, maxBytes: Int = maximumManifestBytes) async throws -> Data {
        guard Self.isGitSHA(sha) else { throw V2GitHubCaptureClientError.invalidResponse }
        let request = try self.request(path: ["repos", location.owner, location.repository, "git", "blobs", sha], method: "GET")
        let (data, response) = try await transport.data(for: request)
        try check(response, bodyBytes: data.count, maximum: min(60 * 1_024 * 1_024, maxBytes * 2 + 1_024_000))
        guard let payload = try? JSONDecoder().decode(BlobPayload.self, from: data),
              payload.sha == sha, payload.encoding == "base64", payload.size <= maxBytes,
              let bytes = Data(base64Encoded: payload.content.filter { !$0.isWhitespace }),
              bytes.count == payload.size, Self.gitBlobSHA(bytes) == sha else {
            throw V2GitHubCaptureClientError.invalidResponse
        }
        return bytes
    }

    private func writeContents(_ bytes: Data, path: String, expectedSHA: String?, message: String) async throws -> String {
        var body: [String: Any] = ["message": message, "branch": location.branch,
                                   "content": bytes.base64EncodedString()]
        if let expectedSHA { body["sha"] = expectedSHA }
        var request = try contentsRequest(path: path, method: "PUT")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await transport.data(for: request)
        if response.statusCode == 409 || response.statusCode == 422 { throw V2GitHubCaptureClientError.conflict }
        try check(response, bodyBytes: data.count, maximum: 2_000_000)
        guard let payload = try? JSONDecoder().decode(WritePayload.self, from: data),
              Self.isGitSHA(payload.content.sha) else { throw V2GitHubCaptureClientError.invalidResponse }
        return payload.content.sha
    }

    private func contentsRequest(path: String, method: String, query: [URLQueryItem] = []) throws -> URLRequest {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw V2GitHubCaptureClientError.invalidLocation
        }
        var request = try self.request(path: ["repos", location.owner, location.repository, "contents"] + parts, method: method)
        if !query.isEmpty {
            var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            components.queryItems = query
            request.url = components.url
        }
        if method == "PUT" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    private func request(path: [String], method: String) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/%?#"))
        let encoded = path.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        guard encoded.allSatisfy({ !$0.isEmpty }) else { throw V2GitHubCaptureClientError.invalidLocation }
        components.percentEncodedPath = "/" + encoded.joined(separator: "/")
        guard let url = components.url else { throw V2GitHubCaptureClientError.invalidLocation }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = method
        request.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private func baseRequest() throws -> URLRequest {
        let nameAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        func validName(_ value: String) -> Bool {
            !value.isEmpty && value != "." && value != ".." && value.unicodeScalars.allSatisfy(nameAllowed.contains)
        }
        let pathParts = location.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let branchParts = location.branch.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let branchValid = !location.branch.isEmpty && location.branch == location.branch.trimmingCharacters(in: .whitespacesAndNewlines)
            && location.branch.rangeOfCharacter(from: .controlCharacters) == nil
            && branchParts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasSuffix(".lock") }
        guard validName(location.owner), validName(location.repository), branchValid,
              !pathParts.isEmpty, pathParts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              location.path.rangeOfCharacter(from: .controlCharacters) == nil,
              ["md", "markdown"].contains((location.path as NSString).pathExtension.lowercased()),
              pathParts.first != ".github", pathParts.first != ".git",
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw V2GitHubCaptureClientError.missingCredential }
            throw V2GitHubCaptureClientError.invalidLocation
        }
        return try request(path: ["repos", location.owner, location.repository], method: "GET")
    }

    private func requireVerified() throws {
        guard repositoryVerified else { throw V2GitHubCaptureClientError.invalidResponse }
    }

    private func check(_ response: HTTPURLResponse, bodyBytes: Int, maximum: Int) throws {
        try validateResponseHost(response)
        guard bodyBytes <= maximum else { throw V2GitHubCaptureClientError.invalidResponse }
        switch response.statusCode {
        case 200, 201: return
        case 401: throw V2GitHubCaptureClientError.unauthorized
        case 403: throw V2GitHubCaptureClientError.forbidden
        case 404: throw V2GitHubCaptureClientError.notFound
        case 409, 422: throw V2GitHubCaptureClientError.conflict
        default: throw V2GitHubCaptureClientError.requestFailed(response.statusCode)
        }
    }

    private func validateResponseHost(_ response: HTTPURLResponse) throws {
        guard response.url?.scheme == "https", response.url?.host == "api.github.com" else {
            throw V2GitHubCaptureClientError.invalidResponse
        }
    }

    private func validateAsset(_ bytes: Data, expectedSHA: String) throws {
        guard Self.isSHA256(expectedSHA) else { throw V2GitHubCaptureClientError.invalidLocation }
        guard !bytes.isEmpty, bytes.count <= Self.maximumAssetBytes else { throw V2GitHubCaptureClientError.assetTooLarge }
        let actual = Self.sha256(bytes)
        guard actual == expectedSHA.lowercased() else {
            throw V2GitHubCaptureClientError.assetHashMismatch(expected: expectedSHA.lowercased(), actual: actual)
        }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func gitBlobSHA(_ data: Data) -> String {
        var input = Data("blob \(data.count)\0".utf8)
        input.append(data)
        return Insecure.SHA1.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }
    }

    private static func isGitSHA(_ value: String) -> Bool {
        value.count == 40 && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }
    }

    private struct RepositoryPayload: Decodable {
        let isPrivate: Bool
        let archived: Bool
        let permissions: Permissions?
        enum CodingKeys: String, CodingKey { case isPrivate = "private", archived, permissions }
        struct Permissions: Decodable { let push: Bool? }
    }
    private struct ContentPayload: Decodable { let type: String; let sha: String; let size: Int; let encoding: String; let content: String? }
    private struct BlobPayload: Decodable { let sha: String; let size: Int; let encoding: String; let content: String }
    private struct WritePayload: Decodable { let content: Blob }
    private struct Blob: Decodable { let sha: String }
}

public extension V2GitHubCaptureClient where Transport == V2URLSessionPlanningTransport {
    init(location: V2GitHubScheduleLocation, token: String) {
        self.init(location: location, token: token, transport: V2URLSessionPlanningTransport())
    }
}
