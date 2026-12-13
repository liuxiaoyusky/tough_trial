import SwiftUI
import ToughTrialV2Core

struct V2ActivityTimeView: View {
    @ObservedObject var store: V2AppStore
    @State var date: Date
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 10)) { clock in
                let report = V2ActivityTimeReport.calculate(date: date, now: clock.date, calendar: store.calendar,
                    segments: store.engine.snapshot.executionSegments, tasks: store.engine.snapshot.tasks,
                    tags: store.engine.snapshot.activityTags)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        DatePicker("日期", selection: $date, displayedComponents: .date)
                            .accessibilityIdentifier("activityTime.date")
                        Text("已记录任务用时占比").font(.title2.bold())
                        Text("按当前标签汇总 · \(duration(report.totalDuration))")
                            .foregroundStyle(.secondary)
                        if report.hasOverlappingSegments {
                            Label("存在重叠记录，待核对。下方是任务累计用时，不代表无重叠的个人时间占比。", systemImage: "exclamationmark.triangle")
                                .font(.subheadline).foregroundStyle(.orange)
                                .accessibilityIdentifier("activityTime.overlap")
                        }
                        if report.totalDuration == 0 {
                            ContentUnavailableView("这一天还没有计时记录", systemImage: "clock",
                                description: Text("开始任务计时后，这里会显示实际投入；计划时长不计入。"))
                        } else {
                            ForEach(report.groups) { group in
                                DisclosureGroup {
                                    ForEach(group.tags) { tag in
                                        row(tag.name + (tag.archived ? " · 已停用" : ""), duration: tag.duration, fraction: tag.fractionOfRecordedTime)
                                    }
                                } label: { row(group.id, duration: group.duration, fraction: group.fractionOfRecordedTime) }
                                .accessibilityIdentifier("activityTime.group.\(group.id)")
                            }
                            if report.unclassifiedDuration > 0 {
                                row("待分类", duration: report.unclassifiedDuration, fraction: report.unclassifiedFractionOfRecordedTime)
                            }
                            Text("仅包含已记录的任务用时，不是全天 24 小时。暂停不累计，跨午夜按日拆分。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding(22)
                }
            }
            .navigationTitle("时间投入")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .background(V2Theme.page)
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 500)
        #endif
    }
    private func row(_ title: String, duration seconds: TimeInterval, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(duration(seconds)) · \(Int((fraction * 100).rounded()))%")
                    .monospacedDigit().font(.subheadline)
            }
            ProgressView(value: fraction).tint(V2Theme.blue)
        }.padding(.vertical, 6).accessibilityElement(children: .combine)
    }
    private func duration(_ value: TimeInterval) -> String {
        let seconds = max(0, Int(value))
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分钟" }
        return "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分钟"
    }
}
