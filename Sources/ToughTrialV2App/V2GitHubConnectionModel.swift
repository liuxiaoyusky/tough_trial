import Foundation
import SwiftUI
import ToughTrialV2Core

@MainActor
enum V2GitHubCredentials {
    static var clientID: String {
        (Bundle.main.object(forInfoDictionaryKey: "ToughTrialGitHubClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static let shared = V2GitHubCredentialSession(clientID: clientID, transport: V2GitHubConnectionTransport(),
        load: { try V2AIProviderKeychain.load(account: $0) },
        save: { try V2AIProviderKeychain.save($0, account: $1) })
}

@MainActor
final class V2GitHubConnectionModel: ObservableObject {
    @Published private(set) var account: V2GitHubAccount?
    @Published private(set) var repositories: [V2GitHubRepository] = []
    @Published private(set) var authorization: V2GitHubDeviceAuthorization?
    @Published private(set) var busy = false
    @Published private(set) var hasMore = false
    @Published var issue: String?
    @Published var selection: V2GitHubRepository?
    private let client = V2GitHubConnectionClient(transport: V2GitHubConnectionTransport())
    private let credentials = V2GitHubCredentials.shared
    private var page = 0
    private var job: Task<Void, Never>?
    private var jobID: UUID?
    var configured: Bool { !V2GitHubCredentials.clientID.isEmpty && !V2GitHubCredentials.clientID.contains("$(") }

    init() {
        #if DEBUG
        if V2GitHubFlowUITestFixture.mode != nil {
            account = V2GitHubFlowUITestFixture.account
            repositories = V2GitHubFlowUITestFixture.repositories
        }
        #endif
    }

    func restore(current: V2GitHubScheduleLocation?, loadRepositories: Bool = true) {
        #if DEBUG
        if V2GitHubFlowUITestFixture.mode != nil { return }
        #endif
        run {
            if let grant = try await self.credentials.pendingAuthorization() {
                try await self.waitForAuthorization(grant)
            } else {
                self.account = try await self.credentials.restore()
            }
            if self.account != nil {
                // Migrate only a matching, verified legacy OAuth copy. Manual tokens stay independent.
                if let current { _ = try await self.credentials.credential(for: current) }
                if loadRepositories { try await self.loadPage(reset: true) }
            }
        }
    }

    func authorize(loadRepositories: Bool = true) {
        guard configured else { return }
        run {
            if self.account == nil, try await self.credentials.pendingAuthorization() == nil {
                do {
                    if let restored = try await self.credentials.restore() {
                        self.account = restored
                        if loadRepositories { try await self.loadPage(reset: true) }
                        return
                    }
                } catch V2GitHubCredentialError.authorizationRequired { }
                catch V2GitHubScheduleError.unauthorized { }
            }
            // Recover a received token before requesting another grant.
            if let recovered = try await self.credentials.resumeReceivedAuthorization() {
                self.account = recovered; self.authorization = nil
            } else {
                let grant = try await self.credentials.beginAuthorization()
                try await self.waitForAuthorization(grant)
            }
            if loadRepositories { try await self.loadPage(reset: true) }
        }
    }

    private func waitForAuthorization(_ grant: V2GitHubDeviceAuthorization) async throws {
        authorization = grant
        var interval = grant.interval
        while try await credentials.pendingAuthorization() != nil {
            try await Task.sleep(for: .seconds(interval))
            do {
                let result = try await credentials.pollAuthorization()
                try Task.checkCancellation()
                switch result {
                case .pending: continue
                case let .slowDown(seconds): interval = max(interval + 5, seconds)
                case .authorized:
                    account = try await credentials.verifiedAccount(); authorization = nil
                    selection = nil; repositories = []; page = 0; hasMore = false
                    return
                }
            } catch let error as URLError where error.code != .cancelled {
                issue = "连接暂时中断，正在继续等待原授权，无需重新输入验证码。"
            }
        }
        authorization = nil
        throw V2GitHubCredentialError.authorizationRequired
    }

    func suspend() { job?.cancel(); job = nil; jobID = nil; busy = false }
    func cancel() {
        suspend()
        authorization = nil
        run { try await self.credentials.cancelAuthorization() }
    }
    func refresh() {
        #if DEBUG
        if V2GitHubFlowUITestFixture.mode != nil { repositories = V2GitHubFlowUITestFixture.repositories; return }
        #endif
        run { try await self.loadPage(reset: true) }
    }
    func loadMore() { run { try await self.loadPage(reset: false) } }
    func create(name: String) {
        run {
            let token = try await self.credentials.currentCredential()
            let repo = try await self.client.createPrivateRepository(name: name.trimmingCharacters(in: .whitespacesAndNewlines), token: token)
            self.repositories.removeAll { $0.id == repo.id }
            self.repositories.insert(repo, at: 0)
            self.selection = repo
        }
    }

    private func loadPage(reset: Bool) async throws {
        let next = reset ? 1 : page + 1
        let token = try await credentials.currentCredential()
        let values = try await client.repositories(token: token, page: next)
        if reset { repositories = []; selection = nil }
        for value in values where value.canSync && !repositories.contains(where: { $0.id == value.id }) {
            repositories.append(value)
        }
        page = next; hasMore = values.count == 100; issue = nil
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let id = UUID(); jobID = id
        busy = true; issue = nil
        job = Task {
            defer { if self.jobID == id { self.busy = false; self.job = nil; self.jobID = nil } }
            do { try await action() }
            catch is CancellationError { }
            catch let error as URLError where error.code == .cancelled { }
            catch { if self.jobID == id { self.issue = error.localizedDescription } }
        }
    }
}

struct V2GitHubConnectionSection: View {
    @ObservedObject var model: V2GitHubConnectionModel
    let current: V2GitHubScheduleLocation?
    @Environment(\.openURL) private var openURL
    @State private var search = ""
    @FocusState private var repositorySearchFocused: Bool
    @State private var newName = "ToughTrial-Data"
    @State private var confirmingCreation = false

    var body: some View {
        Section("连接 GitHub") {
            Text("两台设备选择相同仓库、分支和文件，即可同步任务与日程。其他资料和附件仍留在本机。")
            if let current {
                Label("\(current.owner)/\(current.repository)", systemImage: "link")
                Text("分支：\(current.branch) · 文件：\(current.path)").font(.footnote)
                Button("复制同步位置") { V2Platform.copy("\(current.owner)/\(current.repository)\n\(current.branch)\n\(current.path)") }
            }
            if let account = model.account { Text("已授权：\(account.login)") }
            Text("网页授权会申请 GitHub 的 repo 权限，可访问该账号获准的私有仓库；本 App 只向你选定的日程文件同步。若希望单库授权，可使用下方高级设置。")
                .font(.footnote).foregroundStyle(.secondary)
            Button(model.account == nil ? "连接 GitHub 网页授权" : "重新授权 / 更换账号") { model.authorize() }
                .disabled(model.busy || !model.configured)
                .accessibilityIdentifier("schedule.github.authorize")
            if !model.configured {
                Text("此版本的 GitHub 网页授权尚未配置完成。已有同步仍可使用，高级设置也可连接。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let grant = model.authorization {
                Text(grant.user_code).font(.title2.monospaced()).textSelection(.enabled)
                Button("复制验证码并打开 GitHub") {
                    V2Platform.copy(grant.user_code)
                    openURL(URL(string: "https://github.com/login/device")!)
                }.accessibilityIdentifier("schedule.github.openAuthorization")
                Text("在网页粘贴验证码并确认授权，然后返回此处。关闭此页面后，等待进度会保留；重新打开可继续。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if model.busy {
                ProgressView(model.authorization == nil ? "正在连接 GitHub…" : "等待网页授权…")
                Button("取消") { model.cancel() }
            }
            if let issue = model.issue { Text(issue).foregroundStyle(.red) }
        }
        .onChange(of: model.authorization?.user_code) { _, code in
            if let code {
                V2Platform.copy(code)
                openURL(URL(string: "https://github.com/login/device")!)
            }
        }
        if model.account != nil {
            Section("选择已有私有仓库") {
                TextField("搜索已加载仓库", text: $search).autocorrectionDisabled().v2Autocapitalization(.never)
                    .accessibilityIdentifier("schedule.github.repoSearch")
                    .focused($repositorySearchFocused)
                    .submitLabel(.search)
                    .onSubmit { repositorySearchFocused = false }
                ForEach(model.repositories.filter { search.isEmpty || $0.full_name.localizedCaseInsensitiveContains(search) }) { repo in
                    Button {
                        repositorySearchFocused = false
                        #if DEBUG
                        V2GitHubFlowUITestFixture.record("repo-tapped-" + String(repo.id))
                        #endif
                        model.selection = repo
                    } label: {
                        HStack {
                            Image(systemName: model.selection?.id == repo.id ? "checkmark.circle.fill" : "circle")
                            Text(repo.full_name)
                            if repo.full_name.lowercased() == current.map({ "\($0.owner)/\($0.repository)".lowercased() }) { Text("当前同步库").font(.caption) }
                        }
                    }.disabled(model.busy)
                        .accessibilityIdentifier("schedule.github.repo.\(repo.id)")
                        .accessibilityAddTraits(model.selection?.id == repo.id ? .isSelected : [])
                }
                if model.repositories.isEmpty { Text("没有已加载的可写私有仓库，可以新建，或检查 GitHub 权限。") }
                Button("刷新仓库列表") { model.refresh() }.disabled(model.busy)
                if model.hasMore { Button("加载更多仓库") { model.loadMore() }.disabled(model.busy) }
            }
            Section("新建私有仓库") {
                TextField("仓库名称", text: $newName).autocorrectionDisabled().v2Autocapitalization(.never)
                Text("如果另一台设备已经连接，请在上方选择同一个库，不必再建一个。新库归当前 GitHub 个人账号。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("创建私有仓库") { confirmingCreation = true }.disabled(model.busy || newName.isEmpty)
                    .confirmationDialog("创建私有仓库 \(newName)？", isPresented: $confirmingCreation, titleVisibility: .visible) {
                        Button("创建私有仓库") { model.create(name: newName) }
                        Button("取消", role: .cancel) { }
                    } message: { Text("仅初始化仓库；下一步确认连接后才同步日程。如果创建结果不明，请刷新列表确认，避免重复创建。") }
            }
        }
    }
}
