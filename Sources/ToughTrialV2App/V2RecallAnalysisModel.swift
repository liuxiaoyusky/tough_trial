import SwiftUI
import ToughTrialV2Core

@MainActor
final class V2RecallAnalysisModel: ObservableObject {
    @Published private(set) var isLoading = false
    @Published private(set) var result: V2RecallAnalysis?
    @Published private(set) var input: V2RecallAnalysisInput?
    @Published private(set) var error: String?
    private var task: Task<Void, Never>?
    private var revision = UUID()

    func generate(input: V2RecallAnalysisInput, client: any V2AgentClient) {
        cancel()
        guard input.hasRecords else { return }
        self.input = input
        isLoading = true
        let requestRevision = revision
        task = Task { [weak self] in
            do {
                let result = try await V2RecallAnalysis.generate(input: input, client: client)
                guard let self, self.revision == requestRevision, !Task.isCancelled else { return }
                self.result = result
                self.isLoading = false
            } catch {
                guard let self, self.revision == requestRevision, !Task.isCancelled else { return }
                // Provider response bodies may contain private input; keep them out of the UI/log.
                self.error = "暂时未能生成有记录依据的总结，请重试。原始记录未改动。"
                self.isLoading = false
            }
        }
    }

    func cancel() {
        revision = UUID()
        task?.cancel()
        task = nil
        isLoading = false
        result = nil
        input = nil
        error = nil
    }
}
