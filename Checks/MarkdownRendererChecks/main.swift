import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("Markdown check failed: \(message)") }
}

func plain(_ content: AttributedString) -> String {
    String(content.characters)
}

let markdown = """
# 随手记标题

这是 **加粗**、*斜体*、`代码`和[链接](https://example.com)的中文段落。

- 父级
  - 子级
    1. 深层条目

> 一条引用

```swift
let greeting = "你好"
print(greeting)
```

| 名称 | 说明 |
|:---|---:|
| 标题 | **中文** |

普通文本保留中文。
"""
let document = V2MarkdownDocument(source: markdown)

let headings = document.blocks.compactMap { block -> String? in
    guard case .heading(let level, let content) = block else { return nil }
    expect(level == 1, "heading level")
    return plain(content)
}
expect(headings == ["随手记标题"], "Chinese heading")

let listItems = document.blocks.compactMap { block -> (Int, String)? in
    guard case .listItem(let depth, _, _, let content) = block else { return nil }
    return (depth, plain(content))
}
expect(listItems.count == 3, "all nested list items")
expect(listItems.map(\.0).contains(1), "nested list depth")
expect(listItems.map(\.0).contains(2), "deeper list depth")
expect(listItems.map(\.1).contains("子级"), "nested list text")

expect(document.blocks.contains { if case .quote(let content) = $0 { plain(content).contains("引用") } else { false } }, "blockquote")
expect(document.blocks.contains { if case .code(_, let text) = $0 { text.contains("let greeting = \"你好\"\nprint(greeting)") } else { false } }, "code block keeps newlines")

let tables = document.blocks.compactMap { block -> V2MarkdownTable? in
    guard case .table(let table) = block else { return nil }
    return table
}
expect(tables.count == 1, "table block")
expect(tables[0].rows.count == 2, "table header and body")
expect(tables[0].rows[1].cells.count == 2, "table columns")
expect(plain(tables[0].rows[1].cells[1]).contains("中文"), "table inline text")
expect(tables[0].alignments == [.left, .right], "table alignment")

expect(document.blocks.contains { if case .paragraph(let content) = $0 { plain(content).contains("普通文本保留中文") } else { false } }, "ordinary text")
expect(V2MarkdownSummary.title(markdown) == "随手记标题", "title helper strips Markdown markers")
expect(V2MarkdownSummary.preview(markdown).contains("加粗"), "preview helper strips inline markers")
expect(V2MarkdownSummary.title("") == "附件记录", "attachment title remains accessible")
expect(!V2MarkdownSummary.title("> 仅有引用").isEmpty, "quote-only title fallback")

let hostileHTML = "<script>sendSecretData()</script>"
let hostile = V2MarkdownDocument(source: hostileHTML)
expect(hostile.source == hostileHTML, "HTML input remains only source text")
expect(hostile.blocks.allSatisfy { block in
    switch block {
    case .paragraph, .plainText: true
    case .heading, .listItem, .quote, .code, .thematicBreak, .table: false
    }
}, "HTML does not become executable markup or a remote document")

print("Markdown block checks passed")
