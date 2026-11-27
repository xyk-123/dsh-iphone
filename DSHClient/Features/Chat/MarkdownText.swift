import SwiftUI

// MARK: - Markdown

/// 简单 Markdown 渲染：代码块单独渲染，行内标记交给 AttributedString
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.segments(from: text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .prose(let value):
                    if let attributed = try? AttributedString(
                        markdown: value,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    ) {
                        Text(attributed).font(.body).textSelection(.enabled)
                    } else {
                        Text(value).font(.body).textSelection(.enabled)
                    }
                case .code(let value, let language):
                    CodeBlockView(code: value, language: language)
                }
            }
        }
    }

    enum Segment {
        case prose(String)
        case code(String, String?)
    }

    static func segments(from text: String) -> [Segment] {
        var result: [Segment] = []
        var buffer = ""
        var inCode = false
        var codeBuffer = ""
        var language: String?

        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                if inCode {
                    result.append(.code(codeBuffer, language))
                    codeBuffer = ""
                    language = nil
                    inCode = false
                } else {
                    if !buffer.isEmpty {
                        result.append(.prose(buffer))
                        buffer = ""
                    }
                    let lang = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = lang.isEmpty ? nil : lang
                    inCode = true
                }
                continue
            }
            if inCode {
                codeBuffer += (codeBuffer.isEmpty ? "" : "\n") + line
            } else {
                buffer += (buffer.isEmpty ? "" : "\n") + line
            }
        }
        if inCode, !codeBuffer.isEmpty { result.append(.code(codeBuffer, language)) }
        if !buffer.isEmpty { result.append(.prose(buffer)) }
        return result
    }
}

struct CodeBlockView: View {
    let code: String
    let language: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let language, !language.isEmpty {
                Text(language)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
            }
            // 不用横向 ScrollView：它在受限宽度里容易高度塌陷，代码会变成一片空白。
            // 直接让文本自动换行，永远可见。
            Text(code)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 8))
    }
}