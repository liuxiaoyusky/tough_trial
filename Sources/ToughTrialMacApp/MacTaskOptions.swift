import SwiftUI
import ToughTrialV2Core
import ToughTrialAppShared

struct MacTaskOptions: View {
    @ObservedObject var workspace: V2TaskWorkspace
    @ObservedObject var store: V2AppStore
    @State private var feedback: String?
    @State private var receiptID: String?
    var body: some View {
        if let task = workspace.draft?.original {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Menu("分类", systemImage: "tag") {
                        Button("未分类") { classify(nil) }
                        Button("目标") { classify(.goal) }
                        Button("承诺") { classify(.commitment) }
                        Button("维护") { classify(.maintenance) }
                    }
                    V2ActivityTagPicker(store: store, taskID: task.id,
                        beforeChange: { !workspace.hasChanges || workspace.save() })
                    V2ExecutionHistoryButton(store: store, taskID: task.id)
                    V2TaskActionsView(store: store, taskID: task.id, showsCompletion: true,
                        beforeAction: { !workspace.hasChanges || workspace.save() },
                        onChange: { workspace.discardDraft() }, onNavigate: { store.taskNavigation = $0 })
                    if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
                    if let receiptID { Button("撤销分类") {
                        guard !workspace.hasChanges || workspace.save() else { return }
                        if store.undoTaskChange(receiptID: receiptID) { workspace.discardDraft(); self.receiptID = nil; feedback = "已撤销" }
                    } }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
            }.frame(maxHeight: 280).padding(.horizontal, 24).padding(.bottom, 12)
        }
    }
    private func classify(_ kind: V2Task.Kind?) {
        guard !workspace.hasChanges || workspace.save(),
              let task = store.engine.snapshot.tasks.first(where: { $0.id == workspace.selectedID }) else { return }
        if let receipt = store.editTask(task, title: task.title, note: task.note, classification: .init(kind: kind)) {
            workspace.discardDraft(); receiptID = receipt.changes.isEmpty ? nil : receipt.id
            feedback = "分类已保存"
        } else { feedback = store.errorMessage }
    }
}
