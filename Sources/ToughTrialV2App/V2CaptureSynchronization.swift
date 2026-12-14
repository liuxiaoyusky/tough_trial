import Foundation
import SwiftUI
import ToughTrialV2Core

extension Notification.Name {
    static let v2CaptureSyncUpdated = Notification.Name("V2CaptureSyncUpdated")
}

extension V2AppStore {
    var captureSyncAssets: V2CaptureAssetStore {
        V2CaptureAssetStore(directory: transcriptionDirectory.deletingLastPathComponent()
            .appendingPathComponent("capture-assets", isDirectory: true))
    }

    var captureSyncStatus: V2ScheduleSyncStatus {
        guard let sync = engine.snapshot.captureSyncState, sync.enabled else { return .disabled }
        guard V2PluginStore.shared.enabled("sync") else { return .disabled }
        let conflicts = engine.captureSyncConflictCount
        if conflicts > 0 { return .conflict(conflicts) }
        if captureSyncError != nil || sync.lastError != nil { return .failed }
        if isCaptureSyncing { return .syncing }
        if sync.lastSyncedAt == nil { return .awaitingFirstSync }
        return engine.hasPendingCaptureChanges ? .pending : .synced
    }

    var combinedSyncStatus: V2ScheduleSyncStatus {
        let schedule = scheduleSyncStatus
        guard engine.snapshot.captureSyncState?.enabled == true else { return schedule }
        let capture = captureSyncStatus
        if schedule.needsAttention { return schedule }
        if capture.needsAttention { return capture }
        if schedule == .disabled || schedule == .notConnected { return schedule }
        if scheduleSyncBusy || isCaptureSyncing { return .syncing }
        if capture != .synced { return .pending }
        return schedule
    }

    func setCaptureSynchronizationEnabled(_ enabled: Bool) {
        guard canWrite else { return }
        do {
            guard let location = engine.snapshot.captureSyncState?.location
                ?? engine.snapshot.scheduleDocumentState?.github?.location else {
                throw V2GitHubCaptureClientError.invalidLocation
            }
            if enabled, engine.snapshot.captureSyncState == nil {
                let backup = transcriptionDirectory.deletingLastPathComponent()
                    .appendingPathComponent("capture-sync-backups", isDirectory: true)
                    .appendingPathComponent("before-enable-\(UUID().uuidString).json")
                try V2JSONSnapshotStore(fileURL: backup).save(engine.snapshot)
            }
            try engine.setCaptureSyncEnabled(enabled, location: location)
            captureSyncEpoch &+= 1
            captureSyncError = nil
            captureSyncMessage = enabled ? "已开启，原文与附件将同步到私有仓库。" : "已暂停；各端已有内容仍然保留。"
            captureSynchronizationChanged()
        } catch { captureSyncError = error.localizedDescription }
    }

    func startForegroundCaptureSync() {
        guard !isStoppingServices, V2ReleaseScope.allows(moduleID: "core.capture"),
              V2PluginStore.shared.enabled("sync"), foregroundCaptureSyncTask == nil,
              ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] != "1",
              ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_EMPTY"] != "1" else { return }
        foregroundCaptureSyncTask = Task { @MainActor [weak self] in
            var checked = Date.distantPast
            while !Task.isCancelled {
                guard let self else { return }
                if self.engine.snapshot.captureSyncState?.enabled == true, !self.isCaptureSyncing {
                    let elapsed = Date().timeIntervalSince(checked)
                    let failed = self.engine.snapshot.captureSyncState?.lastError != nil
                    if elapsed >= 30 || (!failed && elapsed >= 5 && self.engine.hasPendingCaptureChanges) {
                        checked = Date()
                        await self.synchronizeConfiguredCapture()
                    }
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    func synchronizeConfiguredCapture() async {
        guard !isCaptureSyncing, canWrite, V2PluginStore.shared.enabled("sync"),
              let sync = engine.snapshot.captureSyncState, sync.enabled else { return }
        #if DEBUG
        if let client = V2CaptureSyncUITestFixture.client(for: self) {
            await synchronizeCapture(using: client)
            return
        }
        #endif
        isCaptureSyncing = true
        captureSyncError = nil
        let epoch = captureSyncEpoch
        do {
            let token = try await V2GitHubCredentials.shared.credential(for: sync.location)
            try checkCaptureSyncLocation(sync.location, epoch: epoch)
            let transport = V2GitHubAuthenticatedTransport(transport: V2GitHubConnectionTransport(),
                credentials: V2GitHubCredentials.shared, location: sync.location)
            isCaptureSyncing = false
            await synchronizeCapture(using: V2GitHubCaptureClient(location: sync.location, token: token, transport: transport), expectedEpoch: epoch)
        } catch {
            isCaptureSyncing = false
            recordCaptureSyncFailure(error, location: sync.location, epoch: epoch)
        }
    }

    func synchronizeCapture<Transport: V2PlanningHTTPTransport>(using client: V2GitHubCaptureClient<Transport>, expectedEpoch: Int? = nil) async {
        guard !isCaptureSyncing, canWrite else { return }
        isCaptureSyncing = true
        captureSyncError = nil
        captureSyncMessage = nil
        defer { isCaptureSyncing = false }
        let epoch = expectedEpoch ?? captureSyncEpoch
        let location = await client.location
        do {
            try checkCaptureSyncLocation(location, epoch: epoch)
            let local = try await engine.prepareCaptureSync {
                try self.checkCaptureSyncLocation(location, epoch: epoch)
            }
            try checkCaptureSyncLocation(location, epoch: epoch)
            try await client.verifyPrivateRepository()
            for attempt in 0..<3 {
                try checkCaptureSyncLocation(location, epoch: epoch)
                let revision = try await client.readManifest()
                try checkCaptureSyncLocation(location, epoch: epoch)
                let (merged, upload) = try await client.prepareManifest(revision, merging: local)
                for asset in merged.assets {
                    try checkCaptureSyncLocation(location, epoch: epoch)
                    let available = await captureSyncAssets.localBytes(for: asset)
                    try checkCaptureSyncLocation(location, epoch: epoch)
                    if let data = available {
                        try await client.ensureAsset(data, sha256: asset.sha256)
                    } else {
                        guard let data = try await client.readAsset(sha256: asset.sha256) else {
                            throw V2CaptureError.assetUnavailable
                        }
                        try checkCaptureSyncLocation(location, epoch: epoch)
                        try await captureSyncAssets.receive(data, for: asset)
                    }
                }
                try checkCaptureSyncLocation(location, epoch: epoch)
                do {
                    if let upload {
                        _ = try await client.writeManifest(upload, expectedSHA: revision?.sha)
                    }
                } catch V2GitHubCaptureClientError.conflict where attempt < 2 { continue }
                try checkCaptureSyncLocation(location, epoch: epoch)
                try await engine.acceptCaptureSync(merged, location: location) {
                    try self.checkCaptureSyncLocation(location, epoch: epoch)
                }
                captureSyncMessage = engine.hasPendingCaptureChanges ? "本轮已同步，新修改正在等待下一轮。" : "原文与附件已同步。"
                captureSynchronizationChanged()
                return
            }
        } catch { recordCaptureSyncFailure(error, location: location, epoch: epoch) }
    }

    func resolveCaptureConflict(recordID: String, choosing nodeID: String, expectedHeads: [String]) {
        do {
            _ = try engine.resolveCaptureSync(recordID: recordID, choosing: nodeID, expectedHeads: expectedHeads)
            captureSyncError = nil
            captureSyncMessage = "已保存选择，双方原版本仍保留在同步数据中。"
            captureSynchronizationChanged()
        } catch { captureSyncError = error.localizedDescription }
    }

    private func checkCaptureSyncLocation(_ location: V2GitHubScheduleLocation, epoch: Int) throws {
        try Task.checkCancellation()
        guard epoch == captureSyncEpoch, canWrite, V2PluginStore.shared.enabled("sync"), !isStoppingServices,
              let sync = engine.snapshot.captureSyncState, sync.enabled, sync.location == location else {
            throw V2CaptureSyncError.staleLocation
        }
    }

    private func recordCaptureSyncFailure(_ error: Error, location: V2GitHubScheduleLocation, epoch: Int) {
        guard epoch == captureSyncEpoch, canWrite, !isStoppingServices, !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled,
              V2PluginStore.shared.enabled("sync"), engine.snapshot.captureSyncState?.enabled == true,
              engine.snapshot.captureSyncState?.location == location else { return }
        captureSyncError = error.localizedDescription
        do { try engine.failCaptureSync(message: error.localizedDescription, location: location) }
        catch { captureSyncError = "本机记录已保留，但同步状态暂时无法保存。" }
        captureSynchronizationChanged()
    }

    private func captureSynchronizationChanged() {
        // Source sync never writes tasks or reflection entries. Only capture readers
        // need to reload their records. The published sync fields refresh the badge.
        NotificationCenter.default.post(name: .v2CaptureSyncUpdated, object: self)
    }
}

// Decode, validate and compare canonical bytes on the client's actor, away from the UI.
private extension V2GitHubCaptureClient {
    func prepareManifest(_ revision: V2GitHubCaptureRevision?, merging local: V2CaptureSyncDocument) throws
        -> (V2CaptureSyncDocument, Data?) {
        try Task.checkCancellation()
        let remote = try revision.map { try V2CaptureSyncDocument.decode($0.data) }
        let merged = try remote.map { try local.merged(with: $0) } ?? local
        try Task.checkCancellation()
        let bytes = try merged.encoded()
        return (merged, try remote?.encoded() == bytes ? nil : bytes)
    }
}

private extension V2CaptureAssetStore {
    #if compiler(>=6.2)
    @concurrent
    #endif
    func localBytes(for asset: V2CaptureAsset) async -> Data? {
        try? data(for: asset)
    }

    #if compiler(>=6.2)
    @concurrent
    #endif
    func receive(_ bytes: Data, for asset: V2CaptureAsset) async throws {
        try Task.checkCancellation()
        _ = try install(data: bytes, for: asset)
    }
}
