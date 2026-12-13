import SwiftUI
import ToughTrialV2Core

/// Shared upright growth-tree canvas used by the iPhone and Mac task workspaces.
/// The layout is measured in world coordinates; the viewport transform is kept
/// here so changes to a branch do not reset the user's current view.
struct V2GrowthTreeCanvas: View {
    var root: V2GrowthTreeLayout.Node
    @Binding var selectedID: String?
    @Binding var expanded: Set<String>
    var focusID: String?
    var fitRequest: Int
    var onOpen: (String) -> Void
    var onFocus: (String) -> Void

    @State private var zoom: CGFloat = 0
    @State private var pan = CGSize.zero
    @State private var dragOrigin: CGSize?
    @State private var magnifyOrigin: CGFloat?
    @State private var cachedLayout: V2GrowthTreeLayout.Result?
    @State private var previousEntries: [V2GrowthTreeLayout.Entry] = []
    @State private var previousWorldSize = CGSize.zero
    @State private var didAppear = false
    @State private var lastRootID = ""
    @State private var lastExpanded: Set<String> = []

    private var layout: V2GrowthTreeLayout.Result {
        cachedLayout ?? V2GrowthTreeLayout.layout(root: root, expanded: expanded)
    }

    var body: some View {
        GeometryReader { viewport in
            let size = viewport.size
            let measured = layout
            let fittedScale = fitScale(for: measured, in: size)
            let activeScale = zoom > 0 ? zoom : fittedScale
            let center = CGPoint(x: size.width / 2 + pan.width, y: size.height / 2 + pan.height)
            let visibleTargets = hitTargets(for: measured, viewport: size, scale: activeScale)

            ZStack {
                Color(red: 0.973, green: 0.980, blue: 0.969)
                    .contentShape(Rectangle())
                    .gesture(panGesture)
                    .simultaneousGesture(magnifyGesture(fittedScale: fittedScale))

                V2GrowthTreeArtwork(
                    layout: measured,
                    selectedID: selectedID,
                    expanded: expanded
                )
                .frame(width: measured.width, height: measured.height)
                .scaleEffect(activeScale, anchor: .center)
                .position(center)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                ForEach(visibleTargets) { target in
                    targetButton(target)
                        .position(screenPoint(target.point, layout: measured, viewport: size, scale: activeScale))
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
            .onAppear {
                guard !didAppear else { return }
                didAppear = true
                cachedLayout = measured
                let hasSavedViewport = restoreRoot(rootID: root.id, viewport: size)
                if !hasSavedViewport, let focusID, focusID != root.id {
                    let restoredLayout = layout
                    focus(focusID, layout: restoredLayout, fittedScale: fitScale(for: restoredLayout, in: size))
                }
            }
            .onDisappear { saveCurrentRoot() }
            .onChange(of: root) { _, newRoot in
                let updatedLayout = V2GrowthTreeLayout.layout(root: newRoot, expanded: expanded)
                cachedLayout = updatedLayout
                if newRoot.id == lastRootID {
                    preserveViewportAnchor(layout: updatedLayout, viewport: size, fittedScale: fitScale(for: updatedLayout, in: size))
                }
            }
            .onChange(of: root.id) { _, newRootID in
                saveCurrentRoot()
                lastRootID = newRootID
                let hasSavedViewport = restoreRoot(rootID: newRootID, viewport: size)
                if !hasSavedViewport, let focusID, focusID != newRootID {
                    let restoredLayout = layout
                    focus(focusID, layout: restoredLayout, fittedScale: fitScale(for: restoredLayout, in: size))
                }
            }
            .onChange(of: expanded) { _, newValue in
                lastExpanded = newValue
                guard !lastRootID.isEmpty else { return }
                UserDefaults.standard.set(Array(newValue).sorted(), forKey: expandedStorageKey(lastRootID))
                let updatedLayout = V2GrowthTreeLayout.layout(root: root, expanded: newValue)
                cachedLayout = updatedLayout
                preserveViewportAnchor(layout: updatedLayout, viewport: size, fittedScale: fitScale(for: updatedLayout, in: size))
            }
            .onChange(of: zoom) { _, _ in saveViewport(for: root.id) }
            .onChange(of: pan) { _, _ in saveViewport(for: root.id) }
            .onChange(of: focusID) { _, newValue in
                guard let newValue else { fit(layout: measured, fittedScale: fittedScale); return }
                focus(newValue, layout: measured, fittedScale: fittedScale)
            }
            .onChange(of: fitRequest) { _, _ in
                fit(layout: measured, fittedScale: fittedScale)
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

    private func fit(layout: V2GrowthTreeLayout.Result, fittedScale: CGFloat) {
        zoom = fittedScale
        pan = .zero
        remember(layout)
    }

    private func focus(
        _ id: String,
        layout: V2GrowthTreeLayout.Result,
        fittedScale: CGFloat
    ) {
        if id == root.id {
            fit(layout: layout, fittedScale: fittedScale)
            return
        }
        guard let entry = layout.entries.first(where: { $0.id == id }) else { return }
        let targetScale = min(max(max(fittedScale * 1.55, 0.44), zoom), 1.35)
        zoom = targetScale
        pan = CGSize(
            width: -(CGFloat(entry.x) - CGFloat(layout.width) / 2) * targetScale,
            height: -(CGFloat(entry.y) - CGFloat(layout.height) / 2) * targetScale
        )
        remember(layout)
    }

    private func preserveViewportAnchor(
        layout newLayout: V2GrowthTreeLayout.Result,
        viewport: CGSize,
        fittedScale: CGFloat
    ) {
        let anchorID = [selectedID, focusID, root.id].compactMap { $0 }.first { id in
            previousEntries.contains(where: { $0.id == id }) && newLayout.entries.contains(where: { $0.id == id })
        }
        let oldEntry = anchorID.flatMap { id in previousEntries.first(where: { $0.id == id }) }
        let newEntry = anchorID.flatMap { id in newLayout.entries.first(where: { $0.id == id }) }

        if let oldEntry, let newEntry, previousWorldSize.width > 0 {
            let scale = zoom > 0 ? zoom : fittedScale
            let oldScreen = CGPoint(
                x: viewport.width / 2 + pan.width + (CGFloat(oldEntry.x) - previousWorldSize.width / 2) * scale,
                y: viewport.height / 2 + pan.height + (CGFloat(oldEntry.y) - previousWorldSize.height / 2) * scale
            )
            let newScreen = CGPoint(
                x: viewport.width / 2 + pan.width + (CGFloat(newEntry.x) - CGFloat(newLayout.width) / 2) * scale,
                y: viewport.height / 2 + pan.height + (CGFloat(newEntry.y) - CGFloat(newLayout.height) / 2) * scale
            )
            pan.width += oldScreen.x - newScreen.x
            pan.height += oldScreen.y - newScreen.y
        }

        previousEntries = newLayout.entries
        previousWorldSize = CGSize(width: newLayout.width, height: newLayout.height)
    }

    private func remember(_ layout: V2GrowthTreeLayout.Result) {
        previousEntries = layout.entries
        previousWorldSize = CGSize(width: layout.width, height: layout.height)
    }

    /// Only view preferences are stored here. Task contents and completion data
    /// remain in the app's normal task store.
    @discardableResult
    private func restoreRoot(rootID: String, viewport: CGSize) -> Bool {
        lastRootID = rootID
        let savedExpansion = UserDefaults.standard.stringArray(forKey: expandedStorageKey(rootID))
        var restoredExpanded = savedExpansion.map(Set.init) ?? allNodeIDs(root)
        // An explicit move/focus must reveal its destination even if this root
        // was previously saved with that branch collapsed.
        if let focusID {
            var pending: [(V2GrowthTreeLayout.Node, [String])] = [(root, [])]
            while let (item, ancestors) = pending.popLast() {
                if item.id == focusID { restoredExpanded.formUnion(ancestors + [item.id]); break }
                pending.append(contentsOf: item.children.map { ($0, ancestors + [item.id]) })
            }
        }
        expanded = restoredExpanded
        lastExpanded = restoredExpanded

        let restoredLayout = V2GrowthTreeLayout.layout(root: root, expanded: restoredExpanded)
        cachedLayout = restoredLayout
        let saved = UserDefaults.standard.dictionary(forKey: viewportStorageKey(rootID))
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
        remember(restoredLayout)
        if let focusID {
            focus(focusID, layout: restoredLayout, fittedScale: fitScale(for: restoredLayout, in: viewport))
        }
        return savedViewportIsUsable(saved)
    }

    private func savedViewportIsUsable(_ saved: [String: Any]?) -> Bool {
        guard let saved,
              let scale = saved["scale"] as? Double,
              let x = saved["x"] as? Double,
              let y = saved["y"] as? Double else { return false }
        return scale.isFinite && x.isFinite && y.isFinite
    }

    private func allNodeIDs(_ node: V2GrowthTreeLayout.Node) -> Set<String> {
        var ids = Set<String>(), pending = [node]
        while let item = pending.popLast() { ids.insert(item.id); pending.append(contentsOf: item.children) }
        return ids
    }

    private func saveCurrentRoot() {
        guard !lastRootID.isEmpty else { return }
        UserDefaults.standard.set(Array(lastExpanded).sorted(), forKey: expandedStorageKey(lastRootID))
        saveViewport(for: lastRootID)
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
        viewport: CGSize,
        scale: CGFloat
    ) -> CGPoint {
        CGPoint(
            x: viewport.width / 2 + pan.width + (point.x - CGFloat(layout.width) / 2) * scale,
            y: viewport.height / 2 + pan.height + (point.y - CGFloat(layout.height) / 2) * scale
        )
    }

    private func hitTargets(
        for layout: V2GrowthTreeLayout.Result,
        viewport: CGSize,
        scale: CGFloat
    ) -> [V2GrowthTreeHitTarget] {
        var candidates: [V2GrowthTreeHitTarget] = []

        for entry in layout.entries {
            let labelPoint = CGPoint(x: entry.labelX + entry.labelWidth / 2, y: entry.labelY + entry.labelHeight / 2)
            candidates.append(V2GrowthTreeHitTarget(
                id: "node.\(entry.id)", entry: entry, kind: .node,
                point: labelPoint,
                width: max(44, CGFloat(entry.labelWidth) * scale + 8),
                height: max(44, CGFloat(entry.labelHeight) * scale + 8)
            ))

            if entry.node.children.isEmpty {
                candidates.append(V2GrowthTreeHitTarget(
                    id: "bud.\(entry.id)", entry: entry, kind: .bud,
                    point: CGPoint(x: entry.x, y: entry.y), width: 44, height: 44
                ))
            } else {
                candidates.append(V2GrowthTreeHitTarget(
                    id: "fold.\(entry.id)", entry: entry, kind: .fold,
                    point: CGPoint(x: entry.x, y: entry.y), width: 44, height: 44
                ))
            }
        }

        let ordered = candidates.sorted {
            let lhs = hitPriority($0)
            let rhs = hitPriority($1)
            if lhs != rhs { return lhs < rhs }
            return $0.id < $1.id
        }

        var accepted: [V2GrowthTreeHitTarget] = []
        var occupied: [CGRect] = []
        for var target in ordered {
            let point = screenPoint(target.point, layout: layout, viewport: viewport, scale: scale)
            var frame = CGRect(
                x: point.x - target.width / 2,
                y: point.y - target.height / 2,
                width: target.width,
                height: target.height
            )
            frame = frame.intersection(CGRect(origin: .zero, size: viewport))
            guard !frame.isNull, frame.width >= 43.5, frame.height >= 43.5 else { continue }
            target.width = frame.width; target.height = frame.height
            target.point.x += (frame.midX - point.x) / scale
            target.point.y += (frame.midY - point.y) / scale
            guard !occupied.contains(where: { $0.intersects(frame) }) else { continue }
            occupied.append(frame)
            accepted.append(target)
        }
        return accepted
    }

    private func hitPriority(_ target: V2GrowthTreeHitTarget) -> Int {
        var value = target.entry.depth * 10
        if target.entry.id == selectedID { value -= 1000 }
        else if target.entry.id == focusID { value -= 800 }
        else if target.entry.id == root.id { value -= 600 }
        if target.kind == .fold { value -= 100 }
        return value
    }

    @ViewBuilder
    private func targetButton(_ target: V2GrowthTreeHitTarget) -> some View {
        Button {
            selectedID = target.entry.id
            switch target.kind {
            case .fold:
                if expanded.contains(target.entry.id) { expanded.remove(target.entry.id) }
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
            let state = expanded.contains(target.entry.id) ? "收起" : "展开"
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
                fit(layout: layout, fittedScale: fittedScale)
            } label: {
                Image(systemName: "viewfinder")
                    .frame(width: 46, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("适应窗口，查看整棵树")
            .accessibilityIdentifier("growth.fit")

            Button {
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
    var expanded: Set<String>

    var body: some View {
        Canvas { context, _ in
            guard let root = layout.entries.first(where: { $0.parentID == nil }) else { return }
            drawTrunk(root, in: &context)

            let entriesByID = Dictionary(uniqueKeysWithValues: layout.entries.map { ($0.id, $0) })
            for entry in layout.entries where entry.parentID != nil {
                guard let parent = entriesByID[entry.parentID!] else { continue }
                drawBranch(from: parent, to: entry, in: &context)
            }

            for entry in layout.entries {
                if entry.node.children.isEmpty {
                    drawBud(at: CGPoint(x: entry.x, y: entry.y), entry: entry, in: &context)
                } else {
                    drawWaterFork(entry, in: &context)
                }
                drawLabel(entry, in: &context)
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
        let isExpanded = expanded.contains(entry.id)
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

    private func drawLabel(_ entry: V2GrowthTreeLayout.Entry, in context: inout GraphicsContext) {
        let rect = CGRect(x: entry.labelX, y: entry.labelY, width: entry.labelWidth, height: entry.labelHeight)
        let isSelected = selectedID == entry.id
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
        let title = Text(entry.node.title)
            .font(.system(size: size, weight: weight, design: entry.depth == 0 ? .serif : .rounded))
            .foregroundColor(color)
        context.draw(title, in: rect)

        if entry.node.completed {
            let check = Text("✓")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(Color(red: 0.22, green: 0.53, blue: 0.37))
            context.draw(check, at: CGPoint(x: rect.maxX + 5, y: rect.midY), anchor: .leading)
        }
    }

    private func branchColor(for entry: V2GrowthTreeLayout.Entry) -> Color {
        let palette: [Color] = [
            Color(red: 0.42, green: 0.61, blue: 0.48),
            Color(red: 0.38, green: 0.58, blue: 0.67),
            Color(red: 0.67, green: 0.51, blue: 0.72),
            Color(red: 0.80, green: 0.57, blue: 0.39),
            Color(red: 0.76, green: 0.47, blue: 0.53),
            Color(red: 0.63, green: 0.60, blue: 0.34),
            Color(red: 0.39, green: 0.62, blue: 0.60)
        ]
        let key = entry.node.colorKey
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}
