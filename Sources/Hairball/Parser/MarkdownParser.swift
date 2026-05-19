import Foundation
import Markdown

public struct ParseOptions: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let parseBlockDirectives = ParseOptions(rawValue: 1 << 0)
    public static let parseSymbolLinks = ParseOptions(rawValue: 1 << 1)
    public static let parseMinimalDoxygen = ParseOptions(rawValue: 1 << 2)

    public static let `default`: ParseOptions = [.parseBlockDirectives]
}

public struct MarkdownParser: Sendable {
    public var options: ParseOptions

    public init(options: ParseOptions = .default) {
        self.options = options
    }

    public func parse(_ markdown: String) -> Document {
        if !options.contains(.parseSymbolLinks) && !options.contains(.parseMinimalDoxygen) {
            return FastMarkdownParser(parseBlockDirectives: options.contains(.parseBlockDirectives))
                .parse(markdown)
        }

        var markdownOptions: Markdown.ParseOptions = []

        if options.contains(.parseBlockDirectives) {
            markdownOptions.insert(.parseBlockDirectives)
        }

        if options.contains(.parseSymbolLinks) {
            markdownOptions.insert(.parseSymbolLinks)
        }
        if options.contains(.parseMinimalDoxygen) {
            markdownOptions.insert(.parseMinimalDoxygen)
        }

        let source = Markdown.Document(parsing: markdown, options: markdownOptions)
        let converter = MarkdownASTConverter()
        let blocks = converter.convertBlockChildren(source)
        return Document(blocks: blocks)
    }
}

// MARK: - Fast Parser

private struct FastMarkdownParser {
    let parseBlockDirectives: Bool

    func parse(_ markdown: String) -> Document {
        guard !markdown.isEmpty else { return Document(blocks: []) }
        if let paragraph = parseCommonSingleLineParagraph(markdown) {
            return Document(blocks: [paragraph])
        }
        if !markdown.utf8.contains(10), let block = parseSingleLine(markdown[...]) {
            return Document(blocks: [block])
        }
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        var blocks: [BlockNode] = []
        blocks.reserveCapacity(lines.count / 2)
        parseBlocks(lines, start: 0, end: lines.count, into: &blocks)
        return Document(blocks: blocks)
    }

    private func parseCommonSingleLineParagraph(_ markdown: String) -> BlockNode? {
        var iterator = markdown.utf8.makeIterator()
        guard let first = iterator.next() else { return nil }
        switch first {
        case 9, 10, 13, 32, 35, 42, 43, 45, 60, 62, 64, 91, 95, 96, 124, 126:
            return nil
        case 48...57:
            return nil
        default:
            break
        }

        var hasInlineMarker = isInlineMarker(first)
        while let byte = iterator.next() {
            if byte == 10 || byte == 13 { return nil }
            if byte == 9 || byte == 32 { continue }
            if isInlineMarker(byte) { hasInlineMarker = true }
        }

        if hasInlineMarker {
            return .paragraph(content: parseInlines(markdown))
        }
        return .paragraph(content: [.text(markdown)])
    }

    private func isInlineMarker(_ byte: UInt8) -> Bool {
        switch byte {
        case 33, 36, 42, 60, 91, 92, 96, 126:
            return true
        default:
            return false
        }
    }

    private func parseSingleLine(_ line: Substring) -> BlockNode? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let heading = parseHeading(line) {
            return heading
        }
        if isThematicBreak(trimmed) {
            return .thematicBreak
        }
        if isHTMLBlock(trimmed) {
            return .htmlBlock(content: trimmed)
        }
        if trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$"), trimmed.count > 4 {
            return .latexBlock(content: String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let quote = stripBlockQuoteMarker(line) {
            return .blockQuote(children: [.paragraph(content: parseInlines(String(quote)))])
        }
        if isUnorderedListItem(line) {
            let content = unorderedListContent(line)
            let checkbox = parseCheckbox(content)
            let text = stripCheckbox(content)
            return .unorderedList(
                tight: true,
                items: [ListItem(children: text.isEmpty ? [] : [.paragraph(content: parseInlines(text))], checkbox: checkbox)]
            )
        }
        if isOrderedListItem(line) {
            let content = orderedListContent(line)
            return .orderedList(
                startIndex: orderedListNumber(line) ?? 1,
                tight: true,
                items: [ListItem(children: content.isEmpty ? [] : [.paragraph(content: parseInlines(content))])]
            )
        }
        return .paragraph(content: parseInlines(trimmed))
    }

    private func parseBlocks(_ lines: [Substring], start: Int, end: Int, into blocks: inout [BlockNode]) {
        var index = start
        while index < end {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            if parseBlockDirectives, let directive = parseDirective(lines, start: index, end: end) {
                blocks.append(directive.block)
                index = directive.next
                continue
            }

            if let heading = parseHeading(line) {
                blocks.append(heading)
                index += 1
                continue
            }

            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak)
                index += 1
                continue
            }

            if isFence(trimmed) {
                let parsed = parseFencedCode(lines, start: index, end: end)
                blocks.append(parsed.block)
                index = parsed.next
                continue
            }

            if trimmed.hasPrefix("$$") {
                let parsed = parseDisplayMath(lines, start: index, end: end)
                blocks.append(parsed.block)
                index = parsed.next
                continue
            }

            if isHTMLBlock(trimmed) {
                blocks.append(.htmlBlock(content: trimmed))
                index += 1
                continue
            }

            if isTableStart(lines, index: index, end: end) {
                let parsed = parseTable(lines, start: index, end: end)
                blocks.append(parsed.block)
                index = parsed.next
                continue
            }

            if isBlockQuote(line) {
                let parsed = parseBlockQuote(lines, start: index, end: end)
                blocks.append(parsed.block)
                index = parsed.next
                continue
            }

            if isUnorderedListItem(line) {
                let parsed = parseUnorderedList(lines, start: index, end: end)
                blocks.append(parsed.block)
                index = parsed.next
                continue
            }

            if isOrderedListItem(line) {
                let parsed = parseOrderedList(lines, start: index, end: end)
                blocks.append(parsed.block)
                index = parsed.next
                continue
            }

            let parsed = parseParagraph(lines, start: index, end: end)
            blocks.append(parsed.block)
            index = parsed.next
        }
    }

    private func parseHeading(_ line: Substring) -> BlockNode? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        var index = trimmed.startIndex
        var level = 0
        while index < trimmed.endIndex, trimmed[index] == "#", level < 6 {
            level += 1
            index = trimmed.index(after: index)
        }
        guard level > 0 else { return nil }
        guard index == trimmed.endIndex || trimmed[index] == " " || trimmed[index] == "\t" else { return nil }
        let content = index == trimmed.endIndex ? "" : String(trimmed[index...]).trimmingCharacters(in: .whitespaces)
        return .heading(level: level, content: parseInlines(content))
    }

    private func parseFencedCode(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int) {
        let opener = lines[start].trimmingCharacters(in: .whitespaces)
        let marker = opener.hasPrefix("~~~") ? "~~~" : "```"
        let language = String(opener.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        var content: [Substring] = []
        var index = start + 1
        while index < end {
            if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(marker) {
                return (.codeBlock(language: language.isEmpty ? nil : language, content: content.joined(separator: "\n")), index + 1)
            }
            content.append(lines[index])
            index += 1
        }
        return (.codeBlock(language: language.isEmpty ? nil : language, content: content.joined(separator: "\n")), index)
    }

    private func parseDisplayMath(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int) {
        let firstLine = lines[start].trimmingCharacters(in: .whitespaces)
        if firstLine.hasPrefix("$$"), firstLine.hasSuffix("$$"), firstLine.count > 4 {
            let content = String(firstLine.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            return (.latexBlock(content: content), start + 1)
        }

        var content: [String] = []
        let afterOpener = firstLine.dropFirst(2).trimmingCharacters(in: .whitespaces)
        if !afterOpener.isEmpty {
            content.append(afterOpener)
        }

        var index = start + 1
        while index < end {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "$$" {
                return (.latexBlock(content: content.joined(separator: "\n")), index + 1)
            }
            if trimmed.hasSuffix("$$") {
                let beforeClose = trimmed.dropLast(2).trimmingCharacters(in: .whitespaces)
                if !beforeClose.isEmpty {
                    content.append(beforeClose)
                }
                return (.latexBlock(content: content.joined(separator: "\n")), index + 1)
            }
            content.append(String(line))
            index += 1
        }

        return (.latexBlock(content: content.joined(separator: "\n")), index)
    }

    private func parseBlockQuote(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int) {
        var quoteLines: [Substring] = []
        var index = start
        while index < end {
            let line = lines[index]
            if let stripped = stripBlockQuoteMarker(line) {
                quoteLines.append(stripped)
                index += 1
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                break
            } else {
                quoteLines.append(line)
                index += 1
            }
        }
        var children: [BlockNode] = []
        parseBlocks(quoteLines, start: 0, end: quoteLines.count, into: &children)
        return (.blockQuote(children: children), index)
    }

    private func parseUnorderedList(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int) {
        var items: [ListItem] = []
        var index = start
        while index < end, isUnorderedListItem(lines[index]) {
            let content = unorderedListContent(lines[index])
            let checkbox = parseCheckbox(content)
            let text = stripCheckbox(content)
            items.append(ListItem(children: text.isEmpty ? [] : [.paragraph(content: parseInlines(text))], checkbox: checkbox))
            index += 1
        }
        return (.unorderedList(tight: true, items: items), index)
    }

    private func parseOrderedList(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int) {
        var items: [ListItem] = []
        var index = start
        let startIndex = orderedListNumber(lines[start]) ?? 1
        while index < end, isOrderedListItem(lines[index]) {
            let content = orderedListContent(lines[index])
            items.append(ListItem(children: content.isEmpty ? [] : [.paragraph(content: parseInlines(content))]))
            index += 1
        }
        return (.orderedList(startIndex: startIndex, tight: true, items: items), index)
    }

    private func parseTable(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int) {
        let header = splitTableRow(lines[start])
        let alignments = splitTableRow(lines[start + 1]).map(parseAlignment)
        var body: [MarkdownTableRow] = []
        var index = start + 2
        while index < end, lines[index].contains("|"), !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            body.append(MarkdownTableRow(cells: splitTableRow(lines[index]).map { MarkdownTableCell(content: parseInlines($0)) }))
            index += 1
        }
        let head = MarkdownTableRow(cells: header.map { MarkdownTableCell(content: parseInlines($0)) })
        return (.table(columnAlignments: alignments, head: head, body: body), index)
    }

    private func parseDirective(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int)? {
        let trimmed = lines[start].trimmingCharacters(in: .whitespaces)
        guard trimmed.first == "@", let brace = trimmed.firstIndex(of: "{") else { return nil }
        let beforeBrace = trimmed[..<brace].dropFirst().trimmingCharacters(in: .whitespaces)
        guard let name = beforeBrace.split(separator: " ").first, !name.isEmpty else { return nil }
        let argument = beforeBrace.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
        var inner: [Substring] = []
        var depth = 1
        var index = start + 1
        while index < end {
            let line = lines[index]
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine == "}" {
                depth -= 1
                if depth == 0 { break }
            } else {
                if trimmedLine.hasSuffix("{") { depth += 1 }
                inner.append(line)
            }
            index += 1
        }
        var children: [BlockNode] = []
        parseBlocks(inner, start: 0, end: inner.count, into: &children)
        return (.blockDirective(name: String(name), arguments: argument.isEmpty ? nil : argument, children: children), min(index + 1, end))
    }

    private func parseParagraph(_ lines: [Substring], start: Int, end: Int) -> (block: BlockNode, next: Int) {
        var parts: [String] = []
        var index = start
        while index < end {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { break }
            if !parts.isEmpty && startsBlock(line, trimmed: trimmed, lines: lines, index: index, end: end) { break }
            parts.append(trimmed)
            index += 1
        }
        return (.paragraph(content: parseInlines(parts.joined(separator: " "))), index)
    }

    private func startsBlock(_ line: Substring, trimmed: String, lines: [Substring], index: Int, end: Int) -> Bool {
        parseHeading(line) != nil ||
        isFence(trimmed) ||
        isThematicBreak(trimmed) ||
        isBlockQuote(line) ||
        isUnorderedListItem(line) ||
        isOrderedListItem(line) ||
        isTableStart(lines, index: index, end: end) ||
        isHTMLBlock(trimmed)
    }

    private func parseInlines(_ text: String) -> [InlineNode] {
        guard !text.isEmpty else { return [] }
        if !containsInlineMarker(text) {
            return [.text(text)]
        }
        if let nodes = text.utf8.withContiguousStorageIfAvailable({ bytes in
            parseInlineBytes(bytes, 0, bytes.count)
        }) {
            return nodes
        }
        return parseInlineBytes(Array(text.utf8), 0, text.utf8.count)
    }

    private func parseInlineBytes(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> [InlineNode] {
        var nodes: [InlineNode] = []
        var index = start
        var pendingStart = start

        func flush() {
            if pendingStart < index {
                nodes.append(.text(decode(bytes, pendingStart, index)))
            }
            pendingStart = index
        }

        while index < end {
            if index + 1 < end, bytes[index] == 96, bytes[index + 1] == 96 {
                if let close = find(bytes, [96, 96], from: index + 2, to: end), close > index + 2 {
                    flush()
                    nodes.append(.inlineCode(decode(bytes, index + 2, close)))
                    index = close + 2
                    pendingStart = index
                    continue
                }
                index += 2
                continue
            }

            if bytes[index] == 96,
               let close = find(bytes, 96, from: index + 1, to: end),
               close > index + 1 {
                flush()
                nodes.append(.inlineCode(decode(bytes, index + 1, close)))
                index = close + 1
                pendingStart = index
                continue
            }

            if bytes[index] == 36 {
                if index + 1 < end, bytes[index + 1] == 36 {
                    index += 2
                    continue
                }
                if let close = findUnescapedDollar(bytes, from: index + 1, to: end), close > index + 1 {
                    flush()
                    nodes.append(.latex(content: decode(bytes, index + 1, close)))
                    index = close + 1
                    pendingStart = index
                    continue
                }
            }

            if index + 1 < end, bytes[index] == 92, bytes[index + 1] == 40,
               let close = findEscapedCloseParen(bytes, from: index + 2, to: end) {
                flush()
                nodes.append(.latex(content: decode(bytes, index + 2, close)))
                index = close + 2
                pendingStart = index
                continue
            }

            if index + 1 < end, bytes[index] == 126, bytes[index + 1] == 126,
               let close = find(bytes, [126, 126], from: index + 2, to: end) {
                flush()
                nodes.append(.strikethrough(children: parseInlineSlice(bytes, index + 2, close)))
                index = close + 2
                pendingStart = index
                continue
            }

            if index + 1 < end, bytes[index] == 42, bytes[index + 1] == 42,
               let close = find(bytes, [42, 42], from: index + 2, to: end) {
                flush()
                nodes.append(.strong(children: parseInlineSlice(bytes, index + 2, close)))
                index = close + 2
                pendingStart = index
                continue
            }

            if bytes[index] == 42,
               let close = find(bytes, 42, from: index + 1, to: end),
               close > index + 1 {
                flush()
                nodes.append(.emphasis(children: parseInlineSlice(bytes, index + 1, close)))
                index = close + 1
                pendingStart = index
                continue
            }

            if index + 1 < end, bytes[index] == 33, bytes[index + 1] == 91,
               let parsed = parseLinkLike(bytes, start: index, end: end, image: true) {
                flush()
                nodes.append(.image(source: parsed.destination, title: parsed.title, children: parseInlineSlice(bytes, parsed.labelStart, parsed.labelEnd)))
                index = parsed.next
                pendingStart = index
                continue
            }

            if bytes[index] == 91,
               let parsed = parseLinkLike(bytes, start: index, end: end, image: false) {
                flush()
                nodes.append(.link(destination: parsed.destination, title: parsed.title, children: parseInlineSlice(bytes, parsed.labelStart, parsed.labelEnd)))
                index = parsed.next
                pendingStart = index
                continue
            }

            if bytes[index] == 60,
               let close = find(bytes, 62, from: index + 1, to: end) {
                flush()
                nodes.append(.inlineHTML(decode(bytes, index, close + 1)))
                index = close + 1
                pendingStart = index
                continue
            }

            index += 1
        }
        flush()
        return nodes
    }

    private func containsInlineMarker(_ text: String) -> Bool {
        for byte in text.utf8 {
            switch byte {
            case 33, 36, 42, 60, 91, 92, 96, 126:
                return true
            default:
                continue
            }
        }
        return false
    }

    private func parseInlineBytes(_ bytes: [UInt8], _ start: Int, _ end: Int) -> [InlineNode] {
        bytes.withUnsafeBufferPointer { parseInlineBytes($0, start, end) }
    }

    private func parseInlineSlice(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> [InlineNode] {
        guard start < end else { return [] }
        var index = start
        while index < end {
            switch bytes[index] {
            case 33, 36, 42, 60, 91, 92, 96, 126:
                return parseInlineBytes(bytes, start, end)
            default:
                index += 1
            }
        }
        return [.text(decode(bytes, start, end))]
    }

    private func decode(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> String {
        String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
    }

    private func parseLinkLike(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int, image: Bool) -> (labelStart: Int, labelEnd: Int, destination: String, title: String?, next: Int)? {
        let labelStart = image ? start + 2 : start + 1
        guard labelStart < end,
              let labelEnd = find(bytes, 93, from: labelStart, to: end),
              labelEnd + 1 < end,
              bytes[labelEnd + 1] == 40,
              let destinationEnd = find(bytes, 41, from: labelEnd + 2, to: end)
        else { return nil }

        let rawDestination = decode(bytes, labelEnd + 2, destinationEnd)
            .trimmingCharacters(in: .whitespaces)
        let pieces = rawDestination.split(separator: " ", maxSplits: 1).map(String.init)
        let title = pieces.count > 1 ? pieces[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) : nil
        return (labelStart, labelEnd, pieces.first ?? "", title, destinationEnd + 1)
    }

    private func find(_ bytes: UnsafeBufferPointer<UInt8>, _ byte: UInt8, from start: Int, to end: Int) -> Int? {
        var index = start
        while index < end {
            if bytes[index] == byte { return index }
            index += 1
        }
        return nil
    }

    private func find(_ bytes: UnsafeBufferPointer<UInt8>, _ pattern: [UInt8], from start: Int, to end: Int) -> Int? {
        guard pattern.count == 2 else { return nil }
        var index = start
        while index + 1 < end {
            if bytes[index] == pattern[0], bytes[index + 1] == pattern[1] { return index }
            index += 1
        }
        return nil
    }

    private func findUnescapedDollar(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Int? {
        var index = start
        while index < end {
            if bytes[index] == 92 {
                index += 2
                continue
            }
            if bytes[index] == 36 {
                return index
            }
            index += 1
        }
        return nil
    }

    private func findEscapedCloseParen(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Int? {
        var index = start
        while index + 1 < end {
            if bytes[index] == 92, bytes[index + 1] == 41 {
                return index
            }
            index += bytes[index] == 92 ? 2 : 1
        }
        return nil
    }

    private func isFence(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
    }

    private func isThematicBreak(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let markers = trimmed.filter { $0 != " " && $0 != "\t" }
        guard markers.count >= 3, let first = markers.first else { return false }
        return (first == "-" || first == "*" || first == "_") && markers.allSatisfy { $0 == first }
    }

    private func isBlockQuote(_ line: Substring) -> Bool {
        stripBlockQuoteMarker(line) != nil
    }

    private func stripBlockQuoteMarker(_ line: Substring) -> Substring? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmed.first == ">" else { return nil }
        let after = trimmed.dropFirst()
        return after.first == " " ? after.dropFirst() : after
    }

    private func isUnorderedListItem(_ line: Substring) -> Bool {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = trimmed.first, first == "-" || first == "*" || first == "+" else { return false }
        let after = trimmed.dropFirst()
        return after.isEmpty || after.first == " " || after.first == "\t"
    }

    private func unorderedListContent(_ line: Substring) -> String {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" }).dropFirst()
        return String(trimmed.drop(while: { $0 == " " || $0 == "\t" }))
    }

    private func isOrderedListItem(_ line: Substring) -> Bool {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        var index = trimmed.startIndex
        while index < trimmed.endIndex, trimmed[index].isNumber {
            index = trimmed.index(after: index)
        }
        guard index > trimmed.startIndex, index < trimmed.endIndex, trimmed[index] == "." || trimmed[index] == ")" else { return false }
        let after = trimmed.index(after: index)
        return after == trimmed.endIndex || trimmed[after] == " " || trimmed[after] == "\t"
    }

    private func orderedListNumber(_ line: Substring) -> Int? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        let digits = trimmed.prefix(while: \.isNumber)
        return Int(digits)
    }

    private func orderedListContent(_ line: Substring) -> String {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        var index = trimmed.startIndex
        while index < trimmed.endIndex, trimmed[index].isNumber {
            index = trimmed.index(after: index)
        }
        if index < trimmed.endIndex { index = trimmed.index(after: index) }
        while index < trimmed.endIndex, trimmed[index] == " " || trimmed[index] == "\t" {
            index = trimmed.index(after: index)
        }
        return String(trimmed[index...])
    }

    private func parseCheckbox(_ text: String) -> CheckboxState? {
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { return .checked }
        if text.hasPrefix("[ ] ") { return .unchecked }
        return nil
    }

    private func stripCheckbox(_ text: String) -> String {
        parseCheckbox(text) == nil ? text : String(text.dropFirst(4))
    }

    private func isTableStart(_ lines: [Substring], index: Int, end: Int) -> Bool {
        guard index + 1 < end, lines[index].contains("|") else { return false }
        let separator = splitTableRow(lines[index + 1])
        return !separator.isEmpty && separator.allSatisfy { cell in
            let stripped = cell.trimmingCharacters(in: CharacterSet(charactersIn: " :-"))
            return stripped.isEmpty && cell.contains("-")
        }
    }

    private func splitTableRow(_ line: Substring) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.first == "|" { trimmed.removeFirst() }
        if trimmed.last == "|" { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    private func parseAlignment(_ marker: String) -> MarkdownTableColumnAlignment {
        let trimmed = marker.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(":"), trimmed.hasSuffix(":") { return .center }
        if trimmed.hasPrefix(":") { return .left }
        if trimmed.hasSuffix(":") { return .right }
        return .none
    }

    private func isHTMLBlock(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("<") && trimmed.hasSuffix(">") && !trimmed.hasPrefix("<!--")
    }
}

// MARK: - AST Converter

private final class MarkdownASTConverter {
    func convertBlockChildren(_ node: some Markdown.Markup) -> [BlockNode] {
        Array(node.children.compactMap { self.convertBlock($0) })
    }

    func convertInlineChildren(_ node: some Markdown.Markup) -> [InlineNode] {
        Array(node.children.compactMap { self.convertInline($0) })
    }

    func convertBlock(_ markup: any Markdown.Markup) -> BlockNode? {
        if let doc = markup as? Markdown.Document {
            return .document(convertBlockChildren(doc))
        }
        if let heading = markup as? Markdown.Heading {
            return .heading(level: heading.level, content: convertInlineChildren(heading))
        }
        if let paragraph = markup as? Markdown.Paragraph {
            return .paragraph(content: convertInlineChildren(paragraph))
        }
        if let codeBlock = markup as? Markdown.CodeBlock {
            let lang = codeBlock.language?.isEmpty == true ? nil : codeBlock.language
            return .codeBlock(language: lang, content: codeBlock.code)
        }
        if let blockQuote = markup as? Markdown.BlockQuote {
            return .blockQuote(children: convertBlockChildren(blockQuote))
        }
        if let orderedList = markup as? Markdown.OrderedList {
            let items = Array(orderedList.children.compactMap { child -> ListItem? in
                guard let item = child as? Markdown.ListItem else { return nil }
                return self.convertListItem(item)
            })
            let tight = isTightList(orderedList)
            return .orderedList(startIndex: Int(orderedList.startIndex), tight: tight, items: items)
        }
        if let unorderedList = markup as? Markdown.UnorderedList {
            let items = Array(unorderedList.children.compactMap { child -> ListItem? in
                guard let item = child as? Markdown.ListItem else { return nil }
                return self.convertListItem(item)
            })
            let tight = isTightList(unorderedList)
            return .unorderedList(tight: tight, items: items)
        }
        if let table = markup as? Markdown.Table {
            let alignments = table.columnAlignments.map { self.convertAlignment($0) }
            let head = convertTableHead(table.head)
            let body = Array(table.body.rows.map { self.convertTableRow($0) })
            return .table(columnAlignments: alignments, head: head, body: body)
        }
        if markup is Markdown.ThematicBreak {
            return .thematicBreak
        }
        if let htmlBlock = markup as? Markdown.HTMLBlock {
            return .htmlBlock(content: htmlBlock.rawHTML)
        }
        if let directive = markup as? Markdown.BlockDirective {
            let args = directive.argumentText.segments.map(\.trimmedText).joined()
            return .blockDirective(
                name: directive.name,
                arguments: args.isEmpty ? nil : args,
                children: convertBlockChildren(directive)
            )
        }
        // List items are handled via convertListItem in list processing
        if markup is Markdown.ListItem {
            return nil
        }
        return nil
    }

    func convertInline(_ markup: any Markdown.Markup) -> InlineNode? {
        if let text = markup as? Markdown.Text {
            return .text(text.string)
        }
        if let emphasis = markup as? Markdown.Emphasis {
            return .emphasis(children: convertInlineChildren(emphasis))
        }
        if let strong = markup as? Markdown.Strong {
            return .strong(children: convertInlineChildren(strong))
        }
        if let strikethrough = markup as? Markdown.Strikethrough {
            return .strikethrough(children: convertInlineChildren(strikethrough))
        }
        if let inlineCode = markup as? Markdown.InlineCode {
            return .inlineCode(inlineCode.code)
        }
        if let link = markup as? Markdown.Link {
            return .link(
                destination: link.destination ?? "",
                title: link.title,
                children: convertInlineChildren(link)
            )
        }
        if let image = markup as? Markdown.Image {
            return .image(
                source: image.source ?? "",
                title: image.title,
                children: convertInlineChildren(image)
            )
        }
        if markup is Markdown.SoftBreak {
            return .softBreak
        }
        if markup is Markdown.LineBreak {
            return .hardBreak
        }
        if let inlineHTML = markup as? Markdown.InlineHTML {
            return .inlineHTML(inlineHTML.rawHTML)
        }
        if let symbolLink = markup as? Markdown.SymbolLink {
            return .inlineCode(symbolLink.destination ?? "")
        }
        return nil
    }

    // MARK: - Helpers

    private func convertListItem(_ item: Markdown.ListItem) -> ListItem {
        let checkbox: CheckboxState?
        if let cb = item.checkbox {
            checkbox = cb == .checked ? .checked : .unchecked
        } else {
            checkbox = nil
        }
        return ListItem(children: convertBlockChildren(item), checkbox: checkbox)
    }

    private func convertAlignment(_ alignment: Markdown.Table.ColumnAlignment?) -> MarkdownTableColumnAlignment {
        guard let alignment = alignment else { return .none }
        switch alignment {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }

    private func convertTableHead(_ head: Markdown.Table.Head) -> MarkdownTableRow {
        let cells = Array(head.cells.map { cell in
            MarkdownTableCell(content: self.convertInlineChildren(cell))
        })
        return MarkdownTableRow(cells: cells)
    }

    private func convertTableRow(_ row: Markdown.Table.Row) -> MarkdownTableRow {
        let cells = Array(row.cells.map { cell in
            MarkdownTableCell(content: self.convertInlineChildren(cell))
        })
        return MarkdownTableRow(cells: cells)
    }

    private func isTightList(_ list: some Markdown.ListItemContainer) -> Bool {
        for item in list.children {
            guard let listItem = item as? Markdown.ListItem else { continue }
            if listItem.childCount > 1 {
                return false
            }
        }
        return true
    }
}
