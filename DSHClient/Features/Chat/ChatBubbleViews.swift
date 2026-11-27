import SwiftUI

// MARK: - 消息行（QQ 风格气泡）

struct ChatRowView: View {
    let item: ChatItem
    let showReasoning: Bool
    @ObservedObject var attachments: AttachmentLoader

    var body: some View {
        switch item.role {
        case .user: userRow
        case .assistant: assistantRow
        case .tool: toolRow
        case .system: systemRow
        }
    }

    // MARK: 自己发的

    private var userRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 52)

            VStack(alignment: .trailing, spacing: 5) {
                if !item.localImageData.isEmpty {
                    ForEach(Array(item.localImageData.enumerated()), id: \.offset) { _, data in
                        if let image = UIImage(data: data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 220)
                                .clipShape(BubbleShape(tailOnRight: true, radius: 14))
                        }
                    }
                }

                ForEach(Array(textAndImageBlocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .text(let t):
                        Text(t)
                            .font(.body)
                            .textSelection(.enabled)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .foregroundStyle(.white)
                            .background(Color.accentColor, in: BubbleShape(tailOnRight: true))
                    case .image(let attachmentId):
                        ChatImageView(attachmentId: attachmentId, loader: attachments)
                    default:
                        EmptyView()
                    }
                }
            }
            .frame(maxWidth: UIScreen.main.bounds.width * 0.76, alignment: .trailing)

            BubbleAvatar(kind: .user)
        }
    }

    // MARK: Agent 回复

    private var assistantRow: some View {
        HStack(alignment: .top, spacing: 8) {
            BubbleAvatar(kind: .assistant)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .text(let t):
                        MarkdownText(text: t)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .background(Color(.secondarySystemBackground),
                                        in: BubbleShape(tailOnRight: false))
                    case .reasoning(let t):
                        if showReasoning {
                            ReasoningView(text: t)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.secondary.opacity(0.07),
                                            in: BubbleShape(tailOnRight: false))
                        }
                    case .toolCall(let name, let args):
                        ToolCallView(name: name, arguments: args)
                    case .toolResult(let t, let isError):
                        ToolResultView(text: t, isError: isError)
                    case .image(let attachmentId):
                        ChatImageView(attachmentId: attachmentId, loader: attachments)
                    }
                }
            }
            .frame(maxWidth: UIScreen.main.bounds.width * 0.78, alignment: .leading)

            Spacer(minLength: 24)
        }
    }

    // MARK: 工具调用

    private var toolRow: some View {
        HStack(alignment: .top, spacing: 8) {
            BubbleAvatar(kind: .tool)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .toolCall(let name, let args): ToolCallView(name: name, arguments: args)
                    case .toolResult(let t, let isError): ToolResultView(text: t, isError: isError)
                    case .text(let t):
                        Text(t).font(.callout)
                    default:
                        EmptyView()
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.06), in: BubbleShape(tailOnRight: false))
            .frame(maxWidth: UIScreen.main.bounds.width * 0.82, alignment: .leading)

            Spacer(minLength: 24)
        }
    }

    // MARK: 系统消息

    private var systemRow: some View {
        HStack {
            Spacer()
            Text(item.plainText)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.08), in: Capsule())
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private var textAndImageBlocks: [ChatBlock] {
        item.blocks.filter { block in
            switch block {
            case .text, .image: return true
            default: return false
            }
        }
    }
}

// MARK: - 头像

struct BubbleAvatar: View {
    enum Kind { case user, assistant, tool }

    let kind: Kind

    var body: some View {
        ZStack {
            Circle()
                .fill(background)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(foreground)
        }
        .frame(width: 30, height: 30)
    }

    private var symbol: String {
        switch kind {
        case .user: return "person.fill"
        case .assistant: return "sparkle"
        case .tool: return "wrench.and.screwdriver.fill"
        }
    }

    private var background: Color {
        switch kind {
        case .user: return Color.accentColor.opacity(0.18)
        case .assistant: return Color.accentColor.opacity(0.14)
        case .tool: return Color.secondary.opacity(0.12)
        }
    }

    private var foreground: Color {
        switch kind {
        case .user, .assistant: return Color.accentColor
        case .tool: return Color.secondary
        }
    }
}

// MARK: - 流式输出气泡

struct StreamingRow: View {
    let live: LiveMessage
    let showReasoning: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            BubbleAvatar(kind: .assistant)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text("正在生成")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ProgressView().controlSize(.mini)
                }

                ForEach(live.blocks) { block in
                    switch block.kind {
                    case .text:
                        if !block.text.isEmpty {
                            MarkdownText(text: block.text)
                        }
                    case .reasoning:
                        if showReasoning, !block.text.isEmpty {
                            ReasoningView(text: block.text)
                        }
                    case .tool:
                        Label("正在调用 \(block.toolName ?? "工具")…",
                              systemImage: "wrench.and.screwdriver")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: BubbleShape(tailOnRight: false))
            .frame(maxWidth: UIScreen.main.bounds.width * 0.78, alignment: .leading)

            Spacer(minLength: 24)
        }
    }
}

// MARK: - 时间分隔

struct ChatTimeDivider: View {
    let date: Date

    var body: some View {
        HStack {
            Spacer()
            Text(Self.format(date))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
            Spacer()
        }
        .padding(.vertical, 4)
    }

    static func format(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "'昨天' HH:mm"
        } else {
            formatter.dateFormat = "M月d日 HH:mm"
        }
        return formatter.string(from: date)
    }
}

// MARK: - 思考过程

struct ReasoningView: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                    Text("思考过程").font(.caption2.weight(.medium))
                    Text("(\(text.count) 字)").font(.caption2).foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if expanded {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

// MARK: - 工具调用卡片

struct ToolCallView: View {
    let name: String
    let arguments: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "wrench.and.screwdriver.fill").font(.caption2)
                    Text(name).font(.caption.weight(.medium))
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            if expanded, !arguments.isEmpty {
                Text(prettyArguments(arguments))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func prettyArguments(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else { return raw }
        return text
    }
}

struct ToolResultView: View {
    let text: String
    let isError: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isError ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(isError ? .red : .green)
                    Text(isError ? "执行失败" : "执行结果").font(.caption2)
                    Text("(\(text.count) 字)").font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            if expanded {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(text)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(8)
                }
                .frame(maxHeight: 280)
                .background(Color.secondary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

