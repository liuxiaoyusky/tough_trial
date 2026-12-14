import SwiftUI
import ToughTrialV2Core
import ToughTrialAppShared

struct MacTaskOptions: View {
    let workspace: V2TaskWorkspace
    @ObservedObject var store: V2AppStore
    let taskID: String
    @State private var feedback: String?
    @State private var receiptID: String?
    var body: some View {
        ScrollViewReader(content: options)
    }

    @ViewBuilder private func options(_ scroll: ScrollViewProxy) -> some View {
        if workspace.selectedID == taskID {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Menu("分类", systemImage: "tag") {
                        Button("未分类") { classify(nil) }
                        Button("目标") { classify(.goal) }
                        Button("承诺") { classify(.commitment) }
                        Button("维护") { classify(.maintenance) }
                    }
                    V2ActivityTagPicker(store: store, taskID: taskID,
                        beforeChange: { !workspace.hasChanges || workspace.save() })
                    V2ExecutionHistoryButton(store: store, taskID: taskID)
                    V2TaskActionsView(store: store, taskID: taskID, showsCompletion: true,
                        beforeAction: { !workspace.hasChanges || workspace.save() },
                        onChange: {
                            workspace.discardDraft()
                            DispatchQueue.main.async {
                                guard workspace.selectedID == taskID else { return }
                                scroll.scrollTo(V2TaskActionsView.feedbackID, anchor: .center)
                            }
                        }, onNavigate: { store.taskNavigation = $0 })
                    if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
                    if let receiptID { Button("撤销分类") {
                        guard workspace.selectedID == taskID, !workspace.hasChanges || workspace.save() else { return }
                        if store.undoTaskChange(receiptID: receiptID) { workspace.discardDraft(); self.receiptID = nil; feedback = "已撤销" }
                    } }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
            }.frame(maxHeight: 280).padding(.horizontal, 24).padding(.bottom, 12)
        }
    }
    private func classify(_ kind: V2Task.Kind?) {
        guard workspace.selectedID == taskID, !workspace.hasChanges || workspace.save(),
              let task = store.engine.task(id: taskID) else { return }
        if let receipt = store.editTask(task, title: task.title, note: task.note, classification: .init(kind: kind)) {
            workspace.discardDraft(); receiptID = receipt.changes.isEmpty ? nil : receipt.id
            feedback = "分类已保存"
        } else { feedback = store.errorMessage }
    }
}
