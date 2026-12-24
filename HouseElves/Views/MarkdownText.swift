import SwiftUI
import UIKit

/// Renders the Markdown agents write: headings, bulleted and numbered lists, quotes,
/// code blocks, horizontal rules, and inline bold, italics, `code` and links.
/// SwiftUI's Text only understands the inline parts, so this splits the text into
/// blocks first and lets Text handle each block's inline formatting.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .tint(.accentColor)
    }

    @ViewBuilder private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case let .paragraph(content):
            Text(Self.inline(content))

        case let .heading(level, content):
            Text(Self.inline(content))
                .font(level == 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 2)

        case let .list(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(Self.inline(item.text))
                    }
                    .padding(.leading, CGFloat(item.depth) * 16)
                }
            }

        case let .quote(content):
            Text(Self.inline(content))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.5)).frame(width: 3)
                }

        case let .code(language, content):
            CodeBlockView(language: language, code: content)

        case .rule:
            Divider()
        }
    }

    /// Bold, italics, `code` and links inside one block. Falls back to the raw text.
    static func inline(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }

    /// The text with the formatting taken out, for speaking aloud and for notifications.
    static func plain(_ markdown: String) -> String {
        MarkdownBlock.parse(markdown).map { block in
            switch block {
            case let .paragraph(content), let .heading(_, content), let .quote(content):
                String(inline(content).characters)
            case let .list(items):
                items.map { String(inline($0.text).characters) }.joined(separator: "\n")
            case let .code(_, content):
                content
            case .rule:
                ""
            }
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }
}

/// A code block as its own cell: the language on top, a Copy button, and the code in a
/// monospaced font that scrolls sideways instead of wrapping.
struct CodeBlockView: View {
    let language: String
    let code: String

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderless)
                .sensoryFeedback(.success, trigger: copied) { _, now in now }
                .accessibilityLabel(copied ? "Copied" : "Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
        }
        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .animation(.snappy, value: copied)
    }
}

enum MarkdownBlock: Equatable {
    struct ListItem: Equatable {
        let marker: String
        let text: String
        let depth: Int
    }

    case paragraph(String)
    case heading(Int, String)
    case list([ListItem])
    case quote(String)
    /// A ``` block: the language after the fence (may be empty) and the code exactly as written.
    case code(language: String, content: String)
    case rule

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
        var paragraph: [String] = []

        func finishParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }

        while let line = lines.popFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                finishParagraph()
                let language = trimmed.drop(while: { $0 == "`" }).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                while let next = lines.popFirst(), !next.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(next)
                }
                blocks.append(.code(language: language, content: code.joined(separator: "\n")))
            } else if trimmed.isEmpty {
                finishParagraph()
            } else if let heading = headingLevel(trimmed) {
                finishParagraph()
                blocks.append(.heading(heading, String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)))
            } else if isRule(trimmed) {
                finishParagraph()
                blocks.append(.rule)
            } else if let item = listItem(line) {
                finishParagraph()
                var items = [item]
                while let next = lines.first, let nextItem = listItem(next) {
                    items.append(nextItem)
                    lines.removeFirst()
                }
                blocks.append(.list(items))
            } else if trimmed.hasPrefix(">") {
                finishParagraph()
                var quoted = [quoteText(trimmed)]
                while let next = lines.first?.trimmingCharacters(in: .whitespaces), next.hasPrefix(">") {
                    quoted.append(quoteText(next))
                    lines.removeFirst()
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
            } else {
                paragraph.append(line)
            }
        }
        finishParagraph()
        return blocks
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> ListItem? {
        let indent = line.prefix(while: { $0 == " " }).count
        let rest = line.dropFirst(indent)
        let depth = min(indent / 2, 3)

        if let bullet = rest.first, "-*+".contains(bullet), rest.dropFirst().first == " " {
            return ListItem(marker: "•", text: String(rest.dropFirst(2)), depth: depth)
        }
        let digits = rest.prefix(while: \.isNumber)
        let afterDigits = rest.dropFirst(digits.count)
        if !digits.isEmpty, let dot = afterDigits.first, dot == "." || dot == ")", afterDigits.dropFirst().first == " " {
            return ListItem(marker: "\(digits).", text: String(afterDigits.dropFirst(2)), depth: depth)
        }
        return nil
    }

    private static func quoteText(_ line: String) -> String {
        String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }
}

#Preview {
    ScrollView {
        MarkdownText(text: """
        ## Tomorrow
        You have **three meetings**. The first starts at *9:30*.

        1. Standup, 9:30
        2. Dentist, 13:00
            - bring the insurance card
        3. Team sync, 10:00

        > Friday's sync was moved once already.

        Run `pytest -q` before pushing:

        ```bash
        uv run pytest -q
        ```

        ---
        Details at [the calendar](https://calendar.google.com).
        """)
        .padding()
    }
}
