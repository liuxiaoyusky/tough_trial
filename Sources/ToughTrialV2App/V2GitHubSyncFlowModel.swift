import Foundation
import SwiftUI
import ToughTrialV2Core

@MainActor
final class V2GitHubSyncFlowModel: ObservableObject {
    enum Phase: Equatable {
        case files
        case confirmation
        case working
        case merge
        case result
    }

    struct ResultSummary: Equatable {
        enum Outcome: Equatable {
            case synced
            case mergedButUploadPending
            case mergeCancelled
            case conflict
        }

        var importedTaskCount: Int
        var activeTaskCount: Int
        var location: V2GitHubScheduleLocation
        var outcome: Outcome
    }

    private struct ValidatedFile {
        var location: V2GitHubScheduleLocation
        var revision: V2GitHubScheduleRevision?
        var document: V2ScheduleDocument?
    }

    typealias DiscoverAction = @MainActor (V2GitHubScheduleLocation, V2GitHubScheduleDiscovery?) async throws -> V2GitHubScheduleDiscovery
    typealias ReadAction = @MainActor (V2GitHubScheduleLocation) async throws -> V2GitHubScheduleRevision
    typealias ConfigureAction = @MainActor (V2GitHubScheduleLocation) async throws -> Void
    typealias SyncAction = @MainActor () async throws -> Void
    typealias AccountAction = @MainActor () async throws -> String?

    @Published private(set) var phase: Phase = .files
    @Published private(set) var discovery: V2GitHubScheduleDiscovery?
    @Published private(set) var selectedCandidateID: String?
    @Published private(set) var isDiscovering = false
    @Published private(set) var isConnecting = false
    @Published private(set) var mutationStarted = false
    @Published private(set) var issue: String?
    @Published private(set) var result: ResultSummary?
    @Published private(set) var mergeChoices: [String: V2ScheduleConflictResolution.Choice] = [:]
    @Published private(set) var accountName: String?
    @Published private(set) var confirmationTaskCount = 0
    @Published private(set) var confirmationUnfinishedCount = 0
    @Published private(set) var confirmationCompletedCount = 0
    @Published private(set) var confirmationIsNewFile = false
    @Published private(set) var simplePresentation = false
    @Published private(set) var previewMerge: V2ScheduleInitialMerge?
    private var previewLocal: V2ScheduleDocument?
    private var previewSHA: String?
    @Published var branch: String
    @Published var manualPath = "schedule.md"
    @Published var newFilePath = "schedule.md"

    let repository: V2GitHubRepository
    let current: V2GitHubScheduleLocation?
    private let store: V2AppStore
    private let discoverAction: DiscoverAction
    private let readAction: ReadAction
    private let configureAction: ConfigureAction
    private let syncAction: SyncAction
    private let accountAction: AccountAction
    private var importedTaskIDs: Set<String> = []
    private var scannedBranch: String?
    private var activeLocation: V2GitHubScheduleLocation?
    private var confirmationSHA: String?
    private var bindingSaved = false
    private var accountTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?
    private var jobID: UUID?
    private var didStart = false

    var candidates: [V2GitHubScheduleDiscoveredSchedule] { discovery?.candidates ?? [] }
    var scanIsComplete: Bool { discovery?.isComplete == true }
    var canContinueSearch: Bool { discovery?.hasMore == true && discovery?.isComplete == false }
    var branchNeedsScan: Bool { branch.trimmingCharacters(in: .whitespacesAndNewlines) != scannedBranch }
    var noValidFilesFound: Bool { scanIsComplete && candidates.isEmpty }
    var selectedCandidate: V2GitHubScheduleDiscoveredSchedule? {
        candidates.first { $0.id == selectedCandidateID }
    }
    var confirmationLocation: V2GitHubScheduleLocation? { activeLocation }
    var initialMerge: V2ScheduleInitialMerge? { store.engine.snapshot.scheduleDocumentState?.github?.initialMerge }
    var canConfirmMerge: Bool {
        guard let proposal = initialMerge else { return false }
        return proposal.conflict.conflicts.allSatisfy { mergeChoices[$0.id] != nil }
    }
    var canDismiss: Bool { !(isConnecting && mutationStarted) }
    var isBusy: Bool { isDiscovering || isConnecting }
    var bindingIsSaved: Bool { bindingSaved }
    var syncRetryAvailable: Bool { bindingSaved && result?.outcome == .mergedButUploadPending }

    init(
        store: V2AppStore,
        repository: V2GitHubRepository,
        current: V2GitHubScheduleLocation?,
        expectedAccountID: Int? = nil,
        discover: DiscoverAction? = nil,
        read: ReadAction? = nil,
        configure: ConfigureAction? = nil,
        sync: SyncAction? = nil,
        account: AccountAction? = nil
    ) {
        self.store = store
        self.repository = repository
        self.current = current
        let repoLocation = repository.location
        let isCurrentRepository = current.map {
            $0.owner.caseInsensitiveCompare(repoLocation.owner) == .orderedSame
                && $0.repository.caseInsensitiveCompare(repoLocation.repository) == .orderedSame
        } ?? false
        branch = isCurrentRepository ? current!.branch : repository.default_branch

        let credentials = V2GitHubCredentials.shared
        discoverAction = discover ?? { location, continuation in
            let token = try await credentials.currentCredential()
            return try await V2GitHubScheduleDiscoveryClient(transport: V2GitHubConnectionTransport())
                .discover(location: location, token: token, continuing: continuation)
        }
        readAction = read ?? { location in
            let token = try await credentials.currentCredential()
            return try await V2GitHubScheduleClient(location: location, token: token,
                transport: V2GitHubConnectionTransport()).read()
        }
        configureAction = configure ?? { location in
            try await store.configureOAuthScheduleSync(location: location, expectedAccountID: expectedAccountID)
        }
        syncAction = sync ?? {
            guard store.canWrite else { throw FlowError.sync("本机任务只读，未能启动同步。") }
            guard !store.scheduleSyncBusy else { throw FlowError.sync("已有同步正在进行，请等待后重试。") }
            let previous = store.engine.snapshot.scheduleDocumentState?.github?.lastSyncedAt
            store.scheduleSyncError = nil
            await store.synchronizeConfiguredSchedule(automaticallyResolve: false)
            let github = store.engine.snapshot.scheduleDocumentState?.github
            if github?.initialMerge != nil || github?.conflict != nil { return }
            if let error = store.scheduleSyncError { throw FlowError.sync(error) }
            try Self.verifyCompletedSync(previous: previous, github: github)
        }
        accountAction = account ?? { try await credentials.verifiedAccount()?.login }
    }

    func beginIfNeeded() {
        guard !didStart else { return }
        didStart = true
        scanBranch()
        loadAccount()
    }

    func beginSimple(location: V2GitHubScheduleLocation, expectedSHA: String?) {
        guard !didStart else { return }
        didStart = true
        simplePresentation = true
        branch = location.branch
        scannedBranch = location.branch
        loadAccount()
        if let expectedSHA { prepareExistingFile(location, expectedSHA: expectedSHA) }
        else {
            runValidation {
                do {
                    _ = try await self.readAction(location)
                    throw FlowError.fileAlreadyExists(location.path)
                } catch V2GitHubScheduleError.notFound {
                    return ValidatedFile(location: location, revision: nil, document: nil)
                }
            }
        }
    }

    private func loadAccount() {
        accountTask = Task { @MainActor in
            do {
                let name = try await accountAction()
                guard !Task.isCancelled else { return }
                accountName = name
                if name == nil { issue = "无法确认 GitHub 账号，请返回仓库列表重新授权。" }
            } catch {
                guard !Task.isCancelled else { return }
                issue = "无法确认 GitHub 账号，请返回仓库列表重新授权。"
            }
        }
    }

    func selectCandidate(_ id: String) {
        guard scanIsComplete, !branchNeedsScan, let candidate = candidates.first(where: { $0.id == id }) else { return }
        selectedCandidateID = candidate.id
        activeLocation = candidate.location
        issue = nil
    }

    func scanBranch() {
        guard !isConnecting else { return }
        let normalized = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.rangeOfCharacter(from: .controlCharacters) == nil else {
            issue = "请填写有效的分支名称。"
            return
        }
        branch = normalized
        scannedBranch = normalized
        selectedCandidateID = nil
        activeLocation = nil
        confirmationSHA = nil
        confirmationIsNewFile = false
        phase = .files
        startDiscovery(continuing: nil, clearPrevious: true)
    }

    func continueSearch() {
        guard !isBusy, canContinueSearch, let discovery else { return }
        startDiscovery(continuing: discovery, clearPrevious: false)
    }

    func retrySearch() {
        guard !isConnecting else { return }
        if canContinueSearch, let discovery {
            startDiscovery(continuing: discovery, clearPrevious: false)
        } else {
            startDiscovery(continuing: nil, clearPrevious: true)
        }
    }

    func reviewSelectedCandidate() {
        guard scanIsComplete, let candidate = selectedCandidate else { return }
        prepareExistingFile(candidate.location, expectedSHA: candidate.sha)
    }

    func reviewManualPath() {
        guard !branchNeedsScan else { return }
        let path = normalizedPath(manualPath)
        guard isMarkdownPath(path) else { issue = "请输入有效的 Markdown 日程路径。"; return }
        let location = makeLocation(path: path)
        runValidation {
            let revision = try await self.readAction(location)
            let document = try V2ScheduleMarkdown.decode(revision.content)
            try V2ScheduleMarkdown.validate(document)
            return ValidatedFile(location: location, revision: revision, document: document)
        }
    }

    func reviewNewFile() {
        guard noValidFilesFound, !branchNeedsScan else { return }
        let path = normalizedPath(newFilePath)
        guard isMarkdownPath(path) else { issue = "请输入有效的 Markdown 日程路径。"; return }
        let location = makeLocation(path: path)
        runValidation {
            do {
                _ = try await self.readAction(location)
                throw FlowError.fileAlreadyExists(path)
            } catch V2GitHubScheduleError.notFound {
                return ValidatedFile(location: location, revision: nil, document: nil)
            }
        }
    }

    func returnToFiles() {
        guard !mutationStarted, phase == .confirmation else { return }
        phase = .files
        activeLocation = nil
        confirmationSHA = nil
        confirmationIsNewFile = false
        issue = nil
    }

    func connectAndSync() {
        guard !isConnecting, !branchNeedsScan, phase == .confirmation, let location = activeLocation,
              location.branch == branch.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        guard accountName != nil else { issue = "请先确认 GitHub 授权账号。"; return }
        isConnecting = true
        phase = .working
        issue = nil
        let id = UUID()
        jobID = id
        connectTask?.cancel()
        connectTask = Task { @MainActor in
            defer {
                if self.jobID == id {
                    self.jobID = nil
                    self.connectTask = nil
                    self.isConnecting = false
                }
            }
            do {
                if !self.bindingSaved {
                    guard self.store.canWrite else { throw FlowError.sync("本机任务只读，未保存连接。") }
                    guard !self.store.scheduleSyncBusy else { throw FlowError.sync("已有同步正在进行，请稍后重试。") }
                    try await self.revalidateConfirmation(location)
                    guard try await self.accountAction() == self.accountName else {
                        throw FlowError.sync("GitHub 账号已变化，请返回后重新查找日程。")
                    }
                    try Task.checkCancellation()
                    self.mutationStarted = true
                    try await self.configureAction(location)
                    self.bindingSaved = true
                }
                try Task.checkCancellation()
                try await self.performSync()
                if self.store.engine.snapshot.scheduleDocumentState?.github?.initialMerge != nil {
                    if let proposal = self.initialMerge, self.canApplySimplePreview(proposal) {
                        let before = Set(self.store.engine.snapshot.tasks.map(\.id))
                        try self.store.engine.confirmInitialScheduleMerge(id: proposal.id, resolutions: [])
                        self.importedTaskIDs.formUnion(Set(self.store.engine.snapshot.tasks.map(\.id)).subtracting(before))
                        self.store.refreshAfterScheduleFileChange()
                        do { try await self.performSync() }
                        catch {
                            self.finish(outcome: .mergedButUploadPending, location: location)
                            self.issue = "任务已合并保存在本机，上传尚未完成，可稍后重试。"
                            return
                        }
                    } else {
                        self.phase = .merge
                        self.mergeChoices = [:]
                        return
                    }
                }
                if self.store.engine.snapshot.scheduleDocumentState?.github?.conflict != nil {
                    self.finish(outcome: .conflict, location: location)
                    self.issue = "发现需要处理的同步冲突，双方任务都已保留。请返回同步设置查看冲突后再试。"
                    return
                }
                self.finish(outcome: .synced, location: location)
            } catch is CancellationError {
                self.phase = .confirmation
            } catch {
                self.phase = self.bindingSaved ? .confirmation : .confirmation
                self.issue = error.localizedDescription
                if !self.bindingSaved { self.mutationStarted = false }
            }
        }
    }

    func cancelBeforeWrite() {
        guard !mutationStarted else { return }
        accountTask?.cancel()
        accountTask = nil
        discoveryTask?.cancel()
        connectTask?.cancel()
        jobID = nil
        discoveryTask = nil
        connectTask = nil
        isDiscovering = false
        isConnecting = false
    }

    func setMergeChoice(_ choice: V2ScheduleConflictResolution.Choice, for conflictID: String) {
        mergeChoices[conflictID] = choice
    }

    func allowedMergeChoices(for conflict: V2ScheduleConflict) -> [V2ScheduleConflictResolution.Choice] {
        guard let proposal = initialMerge else { return [] }
        return V2ScheduleConflictResolver.allowedChoices(for: conflict, in: proposal.conflict)
            .filter { $0 != .mergeText && !($0 == .base && conflict.base == .null) }
    }

    func confirmMerge() {
        guard canConfirmMerge, !isConnecting, let proposal = initialMerge else { return }
        guard store.canWrite else { issue = "本机任务只读，未能确认合并。"; return }
        isConnecting = true
        phase = .working
        issue = nil
        let id = UUID()
        jobID = id
        connectTask = Task { @MainActor in
            defer {
                if self.jobID == id {
                    self.jobID = nil
                    self.connectTask = nil
                    self.isConnecting = false
                }
            }
            let resolutions = proposal.conflict.conflicts.compactMap { conflict in
                self.mergeChoices[conflict.id].map { V2ScheduleConflictResolution(id: conflict.id, choice: $0) }
            }
            do {
                let before = Set(self.store.engine.snapshot.tasks.map(\.id))
                try self.store.engine.confirmInitialScheduleMerge(id: proposal.id, resolutions: resolutions)
                self.importedTaskIDs.formUnion(Set(self.store.engine.snapshot.tasks.map(\.id)).subtracting(before))
                self.store.refreshAfterScheduleFileChange()
                guard let location = self.activeLocation else { throw FlowError.noLocation }
                do {
                    try await self.performSync()
                    if self.store.engine.snapshot.scheduleDocumentState?.github?.conflict != nil {
                        self.finish(outcome: .conflict, location: location)
                        self.issue = "本机合并已保存，但同步发现后续冲突；双方内容均已保留。"
                    } else {
                        self.finish(outcome: .synced, location: location)
                    }
                } catch {
                    self.finish(outcome: .mergedButUploadPending, location: location)
                    self.issue = "合并已保存在本机，上传尚未完成：\(error.localizedDescription)"
                }
            } catch {
                self.phase = .merge
                self.issue = error.localizedDescription
            }
        }
    }

    func cancelMerge() {
        guard !isConnecting, let proposal = initialMerge else { return }
        guard let location = activeLocation else { issue = FlowError.noLocation.localizedDescription; return }
        do {
            try store.engine.cancelInitialScheduleMerge(id: proposal.id)
            store.scheduleSyncError = nil
            store.scheduleSyncMessage = "已取消合并；双方任务均未更改，自动同步已暂停。"
            store.refreshAfterScheduleFileChange()
            mergeChoices = [:]
            finish(outcome: .mergeCancelled, location: location)
        } catch { issue = error.localizedDescription }
    }

    func retrySync() {
        guard syncRetryAvailable, !isConnecting, let location = activeLocation else { return }
        isConnecting = true
        issue = nil
        let id = UUID()
        jobID = id
        connectTask = Task { @MainActor in
            defer {
                if self.jobID == id {
                    self.jobID = nil
                    self.connectTask = nil
                    self.isConnecting = false
                }
            }
            do {
                try await self.performSync()
                if self.store.engine.snapshot.scheduleDocumentState?.github?.conflict != nil {
                    self.finish(outcome: .conflict, location: location)
                    self.issue = "仍有同步冲突，双方内容均已保留。"
                } else {
                    self.finish(outcome: .synced, location: location)
                }
            } catch {
                self.finish(outcome: .mergedButUploadPending, location: location)
                self.issue = "合并已保存在本机，上传尚未完成：\(error.localizedDescription)"
            }
        }
    }

    private func prepareExistingFile(_ location: V2GitHubScheduleLocation, expectedSHA: String?) {
        runValidation {
            let revision = try await self.readAction(location)
            guard expectedSHA == nil || revision.sha == expectedSHA else { throw FlowError.fileChanged }
            let document = try V2ScheduleMarkdown.decode(revision.content)
            try V2ScheduleMarkdown.validate(document)
            return ValidatedFile(location: location, revision: revision, document: document)
        }
    }

    private func runValidation(_ action: @escaping @MainActor () async throws -> ValidatedFile) {
        guard !isBusy else { return }
        issue = nil
        isConnecting = true
        let id = UUID()
        jobID = id
        connectTask?.cancel()
        connectTask = Task { @MainActor in
            defer {
                if self.jobID == id {
                    self.jobID = nil
                    self.connectTask = nil
                    self.isConnecting = false
                }
            }
            do {
                let validated = try await action()
                try Task.checkCancellation()
                guard self.jobID == id else { return }
                guard validated.location.branch == self.branch.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    self.issue = "分支已变更，请重新查找。"
                    return
                }
                self.accept(validated)
            }
            catch is CancellationError { }
            catch { if self.jobID == id { self.issue = error.localizedDescription } }
        }
    }

    private func accept(_ validated: ValidatedFile) {
        activeLocation = validated.location
        confirmationSHA = validated.revision?.sha
        confirmationIsNewFile = validated.revision == nil
        if let document = validated.document {
            confirmationTaskCount = document.tasks.count
            confirmationUnfinishedCount = document.tasks.filter { $0.status != .done && $0.status != .archived }.count
            confirmationCompletedCount = document.tasks.filter { $0.status == .done }.count
        } else {
            let tasks = store.engine.snapshot.tasks
            confirmationTaskCount = tasks.count
            confirmationUnfinishedCount = tasks.filter { $0.status != .done && $0.status != .archived }.count
            confirmationCompletedCount = tasks.filter { $0.status == .done }.count
        }
        if simplePresentation, let remote = validated.document, let revision = validated.revision {
            do {
                let staged = V2Engine(snapshot: store.engine.snapshot, reconcileExecutions: false)
                let local = try staged.prepareScheduleDocument(timeZoneIdentifier: store.calendar.timeZone.identifier)
                previewMerge = try V2ScheduleInitialMerge(local: local, remote: remote, sha: revision.sha)
                previewLocal = local
                previewSHA = revision.sha
            } catch {
                // Keep explicit merge review when a reliable read-only preview is unavailable.
                previewMerge = nil; previewLocal = nil; previewSHA = nil
            }
        }
        phase = .confirmation
        issue = nil
    }

    private func canApplySimplePreview(_ proposal: V2ScheduleInitialMerge) -> Bool {
        guard simplePresentation, var local = previewLocal, previewSHA == proposal.conflict.remoteSHA,
              proposal.conflict.conflicts.isEmpty else { return false }
        local.id = proposal.original.id
        return local == proposal.original
    }

    private func revalidateConfirmation(_ location: V2GitHubScheduleLocation) async throws {
        if confirmationIsNewFile {
            do {
                _ = try await readAction(location)
                throw FlowError.fileAlreadyExists(location.path)
            } catch V2GitHubScheduleError.notFound { return }
        }
        let revision = try await readAction(location)
        guard revision.sha == confirmationSHA else { throw FlowError.fileChanged }
        _ = try V2ScheduleMarkdown.decode(revision.content)
    }

    private func startDiscovery(continuing previous: V2GitHubScheduleDiscovery?, clearPrevious: Bool) {
        guard !isConnecting else { return }
        discoveryTask?.cancel()
        connectTask?.cancel()
        let id = UUID()
        jobID = id
        if clearPrevious { discovery = nil }
        issue = nil
        isDiscovering = true
        let location = makeLocation(path: "schedule.md")
        discoveryTask = Task { @MainActor in
            defer {
                if self.jobID == id {
                    self.jobID = nil
                    self.discoveryTask = nil
                    self.isDiscovering = false
                }
            }
            do {
                let result = try await self.discoverAction(location, previous)
                try Task.checkCancellation()
                guard self.jobID == id else { return }
                self.discovery = result
                if result.isComplete {
                    if result.candidates.count == 1 {
                        let candidate = result.candidates[0]
                        self.selectedCandidateID = candidate.id
                        self.activeLocation = candidate.location
                    } else {
                        self.selectedCandidateID = nil
                        self.activeLocation = nil
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                if self.jobID == id { self.issue = error.localizedDescription }
            }
        }
    }

    static func verifyCompletedSync(previous: Date?, github: V2ScheduleGitHubState?) throws {
        guard let github, let completedAt = github.lastSyncedAt, completedAt != previous,
              github.lastFailure == nil, github.activeAttemptID == nil else {
            throw FlowError.sync("本次同步尚未完成；任务仍保留在本机，请重试。")
        }
    }

    private func performSync() async throws {
        let before = Set(store.engine.snapshot.tasks.map(\.id))
        defer { importedTaskIDs.formUnion(Set(store.engine.snapshot.tasks.map(\.id)).subtracting(before)) }
        try await syncAction()
    }

    private func finish(outcome: ResultSummary.Outcome, location: V2GitHubScheduleLocation) {
        let activeCount = store.engine.snapshot.tasks.filter { $0.status != .archived }.count
        let added = importedTaskIDs.count
        if result == nil {
            result = .init(importedTaskCount: added, activeTaskCount: activeCount,
                           location: location, outcome: outcome)
        } else {
            result?.importedTaskCount = added
            result?.activeTaskCount = activeCount
            result?.outcome = outcome
        }
        phase = .result
    }

    private func makeLocation(path: String) -> V2GitHubScheduleLocation {
        let owner = repository.full_name.split(separator: "/").first.map(String.init) ?? ""
        let repo = repository.full_name.split(separator: "/").last.map(String.init) ?? ""
        return .init(owner: owner, repository: repo, branch: scannedBranch ?? branch,
                     path: path)
    }

    private func normalizedPath(_ path: String) -> String {
        path.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isMarkdownPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
            && ["md", "markdown"].contains((path as NSString).pathExtension.lowercased())
    }

    enum FlowError: Error, LocalizedError {
        case fileChanged, fileAlreadyExists(String), sync(String), noLocation
        var errorDescription: String? {
            switch self {
            case .fileChanged: "日程文件在预览后已有变化，请重新查找并预览。"
            case let .fileAlreadyExists(path): "路径 \(path) 已有文件。为防止覆盖，请选择现有日程或换一个新路径。"
            case let .sync(message): message
            case .noLocation: "缺少已确认的同步位置，请返回重新选择。"
            }
        }
    }
}
