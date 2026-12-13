import SwiftUI
import ToughTrialV2Core

/// Read-only discovery across the account. No binding changes until the user connects.
@MainActor
final class V2GitHubSimpleSetupModel: ObservableObject {
    struct Target: Identifiable, Equatable {
        let repository: V2GitHubRepository
        let schedule: V2GitHubScheduleDiscoveredSchedule?
        var id: String { schedule?.id ?? "new-\(repository.id)" }
        var location: V2GitHubScheduleLocation { schedule?.location ?? repository.location }
    }
    typealias Repositories = @MainActor (Int) async throws -> [V2GitHubRepository]
    typealias Discover = V2GitHubSyncFlowModel.DiscoverAction
    @Published private(set) var targets: [Target] = []
    @Published private(set) var busy = false
    @Published private(set) var complete = false
    @Published private(set) var creating = false
    @Published private(set) var defaultStorageUnavailable = false
    @Published private(set) var issue: String?
    @Published private(set) var checkedCount = 0
    @Published private(set) var creationUncertain = false
    @Published var selection: Target?
    private let repositories: Repositories
    private let discover: Discover
    private let create: @MainActor () async throws -> V2GitHubRepository
    private var reusableRepository: V2GitHubRepository?
    private var job: Task<Void, Never>?
    private var generation = UUID()
    private var loadedAccount: String?

    init(repositories: Repositories? = nil, discover: Discover? = nil,
         create: (@MainActor () async throws -> V2GitHubRepository)? = nil) {
        let client = V2GitHubConnectionClient(transport: V2GitHubConnectionTransport())
        self.repositories = repositories ?? { page in
            try await client.repositories(token: V2GitHubCredentials.shared.currentCredential(), page: page)
        }
        self.discover = discover ?? { location, continuation in
            try await V2GitHubScheduleDiscoveryClient(transport: V2GitHubConnectionTransport())
                .discover(location: location, token: V2GitHubCredentials.shared.currentCredential(), continuing: continuation)
        }
        self.create = create ?? {
            try await client.createPrivateRepository(name: "ToughTrial-Data", token: V2GitHubCredentials.shared.currentCredential())
        }
    }

    func start(account: String, force: Bool = false) {
        guard !busy, force || loadedAccount != account else { return }
        cancel()
        loadedAccount = account
        targets = []; selection = nil; complete = false; checkedCount = 0; reusableRepository = nil; issue = nil
        defaultStorageUnavailable = false
        busy = true
        let id = generation
        job = Task { @MainActor in
            defer { if self.generation == id { self.busy = false; self.job = nil } }
            do {
                var page = 1
                var seen = Set<Int>()
                while true {
                    let values = try await self.repositories(page)
                    try Task.checkCancellation()
                    guard self.generation == id else { return }
                    if values.contains(where: {
                        $0.full_name.caseInsensitiveCompare(account + "/ToughTrial-Data") == .orderedSame && !$0.canSync
                    }) { self.defaultStorageUnavailable = true }
                    for repo in values where repo.canSync && seen.insert(repo.id).inserted {
                        if repo.full_name.caseInsensitiveCompare(account + "/ToughTrial-Data") == .orderedSame {
                            self.reusableRepository = repo
                        }
                        var result: V2GitHubScheduleDiscovery?
                        repeat {
                            result = try await self.discover(repo.location, result)
                            try Task.checkCancellation()
                            guard self.generation == id else { return }
                        } while result?.hasMore == true
                        guard let result, result.isComplete else { throw V2GitHubScheduleError.invalidResponse }
                        self.targets += result.candidates.map { Target(repository: repo, schedule: $0) }
                        self.checkedCount += 1
                    }
                    if values.count < 100 { break }
                    page += 1
                }
                self.complete = true; self.creationUncertain = false
                if self.targets.count == 1 { self.selection = self.targets[0] }
            } catch is CancellationError { }
            catch { if self.generation == id { self.issue = "查找暂时未完成，已有任务没有改动。请重试，或在高级设置中选择。" } }
        }
    }

    func select(_ target: Target) {
        guard complete, !busy, targets.contains(target) else { return }
        selection = target
    }

    func createStorage() {
        guard complete, targets.isEmpty, !busy, !creationUncertain, !defaultStorageUnavailable else { return }
        busy = true; creating = true; issue = nil
        let id = generation
        job = Task { @MainActor in
            defer { if self.generation == id { self.busy = false; self.creating = false; self.job = nil } }
            do {
                let repository: V2GitHubRepository
                if let existing = self.reusableRepository { repository = existing }
                else { repository = try await self.create() }
                try Task.checkCancellation()
                guard self.generation == id else { return }
                self.selection = Target(repository: repository, schedule: nil)
            } catch {
                guard self.generation == id else { return }
                self.creationUncertain = true
                self.issue = "尚未确认同步空间是否准备完成。请先重新查找，避免重复创建；本机任务没有改动。"
            }
        }
    }

    func cancel() {
        if creating { creationUncertain = true }
        job?.cancel(); job = nil; generation = UUID(); busy = false; creating = false
        // Remember this account's attempt so returning from confirmation does not reopen it.
        targets = []; complete = false; selection = nil; issue = nil
    }
}

struct V2GitHubSimpleSetupSection: View {
    @ObservedObject var connection: V2GitHubConnectionModel
    @ObservedObject var model: V2GitHubSimpleSetupModel
    let current: V2GitHubScheduleLocation?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Label(current == nil ? "让手机和 Mac 使用同一份日程" : "你的日程已连接", systemImage: "arrow.triangle.2.circlepath.icloud")
                .font(.headline)
            Text("同步任务、成长树和执行记录。随手记原文与附件可在同步面板中单独开启。")
                .font(.footnote).foregroundStyle(.secondary)
            if let account = connection.account { Text("GitHub · \(account.login)").font(.subheadline) }
            if connection.account == nil {
                Text("授权会允许访问你获准使用的 GitHub 私有仓库；任务只同步到你确认的日程。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("开启同步") { connection.authorize(loadRepositories: false) }
                    .disabled(connection.busy || !connection.configured)
                    .accessibilityIdentifier("schedule.github.simple.start")
                if !connection.configured { Text("此版本尚未配置网页授权，可使用高级设置连接。").font(.footnote) }
            } else if current != nil {
                Text("使用 App 时自动同步；离线编辑也会保留，恢复连接后继续。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("更换日程") { model.start(account: connection.account!.login, force: true) }
                    .disabled(model.busy || connection.busy)
                    .accessibilityIdentifier("schedule.github.simple.change")
            }
            if let grant = connection.authorization {
                Text(grant.user_code).font(.title2.monospaced()).textSelection(.enabled)
                Button("复制验证码并打开 GitHub") {
                    V2Platform.copy(grant.user_code); openURL(URL(string: "https://github.com/login/device")!)
                }.accessibilityIdentifier("schedule.github.openAuthorization")
                Text("在网页确认授权后，返回这里即可继续。").font(.footnote).foregroundStyle(.secondary)
            }
            if connection.busy { ProgressView(connection.authorization == nil ? "正在连接…" : "等待你在网页授权…") }
            if model.busy {
                ProgressView("正在寻找你的日程…已检查 \(model.checkedCount) 个位置")
                    .accessibilityIdentifier("schedule.github.simple.progress")
            }
            if connection.busy || model.busy {
                Button("取消") { connection.cancel(); model.cancel() }
                    .disabled(model.creating)
                    .accessibilityIdentifier("schedule.github.simple.cancel")
            }
            if let issue = model.issue ?? connection.issue {
                Text(issue).foregroundStyle(V2Theme.orange).accessibilityIdentifier("schedule.github.simple.error")
            }
            if let account = connection.account, !model.busy,
               model.issue != nil || model.creationUncertain || model.defaultStorageUnavailable || (!model.complete && current == nil) {
                Button("重新查找") { model.start(account: account.login, force: true) }
                    .disabled(model.busy).accessibilityIdentifier("schedule.github.simple.retry")
            }
            if model.complete && !model.busy && model.targets.count > 1 {
                Text("找到了多份日程，请选择你要继续使用的一份。").font(.subheadline)
                ForEach(model.targets) { target in
                    Button { model.select(target) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(target.repository.full_name)
                            if let file = target.schedule {
                                Text(file.location.path).font(.caption).foregroundStyle(.secondary)
                                Text("\(file.taskCount) 项任务 · 未完成 \(file.unfinishedCount) · 已完成 \(file.completedCount)")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }.accessibilityIdentifier("schedule.github.simple.target.\(target.id)")
                }
            }
            if model.complete && model.targets.isEmpty && model.defaultStorageUnavailable {
                Text("已有的专用同步空间目前无法写入。请在高级设置选择其他位置，或到 GitHub 恢复它的写入权限后重新查找。")
                    .font(.subheadline).foregroundStyle(V2Theme.orange)
            }
            if model.complete && !model.busy && model.targets.isEmpty && !model.creationUncertain && !model.defaultStorageUnavailable {
                Text("没有找到已有日程。将为你准备专用的 GitHub 私有存储空间，下一步确认后同步本机任务。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("准备我的同步空间") { model.createStorage() }
                    .accessibilityIdentifier("schedule.github.simple.create")
            }
        }
        .onChange(of: connection.authorization?.user_code) { _, code in
            if let code { V2Platform.copy(code); openURL(URL(string: "https://github.com/login/device")!) }
        }
        .onChange(of: connection.account?.login) { _, login in
            model.cancel()
            if let login, current == nil { model.start(account: login, force: true) }
        }
        .onAppear { if let account = connection.account, current == nil { model.start(account: account.login) } }
    }
}
