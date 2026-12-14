import SwiftUI
import CoreText
import ToughTrialV2Core

/// Shared upright growth-tree canvas used by the iPhone and Mac task workspaces.
/// The layout is measured in world coordinates; the viewport transform is kept
/// here so changes to a branch do not reset the user's current view.
struct V2GrowthTreeCanvas: View {
    var root: V2GrowthTreeLayout.Node
    @Binding var selectedID: String?
    @Binding var expanded: Set<String>
    @Binding var focusID: String?
    var fitRequest: Int
    var onOpen: (String) -> Void
    var onFocus: (String) -> Void

    @State private var zoom: CGFloat = 0
    @State private var pan = CGSize.zero
    @State private var dragOrigin: CGSize?
    @State private var magnifyOrigin: CGFloat?
    @State private var cachedLayout: V2GrowthTreeLayout.Result?
    @State private var pendingFit: Measurement?
    @State private var lastRootID = ""
    @State private var lastExpanded: Set<String> = []
    @State private var viewportSize = CGSize.zero

    private struct Measurement: Equatable, Sendable {
        let root: V2GrowthTreeLayout.Node
        let expanded: Set<String>
    }

    var body: some View {
        GeometryReader { viewport in
            let request = root.id == lastRootID ? Measurement(root: root, expanded: expanded) : nil
            ZStack {
                if let cachedLayout, request != nil {
                    canvas(cachedLayout)
                } else {
                    Color(red: 0.973, green: 0.980, blue: 0.969)
                        .overlay { ProgressView().accessibilityLabel("正在排列成长树") }
                }
            }
            .onChange(of: viewport.size, initial: true) { _, size in viewportSize = size }
            .onChange(of: root.id, initial: true) { _, newID in
                guard newID != lastRootID else { return }
                saveCurrentRoot()
                restoreExpansion(rootID: newID)
            }
            .onChange(of: fitRequest) { _, _ in
                requestFit()
            }
            .task(id: request) {
                guard let request, !Task.isCancelled, request.root.id == lastRootID, request.expanded == expanded else { return }
                if lastExpanded != request.expanded {
                    lastExpanded = request.expanded
                    UserDefaults.standard.set(Array(lastExpanded).sorted(), forKey: expandedStorageKey(request.root.id))
                }
                let measured = await Task.detached(priority: .userInitiated) {
                    V2GrowthTreeLayout.layout(root: request.root, expanded: request.expanded)
                }.value
                // Changing roots, editing, folding or leaving cancels the old view task.
                guard !Task.isCancelled, request.root.id == lastRootID, request.expanded == expanded else { return }
                if cachedLayout == nil {
                    restoreViewport(layout: measured, viewport: viewportSize)
                } else if let focusID, cachedLayout?.entry(id: focusID) == nil, measured.entry(id: focusID) != nil {
                    focus(focusID, layout: measured, fittedScale: fitScale(for: measured, in: viewportSize))
                } else {
                    preserveViewportAnchor(layout: measured, viewport: viewportSize,
                                           fittedScale: fitScale(for: measured, in: viewportSize))
                }
                // A user can ask to fit while the preceding layout is still visible.
                if pendingFit == request {
                    fit(to: fitScale(for: measured, in: viewportSize))
                    saveViewport(for: request.root.id)
                }
                pendingFit = nil
                cachedLayout = measured
            }
        }
        .onDisappear { saveCurrentRoot() }
    }

    private func canvas(_ measured: V2GrowthTreeLayout.Result) -> some View {
        GeometryReader { viewport in
            let size = viewport.size
            let fittedScale = fitScale(for: measured, in: size)
            let activeScale = zoom > 0 ? zoom : fittedScale
            let center = CGPoint(x: size.width / 2 + pan.width, y: size.height / 2 + pan.height)
            let region = V2GrowthTreeArtwork.drawingBounds(layout: measured, viewport: size, pan: pan, scale: activeScale)
            let visibleTargets = hitTargets(for: measured, viewport: size, scale: activeScale)

            ZStack {
                Color(red: 0.973, green: 0.980, blue: 0.969)
                    .contentShape(Rectangle())
                    .gesture(panGesture)
                    .simultaneousGesture(magnifyGesture(fittedScale: fittedScale))

                if !region.isEmpty {
                    V2GrowthTreeArtwork(layout: measured, selectedID: selectedID,
                                        region: region, scale: activeScale)
                        .frame(width: region.width * activeScale, height: region.height * activeScale)
                        .position(x: center.x + (region.midX - measured.width / 2) * activeScale,
                                  y: center.y + (region.midY - measured.height / 2) * activeScale)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                ForEach(visibleTargets) { target in
                    targetButton(target)
                        .position(screenPoint(target.point, layout: measured, center: center, scale: activeScale))
                }
            }
            .clipped()
            .overlay(alignment: .bottom) {
                zoomControls(layout: measured, fittedScale: fittedScale)
                    .padding(.bottom, 10)
                    .padding(.horizontal, 12)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("成长树")
            .accessibilityHint("拖动空白处平移，双指缩放。选择任务名称查看详情，选择分叉圆点展开或收起子分支。")
            .accessibilityIdentifier("growth.canvas")
            .onChange(of: zoom) { _, _ in saveViewport(for: root.id) }
            .onChange(of: pan) { _, _ in saveViewport(for: root.id) }
            .onChange(of: focusID) { _, newValue in
                guard let newValue, newValue != root.id else { requestFit(); return }
                pendingFit = nil
                focus(newValue, layout: measured, fittedScale: fittedScale)
            }
            .onChange(of: size) { _, newSize in
                guard newSize.width > 0, newSize.height > 0 else { return }
                if zoom <= 0 { zoom = fitScale(for: measured, in: newSize) }
            }
        }
        .background(Color(red: 0.973, green: 0.980, blue: 0.969))
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                pendingFit = nil
                let origin = dragOrigin ?? pan
                if dragOrigin == nil { dragOrigin = origin }
                pan = CGSize(
                    width: origin.width + value.translation.width,
                    height: origin.height + value.translation.height
                )
            }
            .onEnded { _ in dragOrigin = nil }
    }

    private func magnifyGesture(fittedScale: CGFloat) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                pendingFit = nil
                if magnifyOrigin == nil { magnifyOrigin = zoom > 0 ? zoom : fittedScale }
                zoom = min(max((magnifyOrigin ?? fittedScale) * value.magnification, 0.012), 3.2)
            }
            .onEnded { _ in magnifyOrigin = nil }
    }

    private func fitScale(for layout: V2GrowthTreeLayout.Result, in viewport: CGSize) -> CGFloat {
        guard viewport.width > 0, viewport.height > 0, layout.width > 0, layout.height > 0 else { return 0.32 }
        let widthScale = max(120, viewport.width - 48) / CGFloat(layout.width)
        let heightScale = max(160, viewport.height - 104) / CGFloat(layout.height)
        return min(max(min(widthScale, heightScale) * 0.94, 0.012), 1.4)
    }

    private func requestFit() {
        pendingFit = Measurement(root: root, expanded: expanded)
        if let cachedLayout { fit(to: fitScale(for: cachedLayout, in: viewportSize)) }
    }

    private func fit(to fittedScale: CGFloat) {
        zoom = fittedScale
        pan = .zero
    }

    private func focus(
        _ id: String,
        layout: V2GrowthTreeLayout.Result,
        fittedScale: CGFloat
    ) {
        if id == root.id {
            fit(to: fittedScale)
            return
        }
        guard let entry = layout.entry(id: id) else { return }
        let targetScale = min(max(max(fittedScale * 1.55, 0.44), zoom), 1.35)
        zoom = targetScale
        pan = CGSize(
            width: -(CGFloat(entry.x) - CGFloat(layout.width) / 2) * targetScale,
            height: -(CGFloat(entry.y) - CGFloat(layout.height) / 2) * targetScale
        )
    }

    private func preserveViewportAnchor(
        layout newLayout: V2GrowthTreeLayout.Result,
        viewport: CGSize,
        fittedScale: CGFloat
    ) {
        guard let oldLayout = cachedLayout else { return }
        let scale = zoom > 0 ? zoom : fittedScale
        for id in [selectedID, focusID, root.id].compactMap({ $0 }) {
            guard let old = oldLayout.entry(id: id), let new = newLayout.entry(id: id) else { continue }
            pan = CGSize(
                width: pan.width + (old.x - new.x + (newLayout.width - oldLayout.width) / 2) * scale,
                height: pan.height + (old.y - new.y + (newLayout.height - oldLayout.height) / 2) * scale
            )
            break
        }
        fitIfOutside(newLayout, viewport: viewport)
    }

    private func fitIfOutside(_ layout: V2GrowthTreeLayout.Result, viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        if abs(pan.width) >= (layout.width * zoom + viewport.width) / 2 ||
            abs(pan.height) >= (layout.height * zoom + viewport.height) / 2 {
            fit(to: fitScale(for: layout, in: viewport))
        }
    }

    /// Only view preferences are stored here. Task contents and completion data
    /// remain in the app's normal task store.
    private func restoreExpansion(rootID: String) {
        pendingFit = nil
        cachedLayout = nil
        lastRootID = rootID
        let savedExpansion = UserDefaults.standard.stringArray(forKey: expandedStorageKey(rootID))
        var restoredExpanded = savedExpansion.map(Set.init) ?? allNodeIDs(root)
        // An explicit move/focus must reveal its destination even if this root
        // was previously saved with that branch collapsed.
        // A cross-tree move selects the moved task without entering branch focus.
        // A normal root switch clears selection and keeps its saved viewport.
        let revealID = focusID ?? (selectedID == rootID ? nil : selectedID)
        if let revealID, savedExpansion != nil {
            var path: [String] = []
            var pending: [(V2GrowthTreeLayout.Node, Int)] = [(root, 0)]
            while let (item, depth) = pending.popLast() {
                path.removeLast(path.count - depth)
                path.append(item.id)
                if item.id == revealID { restoredExpanded.formUnion(path); break }
                for child in item.children { pending.append((child, depth + 1)) }
            }
        }
        expanded = restoredExpanded
        lastExpanded = restoredExpanded
    }

    private func restoreViewport(layout restoredLayout: V2GrowthTreeLayout.Result, viewport: CGSize) {
        let saved = UserDefaults.standard.dictionary(forKey: viewportStorageKey(lastRootID))
        if let saved,
           let scale = saved["scale"] as? Double,
           let x = saved["x"] as? Double,
           let y = saved["y"] as? Double,
           scale.isFinite, x.isFinite, y.isFinite {
            zoom = min(max(CGFloat(scale), 0.012), 3.2)
            pan = CGSize(width: CGFloat(x), height: CGFloat(y))
        } else {
            zoom = fitScale(for: restoredLayout, in: viewport)
            pan = .zero
        }
        fitIfOutside(restoredLayout, viewport: viewport)
        if let revealID = focusID ?? (selectedID == root.id ? nil : selectedID) {
            focus(revealID, layout: restoredLayout, fittedScale: fitScale(for: restoredLayout, in: viewport))
        }
    }

    private func allNodeIDs(_ node: V2GrowthTreeLayout.Node) -> Set<String> {
        var ids = Set<String>(), pending = [node]
        while let item = pending.popLast() { ids.insert(item.id); pending.append(contentsOf: item.children) }
        return ids
    }

    private func saveCurrentRoot() {
        guard !lastRootID.isEmpty else { return }
        UserDefaults.standard.set(Array(lastExpanded).sorted(), forKey: expandedStorageKey(lastRootID))
        if cachedLayout != nil { saveViewport(for: lastRootID) }
    }

    private func saveViewport(for rootID: String) {
        guard !rootID.isEmpty, zoom.isFinite, pan.width.isFinite, pan.height.isFinite else { return }
        UserDefaults.standard.set(
            ["scale": Double(zoom), "x": Double(pan.width), "y": Double(pan.height)],
            forKey: viewportStorageKey(rootID)
        )
    }

    private func expandedStorageKey(_ rootID: String) -> String {
        "toughtrial.growth.canvas.v1.\(rootID).expanded"
    }

    private func viewportStorageKey(_ rootID: String) -> String {
        "toughtrial.growth.canvas.v1.\(rootID).viewport"
    }

    private func screenPoint(
        _ point: CGPoint,
        layout: V2GrowthTreeLayout.Result,
        center: CGPoint,
        scale: CGFloat
    ) -> CGPoint {
        CGPoint(
            x: center.x + (point.x - CGFloat(layout.width) / 2) * scale,
            y: center.y + (point.y - CGFloat(layout.height) / 2) * scale
        )
    }

    private func hitTargets(
        for layout: V2GrowthTreeLayout.Result,
        viewport: CGSize,
        scale: CGFloat
    ) -> [V2GrowthTreeHitTarget] {
        let bounds = CGRect(origin: .zero, size: viewport)
        let center = CGPoint(x: viewport.width / 2 + pan.width, y: viewport.height / 2 + pan.height)
        let selected = selectedID, focused = focusID
        typealias Kind = V2GrowthTreeHitTarget.Kind
        struct Candidate {
            let index: Int
            let kind: Kind
            let id: String
            let frame: CGRect
            let point: CGPoint
        }
        var candidates: [Int: [Candidate]] = [:]
        func include(_ index: Int, _ kind: Kind, _ point: CGPoint, width: CGFloat, height: CGFloat) {
            let screen = screenPoint(point, layout: layout, center: center, scale: scale)
            guard screen.x + width / 2 > 0, screen.x - width / 2 < viewport.width,
                  screen.y + height / 2 > 0, screen.y - height / 2 < viewport.height else { return }
            let frame = CGRect(x: screen.x - width / 2, y: screen.y - height / 2, width: width, height: height)
                .intersection(bounds)
            guard !frame.isNull, frame.width >= 43.5, frame.height >= 43.5 else { return }
            let entry = layout.entries[index]
            let adjusted = CGPoint(x: point.x + (frame.midX - screen.x) / scale,
                                   y: point.y + (frame.midY - screen.y) / scale)
            let prefix = kind == .node ? "node." : kind == .bud ? "bud." : "fold."
            let priority = hitPriority(entry, kind: kind, selected: selected, focused: focused)
            candidates[priority, default: []].append(Candidate(index: index, kind: kind, id: prefix + entry.id,
                                                               frame: frame, point: adjusted))
        }
        // The smallest hit target extends 22 screen points on either side.
        let left = layout.width / 2 - (center.x + 22) / scale
        let top = layout.height / 2 - (center.y + 22) / scale
        layout.forEachCandidate(x: left...(left + (viewport.width + 44) / scale),
                                y: top...(top + (viewport.height + 44) / scale)) { i, entry in
            include(i, .node, CGPoint(x: entry.labelX + entry.labelWidth / 2, y: entry.labelY + entry.labelHeight / 2),
                    width: max(44, entry.labelWidth * scale + 8), height: max(44, entry.labelHeight * scale + 8))
            include(i, entry.node.children.isEmpty ? .bud : .fold, CGPoint(x: entry.x, y: entry.y), width: 44, height: 44)
        }
        var accepted: [V2GrowthTreeHitTarget] = []
        // A zoomed-out crown can have thousands of candidates. Compare only
        // targets sharing a column, including both edges of wide labels.
        var occupied: [Int: [CGRect]] = [:]
        func columns(_ frame: CGRect) -> ClosedRange<Int> {
            Int(frame.minX / 44)...Int(frame.maxX / 44)
        }
        func overlaps(_ frame: CGRect) -> Bool {
            for column in columns(frame) {
                for rect in occupied[column, default: []] where rect.intersects(frame) { return true }
            }
            return false
        }
        // Reject targets already covered by a higher priority before sorting ties by ID.
        for priority in candidates.keys.sorted() {
            var batch = candidates[priority, default: []].filter { !overlaps($0.frame) }
            batch.sort { $0.id < $1.id }
            for item in batch where !overlaps(item.frame) {
                for column in columns(item.frame) { occupied[column, default: []].append(item.frame) }
                accepted.append(.init(id: item.id, entry: layout.entries[item.index], kind: item.kind, point: item.point,
                                      width: item.frame.width, height: item.frame.height))
            }
        }
        return accepted
    }

    private func hitPriority(_ entry: V2GrowthTreeLayout.Entry, kind: V2GrowthTreeHitTarget.Kind,
                             selected: String?, focused: String?) -> Int {
        var value = entry.depth * 10
        if entry.id == selected { value -= 1000 }
        else if entry.id == focused { value -= 800 }
        else if entry.id == root.id { value -= 600 }
        if kind == .fold { value -= 100 }
        return value
    }

    @ViewBuilder
    private func targetButton(_ target: V2GrowthTreeHitTarget) -> some View {
        Button {
            selectedID = target.entry.id
            switch target.kind {
            case .fold:
                pendingFit = nil
                if target.entry.isExpanded { expanded.remove(target.entry.id) }
                else { expanded.insert(target.entry.id) }
            case .node, .bud:
                onOpen(target.entry.id)
            }
        } label: {
            Color.clear
                .frame(width: target.width, height: target.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(for: target))
        .accessibilityHint(target.kind == .fold ? "分叉圆点只展开或收起子分支" : "打开任务详情")
        .accessibilityIdentifier(target.kind == .fold ? "growth.fold.\(target.entry.id)" : "growth.node.\(target.entry.id)")
        .contextMenu {
            Button("聚焦此分支", systemImage: "scope") { onFocus(target.entry.id) }
            if target.entry.id != root.id {
                Button("查看整棵树", systemImage: "viewfinder") { onFocus(root.id) }
            }
        }
    }

    private func accessibilityLabel(for target: V2GrowthTreeHitTarget) -> String {
        switch target.kind {
        case .fold:
            let state = target.entry.isExpanded ? "收起" : "展开"
            let progress = V2GrowthTreeLayout.terminalProgress(target.entry.node)
            if progress.total == 0 { return "\(state) \(target.entry.node.title) 子分支；暂无可执行末级任务" }
            return "\(state) \(target.entry.node.title) 子分支；完成 \(progress.completed) 项，共 \(progress.total) 项末级任务"
        case .bud, .node:
            return target.entry.node.completed ? "查看任务：\(target.entry.node.title)，已完成" : "查看任务：\(target.entry.node.title)"
        }
    }

    private func zoomControls(layout: V2GrowthTreeLayout.Result, fittedScale: CGFloat) -> some View {
        HStack(spacing: 2) {
            Button {
                pendingFit = nil
                zoom = min(max((zoom > 0 ? zoom : fittedScale) / 1.2, 0.012), 3.2)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("缩小树")
            .accessibilityIdentifier("growth.zoomOut")
            .disabled((zoom > 0 ? zoom : fittedScale) <= 0.012)

            Button {
                onFocus(root.id)
                requestFit()
            } label: {
                Image(systemName: "viewfinder")
                    .frame(width: 46, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("适应窗口，查看整棵树")
            .accessibilityIdentifier("growth.fit")

            Button {
                pendingFit = nil
                zoom = min(max((zoom > 0 ? zoom : fittedScale) * 1.2, 0.012), 3.2)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("放大树")
            .accessibilityIdentifier("growth.zoomIn")

            Menu {
                ForEach(layout.entries, id: \.id) { entry in
                    Button(entry.node.title) {
                        selectedID = entry.id
                        onOpen(entry.id)
                    }
                    .accessibilityIdentifier("growth.navigate.\(entry.id)")
                }
            } label: {
                Image(systemName: "list.bullet")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("浏览树节点")
            .accessibilityHint("树缩小时，可从此处选择节点或展开分支")
            .accessibilityIdentifier("growth.nodeNavigator")
        }
        .font(.system(size: 15, weight: .medium, design: .rounded))
        .foregroundStyle(Color(red: 0.27, green: 0.40, blue: 0.32))
        .buttonStyle(.plain)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color(red: 0.85, green: 0.89, blue: 0.84), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.08), radius: 12, y: 4)
    }
}

private struct V2GrowthTreeHitTarget: Identifiable {
    enum Kind: Equatable { case node, fold, bud }
    var id: String
    var entry: V2GrowthTreeLayout.Entry
    var kind: Kind
    var point: CGPoint
    var width: CGFloat
    var height: CGFloat
}

private struct V2GrowthTreeArtwork: View {
    var layout: V2GrowthTreeLayout.Result
    var selectedID: String?
    var region: CGRect
    var scale: CGFloat

    // Allocate the visible region at screen scale. A world-sized backing
    // texture can exceed the GPU limit even if the view is scaled down later.
    static func drawingBounds(
        layout: V2GrowthTreeLayout.Result, viewport: CGSize, pan: CGSize, scale: CGFloat
    ) -> CGRect {
        let width = viewport.width / scale, height = viewport.height / scale
        let x = (layout.width - width) / 2 - pan.width / scale
        let y = (layout.height - height) / 2 - pan.height / scale
        let step = max(64, pow(2, floor(log2(max(1, width, height))) - 2))
        let left = floor(x / step) * step, top = floor(y / step) * step
        // One extra step covers every offset inside this cell. Panning within
        // it moves the cached drawing without invalidating its opposite edge.
        let area = CGRect(x: left, y: top, width: width + step, height: height + step)
        return area.intersection(CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
    }

    var body: some View {
        ZStack {
            V2GrowthTreeDrawing(layout: layout, region: region, scale: scale)
            if let selectedID, let entry = layout.entry(id: selectedID) {
                Canvas { context, _ in
                    context.scaleBy(x: scale, y: scale)
                    context.translateBy(x: -region.minX, y: -region.minY)
                    V2GrowthTreeDrawing.drawLabel(entry, selected: true, in: &context)
                }
            }
        }
    }
}

private struct V2GrowthTreeDrawing: View {
    var layout: V2GrowthTreeLayout.Result
    var region: CGRect
    var scale: CGFloat

    var body: some View {
        Canvas { context, _ in
            guard let root = layout.entries.first(where: { $0.parentID == nil }) else { return }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -region.minX, y: -region.minY)
            // Count labels, buds and selection rings extend beyond their anchors.
            let bounds = region.insetBy(dx: -180, dy: -180)
            drawTrunk(root, in: &context)

            let check = context.resolve(Text("✓")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(Color(red: 0.22, green: 0.53, blue: 0.37)))
            let x = Double(bounds.minX)...Double(bounds.maxX)
            let y = Double(bounds.minY)...Double(bounds.maxY)
            layout.forEachCandidate(x: x, y: y) { _, entry in
                guard let parentID = entry.parentID, let parent = layout.entry(id: parentID) else { return }
                // Both curve controls are between the endpoints. Keep branches
                // crossing the viewport even when both nodes are offscreen.
                if max(parent.x, entry.x) < bounds.minX || min(parent.x, entry.x) > bounds.maxX
                    || max(parent.y, entry.y) < bounds.minY || min(parent.y, entry.y) > bounds.maxY { return }
                drawBranch(from: parent, to: entry, in: &context)
            }

            layout.forEachCandidate(x: x, y: y) { _, entry in
                let point = CGPoint(x: entry.x, y: entry.y)
                if bounds.contains(point) {
                    if entry.node.children.isEmpty {
                        drawBud(at: point, entry: entry, in: &context)
                    } else {
                        drawWaterFork(entry, in: &context)
                    }
                }
                if !bounds.intersects(CGRect(x: entry.labelX, y: entry.labelY, width: entry.labelWidth, height: entry.labelHeight)) { return }
                Self.drawLabel(entry, selected: false, in: &context, overview: scale < 0.08, check: check)
            }
        }
    }

    private func drawTrunk(_ root: V2GrowthTreeLayout.Entry, in context: inout GraphicsContext) {
        let x = CGFloat(root.x)
        let y = CGFloat(root.y)
        var trunk = Path()
        trunk.move(to: CGPoint(x: x - 13, y: y + 109))
        trunk.addCurve(to: CGPoint(x: x - 6, y: y), control1: CGPoint(x: x - 7, y: y + 60), control2: CGPoint(x: x - 11, y: y + 29))
        trunk.addLine(to: CGPoint(x: x + 6, y: y))
        trunk.addCurve(to: CGPoint(x: x + 15, y: y + 109), control1: CGPoint(x: x + 4, y: y + 33), control2: CGPoint(x: x + 12, y: y + 76))
        trunk.closeSubpath()
        context.fill(trunk, with: .color(Color(red: 0.55, green: 0.63, blue: 0.56)))

        var highlight = Path()
        highlight.move(to: CGPoint(x: x - 1, y: y + 99))
        highlight.addCurve(to: CGPoint(x: x, y: y + 8), control1: CGPoint(x: x + 1, y: y + 60), control2: CGPoint(x: x - 2, y: y + 34))
        context.stroke(highlight, with: .color(.white.opacity(0.34)), lineWidth: 1.6)
    }

    private func drawBranch(from parent: V2GrowthTreeLayout.Entry, to child: V2GrowthTreeLayout.Entry, in context: inout GraphicsContext) {
        let startPoint = CGPoint(x: parent.x, y: parent.y)
        let endPoint = CGPoint(x: child.x, y: child.y)
        let dx = endPoint.x - startPoint.x
        let dy = endPoint.y - startPoint.y
        let start = max(2.2, min(14, sqrt(CGFloat(child.leaves)) * 4.2))
        let end = max(1.8, start * 0.58)
        let c1 = CGPoint(x: startPoint.x + dx * 0.13, y: startPoint.y + dy * 0.48)
        let c2 = CGPoint(x: endPoint.x - dx * 0.26, y: endPoint.y - dy * 0.12)

        var branch = Path()
        branch.move(to: CGPoint(x: startPoint.x - start / 2, y: startPoint.y))
        branch.addCurve(
            to: CGPoint(x: endPoint.x - end / 2, y: endPoint.y),
            control1: CGPoint(x: c1.x - start / 2, y: c1.y),
            control2: CGPoint(x: c2.x - end / 2, y: c2.y)
        )
        branch.addQuadCurve(to: CGPoint(x: endPoint.x + end / 2, y: endPoint.y), control: CGPoint(x: endPoint.x, y: endPoint.y - 2))
        branch.addCurve(
            to: CGPoint(x: startPoint.x + start / 2, y: startPoint.y),
            control1: CGPoint(x: c2.x + end / 2, y: c2.y),
            control2: CGPoint(x: c1.x + start / 2, y: c1.y)
        )
        branch.closeSubpath()
        let tone = branchColor(for: child)
        context.fill(branch, with: .color(tone.opacity(child.node.completed ? 0.57 : 0.86)))

        var vein = Path()
        vein.move(to: startPoint)
        vein.addCurve(to: endPoint, control1: c1, control2: c2)
        context.stroke(vein, with: .color(.white.opacity(0.36)), lineWidth: max(0.7, start * 0.12))
    }

    private func drawWaterFork(_ entry: V2GrowthTreeLayout.Entry, in context: inout GraphicsContext) {
        let center = CGPoint(x: entry.x, y: entry.y)
        let halo = CGRect(x: center.x - 22, y: center.y - 22, width: 44, height: 44)
        let circle = CGRect(x: center.x - 12, y: center.y - 12, width: 24, height: 24)
        context.fill(Path(ellipseIn: halo), with: .color(Color(red: 0.86, green: 0.92, blue: 0.86)))
        context.fill(Path(ellipseIn: circle), with: .color(Color(red: 0.98, green: 0.99, blue: 0.97)))

        let progress = V2GrowthTreeLayout.terminalProgress(entry.node)
        if progress.total > 0, progress.completed > 0 {
            let ratio = min(max(CGFloat(progress.completed) / CGFloat(progress.total), 0), 1)
            let waterY = center.y + 12 - 24 * ratio
            var water = Path()
            water.move(to: CGPoint(x: center.x - 13, y: waterY))
            water.addQuadCurve(to: CGPoint(x: center.x + 13, y: waterY), control: CGPoint(x: center.x, y: waterY - 1.4))
            water.addLine(to: CGPoint(x: center.x + 13, y: center.y + 13))
            water.addLine(to: CGPoint(x: center.x - 13, y: center.y + 13))
            water.closeSubpath()
            var clipped = context
            clipped.clip(to: Path(ellipseIn: circle))
            clipped.fill(water, with: .color(Color(red: 0.27, green: 0.64, blue: 0.47)))
        }

        context.stroke(Path(ellipseIn: circle), with: .color(Color(red: 0.44, green: 0.65, blue: 0.53)), lineWidth: 1.35)
        let isExpanded = entry.isExpanded
        var sign = Path()
        sign.move(to: CGPoint(x: center.x - 3, y: center.y))
        sign.addLine(to: CGPoint(x: center.x + 3, y: center.y))
        if !isExpanded {
            sign.move(to: CGPoint(x: center.x, y: center.y - 3))
            sign.addLine(to: CGPoint(x: center.x, y: center.y + 3))
        }
        context.stroke(sign, with: .color(Color(red: 0.24, green: 0.39, blue: 0.29)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

        if !isExpanded {
            let count = Text("+\(entry.node.children.count)")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(Color(red: 0.35, green: 0.46, blue: 0.38))
            context.draw(count, at: CGPoint(x: center.x + 21, y: center.y + 1), anchor: .leading)
        }
    }

    private func drawBud(at point: CGPoint, entry: V2GrowthTreeLayout.Entry, in context: inout GraphicsContext) {
        var bud = Path()
        bud.move(to: CGPoint(x: point.x, y: point.y + 3))
        bud.addQuadCurve(to: CGPoint(x: point.x - 7, y: point.y - 22), control: CGPoint(x: point.x - 15, y: point.y - 5))
        bud.addQuadCurve(to: CGPoint(x: point.x, y: point.y + 3), control: CGPoint(x: point.x + 9, y: point.y - 15))
        bud.closeSubpath()
        let tone = entry.node.completed ? Color(red: 0.27, green: 0.64, blue: 0.47) : branchColor(for: entry)
        context.fill(bud, with: .color(tone.opacity(entry.node.completed ? 0.78 : 0.5)))
        context.stroke(bud, with: .color(tone.opacity(0.76)), lineWidth: 1)
    }

    // When the text is under two points tall, draw a single short run
    // directly. Leave wrapping, emoji and complex scripts to SwiftUI.
    private static let leafFont = overviewFont(size: 20)
    private static let branchFont = overviewFont(size: 24)

    private static func overviewFont(size: CGFloat) -> CTFont? {
        guard let system = CTFontCreateUIFontForLanguage(.system, size, nil) else { return nil }
        return CTFontCreateForString(system, "树" as CFString, CFRange(location: 0, length: 1))
    }

    private static func drawSmallTitle(_ title: String, in rect: CGRect, font: CTFont?, color: Color,
                                       context: inout GraphicsContext) -> Bool {
        let units = Array(title.utf16.prefix(17))
        guard !units.isEmpty, units.count <= 16,
              units.allSatisfy({ 32...126 ~= $0 || 0x4E00...0x9FFF ~= $0 }),
              let fill = color.cgColor, let font else { return false }
        var glyphs = Array(repeating: CGGlyph(), count: units.count)
        guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) else { return false }
        var advances = Array(repeating: CGSize.zero, count: units.count)
        let width = CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, units.count)
        guard width <= rect.width else { return false }
        var x = rect.minX
        let points = advances.map { advance -> CGPoint in
            defer { x += advance.width }
            return CGPoint(x: x, y: 0)
        }
        context.withCGContext { cg in
            cg.translateBy(x: 0, y: rect.minY + CTFontGetAscent(font))
            cg.scaleBy(x: 1, y: -1)
            cg.textMatrix = .identity
            cg.setFillColor(fill)
            CTFontDrawGlyphs(font, glyphs, points, glyphs.count, cg)
        }
        return true
    }

    static func drawLabel(_ entry: V2GrowthTreeLayout.Entry, selected isSelected: Bool, in context: inout GraphicsContext, overview: Bool = false, check: GraphicsContext.ResolvedText? = nil) {
        let rect = CGRect(x: entry.labelX, y: entry.labelY, width: entry.labelWidth, height: entry.labelHeight)
        if isSelected {
            let selection = Path(roundedRect: rect.insetBy(dx: -7, dy: -4), cornerRadius: 9)
            context.fill(selection, with: .color(Color(red: 0.88, green: 0.94, blue: 0.88)))
            context.stroke(selection, with: .color(Color(red: 0.75, green: 0.85, blue: 0.77).opacity(0.8)), lineWidth: 0.8)
        }

        let size: CGFloat = entry.depth == 0 ? 30 : (entry.node.children.isEmpty ? 20 : 24)
        let weight: Font.Weight = entry.depth == 0 ? .semibold : (entry.node.children.isEmpty ? .regular : .medium)
        let color = entry.node.completed
            ? Color(red: 0.39, green: 0.49, blue: 0.42)
            : Color(red: 0.14, green: 0.23, blue: 0.18)
        if !overview || entry.depth == 0 || !drawSmallTitle(
            entry.node.title, in: rect, font: entry.node.children.isEmpty ? leafFont : branchFont,
            color: color, context: &context
        ) {
            let title = Text(entry.node.title)
                .font(.system(size: size, weight: weight, design: entry.depth == 0 ? .serif : .rounded))
                .foregroundColor(color)
            context.draw(title, in: rect)
        }

        if entry.node.completed {
            if isSelected { context.clip(to: Path(roundedRect: rect.insetBy(dx: -7, dy: -4), cornerRadius: 9)) }
            let check = check ?? context.resolve(Text("✓")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(Color(red: 0.22, green: 0.53, blue: 0.37)))
            context.draw(check, at: CGPoint(x: rect.maxX + 5, y: rect.midY), anchor: .leading)
        }
    }

    private static let palette: [Color] = [
        Color(red: 0.42, green: 0.61, blue: 0.48),
        Color(red: 0.38, green: 0.58, blue: 0.67),
        Color(red: 0.67, green: 0.51, blue: 0.72),
        Color(red: 0.80, green: 0.57, blue: 0.39),
        Color(red: 0.76, green: 0.47, blue: 0.53),
        Color(red: 0.63, green: 0.60, blue: 0.34),
        Color(red: 0.39, green: 0.62, blue: 0.60)
    ]

    private func branchColor(for entry: V2GrowthTreeLayout.Entry) -> Color {
        let key = entry.node.colorKey
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Self.palette[Int(hash % UInt64(Self.palette.count))]
    }
}
