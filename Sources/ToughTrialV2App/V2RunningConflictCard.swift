import SwiftUI
import ToughTrialV2Core

struct V2RunningConflictCard: View {
    @ObservedObject var store: V2AppStore
    @State private var issue: String?
    var body: some View {
        let open = store.engine.openExecutionSegments()
        VStack(alignment: .leading, spacing: 12) {
            Label("有多个未结束计时，待核对", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text("可能来自旧记录或手机与 Mac 离线操作。请选择现在继续的一项，其余从现在暂停。之前重叠的用时保留，可在回想的时间投入中核对。")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(open) { segment in
                let task = store.engine.snapshot.tasks.first { $0.id == segment.taskID }
                let invalid = task?.status == .done || task?.status == .archived
                Button {
                    resolve(segment.id, open: open)
                } label: {
                    VStack(alignment: .leading) {
                        Text("继续：\(segment.titleSnapshot)")
                        Text(segment.startAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption)
                        if invalid { Text("任务已完成或归档，请选择全部暂停").font(.caption) }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.buttonStyle(.bordered).disabled(invalid || !store.canWrite)
                    .accessibilityIdentifier("timer.conflict.keep.\(segment.id)")
            }
            Button("全部暂停") { resolve(nil, open: open) }
                .buttonStyle(.bordered).disabled(!store.canWrite)
                .accessibilityIdentifier("timer.conflict.pauseAll")
            if let issue { Text(issue).foregroundStyle(.red).font(.caption) }
        }.padding(18).background(V2Theme.ColorRole.surfaceRaised, in: RoundedRectangle(cornerRadius: 18))
    }
    private func resolve(_ id: String?, open: [V2ExecutionSegment]) {
        do {
            try store.engine.resolveRunningExecutions(keeping: id, expectedOpenIDs: Set(open.map(\.id)))
            store.refreshProjection(at: Date())
        } catch { issue = "记录已变化或暂时无法保存，请重新选择。" }
    }
}
