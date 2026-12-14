import Foundation
import Combine
import ToughTrialV2Core

/// The queue saves each result independently; cancellation never rolls back successful work.
@MainActor
final class V2ActivityClassificationModel: ObservableObject {
    struct Batch: Codable, Identifiable {
        var id = UUID().uuidString
        var ids: [String]
        var processed: Set<String> = []
        var failures: [String: String] = [:]
        var receipts: [String] = []
    }
    private struct SavedState: Codable {
        var batch: Batch?
        var history: [Batch]
        var automaticIDs: [String]
    }
    @Published private(set) var batch: Batch?
    @Published private(set) var history: [Batch] = []
    @Published private(set) var automaticPendingCount = 0
    @Published private(set) var isRunning = false
    @Published private(set) var message: String?
    private let engine: V2Engine
    private let fileURL: URL?
    private let client: () throws -> any V2ActivityTagClient
    private let onChange: () -> Void
    private var worker: Task<Void, Never>?
    private var generation = UUID()
    private var knownIDs = Set<String>()
    private var observedRevision: UInt64?
    private var automaticIDs: [String] = []
    private var automaticPaused = false

    init(engine: V2Engine, fileURL: URL?, client: @escaping () throws -> any V2ActivityTagClient,
         onChange: @escaping () -> Void) {
        self.engine = engine; self.fileURL = fileURL; self.client = client; self.onChange = onChange
        if let fileURL, let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            batch = saved.batch; history = saved.history; automaticIDs = saved.automaticIDs
            if var current = batch { recoverCommittedResults(&current); batch = current }
            for index in history.indices { recoverCommittedResults(&history[index]) }
        }
        let hadPendingWork = !automaticIDs.isEmpty
        reconcileAutomaticQueue()
        // No worker will start to save the reconciled queue when it is empty.
        if hadPendingWork && automaticIDs.isEmpty { persist() }
        observedRevision = engine.taskIdentityRevision
    }

    // Reconcile a restored queue or a changed task list in one pass. Discarding
    // missing IDs one at a time used to rewrite the entire file for each ID.
    private func reconcileAutomaticQueue() {
        var current = Set<String>(), eligible = Set<String>()
        var additions: [String] = []
        for task in engine.snapshot.tasks where current.insert(task.id).inserted {
            guard task.activityTag == nil, task.activityTagRevision == nil,
                  task.activityTagSuggestion == nil else { continue }
            eligible.insert(task.id)
            if !knownIDs.contains(task.id) { additions.append(task.id) }
        }
        knownIDs = current
        automaticIDs = (automaticIDs + additions).filter { eligible.remove($0) != nil }
        automaticPendingCount = automaticIDs.count
    }

    func observeNewTasks() {
        guard observedRevision != engine.taskIdentityRevision else { return }
        reconcileAutomaticQueue()
        guard persist() else { observedRevision = nil; return }
        observedRevision = engine.taskIdentityRevision
        if worker == nil && !automaticPaused && !automaticIDs.isEmpty { runAutomatic() }
    }

    func startAll() { start(ids: engine.snapshot.tasks.map(\.id)) }
    func start(ids: [String]) {
        cancel()
        if let batch { history.append(batch) }
        batch = Batch(ids: ids)
        guard persist() else { return }
        resume()
    }
    func resume() {
        guard worker == nil, batch != nil else { return }
        batch?.failures = [:]
        let token = UUID(); generation = token
        isRunning = true; message = nil
        worker = Task { [weak self] in
            guard let self else { return }
            let ids = self.batch?.ids ?? []
            for id in ids {
                guard !Task.isCancelled, self.generation == token else { break }
                if self.batch?.processed.contains(id) == true { continue }
                do {
                    let receipt = try await self.classify(id, replacingManual: true)
                    guard !Task.isCancelled, self.generation == token else { break }
                    self.batch?.processed.insert(id)
                    if let receipt, self.batch?.receipts.contains(receipt) == false { self.batch?.receipts.append(receipt) }
                } catch is CancellationError { break }
                catch {
                    self.batch?.failures[id] = error.localizedDescription
                    // Missing configuration affects the whole queue; do not keep retrying it.
                    if error is V2AIProviderSettingsError { self.message = error.localizedDescription; _ = self.persist(); break }
                }
                guard self.persist() else { break }
            }
            guard self.generation == token else { return }
            self.worker = nil; self.isRunning = false
            _ = self.persist()
            if !self.automaticPaused && !self.automaticIDs.isEmpty { self.runAutomatic() }
        }
    }
    func selectBatch(_ id: String) {
        guard let selected = history.first(where: { $0.id == id }) else { return }
        cancel()
        history.removeAll { $0.id == id }
        if let batch { history.append(batch) }
        batch = selected
        if var current = batch { recoverCommittedResults(&current); batch = current }
        _ = persist()
    }
    func resumeAutomatic() {
        automaticPaused = false
        if worker == nil && !automaticIDs.isEmpty { runAutomatic() }
    }
    private func recoverCommittedResults(_ batch: inout Batch) {
        if let receipt = engine.snapshot.activityTagBatchReceipts.first(where: { $0.id == batch.id }) {
            batch.processed.formUnion(receipt.changes.map(\.taskID))
            if !batch.receipts.contains(receipt.id) { batch.receipts.append(receipt.id) }
        }
    }
    func cancel() {
        generation = UUID(); worker?.cancel(); worker = nil; isRunning = false
        automaticPaused = true
        if batch != nil { message = "已暂停，成功结果已保留" }
        _ = persist()
    }
    func undoBatch() {
        cancel()
        guard let receipts = batch?.receipts else { return }
        var restored = 0, skipped = 0
        do {
            for id in receipts.reversed() {
                let result = try engine.undoActivityTagBatch(id: id)
                restored += result.restoredTaskIDs.count; skipped += result.skippedTaskIDs.count
            }
            batch = nil; _ = persist(); onChange()
            message = "已撤销 \(restored) 项标签；跳过 \(skipped) 项后续修改"
        } catch { message = error.localizedDescription }
    }
    private func runAutomatic() {
        guard worker == nil else { return }
        let token = UUID(); generation = token
        isRunning = true; message = nil
        worker = Task { [weak self] in
            guard let self else { return }
            var staleRetries: Set<String> = []
            while !self.automaticIDs.isEmpty && !Task.isCancelled && self.generation == token {
                let id = self.automaticIDs[0]
                do {
                    _ = try await self.classify(id, replacingManual: false)
                    guard self.generation == token, !Task.isCancelled else { break }
                    guard self.automaticIDs.first == id else { continue }
                    self.automaticIDs.removeFirst()
                    self.automaticPendingCount = self.automaticIDs.count
                    guard self.persist() else { break }
                }
                catch is CancellationError { break }
                catch let error as V2ActivityTagError where error == .staleTask || error == .staleCatalog {
                    guard self.generation == token, !Task.isCancelled else { break }
                    guard self.automaticIDs.first == id else { continue }
                    if staleRetries.insert(id).inserted {
                        self.automaticIDs.removeFirst(); self.automaticIDs.append(id)
                    } else {
                        self.message = "部分任务持续变化，稍后可在详情重新分类。"
                        self.automaticIDs.removeFirst()
                    }
                    self.automaticPendingCount = self.automaticIDs.count
                    guard self.persist() else { break }
                }
                catch {
                    guard self.generation == token, !Task.isCancelled else { break }
                    guard self.automaticIDs.first == id else { continue }
                    self.message = "任务已保存，活动标签待分类：\(error.localizedDescription)"
                    self.automaticPaused = true; _ = self.persist(); break
                }
                await Task.yield()
            }
            guard self.generation == token else { return }
            self.worker = nil; self.isRunning = false
        }
    }
    private func classify(_ id: String, replacingManual: Bool) async throws -> String? {
        let batchID = replacingManual ? batch?.id : nil
        let before = engine.snapshot
        guard let task = engine.task(id: id) else { return nil }
        if !replacingManual && (task.activityTag != nil || task.activityTagRevision != nil || task.activityTagSuggestion != nil) { return nil }
        let service = try client()
        guard let fingerprint = V2ActivityTag.inputFingerprint(taskID: id, in: before) else { return nil }
        let revision = before.activityTagCatalogRevision
        var ancestors = V2GrowthTree.path(to: id, in: before.tasks).dropLast().map(\.title)
        if let contextID = task.contextID, let context = before.taskContexts.first(where: { $0.id == contextID }) {
            ancestors.insert(context.title + "\n" + context.note, at: 0)
        }
        let outcome = try await service.classify(.init(task: task, ancestorTitles: ancestors, tags: before.activityTags))
        try Task.checkCancellation()
        let receipt: String?
        switch outcome {
        case let .tagged(tagID):
            if replacingManual {
                let result = try engine.applyActivityTagBatch([.init(taskID: id, tagID: tagID, expectedInputFingerprint: fingerprint)],
                    expectedCatalogRevision: revision, allowReplacingManual: true, batchID: batchID)
                receipt = result.changes.isEmpty ? nil : result.id
            } else {
                _ = try engine.applyAIActivityTag(taskID: id, tagID: tagID, expectedInputFingerprint: fingerprint, expectedCatalogRevision: revision)
                receipt = nil
            }
        case let .suggestion(name, group, reason):
            _ = try engine.recordActivityTagSuggestion(taskID: id, name: name, group: group, reason: reason,
                expectedInputFingerprint: fingerprint, expectedCatalogRevision: revision)
            receipt = nil
        case let .insufficient(reason):
            message = "\(task.title)：\(reason)"
            receipt = nil
        }
        // Record immediately on the main actor after the domain commit. The shared
        // receipt ID also recovers a process exit between the two file writes.
        if replacingManual && batch?.id == batchID {
            batch?.processed.insert(id)
            if let receipt, batch?.receipts.contains(receipt) == false { batch?.receipts.append(receipt) }
            guard persist() else { throw V2CaptureError.persistenceFailure }
        }
        onChange()
        return receipt
    }
    @discardableResult private func persist() -> Bool {
        guard let fileURL else { return true }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(SavedState(batch: batch, history: history, automaticIDs: automaticIDs))
                .write(to: fileURL, options: .atomic)
            return true
        } catch { message = "分类进度无法保存，已停止后续请求。"; return false }
    }
}
