import SwiftUI
import UIKit

// Isolated visual study. Uses the production V2Theme; never reads or writes user tasks.
enum GrowthStudy: String, CaseIterable {
    case a, b, c, d
    var name: String {
        switch self {
        case .a: "自然舒展"
        case .b: "对称树冠"
        case .c: "单侧枝条"
        case .d: "聚焦生长"
        }
    }
}

private let titles = ["看懂主旋律曲谱", "慢速完整弹一遍", "难段 10 秒弹原速", "双手配合弹顺难段", "跟节拍器连贯弹奏", "录下完整的一遍"]
private let tones = [V2Theme.ColorRole.goalTeal, V2Theme.ColorRole.goalBlue,
                     V2Theme.ColorRole.goalOrange, V2Theme.ColorRole.goalViolet,
                     V2Theme.ColorRole.goalRose, V2Theme.ColorRole.goalTeal]

private struct WaterLevel: View {
    var value: CGFloat = 1.0 / 3
    var diameter: CGFloat = 24
    var body: some View {
        ZStack(alignment: .bottom) {
            Circle().fill(V2Theme.ColorRole.surface)
            Rectangle().fill(V2Theme.ColorRole.taskComplete)
                .frame(height: diameter * value)
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(V2Theme.ColorRole.taskComplete.opacity(0.65), lineWidth: 1.3))
        .accessibilityLabel("已完成六项中的两项")
    }
}

private struct TaskTip: View {
    let index: Int
    var width: CGFloat = 164
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(String(format: "%02d", index + 1)).monospacedDigit()
                if index < 2 {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    Text("已完成")
                } else if index == 2 {
                    Text("下一步")
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(index < 2 ? V2Theme.ColorRole.taskComplete : tones[index])
            Text(titles[index])
                .font(.system(size: compact ? 14 : 16, weight: index == 2 ? .semibold : .medium))
                .foregroundStyle(index < 2 ? V2Theme.ColorRole.textSecondary : V2Theme.ink)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width, height: compact ? 45 : 52, alignment: .bottomLeading)
    }
}

struct GrowthTreeStudy: View {
    let study: GrowthStudy
    private let trunk = Color(red: 0.61, green: 0.68, blue: 0.65)

    var body: some View {
        ZStack(alignment: .topLeading) {
            V2Theme.page
            header
            if study == .d { focusedTree } else { fullTree }
            if study == .d { focusPanel } else { nextStep }
            navigation
        }
        .frame(width: 430, height: 932)
        .foregroundStyle(V2Theme.ink)
        .environment(\.colorScheme, .light)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("任务").font(.system(size: 14, weight: .medium)).foregroundStyle(V2Theme.secondary)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(V2Theme.tertiary)
                Text("成长").font(.system(size: 14, weight: .semibold))
                Spacer()
                Image(systemName: "ellipsis").font(.system(size: 23, weight: .medium))
            }
            HStack(alignment: .firstTextBaseline) {
                Text("我的成长").font(V2Theme.TypeRole.displayMedium)
                Spacer()
                Text("2").foregroundStyle(V2Theme.ColorRole.taskComplete)
                    .font(.system(size: 25, weight: .semibold, design: .rounded))
                Text("/ 6 次成功").foregroundStyle(V2Theme.secondary).font(.system(size: 12, weight: .medium))
            }
            Text("从一首歌开始。").font(.system(size: 14)).foregroundStyle(V2Theme.secondary)
        }
        .frame(width: 374).position(x: 215, y: 114)
    }

    private var fullTree: some View {
        ZStack(alignment: .topLeading) {
            switch study {
            case .a: organic
            case .b: canopy
            case .c: unilateral
            case .d: EmptyView()
            }
        }.frame(width: 430, height: 560).offset(y: 182)
    }

    // The paths intentionally include the text underline: the branch and the label are one shape.
    private func branch(_ index: Int, start: CGPoint, control1: CGPoint, control2: CGPoint,
                        end: CGPoint, tipX: CGFloat, tipWidth: CGFloat = 164,
                        compact: Bool = false) -> some View {
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: start)
                p.addCurve(to: end, control1: control1, control2: control2)
                p.addLine(to: CGPoint(x: tipX < end.x ? tipX : tipX + tipWidth, y: end.y))
            }.stroke(tones[index].opacity(index < 2 ? 0.52 : 0.82), style: StrokeStyle(lineWidth: index == 2 ? 2.3 : 1.7, lineCap: .round, lineJoin: .round))
            TaskTip(index: index, width: tipWidth, compact: compact)
                .position(x: tipX + tipWidth / 2, y: end.y - (compact ? 28 : 32))
        }
    }

    private func root(x: CGFloat, y: CGFloat) -> some View {
        VStack(spacing: 5) {
            Text("弹会《爱乐之城》").font(.system(size: 20, weight: .semibold, design: .rounded))
            Text("我的第一棵音乐树").font(.system(size: 11)).foregroundStyle(V2Theme.secondary)
        }.frame(width: 240).position(x: x, y: y)
    }

    private var organic: some View {
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: CGPoint(x: 214, y: 461))
                p.addCurve(to: .init(x: 215,y: 406), control1: .init(x: 217,y: 444), control2: .init(x: 217,y: 423))
                p.addCurve(to: .init(x: 214,y: 372), control1: .init(x: 215,y: 394), control2: .init(x: 214,y: 383))
                p.addCurve(to: .init(x: 208,y: 300), control1: .init(x: 214,y: 350), control2: .init(x: 210,y: 320))
                p.addCurve(to: .init(x: 204,y: 245), control1: .init(x: 208,y: 280), control2: .init(x: 204,y: 263))
                p.addCurve(to: .init(x: 212,y: 174), control1: .init(x: 204,y: 220), control2: .init(x: 209,y: 197))
                p.addCurve(to: .init(x: 221,y: 110), control1: .init(x: 214,y: 154), control2: .init(x: 221,y: 133))
            }.stroke(trunk, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            branch(0, start: .init(x: 215,y: 406), control1: .init(x: 199,y: 406), control2: .init(x: 194,y: 361), end: .init(x: 192,y: 361), tipX: 28)
            branch(1, start: .init(x: 214,y: 372), control1: .init(x: 228,y: 367), control2: .init(x: 232,y: 312), end: .init(x: 238,y: 312), tipX: 238)
            branch(2, start: .init(x: 208,y: 300), control1: .init(x: 197,y: 289), control2: .init(x: 197,y: 249), end: .init(x: 192,y: 249), tipX: 28)
            branch(3, start: .init(x: 204,y: 245), control1: .init(x: 228,y: 230), control2: .init(x: 228,y: 200), end: .init(x: 238,y: 200), tipX: 238)
            branch(4, start: .init(x: 212,y: 174), control1: .init(x: 196,y: 164), control2: .init(x: 198,y: 137), end: .init(x: 192,y: 137), tipX: 28)
            branch(5, start: .init(x: 221,y: 110), control1: .init(x: 229,y: 101), control2: .init(x: 230,y: 88), end: .init(x: 238,y: 88), tipX: 238)
            WaterLevel().position(x: 215,y: 406)
            root(x: 215,y: 492)
        }
    }

    private var canopy: some View {
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: .init(x: 215,y: 461)); p.addLine(to: .init(x: 215,y: 388))
                p.move(to: .init(x: 215,y: 388))
                p.addCurve(to: .init(x: 195,y: 357), control1: .init(x: 205,y: 377), control2: .init(x: 199,y: 370))
                p.addCurve(to: .init(x: 183,y: 282), control1: .init(x: 183,y: 334), control2: .init(x: 181,y: 302))
                p.addCurve(to: .init(x: 188,y: 208), control1: .init(x: 183,y: 260), control2: .init(x: 188,y: 231))
                p.move(to: .init(x: 215,y: 388))
                p.addCurve(to: .init(x: 237,y: 344), control1: .init(x: 225,y: 375), control2: .init(x: 231,y: 362))
                p.addCurve(to: .init(x: 248,y: 272), control1: .init(x: 246,y: 319), control2: .init(x: 250,y: 297))
                p.addCurve(to: .init(x: 244,y: 196), control1: .init(x: 248,y: 246), control2: .init(x: 244,y: 221))
            }.stroke(trunk, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            branch(0, start: .init(x: 195,y: 357), control1: .init(x: 184,y: 337), control2: .init(x: 179,y: 328), end: .init(x: 173,y: 328), tipX: 25, tipWidth: 148)
            branch(1, start: .init(x: 237,y: 344), control1: .init(x: 249,y: 333), control2: .init(x: 252,y: 328), end: .init(x: 257,y: 328), tipX: 257, tipWidth: 148)
            branch(2, start: .init(x: 183,y: 282), control1: .init(x: 178,y: 268), control2: .init(x: 179,y: 225), end: .init(x: 173,y: 225), tipX: 25, tipWidth: 148)
            branch(3, start: .init(x: 248,y: 272), control1: .init(x: 254,y: 261), control2: .init(x: 252,y: 225), end: .init(x: 257,y: 225), tipX: 257, tipWidth: 148)
            branch(4, start: .init(x: 188,y: 208), control1: .init(x: 180,y: 178), control2: .init(x: 181,y: 122), end: .init(x: 173,y: 122), tipX: 25, tipWidth: 148)
            branch(5, start: .init(x: 244,y: 196), control1: .init(x: 251,y: 169), control2: .init(x: 251,y: 122), end: .init(x: 257,y: 122), tipX: 257, tipWidth: 148)
            WaterLevel().position(x: 215,y: 388)
            root(x: 215,y: 492)
        }
    }

    private var unilateral: some View {
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: .init(x: 215,y: 472))
                p.addCurve(to: .init(x: 65,y: 445), control1: .init(x: 181,y: 472), control2: .init(x: 65,y: 482))
                p.addLine(to: .init(x: 65,y: 313))
                p.addCurve(to: .init(x: 72,y: 247), control1: .init(x: 65,y: 290), control2: .init(x: 72,y: 270))
                p.addLine(to: .init(x: 72,y: 115))
            }.stroke(trunk, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            ForEach(0..<6) { i in
                let y = CGFloat(421 - i * 66)
                branch(i, start: .init(x: i < 3 ? 65 : 72,y: y + 24), control1: .init(x: 92,y: y + 23), control2: .init(x: 100,y: y), end: .init(x: 127,y: y), tipX: 127, tipWidth: 262)
            }
            WaterLevel().position(x: 65,y: 445)
            root(x: 215,y: 502)
        }
    }

    private var focusedTree: some View {
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: .init(x: 215,y: 354))
                p.addCurve(to: .init(x: 211,y: 322), control1: .init(x: 215,y: 343), control2: .init(x: 211,y: 333))
                p.addLine(to: .init(x: 211,y: 132))
            }.stroke(trunk, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            ForEach(0..<6) { i in
                let left = i % 2 == 0
                let y = CGFloat(278 - (i / 2) * 84) - (left ? 0 : 22)
                branch(i, start: .init(x: 211,y: y + 44), control1: .init(x: left ? 190 : 232,y: y + 37), control2: .init(x: left ? 190 : 232,y: y), end: .init(x: left ? 190 : 240,y: y), tipX: left ? 30 : 240, tipWidth: 160, compact: true)
            }
            WaterLevel().position(x: 211,y: 322)
            root(x: 215,y: 382)
        }.frame(width: 430,height: 430).offset(y: 183)
    }

    private var nextStep: some View {
        VStack(alignment: .leading, spacing: 11) {
            Rectangle().fill(V2Theme.line).frame(height: 0.5)
            HStack {
                VStack(alignment: .leading,spacing: 6) {
                    Text("下一次小小的成功").font(.system(size: 11, weight: .medium)).foregroundStyle(V2Theme.secondary)
                    Text(titles[2]).font(.system(size: 16, weight: .semibold))
                }
                Spacer()
                Image(systemName: "arrow.up.right").font(.system(size: 18, weight: .medium)).foregroundStyle(V2Theme.ColorRole.goalOrange)
            }
        }.frame(width: 374).position(x: 215,y: 782)
    }

    private var focusPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("03 / 下一次成功").font(.system(size: 11, weight: .semibold)).foregroundStyle(V2Theme.ColorRole.goalOrange)
                Spacer()
                Image(systemName: "pencil").font(.system(size: 14)).foregroundStyle(V2Theme.secondary)
            }
            Text(titles[2]).font(.system(size: 22,weight: .semibold))
            Text("挑最难的 10 秒，按原速连弹 3 次。\n先把这一小段弹顺，不急着弹整首。")
                .font(.system(size: 14)).foregroundStyle(V2Theme.secondary).lineSpacing(5)
            HStack {
                Image(systemName: "play.fill")
                Text("开始练习")
                Spacer()
                Text("约 15 分钟").font(.system(size: 12, weight: .regular)).opacity(0.85)
            }.font(.system(size: 15,weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal,16).frame(height: 45)
                .background(V2Theme.ColorRole.primary,in: RoundedRectangle(cornerRadius: 14))
        }.padding(20).frame(width: 382)
            .background(V2Theme.panel,in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(V2Theme.line.opacity(0.6),lineWidth: 0.6))
            .position(x: 215,y: 721)
    }

    private var navigation: some View {
        VStack(spacing: 0) {
            Rectangle().fill(V2Theme.line.opacity(0.6)).frame(height: 0.5)
            HStack(spacing: 0) {
                navItem("calendar", "今天", selected: false)
                navItem("square.3.layers.3d", "任务", selected: true)
                navItem("square.and.pencil", "随手记", selected: false)
                navItem("ellipsis.circle", "更多插件", selected: false)
            }.padding(.top,14)
            Capsule().fill(V2Theme.ink).frame(width: 134,height: 5).padding(.top,22)
        }.frame(width: 430,height: 88,alignment: .top)
            .background(V2Theme.panel.opacity(0.92)).position(x: 215,y: 888)
    }

    private func navItem(_ symbol: String, _ title: String, selected: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 22,weight: .regular))
            Text(title).font(.system(size: 10,weight: selected ? .semibold : .regular))
        }.foregroundStyle(selected ? V2Theme.blue : V2Theme.secondary).frame(maxWidth: .infinity)
    }
}

@main
struct GrowthTreeReviewApp: App {
    @State private var exported = false
    var body: some Scene {
        WindowGroup {
            Text(exported ? "四版原生预览已导出" : "正在导出成长树预览…")
                .task { if !exported { exportPreviews(); exported = true } }
        }
    }

    @MainActor private func exportPreviews() {
        let dir = URL.documentsDirectory.appending(path: "growth-review")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for study in GrowthStudy.allCases {
                let renderer = ImageRenderer(content: GrowthTreeStudy(study: study).environment(\.locale, Locale(identifier: "zh_CN")))
                renderer.scale = 3
                renderer.isOpaque = true
                guard let data = renderer.uiImage?.pngData() else { fatalError("Render failed: \(study)") }
                try data.write(to: dir.appending(path: "growth-\(study.rawValue).png"))
            }
            try "iOS \(UIDevice.current.systemVersion); SwiftUI ImageRenderer; 430×932 pt @3x; synthetic data".write(to: dir.appending(path: "provenance.txt"), atomically: true, encoding: .utf8)
        } catch { fatalError("Export failed: \(error)") }
    }
}
