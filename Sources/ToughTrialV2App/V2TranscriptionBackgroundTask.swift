import Foundation
#if os(iOS)
import UIKit
@preconcurrency import BackgroundTasks
#endif

/// A system grant, never a promise of unlimited runtime. Expiration cancels the owned job.
@MainActor
final class V2TranscriptionBackgroundTask {
    private var finished = false
    private var started = false
    private var work: (() -> Void)?
    private var expired: (() -> Void)?
    private var progress = ""
    #if os(iOS)
    private var assertion: UIBackgroundTaskIdentifier = .invalid
    private var requestID: String?
    private var continuedTask: BGTask?
    #endif

    func begin(enabled: Bool, progress: String, status: @escaping (String) -> Void,
               expired: @escaping () -> Void, work: @escaping () -> Void) {
        self.work = work; self.expired = expired; self.progress = progress
        #if os(iOS)
        if enabled {
            if #available(iOS 26.0, *) {
                let identifier = "\(Bundle.main.bundleIdentifier ?? "com.skyliu.toughtrial").transcription.\(UUID().uuidString)"
                requestID = identifier
                let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
                    MainActor.assumeIsolated {
                        guard let self, !self.finished, let task = task as? BGContinuedProcessingTask else {
                            task.setTaskCompleted(success: false); return
                        }
                        self.continuedTask = task
                        task.expirationHandler = { [weak self] in
                            Task { @MainActor in self?.expire() }
                        }
                        task.progress.totalUnitCount = 1_000
                        task.progress.completedUnitCount = 0
                        self.update(self.progress)
                        status("可切换页面或 App，系统正在支持后台处理。")
                        self.startWork()
                    }
                }
                if registered {
                    let request = BGContinuedProcessingTaskRequest(identifier: identifier,
                        title: "录音文字处理", subtitle: progress)
                    request.strategy = .fail
                    do {
                        try BGTaskScheduler.shared.submit(request)
                        status("正在申请后台处理，可离开此页面。")
                        return
                    } catch {
                        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
                    }
                }
                requestID = nil
            }
            // Older systems or a declined continued-processing grant get only finite time.
            assertion = UIApplication.shared.beginBackgroundTask(withName: "录音文字处理") { [weak self] in
                Task { @MainActor in self?.expire() }
            }
            status("可离开此页面；切换 App 后仅有有限后台时间，系统暂停时会保留已保存内容。")
        }
        #endif
        startWork()
    }

    private func startWork() {
        guard !started, !finished else { return }
        started = true
        let action = work; work = nil
        action?()
    }

    private func expire() {
        guard !finished else { return }
        expired?()
        finish(success: false)
    }

    func update(_ message: String) {
        progress = message
        #if os(iOS)
        if #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask {
            task.updateTitle("录音文字处理", subtitle: message)
        }
        #endif
    }

    func advance(to units: Int64) {
        #if os(iOS)
        if #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = max(task.progress.completedUnitCount, min(999, units))
        }
        #endif
    }

    func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        work = nil; expired = nil
        #if os(iOS)
        if let task = continuedTask {
            task.expirationHandler = nil
            if #available(iOS 26.0, *), success, let continued = task as? BGContinuedProcessingTask {
                continued.progress.completedUnitCount = continued.progress.totalUnitCount
            }
            task.setTaskCompleted(success: success)
        } else if let requestID { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: requestID) }
        continuedTask = nil
        if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion); assertion = .invalid }
        #endif
    }
}
