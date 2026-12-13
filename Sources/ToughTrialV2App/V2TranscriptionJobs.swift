import Foundation
import ToughTrialV2Core
#if os(iOS)
import UIKit
#endif

struct V2TranscriptionJob {
    enum Kind { case transcription, summary, refinement }
    var kind: Kind
    var progress: String
    var backgroundMessage = "可离开此页面，处理会继续。"
    var cancelling = false
    var pipeline = false
}

@MainActor
extension V2TranscriptionStore {
    func startTranscription(_ record: V2TranscriptionRecord, provider: V2TranscriptionRecord.Provider) {
        runJob(record.id, kind: .transcription) {
            let ticket = try V2PluginStore.shared.ticket(["transcription"])
            guard var current = self.record(record.id) else { throw CancellationError() }
            current.status = .processing
            current.errorMessage = nil; current.diagnosticDetails = nil
            current.processingStage = .sourceRead
            try self.update(current)
            do {
                try await V2TranscriptionProcessor.transcribe(record, store: self, provider: provider) {
                    self.reportJob(record.id, progress: $0)
                }
                try Task.checkCancellation()
                try V2PluginStore.shared.validate(ticket)
                guard var finished = self.record(record.id) else { throw CancellationError() }
                finished.status = .complete
                finished.processingStage = nil; finished.diagnosticDetails = nil
                try self.update(finished)
            } catch {
                if let latest = self.record(record.id) {
                    let failed = V2TranscriptionProcessor.failedRecord(latest, error: error,
                        provider: provider, cancelled: Task.isCancelled)
                    do { try self.update(failed) }
                    catch { self.jobDiagnostics[record.id] = failed.diagnosticDetails; throw error }
                }
                throw error
            }
            self.backgroundTasks[record.id]?.advance(to: 700)
            // A failed summary must not discard a successful transcription or prevent polishing.
            self.reportJob(record.id, kind: .summary, progress: "正在生成摘要…")
            do {
                if let latest = self.record(record.id) {
                    try await V2TranscriptionProcessor.summarize(latest, store: self)
                }
            } catch {
                try Task.checkCancellation()
                self.jobIssues[record.id] = error.localizedDescription
            }
            try Task.checkCancellation()
            self.backgroundTasks[record.id]?.advance(to: 800)
            self.reportJob(record.id, kind: .refinement, progress: "正在整理逐字稿…")
            try await self.performRefinement(record.id)
        }
    }

    func startSummary(_ record: V2TranscriptionRecord) {
        runJob(record.id, kind: .summary) {
            try await V2TranscriptionProcessor.summarize(record, store: self)
        }
    }

    func startRefinement(_ record: V2TranscriptionRecord) {
        runJob(record.id, kind: .refinement) { try await self.performRefinement(record.id) }
    }

    private func performRefinement(_ id: UUID) async throws {
        guard let record = record(id) else { throw CancellationError() }
        var transform: ((String) async throws -> String)?
        #if DEBUG
        if ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TESTING"] == "1",
           let mode = ProcessInfo.processInfo.environment["TOUGH_TRIAL_UI_TEST_REFINEMENT"] {
            transform = { _ in
                // Continued-mode fixtures contain six blocks, each completing real processor work.
                try await Task.sleep(for: .seconds(mode == "background" ? 20 : mode == "continued" ? 10 : 30))
                #if os(iOS)
                if mode != "slow", UIApplication.shared.applicationState == .background {
                    return "已在后台完成的合成整理稿。"
                }
                #endif
                return "用于验证持续处理的合成整理稿。"
            }
        }
        #endif
        try await V2TranscriptionProcessor.refine(record, store: self,
            progress: { self.reportJob(id, progress: $0) }, transform: transform,
            completed: { count, total in
                let pipeline = self.jobs[id]?.pipeline == true
                self.backgroundTasks[id]?.advance(to: (pipeline ? 800 : 0)
                    + Int64(count * (pipeline ? 200 : 1_000) / max(1, total)))
            })
    }

    /// The store owns work for its entire lifetime; SwiftUI pages only observe it.
    func runJob(_ id: UUID, kind: V2TranscriptionJob.Kind,
                operation: @escaping @MainActor () async throws -> Void) {
        guard jobs[id] == nil, let record = record(id), issue == nil else { return }
        guard V2PluginStore.shared.enabled("transcription") else { return }
        guard kind == .transcription || record.status != .processing else { return }
        do {
            var current = record; current.errorMessage = nil
            try update(current)
        } catch { jobIssues[id] = error.localizedDescription; return }
        let title = kind == .transcription ? "正在转录…" : kind == .summary ? "正在生成摘要…" : "正在整理逐字稿…"
        jobs[id] = .init(kind: kind, progress: title, pipeline: kind == .transcription)
        jobIssues[id] = nil
        jobDiagnostics[id] = nil
        let background = V2TranscriptionBackgroundTask()
        backgroundTasks[id] = background
        background.begin(enabled: usesSystemBackground, progress: title,
            status: { [weak self] message in self?.jobs[id]?.backgroundMessage = message },
            expired: { [weak self] in self?.cancelJob(id, systemExpired: true) }) { [self] in
            guard jobs[id]?.cancelling == false else { finishJob(id, success: false); return }
            jobTasks[id] = Task { [self] in
                var success = false
                defer { finishJob(id, success: success) }
                do {
                    try Task.checkCancellation()
                    try await operation()
                    try Task.checkCancellation()
                    success = jobIssues[id] == nil
                } catch {
                    let message = Task.isCancelled
                        ? jobIssues[id] ?? "已取消处理，已保存的内容保留。"
                        : error.localizedDescription
                    jobIssues[id] = message
                    if var latest = self.record(id) {
                        latest.errorMessage = message
                        if latest.status == .processing { latest.status = .failed }
                        do { try update(latest) } catch { jobIssues[id] = error.localizedDescription }
                    }
                }
            }
        }
    }

    func reportJob(_ id: UUID, kind: V2TranscriptionJob.Kind? = nil, progress: String) {
        if let kind { jobs[id]?.kind = kind }
        jobs[id]?.progress = progress
        backgroundTasks[id]?.update(progress)
    }

    func cancelJob(_ id: UUID, systemExpired: Bool = false) {
        guard jobs[id] != nil else { return }
        jobs[id]?.cancelling = true
        jobs[id]?.progress = "正在停止并保存…"
        jobIssues[id] = systemExpired
            ? "系统已暂停后台处理，已保存的内容保留。返回后可继续转录，或重新生成摘要 / 整理稿。"
            : jobs[id]?.kind == .refinement ? "已取消整理，原始稿已保留。" : "已取消处理，已保存的内容保留。"
        jobTasks[id]?.cancel()
        backgroundTasks[id]?.finish(success: false)
        if jobTasks[id] == nil { finishJob(id, success: false) }
    }

    func cancelAllJobs() { for id in Array(jobs.keys) { cancelJob(id) } }

    private func finishJob(_ id: UUID, success: Bool) {
        backgroundTasks[id]?.finish(success: success)
        backgroundTasks[id] = nil
        jobTasks[id] = nil
        jobs[id] = nil
    }
}
