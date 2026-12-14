import SwiftUI
import ToughTrialV2Core

/// One chronological timeline; the focus card is part of the same page scroll.
struct V2TodayExecutionBoard: View {
    @ObservedObject var store: V2AppStore
    let onFocus: (V2ActiveSession) -> Void
    @ScaledMetric(relativeTo: .subheadline) private var actionMinimumWidth = 112.0
    @State private var editingPlan: V2PlanItem?
    @State private var showRecurringRules = false

    var body: some View {
        let items = store.todayTimelineItems
        let editablePlans = Dictionary(store.planReminderItems().lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("今日规划 · \(items.count)")
                    .font(V2Theme.TypeRole.titleLarge)
                    .foregroundStyle(V2Theme.ColorRole.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button {
                    showRecurringRules = true
                } label: {
                    Text("管理每日任务")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(V2Theme.blue)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("today.plan.manageDailyRules")
            }
            if items.isEmpty {
                Text("暂无其他安排，点右下角添加")
                    .font(.subheadline).foregroundStyle(V2Theme.ColorRole.textSecondary)
            }
            ForEach(items, id: \.id) { item in
                timelineRow(item, editablePlan: item.planItemID.flatMap { editablePlans[$0] },
                            isFirst: item.id == items.first?.id, isLast: item.id == items.last?.id).id(item.id)
            }
        }
        .v2Sheet(isPresented: $showRecurringRules) {
            V2RecurringRulesView(store: store)
        }
        .v2Sheet(isPresented: Binding(get: { editingPlan != nil }, set: { if !$0 { editingPlan = nil } })) {
            if let editingPlan {
                NavigationStack {
                    V2PlanReminderEditor(store: store, item: editingPlan, planningOnly: true) { _, _ in
                        self.editingPlan = nil
                    }
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func timelineRow(_ item: V2TimelineItem, editablePlan: V2PlanItem?, isFirst: Bool, isLast: Bool) -> some View {
        let session = store.todayRunningSession(for: item)
        let settled = item.isDone || store.dailyPlan(for: item)?.status == .notCompleted
        let nodeY: CGFloat = settled ? 20 : 24
        let nodeColor = session != nil ? V2Theme.ColorRole.taskActive
            : settled ? V2Theme.ColorRole.textTertiary : V2Theme.ColorRole.taskIncomplete
        return HStack(alignment: .top, spacing: 18) {
            Text(item.timeLabel)
                .font(V2Theme.TypeRole.labelSmall).monospacedDigit()
                .foregroundStyle(V2Theme.ColorRole.textSecondary)
                .frame(width: 42, height: 20, alignment: .trailing)
                .padding(.top, nodeY - 10)
                .accessibilityIdentifier("today.timeline.time.\(item.title)")
            planRow(item, session: session, editablePlan: editablePlan)
        }
        .background {
            GeometryReader { geometry in
                Path { path in
                    path.move(to: CGPoint(x: 51, y: isFirst ? nodeY : 0))
                    path.addLine(to: CGPoint(x: 51, y: isLast ? nodeY : geometry.size.height + 12))
                }
                .stroke(V2Theme.ColorRole.outline, lineWidth: 1)
                Circle().fill(nodeColor).frame(width: 8, height: 8)
                    .position(x: 51, y: nodeY)
            }
            .accessibilityHidden(true)
        }
    }

    private func planRow(_ item: V2TimelineItem, session: V2ActiveSession?, editablePlan: V2PlanItem?) -> some View {
        let skipped = store.dailyPlan(for: item)?.status == .notCompleted
        let settled = item.isDone || skipped
        let selected = store.state.selectedTimelineItemID == item.id
        return VStack(alignment: .leading, spacing: settled ? 4 : 8) {
            Button {
                if let session { onFocus(session) }
                else { store.selectTodayItem(item) }
            } label: {
                VStack(alignment: .leading, spacing: settled ? 4 : 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label(item.title, systemImage: session != nil ? "timer"
                            : item.kind == .executionRecord ? "waveform.path"
                            : skipped ? "minus.circle" : settled ? "checkmark.circle.fill" : "circle.dashed")
                            .font(settled ? V2Theme.TypeRole.bodyMedium : V2Theme.TypeRole.titleMedium)
                            .strikethrough(settled)
                            .foregroundStyle(settled ? V2Theme.ColorRole.textSecondary : V2Theme.ColorRole.textPrimary)
                        if settled {
                            Text(skipped ? "今天没做" : "已完成").font(V2Theme.TypeRole.labelSmall)
                                .foregroundStyle(V2Theme.ColorRole.textSecondary)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(V2Theme.ColorRole.surfaceMuted, in: Capsule())
                                .fixedSize()
                        }
                    }
                    if let session {
                        V2SessionClock(session: session) { delta in
                            Text("计时中 · 本段 \(duration(session.currentElapsedSeconds + delta))")
                        }
                            .font(V2Theme.TypeRole.bodySmall)
                            .foregroundStyle(V2Theme.ColorRole.taskActive)
                    }
                    Text(item.detail)
                        .font(V2Theme.TypeRole.bodySmall)
                        .foregroundStyle(V2Theme.ColorRole.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(settled ? 10 : 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(item.kind != .task && session == nil)
            .accessibilityIdentifier(session != nil ? "today.queue.\(item.title)" : "today.plan.\(item.title)")
            .accessibilityLabel("\(item.timeLabel) \(item.title) \(skipped ? "今天没做，" : settled ? "已完成，" : "")\(item.detail)")
            .accessibilityValue(session != nil ? "计时中" : skipped ? "今天没做" : settled ? "已完成" : "未完成")
            .accessibilityHint(session != nil ? "查看当前计时任务" : "点按查看任务操作")

            if let plan = editablePlan {
                Button {
                    guard store.validateTodayPlan(item) else { return }
                    editingPlan = plan
                } label: {
                    Label(plan.startAt == nil ? "设置时间" : "修改时间", systemImage: "clock")
                        .font(.subheadline)
                        .foregroundStyle(V2Theme.blue)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .accessibilityLabel("\(item.title)，\(plan.startAt == nil ? "设置计划时间" : "修改计划时间")")
                .accessibilityIdentifier("today.time.\(item.title)")
            }

            if item.kind == .task && session == nil && selected {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: actionMinimumWidth), spacing: 8)], spacing: 8) {
                    if let taskID = item.taskID {
                        Button("详情", systemImage: "doc.text") {
                            store.taskNavigation = .init(taskID: taskID, destination: .list, openDetails: true)
                        }.accessibilityIdentifier("today.details.\(item.title)")
                    }
                    if settled {
                        Button("恢复", systemImage: "arrow.uturn.backward") { store.restoreTodayItem(item) }
                            .accessibilityIdentifier("today.restore.\(item.title)")
                    } else {
                        Button("开始 / 继续", systemImage: "play.fill") { store.startTodayItem(item) }
                            .accessibilityIdentifier("today.start.\(item.title)")
                        Button("Zen", systemImage: "leaf.fill") {
                            guard store.validateTodayPlan(item) else { return }
                            store.startZen(planItemID: item.planItemID, taskID: item.taskID, title: item.title)
                        }
                        .accessibilityIdentifier("today.zen.\(item.title)")
                        Button("完成", systemImage: "checkmark") { store.completeTodayItem(item) }
                            .accessibilityIdentifier("today.complete.\(item.title)")
                        if let plan = store.dailyPlan(for: item) {
                            Button("今天没做", systemImage: "minus.circle") { _ = store.setDailyPlanStatus(plan, status: .notCompleted) }
                                .accessibilityIdentifier("today.skip.\(item.title)")
                        }
                    }
                }
                .buttonStyle(V2TodayPlanActionStyle())
                .padding(.horizontal, settled ? 10 : 14)
                .padding(.bottom, settled ? 10 : 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(settled && !selected ? .clear : V2Theme.ColorRole.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(selected ? V2Theme.blue.opacity(0.3) : .clear))
    }

    private func duration(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    }
}

private struct V2TodayPlanActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(V2Theme.TypeRole.labelMedium)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(V2Theme.ColorRole.primary)
            .background(V2Theme.ColorRole.primaryContainer, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
