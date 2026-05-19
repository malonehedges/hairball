import Foundation

public struct Document: Equatable, Hashable, Sendable {
    public var blocks: [BlockNode]
    public var metadata: [String: String]

    public init(blocks: [BlockNode], metadata: [String: String] = [:]) {
        self.blocks = blocks
        self.metadata = metadata
    }

    public var plainText: String {
        var result = ""
        appendPlainText(blocks, to: &result)
        return result
    }

    // MARK: - Private helpers

    private func appendPlainText(_ blocks: [BlockNode], to result: inout String) {
        for (index, block) in blocks.enumerated() {
            if index > 0 { result.append("\n") }
            appendPlainText(from: block, to: &result)
        }
    }

    private func appendPlainText(_ inlines: [InlineNode], to result: inout String) {
        for inline in inlines {
            appendPlainText(from: inline, to: &result)
        }
    }

    private func appendPlainText(from block: BlockNode, to result: inout String) {
        switch block {
        case .document(let children):
            appendPlainText(children, to: &result)
        case .heading(_, let content), .paragraph(let content):
            appendPlainText(content, to: &result)
        case .codeBlock(_, let content), .htmlBlock(let content), .customBlock(_, let content), .latexBlock(let content):
            result.append(content)
        case .blockQuote(let children):
            appendPlainText(children, to: &result)
        case .orderedList(_, _, let items), .unorderedList(_, let items):
            for (index, item) in items.enumerated() {
                if index > 0 { result.append("\n") }
                appendPlainText(item.children, to: &result)
            }
        case .table(_, let head, let body):
            appendPlainText(from: head, to: &result)
            if !head.cells.isEmpty && !body.isEmpty { result.append("\n") }
            for (rowIndex, row) in body.enumerated() {
                if rowIndex > 0 { result.append("\n") }
                appendPlainText(from: row, to: &result)
            }
        case .thematicBreak:
            break
        case .blockDirective(_, _, let children):
            appendPlainText(children, to: &result)
        }
    }

    private func appendPlainText(from row: MarkdownTableRow, to result: inout String) {
        for (index, cell) in row.cells.enumerated() {
            if index > 0 { result.append("\t") }
            appendPlainText(cell.content, to: &result)
        }
    }

    private func appendPlainText(from inline: InlineNode, to result: inout String) {
        switch inline {
        case .text(let string), .inlineCode(let string), .inlineHTML(let string), .latex(let string), .customInline(_, let string):
            result.append(string)
        case .emphasis(let children), .strong(let children), .strikethrough(let children):
            appendPlainText(children, to: &result)
        case .link(_, _, let children), .image(_, _, let children):
            appendPlainText(children, to: &result)
        case .softBreak:
            result.append(" ")
        case .hardBreak, .lineBreak:
            result.append("\n")
        case .citation(_, _, let title):
            result.append(title ?? "")
        }
    }

    private func plainText(from block: BlockNode) -> String {
        switch block {
        case .document(let children):
            return children.map { plainText(from: $0) }.joined(separator: "\n")
        case .heading(_, let content):
            return content.map { plainText(from: $0) }.joined()
        case .paragraph(let content):
            return content.map { plainText(from: $0) }.joined()
        case .codeBlock(_, let content):
            return content
        case .blockQuote(let children):
            return children.map { plainText(from: $0) }.joined(separator: "\n")
        case .orderedList(_, _, let items):
            return items.map { item in
                item.children.map { plainText(from: $0) }.joined(separator: "\n")
            }.joined(separator: "\n")
        case .unorderedList(_, let items):
            return items.map { item in
                item.children.map { plainText(from: $0) }.joined(separator: "\n")
            }.joined(separator: "\n")
        case .table(_, let head, let body):
            let headText = head.cells.map { cell in
                cell.content.map { plainText(from: $0) }.joined()
            }.joined(separator: "\t")
            let bodyText = body.map { row in
                row.cells.map { cell in
                    cell.content.map { plainText(from: $0) }.joined()
                }.joined(separator: "\t")
            }.joined(separator: "\n")
            return headText.isEmpty ? bodyText : headText + "\n" + bodyText
        case .thematicBreak:
            return ""
        case .htmlBlock(let content):
            return content
        case .customBlock(_, let content):
            return content
        case .latexBlock(let content):
            return content
        case .blockDirective(_, _, let children):
            return children.map { plainText(from: $0) }.joined(separator: "\n")
        }
    }

    private func plainText(from inline: InlineNode) -> String {
        switch inline {
        case .text(let string):
            return string
        case .emphasis(let children):
            return children.map { plainText(from: $0) }.joined()
        case .strong(let children):
            return children.map { plainText(from: $0) }.joined()
        case .strikethrough(let children):
            return children.map { plainText(from: $0) }.joined()
        case .inlineCode(let string):
            return string
        case .link(_, _, let children):
            return children.map { plainText(from: $0) }.joined()
        case .image(_, _, let children):
            return children.map { plainText(from: $0) }.joined()
        case .softBreak:
            return " "
        case .hardBreak, .lineBreak:
            return "\n"
        case .inlineHTML(let string):
            return string
        case .latex(let content):
            return content
        case .citation(_, _, let title):
            return title ?? ""
        case .customInline(_, let content):
            return content
        }
    }
}
