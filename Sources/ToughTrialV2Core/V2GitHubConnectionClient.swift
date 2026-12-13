import Foundation

public enum V2GitHubConnectionError: Error, LocalizedError, Sendable {
    case message(String)
    public var errorDescription: String? { if case let .message(text) = self { text } else { nil } }
}

public struct V2GitHubDeviceAuthorization: Codable, Equatable, Sendable {
    public let device_code: String
    public let user_code: String
    public let verification_uri: String
    public let expires_in: Int
    public let interval: Int
}

public enum V2GitHubAuthorizationResult: Equatable, Sendable {
    case pending, slowDown(Int), authorized(V2GitHubOAuthToken)
}

public struct V2GitHubAccount: Codable, Equatable, Sendable {
    public let id: Int
    public let login: String
}

public struct V2GitHubRepository: Decodable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let full_name: String
    public let default_branch: String
    public let `private`: Bool
    public let archived: Bool
    public let permissions: Permissions?
    public struct Permissions: Decodable, Equatable, Sendable { public let push: Bool }
    public var canSync: Bool { self.private && !archived && permissions?.push == true }
    public var location: V2GitHubScheduleLocation {
        let parts = full_name.split(separator: "/")
        return .init(owner: parts.first.map(String.init) ?? "", repository: parts.last.map(String.init) ?? "",
                     branch: default_branch, path: "schedule.md")
    }
}

/// The desktop and phone share API behavior; credentials never enter a schedule document.
public struct V2GitHubConnectionClient<Transport: V2PlanningHTTPTransport>: Sendable {
    private struct Reply: Decodable {
        var access_token: String?; var scope: String?; var error: String?; var interval: Int?
        var refresh_token: String?; var expires_in: Int?; var refresh_token_expires_in: Int?
    }
    private let transport: Transport
    public init(transport: Transport) { self.transport = transport }

    public func beginAuthorization(clientID: String) async throws -> V2GitHubDeviceAuthorization {
        guard !clientID.isEmpty, clientID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw V2GitHubConnectionError.message("此版本尚未配置 GitHub 网页授权，请等待配置完成，或使用高级设置。")
        }
        let data = try await request(host: "github.com", path: "/login/device/code", body: ["client_id": clientID, "scope": "repo"])
        let value = try JSONDecoder().decode(V2GitHubDeviceAuthorization.self, from: data)
        guard value.verification_uri == "https://github.com/login/device", !value.device_code.isEmpty,
              !value.user_code.isEmpty, (1...3600).contains(value.expires_in), (1...300).contains(value.interval) else {
            throw V2GitHubScheduleError.invalidResponse
        }
        return value
    }

    public func poll(clientID: String, deviceCode: String, now: Date = Date()) async throws -> V2GitHubAuthorizationResult {
        let data = try await request(host: "github.com", path: "/login/oauth/access_token", body: [
            "client_id": clientID, "device_code": deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
        ])
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        switch reply.error {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown(max(1, reply.interval ?? 0))
        case "access_denied", "expired_token": throw V2GitHubCredentialError.authorizationRequired
        case .some: throw V2GitHubConnectionError.message("GitHub 授权未完成，请检查应用的设备授权配置后重试。")
        case nil: break
        }
        return .authorized(try token(from: reply, now: now))
    }

    public func refresh(clientID: String, refreshToken: String, now: Date) async throws -> V2GitHubOAuthToken {
        let data = try await request(host: "github.com", path: "/login/oauth/access_token", body: [
            "client_id": clientID, "grant_type": "refresh_token", "refresh_token": refreshToken
        ])
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if reply.error == "bad_refresh_token" || reply.error == "expired_token" {
            throw V2GitHubCredentialError.authorizationRequired
        }
        guard reply.error == nil else { throw V2GitHubConnectionError.message("GitHub 凭据续期暂未完成，请稍后重试。") }
        return try token(from: reply, now: now)
    }

    private func token(from reply: Reply, now: Date) throws -> V2GitHubOAuthToken {
        guard let token = reply.access_token, !token.isEmpty,
              reply.scope?.split(whereSeparator: { $0 == "," || $0 == " " }).contains("repo") == true else {
            throw V2GitHubConnectionError.message("未获得私有仓库权限，请重新授权，或使用高级设置中的单库凭据。")
        }
        return .init(accessToken: token, refreshToken: reply.refresh_token,
                     expiresAt: reply.expires_in.map { now.addingTimeInterval(TimeInterval($0)) },
                     refreshExpiresAt: reply.refresh_token_expires_in.map { now.addingTimeInterval(TimeInterval($0)) })
    }

    public func account(token: String) async throws -> V2GitHubAccount {
        try await decode(path: "/user", token: token)
    }

    /// Return the entire page so callers can paginate even when every row is filtered out.
    public func repositories(token: String, page: Int) async throws -> [V2GitHubRepository] {
        guard page > 0 else { throw V2GitHubScheduleError.invalidLocation }
        return try await decode(path: "/user/repos", token: token, query: [
            .init(name: "visibility", value: "private"), .init(name: "sort", value: "updated"),
            .init(name: "per_page", value: "100"), .init(name: "page", value: String(page))
        ])
    }

    public func createPrivateRepository(name: String, token: String) async throws -> V2GitHubRepository {
        guard !name.isEmpty, name.count <= 100, name != ".", name != "..",
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else {
            throw V2GitHubConnectionError.message("仓库名请使用字母、数字、短横线、下划线或点，最多 100 字。")
        }
        let data = try await request(host: "api.github.com", path: "/user/repos", token: token,
            body: ["name": name, "private": true, "auto_init": true,
                   "description": "Tough Trial personal task and schedule sync"])
        let repo = try JSONDecoder().decode(V2GitHubRepository.self, from: data)
        guard repo.private, !repo.archived else { throw V2GitHubScheduleError.invalidResponse }
        return repo
    }

    private func decode<T: Decodable>(path: String, token: String, query: [URLQueryItem] = []) async throws -> T {
        try await JSONDecoder().decode(T.self, from: request(host: "api.github.com", path: path, token: token, query: query))
    }

    private func request(host: String, path: String, token: String? = nil,
                         query: [URLQueryItem] = [], body: [String: any Sendable]? = nil) async throws -> Data {
        var url = URLComponents(); url.scheme = "https"; url.host = host; url.path = path
        if !query.isEmpty { url.queryItems = query }
        guard let endpoint = url.url else { throw V2GitHubScheduleError.invalidLocation }
        var request = URLRequest(url: endpoint); request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            guard !token.isEmpty, !token.contains(where: { $0.isNewline }) else { throw V2GitHubScheduleError.missingCredential }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard response.url?.scheme == "https", response.url?.host == host, data.count < 4_000_000 else {
            throw V2GitHubScheduleError.invalidResponse
        }
        switch response.statusCode {
        case 200, 201: return data
        case 401: throw V2GitHubScheduleError.unauthorized
        case 403, 429: throw V2GitHubConnectionError.message("GitHub 暂时拒绝访问，请检查权限或稍后重试。")
        case 422: throw V2GitHubConnectionError.message("仓库名称可能已存在。请刷新仓库列表，或更换名称。")
        default: throw V2GitHubScheduleError.requestFailed(response.statusCode)
        }
    }
}

/// OAuth codes/tokens must never follow a redirect to a different endpoint.
public final class V2GitHubConnectionTransport: NSObject, V2PlanningHTTPTransport, URLSessionTaskDelegate, Sendable {
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw V2GitHubScheduleError.invalidResponse }
        return (data, response)
    }
}
