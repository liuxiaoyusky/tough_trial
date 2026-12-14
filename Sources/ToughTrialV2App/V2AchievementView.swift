import SwiftUI
import ToughTrialV2Core

struct V2AchievementButton: View {
    let store: V2AppStore
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            #if os(iOS)
            VStack(spacing: 3) {
                Image(systemName: "medal").font(.title3)
                Text("成就").font(V2Theme.TypeRole.labelSmall)
            }
            .foregroundStyle(V2Theme.ColorRole.onTaskPausedContainer)
            .frame(width: 44, height: 54)
            .background(V2Theme.ColorRole.taskPausedContainer, in: RoundedRectangle(cornerRadius: 16))
            #else
            Label("成就", systemImage: "medal")
            #endif
        }
        #if os(iOS)
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel("成就")
        .accessibilityIdentifier("recall.achievements")
        .sheet(isPresented: $showing) {
            V2AchievementView(snapshot: store.engine.snapshot)
                #if os(macOS)
                .frame(width: 560, height: 438)
                #endif
        }
    }
}

private struct V2AchievementView: View {
    let snapshot: V2AppSnapshot
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var cards: [V2AchievementCard] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("成就卡").font(.title2.bold())
                Spacer()
                if !cards.isEmpty {
                    Text("已解锁 \(cards.filter(\.isUnlocked).count) / \(cards.count)")
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .accessibilityIdentifier("achievements.count")
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭成就卡")
                .accessibilityIdentifier("achievements.close")
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.vertical, 10)

            ScrollView {
                if cards.isEmpty {
                    ProgressView("正在整理成就…").padding()
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 260 : 145), spacing: 12)], spacing: 12) {
                        ForEach(cards) { card in
                            AchievementTile(card: card)
                        }
                    }
                    .padding(.horizontal, 16)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    Text("按本机已保存的记录统计。计时在暂停或结束后计入，天数无需连续。")
                        .font(.footnote).foregroundStyle(V2Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                }
            }
        }
        .foregroundStyle(V2Theme.ink)
        .v2ScreenBackground()
        .task {
            let result = await Self.load(snapshot)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { cards = result }
        }
    }

    @concurrent
    private static func load(_ snapshot: V2AppSnapshot) async -> [V2AchievementCard] {
        V2AchievementCard.cards(in: snapshot)
    }
}

private struct AchievementTile: View {
    let card: V2AchievementCard

    private var details: (title: String, rule: String, symbol: String, color: Color) {
        switch card.id {
        case .firstTask: ("第一步", "完成 1 个任务", "flag.fill", V2Theme.ColorRole.onTaskActiveContainer)
        case .focus: ("专注一刻", "单段计时满 15 分钟", "timer", V2Theme.ColorRole.onPrimaryContainer)
        case .firstRecall: ("写给自己", "保存第一篇回想", "pencil.and.outline", V2Theme.ColorRole.onTaskPausedContainer)
        case .sevenDays: ("七日足迹", "在 7 个不同日子计时", "shoeprints.fill", V2Theme.ColorRole.onTaskPausedContainer)
        case .hundredTasks: ("积少成多", "完成 100 个任务", "mountain.2.fill", V2Theme.ColorRole.onTaskActiveContainer)
        case .thirtyRecalls: ("三十页", "累计 30 天写回想", "books.vertical.fill", V2Theme.ColorRole.onPrimaryContainer)
        }
    }

    var body: some View {
        let info = details
        let color = card.isUnlocked ? info.color : V2Theme.secondary
        let progress = "\(card.progress) / \(card.goal)"
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ZStack {
                    if card.isUnlocked {
                        Image(systemName: "seal.fill").resizable().foregroundStyle(color.gradient)
                    } else {
                        Circle().fill(color.opacity(0.08))
                        Circle().strokeBorder(color.opacity(0.42), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    Image(systemName: info.symbol)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(card.isUnlocked ? V2Theme.ColorRole.textInverse : color)
                }
                .frame(width: 44, height: 44)
                Spacer(minLength: 2)
                Label(card.isUnlocked ? "已解锁" : "未解锁", systemImage: card.isUnlocked ? "checkmark" : "lock")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(info.title).font(.headline)
                Text(info.rule).font(.caption).foregroundStyle(V2Theme.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                GeometryReader { bounds in
                    Capsule().fill(color.opacity(0.12))
                    Capsule().fill(color)
                        .frame(width: bounds.size.width * CGFloat(card.progress) / CGFloat(card.goal))
                }
                .frame(height: 5)
                Text(progress).font(.caption.monospacedDigit()).foregroundStyle(color).fixedSize()
            }
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 18).fill(V2Theme.panel)
            if card.isUnlocked { RoundedRectangle(cornerRadius: 18).fill(color.opacity(0.06)) }
        }
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(card.isUnlocked ? color.opacity(0.38) : V2Theme.line))
        .accessibilityElement(children: .ignore)
        #if os(macOS)
        .accessibilityLabel("\(info.title)，\(info.rule)，\(card.isUnlocked ? "已解锁" : "未解锁")，\(progress)")
        #else
        .accessibilityLabel("\(info.title)，\(info.rule)")
        .accessibilityValue((card.isUnlocked ? "已解锁，" : "未解锁，") + progress)
        #endif
        .accessibilityIdentifier("achievement." + card.id.rawValue)
    }
}
