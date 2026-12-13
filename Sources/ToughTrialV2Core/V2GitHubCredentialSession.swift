import Foundation
import CryptoKit

public struct V2GitHubOAuthToken: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let refreshExpiresAt: Date?
    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil, refreshExpiresAt: Date? = nil) {
        self.accessToken = accessToken; self.refreshToken = refreshToken
        self.expiresAt = expiresAt; self.refreshExpiresAt = refreshExpiresAt
    }
}

public enum V2GitHubCredentialError: Error, Equatable, LocalizedError {
    case authorizationRequired, accountMismatch
    public var errorDescription: String? {
        switch self {
        case .authorizationRequired: "GitHub 凭据无法续期，请完成一次网页授权。原同步配置与任务已保留。"
        case .accountMismatch: "当前登录账号与此同步库绑定的账号不同。请切回原账号，或确认同步位置后重新连接。"
        }
    }
}

/// Persist the complete value in Keychain. Repository bindings reference an identity, never a token copy.
public actor V2GitHubCredentialSession<Transport: V2PlanningHTTPTransport> {
    private struct Session: Codable, Equatable { var account: V2GitHubAccount; var token: V2GitHubOAuthToken }
    private struct Grant: Codable, Equatable { var value: V2GitHubDeviceAuthorization; var expiresAt: Date }
    private struct State: Codable {
        var session: Session?
        var bindings: [String: Int] = [:]
        var manual: Set<String> = []
        var verifiedCopies: [String: Int] = [:]
        var grant: Grant?
        var pending: V2GitHubOAuthToken?
    }
    private let client: V2GitHubConnectionClient<Transport>
    private let clientID: String
    private let load: @Sendable (String) throws -> String
    private let save: @Sendable (String, String) throws -> Void
    private let stateKey = "github-schedule.credentials.v1"
    private var refreshing: (UUID, Task<String, Error>)?
    private var polling: (UUID, Task<V2GitHubAuthorizationResult, Error>)?

    public init(clientID: String, transport: Transport, load: @escaping @Sendable (String) throws -> String,
                save: @escaping @Sendable (String, String) throws -> Void) {
        self.clientID = clientID; self.client = .init(transport: transport); self.load = load; self.save = save
    }
    public static func repositoryKey(_ location: V2GitHubScheduleLocation) -> String {
        "github-schedule.\(location.owner.lowercased())/\(location.repository.lowercased())"
    }
    private func read() throws -> State {
        let text = try load(stateKey)
        return text.isEmpty ? State() : try JSONDecoder().decode(State.self, from: Data(text.utf8))
    }
    private func write(_ state: State) throws {
        try save(String(decoding: JSONEncoder().encode(state), as: UTF8.self), stateKey)
    }
    public func verifiedAccount() throws -> V2GitHubAccount? { try read().session?.account }
    public func resumeReceivedAuthorization() async throws -> V2GitHubAccount? {
        guard let pending = try read().pending else { return nil }
        return try await accept(pending)
    }
    private func fingerprint(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func accept(_ token: V2GitHubOAuthToken) async throws -> V2GitHubAccount {
        try Task.checkCancellation()
        var state = try read(); state.pending = token; try write(state)
        let identity: V2GitHubAccount
        do { identity = try await client.account(token: token.accessToken) }
        catch V2GitHubScheduleError.unauthorized {
            state = try read()
            if state.pending == token { state.pending = nil; state.grant = nil; try write(state) }
            throw V2GitHubCredentialError.authorizationRequired
        }
        try Task.checkCancellation()
        state = try read()
        guard state.pending == token else { throw CancellationError() }
        state.session = .init(account: identity, token: token); state.pending = nil; state.grant = nil
        state.verifiedCopies[fingerprint(token.accessToken)] = identity.id
        try write(state)
        return identity
    }

    public func restore(now: Date = Date()) async throws -> V2GitHubAccount? {
        let state = try read()
        if let pending = state.pending { return try await accept(pending) }
        if state.session != nil {
            let token = try await currentCredential(now: now)
            do { return try await client.account(token: token) }
            catch V2GitHubScheduleError.unauthorized {
                let renewed = try await currentCredential(now: now, forceRefresh: true)
                return try await client.account(token: renewed)
            }
        }
        let legacy = try load("github-schedule.oauth")
        return legacy.isEmpty ? nil : try await accept(.init(accessToken: legacy))
    }

    public func bindOAuth(to location: V2GitHubScheduleLocation, expectedAccountID: Int? = nil) throws {
        var state = try read()
        guard let session = state.session else { throw V2GitHubCredentialError.authorizationRequired }
        guard expectedAccountID == nil || session.account.id == expectedAccountID else { throw V2GitHubCredentialError.accountMismatch }
        _ = try V2GitHubScheduleClient(location: location, token: session.token.accessToken, transport: V2GitHubConnectionTransport()).makeReadRequest()
        let key = Self.repositoryKey(location)
        state.bindings[key] = session.account.id; state.manual.remove(key)
        try write(state)
    }
    public func saveManual(_ token: String, for location: V2GitHubScheduleLocation) throws {
        let key = Self.repositoryKey(location)
        try save(token, key)
        var state = try read(); state.bindings.removeValue(forKey: key); state.manual.insert(key)
        try write(state)
    }
    public func credential(for location: V2GitHubScheduleLocation, now: Date = Date()) async throws -> String {
        let key = Self.repositoryKey(location)
        var state = try read()
        if state.bindings[key] == nil {
            let raw = try load(key)
            if !state.manual.contains(key), !raw.isEmpty, let identity = state.verifiedCopies[fingerprint(raw)] {
                state.bindings[key] = identity; try write(state)
            } else {
                guard !raw.isEmpty else { throw V2GitHubScheduleError.missingCredential }
                return raw
            }
        }
        guard state.bindings[key] == state.session?.account.id else { throw V2GitHubCredentialError.accountMismatch }
        let token = try await currentCredential(now: now)
        let latest = try read()
        guard latest.bindings[key] == latest.session?.account.id else { throw V2GitHubCredentialError.accountMismatch }
        return token
    }

    public func recoverCredential(for location: V2GitHubScheduleLocation, rejected: String, now: Date = Date()) async throws -> String {
        let latest = try await credential(for: location, now: now)
        if latest != rejected { return latest }
        guard try read().bindings[Self.repositoryKey(location)] != nil else { throw V2GitHubScheduleError.unauthorized }
        _ = try await currentCredential(now: now, forceRefresh: true)
        return try await credential(for: location, now: now)
    }

    public func currentCredential(now: Date = Date(), forceRefresh: Bool = false) async throws -> String {
        guard let session = try read().session else { throw V2GitHubCredentialError.authorizationRequired }
        guard forceRefresh || session.token.expiresAt.map({ $0 <= now.addingTimeInterval(60) }) == true else {
            return session.token.accessToken
        }
        if let refreshing { return try await refreshing.1.value }
        guard let refresh = session.token.refreshToken, !refresh.isEmpty,
              session.token.refreshExpiresAt.map({ $0 > now }) ?? true else { throw V2GitHubCredentialError.authorizationRequired }
        let id = UUID()
        let task = Task<String, Error> {
            let token = try await self.client.refresh(clientID: self.clientID, refreshToken: refresh, now: now)
            var state = try self.read()
            // A later login wins over an in-flight refresh of an old session.
            guard state.session == session else { throw CancellationError() }
            state.session?.token = token; try self.write(state)
            return token.accessToken
        }
        refreshing = (id, task)
        defer { if refreshing?.0 == id { refreshing = nil } }
        return try await task.value
    }

    public func pendingAuthorization(now: Date = Date()) throws -> V2GitHubDeviceAuthorization? {
        guard let grant = try read().grant, grant.expiresAt > now else { return nil }
        return grant.value
    }
    public func beginAuthorization(now: Date = Date()) async throws -> V2GitHubDeviceAuthorization {
        if let grant = try pendingAuthorization(now: now) { return grant }
        let grant = try await client.beginAuthorization(clientID: clientID)
        try Task.checkCancellation()
        var state = try read(); state.grant = .init(value: grant, expiresAt: now.addingTimeInterval(TimeInterval(grant.expires_in)))
        try write(state)
        return grant
    }
    public func pollAuthorization(now: Date = Date()) async throws -> V2GitHubAuthorizationResult {
        if let polling { return try await polling.1.value }
        // Closing a view must not discard a token GitHub has already issued.
        // Explicit cancellation clears the grant, so a late response cannot be accepted.
        let id = UUID()
        let task = Task { try await self.receiveAuthorization(now: now) }
        polling = (id, task)
        defer { if polling?.0 == id { polling = nil } }
        return try await task.value
    }
    private func receiveAuthorization(now: Date) async throws -> V2GitHubAuthorizationResult {
        if let pending = try read().pending {
            _ = try await accept(pending)
            return .authorized(pending)
        }
        guard let grant = try pendingAuthorization(now: now) else { throw V2GitHubCredentialError.authorizationRequired }
        let result: V2GitHubAuthorizationResult
        do { result = try await client.poll(clientID: clientID, deviceCode: grant.device_code, now: now) }
        catch V2GitHubCredentialError.authorizationRequired { try cancelAuthorization(); throw V2GitHubCredentialError.authorizationRequired }
        guard try pendingAuthorization(now: now) == grant else { throw CancellationError() }
        if case let .authorized(token) = result { _ = try await accept(token) }
        return result
    }
    public func cancelAuthorization() throws {
        var state = try read(); state.grant = nil; state.pending = nil; try write(state)
    }
}

/// Retry a rejected request once after renewal. A 403 never triggers authorization.
public struct V2GitHubAuthenticatedTransport<Transport: V2PlanningHTTPTransport>: V2PlanningHTTPTransport {
    private let transport: Transport
    private let credentials: V2GitHubCredentialSession<Transport>
    private let location: V2GitHubScheduleLocation
    public init(transport: Transport, credentials: V2GitHubCredentialSession<Transport>, location: V2GitHubScheduleLocation) {
        self.transport = transport; self.credentials = credentials; self.location = location
    }
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.url?.scheme == "https", request.url?.host == "api.github.com" else { throw V2GitHubScheduleError.invalidLocation }
        var request = request
        let token = try await credentials.credential(for: location)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let first = try await transport.data(for: request)
        guard first.1.statusCode == 401 else { return first }
        let renewed = try await credentials.recoverCredential(for: location, rejected: token)
        try Task.checkCancellation()
        request.setValue("Bearer \(renewed)", forHTTPHeaderField: "Authorization")
        return try await transport.data(for: request)
    }
}
