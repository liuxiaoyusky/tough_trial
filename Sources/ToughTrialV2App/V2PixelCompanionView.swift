import ImageIO
import SwiftUI

struct V2PixelCompanion: Codable, Equatable, Identifiable, Sendable {
    enum Series: String, Codable, CaseIterable, Identifiable, Sendable {
        case cozy, mon, morimens

        var id: Self { self }
        var title: String {
            switch self {
            case .cozy: "治愈日常"
            case .mon: "衣帽小兽"
            case .morimens: "星海人偶"
            }
        }
    }

    enum Scene: String, Codable, CaseIterable, Identifiable, Sendable {
        case deep, light, read, rest, shuffle

        var id: Self { self }
        var title: String {
            switch self {
            case .deep: "专注"
            case .light: "轻任务"
            case .read: "阅读"
            case .rest: "放空"
            case .shuffle: "洗牌"
            }
        }

        var colors: [Color] {
            switch self {
            case .deep: [Color(rgb: 0xFFF6E5), Color(rgb: 0xFFD99D)]
            case .light: [Color(rgb: 0xF1F8E7), Color(rgb: 0xBEDAAF)]
            case .read: [Color(rgb: 0xF9F5FF), Color(rgb: 0xD1C6EF)]
            case .rest: [Color(rgb: 0xF2F8FD), Color(rgb: 0xAECDE7)]
            case .shuffle: [V2Theme.ColorRole.surfaceRaised, V2Theme.ColorRole.surfaceMuted]
            }
        }
    }

    let id: String
    let title: String
    let series: Series
    let seriesLabel: String
    let scene: Scene
    let caption: String
    let filename: String
    let frames: Int
    let durationMs: Int
    let tag: String
}

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct V2PixelCompanionCatalog: Sendable {
    static let shared = V2PixelCompanionCatalog()
    static let preferenceKey = "focus.pixelCompanionID"

    private struct Manifest: Decodable {
        let version: Int
        let items: [V2PixelCompanion]
    }

    let items: [V2PixelCompanion]
    private let directory: URL?

    init(bundle: Bundle = .main) {
        let url = bundle.url(forResource: "manifest", withExtension: "json", subdirectory: "PixelCompanions")
        directory = url?.deletingLastPathComponent()
        if let url, let data = try? Data(contentsOf: url),
           let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.version == 1 {
            items = manifest.items
        } else { items = [] }
    }

    func url(for item: V2PixelCompanion) -> URL? {
        directory?.appendingPathComponent(item.filename)
    }

    func filtered(query: String = "", series: V2PixelCompanion.Series? = nil,
                  scene: V2PixelCompanion.Scene? = nil) -> [V2PixelCompanion] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            (series == nil || item.series == series) && (scene == nil || item.scene == scene) &&
            (text.isEmpty || [item.title, item.seriesLabel, item.tag, item.caption].contains { $0.localizedStandardContains(text) })
        }
    }

    func choose(scene: V2PixelCompanion.Scene, series: V2PixelCompanion.Series? = nil,
                preferredID: String = "", excluding previousID: String? = nil) -> V2PixelCompanion? {
        if scene != .shuffle, let preferred = items.first(where: { $0.id == preferredID }) { return preferred }
        let candidates = filtered(series: series, scene: scene)
        let pool = candidates.isEmpty ? filtered(scene: scene) : candidates
        return pool.filter { $0.id != previousID }.randomElement() ?? pool.first
    }
}

final class V2PixelGIFFrames: Sendable {
    let images: [CGImage]
    let endTimes: [TimeInterval]
    var duration: TimeInterval { endTimes.last ?? 0 }

    init?(url: URL, firstFrameOnly: Bool) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        var images: [CGImage] = []
        var endTimes: [TimeInterval] = []
        var elapsed: TimeInterval = 0
        for index in 0..<(firstFrameOnly ? 1 : CGImageSourceGetCount(source)) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { break }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ??
                (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            elapsed += delay.isFinite && delay > 0 ? delay : 0.1
            images.append(image)
            endTimes.append(elapsed)
        }
        guard !images.isEmpty else { return nil }
        self.images = images
        self.endTimes = endTimes
    }

    func index(at elapsed: TimeInterval) -> Int {
        let phase = max(0, elapsed).truncatingRemainder(dividingBy: duration)
        return endTimes.firstIndex { phase < $0 } ?? 0
    }
}

private actor V2PixelGIFCache {
    static let shared = V2PixelGIFCache()
    private let cache = NSCache<NSString, V2PixelGIFFrames>()

    init() { cache.totalCostLimit = 16 * 1024 * 1024 }

    func load(url: URL, still: Bool) -> V2PixelGIFFrames? {
        guard !Task.isCancelled else { return nil }
        let key = (url.absoluteString + (still ? "#still" : "")) as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let frames = V2PixelGIFFrames(url: url, firstFrameOnly: still) else { return nil }
        cache.setObject(frames, forKey: key, cost: frames.images.reduce(0) { $0 + $1.bytesPerRow * $1.height })
        return frames
    }
}

struct V2PixelGIFImageView: View {
    let companion: V2PixelCompanion
    var stillOnly: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    #endif
    @State private var frames: V2PixelGIFFrames?
    @State private var start = Date()
    @State private var loadedID: String?

    private var still: Bool {
        if stillOnly { return true }
        #if os(macOS)
        return reduceMotion || scenePhase != .active || controlActiveState == .inactive
        #else
        return reduceMotion || scenePhase != .active
        #endif
    }
    private var loadID: String { companion.id + (still ? "#still" : "") }

    var body: some View {
        Group {
            if let frames, loadedID == companion.id {
                if still || frames.images.count < 2 {
                    image(frames.images[0])
                } else {
                    TimelineView(.periodic(from: start, by: 0.12)) { tick in
                        image(frames.images[frames.index(at: tick.date.timeIntervalSince(start))])
                    }
                }
            } else {
                Color.clear.aspectRatio(4 / 3, contentMode: .fit)
            }
        }
        .accessibilityHidden(true)
        .task(id: loadID) {
            guard let url = V2PixelCompanionCatalog.shared.url(for: companion) else { return }
            let value = await V2PixelGIFCache.shared.load(url: url, still: still)
            guard !Task.isCancelled else { return }
            frames = value
            loadedID = companion.id
            start = .now
        }
        .onDisappear { frames = nil }
    }

    private func image(_ cgImage: CGImage) -> some View {
        GeometryReader { geometry in
            let fit = min(geometry.size.width / CGFloat(cgImage.width), geometry.size.height / CGFloat(cgImage.height))
            let pixels = floor(fit * displayScale)
            let imageScale = pixels >= 1 ? pixels / displayScale : fit
            Image(decorative: cgImage, scale: 1)
                .interpolation(.none)
                .resizable()
                .aspectRatio(4 / 3, contentMode: .fit)
                .frame(width: CGFloat(cgImage.width) * imageScale, height: CGFloat(cgImage.height) * imageScale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.aspectRatio(4 / 3, contentMode: .fit)
    }
}

struct V2PixelCompanionGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(V2PixelCompanionCatalog.preferenceKey) private var preferredID = ""
    @State private var series: V2PixelCompanion.Series?
    @State private var scene: V2PixelCompanion.Scene?
    @State private var query = ""
    @State private var preview: V2PixelCompanion?
    private let catalog = V2PixelCompanionCatalog.shared

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextField("搜索伙伴名称", text: $query)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("pixel.gallery.search")
                HStack {
                    Picker("系列", selection: $series) {
                        Text("全部 \(catalog.items.count)").tag(nil as V2PixelCompanion.Series?)
                        ForEach(V2PixelCompanion.Series.allCases) { value in
                            Text("\(value.title) \(catalog.filtered(series: value).count)").tag(Optional(value))
                        }
                    }
                    Picker("场景", selection: $scene) {
                        Text("全部场景").tag(nil as V2PixelCompanion.Scene?)
                        ForEach(V2PixelCompanion.Scene.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                }.pickerStyle(.menu)
                if let preferred = catalog.items.first(where: { $0.id == preferredID }) {
                    HStack {
                        Text("优先陪伴 · " + preferred.title).font(.subheadline)
                        Spacer()
                        Button("恢复按场景随机") { preferredID = "" }
                    }
                }
                ScrollView {
                    let results = catalog.filtered(query: query, series: series, scene: scene)
                    if results.isEmpty {
                        ContentUnavailableView("没有找到伙伴", systemImage: "sparkles", description: Text("试试其他名称或筛选条件。"))
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 12)], spacing: 12) {
                        ForEach(results) { item in
                            Button { preview = item } label: {
                                VStack(spacing: 6) {
                                    V2PixelGIFImageView(companion: item, stillOnly: true).frame(height: 72)
                                    Text(item.title).font(.subheadline.weight(.semibold))
                                    Text(item.scene.title).font(.caption).foregroundStyle(V2Theme.secondary)
                                }
                                .frame(maxWidth: .infinity).padding(8)
                                .background(item.scene.colors[0], in: RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("pixel.gallery.\(item.id)")
                        }
                    }
                }
            }
            .padding(16).background(V2Theme.page)
            .navigationTitle("像素伙伴图鉴").v2InlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
            .navigationDestination(item: $preview) { item in
                ScrollView {
                    VStack(spacing: 16) {
                        Button("返回图鉴", systemImage: "chevron.left") { preview = nil }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        V2PixelGIFImageView(companion: item)
                            .frame(maxWidth: 320)
                            .background(item.scene.colors[0], in: RoundedRectangle(cornerRadius: 22))
                        Text(item.caption)
                        Button(preferredID == item.id ? "恢复按场景随机" : "设为优先陪伴") {
                            preferredID = preferredID == item.id ? "" : item.id
                        }.buttonStyle(.borderedProminent)
                    }.frame(maxWidth: .infinity).padding(24)
                }.background(V2Theme.page).navigationTitle(item.title)
            }
        }
        .preferredColorScheme(.light)
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
    }
}

extension V2PixelCompanion: Hashable {}
