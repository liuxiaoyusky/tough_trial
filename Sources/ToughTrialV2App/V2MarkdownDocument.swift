import Foundation

struct V2MarkdownDocument {
    enum Block {
        case paragraph(AttributedString)
        case heading(level: Int, content: AttributedString)
        case listItem(depth: Int, ordered: Bool, ordinal: Int, content: AttributedString)
        case quote(AttributedString)
        case code(languageHint: String?, text: String)
        case thematicBreak
        case table(V2MarkdownTable)
        case plainText(String)
    }

    let source: String
    let blocks: [Block]

    init(source: String) {
        self.source = source
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            self.blocks = []
            return
        }

        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            self.blocks = [.plainText(source)]
            return
        }
        self.blocks = Self.makeBlocks(from: parsed, fallback: source)
    }

    private struct Event {
        var intent: PresentationIntent?
        var content: AttributedString
    }

    private struct TableCellEvent {
        var tableID: Int
        var rowID: String
        var isHeader: Bool
        var column: Int
        var alignments: [V2MarkdownTable.Alignment]
        var content: AttributedString
    }

    private enum ClassifiedEvent {
        case block(Block)
        case tableCell(TableCellEvent)
    }

    private static func makeBlocks(from attributed: AttributedString, fallback source: String) -> [Block] {
        var events: [Event] = []
        for run in attributed.runs {
            let fragment = AttributedString(attributed[run.range])
            guard !fragment.characters.isEmpty else { continue }
            if let lastIndex = events.indices.last,
               events[lastIndex].intent == run.presentationIntent {
                events[lastIndex].content.append(fragment)
            } else {
                events.append(Event(intent: run.presentationIntent, content: fragment))
            }
        }

        guard !events.isEmpty else { return [.plainText(source)] }
        var blocks: [Block] = []
        var table: TableAccumulator?

        for event in events {
            switch classify(event) {
            case .block(let block):
                if let pendingTable = table {
                    blocks.append(.table(pendingTable.finish()))
                    table = nil
                }
                blocks.append(block)
            case .tableCell(let cell):
                if let current = table, current.id != cell.tableID {
                    blocks.append(.table(current.finish()))
                    table = nil
                }
                if table == nil {
                    table = TableAccumulator(id: cell.tableID, alignments: cell.alignments)
                }
                table?.append(cell)
            }
        }
        if let table { blocks.append(.table(table.finish())) }

        return blocks.isEmpty ? [.plainText(source)] : blocks
    }

    // Kept separate so block and table structure are translated once before SwiftUI renders it.
    private static func classify(_ event: Event) -> ClassifiedEvent {
        let components = event.intent?.components ?? []
        let kinds = components.map(\.kind)

        if let cellType = components.first(where: {
            if case .tableCell = $0.kind { return true }
            return false
        }), let tableType = components.first(where: {
            if case .table = $0.kind { return true }
            return false
        }) {
            let rowType = components.first(where: {
                switch $0.kind {
                case .tableHeaderRow, .tableRow: return true
                default: return false
                }
            })
            let rowID: String
            let isHeader: Bool
            if let rowType {
                switch rowType.kind {
                case .tableHeaderRow:
                    rowID = "header-\(rowType.identity)"
                    isHeader = true
                case .tableRow:
                    rowID = "row-\(rowType.identity)"
                    isHeader = false
                default:
                    rowID = "cell-\(cellType.identity)"
                    isHeader = false
                }
            } else {
                rowID = "cell-\(cellType.identity)"
                isHeader = false
            }
            let columnIndex: Int
            if case .tableCell(let index) = cellType.kind {
                columnIndex = index
            } else {
                columnIndex = 0
            }
            let alignments: [V2MarkdownTable.Alignment]
            if case .table(let columns) = tableType.kind {
                alignments = columns.map { column in
                    switch column.alignment {
                    case .left: .left
                    case .center: .center
                    case .right: .right
                    @unknown default: .left
                    }
                }
            } else {
                alignments = []
            }
            return .tableCell(TableCellEvent(
                tableID: tableType.identity,
                rowID: rowID,
                isHeader: isHeader,
                column: columnIndex,
                alignments: alignments,
                content: event.content
            ))
        }

        if let codeType = components.first(where: {
            if case .codeBlock = $0.kind { return true }
            return false
        }) {
            let language: String?
            if case .codeBlock(let hint) = codeType.kind { language = hint } else { language = nil }
            return .block(.code(languageHint: language, text: String(event.content.characters)))
        }

        if kinds.contains(where: { if case .thematicBreak = $0 { true } else { false } }) {
            return .block(.thematicBreak)
        }

        if let item = components.first(where: {
            if case .listItem = $0.kind { return true }
            return false
        }) {
            let depth = max(0, kinds.reduce(into: 0) { count, kind in
                if case .orderedList = kind { count += 1 }
                if case .unorderedList = kind { count += 1 }
            } - 1)
            let ordered = kinds.contains(where: { if case .orderedList = $0 { true } else { false } })
            let ordinal: Int
            if case .listItem(let value) = item.kind { ordinal = value } else { ordinal = 1 }
            return .block(.listItem(
                depth: depth,
                ordered: ordered,
                ordinal: ordinal,
                content: event.content
            ))
        }

        if let header = kinds.compactMap({ kind -> Int? in
            if case .header(let level) = kind { return level }
            return nil
        }).first {
            return .block(.heading(level: header, content: event.content))
        }

        if kinds.contains(where: { if case .blockQuote = $0 { true } else { false } }) {
            return .block(.quote(event.content))
        }

        if event.intent == nil {
            let content = String(event.content.characters)
            let paragraphs = content.components(separatedBy: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return .block(.paragraph(AttributedString(paragraphs.joined(separator: "\n"))))
        }

        return .block(.paragraph(event.content))
    }

    private struct TableAccumulator {
        struct Row {
            var id: String
            var isHeader: Bool
            var cells: [Int: AttributedString] = [:]
        }

        var id: Int
        var alignments: [V2MarkdownTable.Alignment]
        var rows: [Row] = []

        mutating func append(_ cell: TableCellEvent) {
            if rows.last?.id != cell.rowID {
                rows.append(Row(id: cell.rowID, isHeader: cell.isHeader))
            }
            rows[rows.count - 1].cells[cell.column] = cell.content
            if alignments.isEmpty { alignments = cell.alignments }
        }

        func finish() -> V2MarkdownTable {
            let columnCount = max(alignments.count, rows.map { ($0.cells.keys.max() ?? -1) + 1 }.max() ?? 0)
            let normalizedAlignments = (0..<columnCount).map { index in
                index < alignments.count ? alignments[index] : .left
            }
            let finishedRows = rows.map { row in
                let cells = (0..<columnCount).map { row.cells[$0] ?? AttributedString() }
                return V2MarkdownTable.Row(isHeader: row.isHeader, cells: cells)
            }
            return V2MarkdownTable(alignments: normalizedAlignments, rows: finishedRows)
        }
    }
}

struct V2MarkdownTable {
    enum Alignment: Equatable {
        case left
        case center
        case right
    }

    struct Row {
        var isHeader: Bool
        var cells: [AttributedString]
    }

    var alignments: [Alignment]
    var rows: [Row]
}

enum V2MarkdownSummary {
    static func title(_ source: String) -> String {
        let document = V2MarkdownDocument(source: source)
        for block in document.blocks {
            switch block {
            case .heading(_, let content):
                let text = cleaned(content)
                if !text.isEmpty { return text }
            case .paragraph(let content), .listItem(_, _, _, let content):
                let text = cleaned(content)
                if !text.isEmpty { return text }
            case .plainText(let text):
                let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                let value = stripLeadingMarker(first)
                if !value.isEmpty { return value }
            case .quote, .code, .thematicBreak, .table:
                continue
            }
        }
        return source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "附件记录" : "随手记"
    }

    static func preview(_ source: String) -> String {
        let document = V2MarkdownDocument(source: source)
        let title = title(source)
        for block in document.blocks {
            let text: String
            switch block {
            case .paragraph(let content), .listItem(_, _, _, let content):
                text = cleaned(content)
            case .plainText(let content):
                text = content.split(whereSeparator: \.isNewline).dropFirst().map(String.init)
                    .map(stripLeadingMarker).joined(separator: " ")
            case .heading, .quote, .code, .thematicBreak, .table:
                continue
            }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value != title else { continue }
            let characters = Array(value)
            return characters.count > 240 ? String(characters.prefix(240)) + "…" : value
        }
        return ""
    }

    private static func cleaned(_ attributed: AttributedString) -> String {
        String(attributed.characters)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripLeadingMarker(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.first == "#" { result.removeFirst() }
        if result.first == "-" || result.first == "*" || result.first == "+" {
            result.removeFirst()
        } else if let range = result.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
