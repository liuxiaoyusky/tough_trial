import SwiftUI

public struct V2MarkdownContent: View {
    private let text: String
    private let fontSize: CGFloat
    @State private var document: V2MarkdownDocument?

    public init(text: String, fontSize: CGFloat = 18) {
        self.text = text
        self.fontSize = fontSize
    }

    private var effectiveFontSize: CGFloat {
        max(12, fontSize)
    }

    public var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if let document, document.source == text {
                if document.blocks.isEmpty {
                    Text("暂无内容")
                        .font(.system(size: effectiveFontSize))
                        .foregroundStyle(V2Theme.ColorRole.textSecondary)
                } else {
                    ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                        blockView(block)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(maxWidth: 760, alignment: .leading)
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(V2Theme.ColorRole.primary)
        .onChange(of: text, initial: true) { _, newValue in
            document = V2MarkdownDocument(source: newValue)
        }
    }

    @ViewBuilder
    private func blockView(_ block: V2MarkdownDocument.Block) -> some View {
        switch block {
        case .paragraph(let content):
            inlineText(content, size: effectiveFontSize)
                .lineSpacing(effectiveFontSize * 0.3)
        case .heading(let level, let content):
            inlineText(content, size: headingSize(level), weight: .bold)
                .padding(.top, level <= 2 ? 8 : 2)
                .accessibilityAddTraits(.isHeader)
        case .listItem(let depth, let ordered, let ordinal, let content):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(listMarker(ordered: ordered, ordinal: ordinal, depth: depth))
                    .font(.system(size: effectiveFontSize, weight: .semibold))
                    .foregroundStyle(V2Theme.ColorRole.primary)
                    .frame(minWidth: 20, alignment: .trailing)
                inlineText(content, size: effectiveFontSize)
                    .lineSpacing(effectiveFontSize * 0.25)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(depth) * 22)
        case .quote(let content):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(V2Theme.ColorRole.primary.opacity(0.55))
                    .frame(width: 3)
                inlineText(content, size: effectiveFontSize, weight: .regular)
                    .italic()
                    .foregroundStyle(V2Theme.ColorRole.textSecondary)
                    .lineSpacing(effectiveFontSize * 0.25)
            }
            .padding(.vertical, 4)
        case .code(_, let code):
            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(size: effectiveFontSize * 0.88, design: .monospaced))
                    .foregroundStyle(V2Theme.ColorRole.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(V2Theme.ColorRole.surfaceMuted)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        case .thematicBreak:
            Rectangle()
                .fill(V2Theme.ColorRole.outline)
                .frame(height: 1)
                .padding(.vertical, 5)
        case .table(let table):
            tableView(table)
        case .plainText(let source):
            Text(source)
                .font(.system(size: effectiveFontSize))
                .foregroundStyle(V2Theme.ColorRole.textPrimary)
                .lineSpacing(effectiveFontSize * 0.3)
                .textSelection(.enabled)
        }
    }

    private func inlineText(
        _ content: AttributedString,
        size: CGFloat,
        weight: Font.Weight = .regular
    ) -> some View {
        Text(content)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(V2Theme.ColorRole.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        let factor: CGFloat
        switch level {
        case 1: factor = 1.8
        case 2: factor = 1.5
        case 3: factor = 1.3
        case 4: factor = 1.15
        case 5: factor = 1.05
        default: factor = 1
        }
        return effectiveFontSize * factor
    }

    private func listMarker(ordered: Bool, ordinal: Int, depth: Int) -> String {
        guard ordered else { return depth == 0 ? "•" : "◦" }
        return "\(max(1, ordinal))."
    }

    private func tableView(_ table: V2MarkdownTable) -> some View {
        ScrollView(.horizontal) {
            VStack(spacing: 0) {
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(row.cells.enumerated()), id: \.offset) { index, cell in
                            inlineText(
                                cell,
                                size: effectiveFontSize * (row.isHeader ? 0.92 : 0.88),
                                weight: row.isHeader ? .semibold : .regular
                            )
                            .multilineTextAlignment(textAlignment(for: index, in: table))
                            .frame(width: 168, alignment: frameAlignment(for: index, in: table))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(row.isHeader ? V2Theme.ColorRole.surfaceMuted : V2Theme.ColorRole.surface)
                            .overlay(alignment: .trailing) {
                                Rectangle().fill(V2Theme.ColorRole.outline.opacity(0.7)).frame(width: 1)
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(V2Theme.ColorRole.outline.opacity(0.7)).frame(height: 1)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(V2Theme.ColorRole.outline, lineWidth: 1))
        }
    }

    private func textAlignment(for index: Int, in table: V2MarkdownTable) -> TextAlignment {
        guard table.alignments.indices.contains(index) else { return .leading }
        return switch table.alignments[index] {
        case .left: TextAlignment.leading
        case .center: TextAlignment.center
        case .right: TextAlignment.trailing
        }
    }

    private func frameAlignment(for index: Int, in table: V2MarkdownTable) -> Alignment {
        guard table.alignments.indices.contains(index) else { return .leading }
        return switch table.alignments[index] {
        case .left: Alignment.leading
        case .center: Alignment.center
        case .right: Alignment.trailing
        }
    }
}
