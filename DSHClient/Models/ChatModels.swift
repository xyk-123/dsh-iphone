import Foundation

// MARK: - 渲染用的内容块

enum ChatBlock: Equatable {
    case text(String)
    case reasoning(String)
    case toolCall(name: String, arguments: String)
    case toolResult(text: String, isError: Bool)
    case image(attachmentId: String)
}

// MARK: - 聊天行

enum ChatRole: String {
    case user
    case assistant
    case tool
    case system

    var isUser: Bool { self == .user }
}

struct ChatItem: Identifiable, Equatable {
    let id: String
    var seq: Int
    var role: ChatRole
    var blocks: [ChatBlock]
    var time: Date
    /// 工具行的调用 id，用于把 tool/call 和 tool/result 合并成一行
    var toolCallId: String?
    /// 乐观消息里尚未上传的本地图片（发送后立即预览用）
    var localImageData: [Data] = []

    var plainText: String {
        blocks.compactMap { block -> String? in
            switch block {
            case .text(let t): return t
            case .reasoning(let t): return t
            case .toolResult(let t, _): return t
            case .toolCall(let name, _): return "调用 \(name)"
            case .image: return "[图片]"
            }
        }.joined(separator: "\n")
    }

    /// 这条消息里用户可见的正文（不含思考）
    var visibleText: String {
        blocks.compactMap { block -> String? in
            if case .text(let t) = block { return t }
            return nil
        }.joined(separator: "\n")
    }
}

// MARK: - 从 wire 事件构造聊天行

enum ChatItemFactory {

    /// 解析消息体的 `content` 数组。
    ///
    /// `includeToolCalls` 为 false 时跳过 `tool-call` 块 —— 工具调用统一由
    /// `tool/call` + `tool/result` 事件渲染（它们带 callId，能成对合并），
    /// 否则会和 assistant/message 里的同名块重复显示。
    static func blocks(from content: JSONValue?, includeToolCalls: Bool = true) -> [ChatBlock] {
        guard let parts = content?.arrayValue else { return [] }
        var out: [ChatBlock] = []
        for part in parts {
            let type = part["type"]?.stringValue ?? ""
            switch type {
            case "text":
                if let t = part["text"]?.stringValue, !t.isEmpty {
                    out.append(.text(t))
                }
            case "reasoning", "thinking":
                if let t = part["text"]?.stringValue ?? part["thinking"]?.stringValue, !t.isEmpty {
                    out.append(.reasoning(t))
                }
            case "tool-call", "tool_call":
                guard includeToolCalls else { continue }
                let name = part["name"]?.stringValue ?? part["toolName"]?.stringValue ?? "工具"
                var args = ""
                if let a = part["arguments"] {
                    if let raw = a.stringValue {
                        args = raw
                    } else if let encoded = try? JSONEncoder().encode(a) {
                        args = String(data: encoded, encoding: .utf8) ?? ""
                    }
                }
                out.append(.toolCall(name: name, arguments: args))
            case "image":
                let id = part["attachment"]?["attachmentId"]?.stringValue
                    ?? part["attachmentId"]?.stringValue ?? ""
                out.append(.image(attachmentId: id))
            default:
                if let t = part["text"]?.stringValue, !t.isEmpty {
                    out.append(.text(t))
                }
            }
        }
        return out
    }

    /// 把一个持久事件转成可渲染的行；nil 表示不产生聊天行
    static func items(from event: SessionWireEvent) -> [ChatItem] {
        let data = event.data
        switch event.type {
        case "user/message":
            // `source.kind` 可能是 user / runtime-context / skill-catalog / time-context…
            // 只有真正的用户输入才渲染成用户气泡，其余是注入的上下文，不显示。
            let sourceKind = data["source"]?["kind"]?.stringValue
            let isSubagentPrompt = data["source"]?["kind"]?.stringValue == "subagent"
            guard sourceKind == "user" || isSubagentPrompt else { return [] }

            let id = data["id"]?.stringValue ?? "u-\(event.seq)"
            let blocks = blocks(from: data["content"])
            guard !blocks.isEmpty else { return [] }
            return [ChatItem(
                id: id, seq: event.seq, role: .user,
                blocks: blocks, time: event.time
            )]

        case "assistant/message":
            let message = data["message"]
            let id = message?["id"]?.stringValue ?? "a-\(event.seq)"
            let content = message?["content"] ?? data["content"]
            // 工具调用由 tool/call 事件负责渲染，这里跳过避免重复
            let blocks = blocks(from: content, includeToolCalls: false)
            guard !blocks.isEmpty else { return [] }
            return [ChatItem(
                id: id, seq: event.seq, role: .assistant,
                blocks: blocks, time: event.time
            )]

        case "tool/call":
            let callId = data["callId"]?.stringValue ?? "tc-\(event.seq)"
            let name = data["name"]?.stringValue ?? "工具"
            let args = data["arguments"]?.stringValue ?? ""
            return [ChatItem(
                id: "call-\(callId)", seq: event.seq, role: .tool,
                blocks: [.toolCall(name: name, arguments: args)],
                time: event.time, toolCallId: callId
            )]

        case "tool/result":
            let callId = data["toolCallId"]?.stringValue
                ?? data["message"]?["toolCallId"]?.stringValue
                ?? data["message"]?["source"]?["callId"]?.stringValue
                ?? "tr-\(event.seq)"
            let isError = data["message"]?["isError"]?.boolValue
                ?? data["isError"]?.boolValue ?? false
            let content = data["message"]?["content"] ?? data["content"]
            var text = ""
            if let arr = content?.arrayValue {
                text = arr.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            } else if let s = content?.stringValue {
                text = s
            }
            return [ChatItem(
                id: "result-\(callId)", seq: event.seq, role: .tool,
                blocks: [.toolResult(text: text, isError: isError)],
                time: event.time, toolCallId: callId
            )]

        case "system/message", "developer/message":
            let id = data["id"]?.stringValue ?? data["message"]?["id"]?.stringValue ?? "s-\(event.seq)"
            let content = data["message"]?["content"] ?? data["content"]
            let blocks = blocks(from: content, includeToolCalls: false)
            guard !blocks.isEmpty else { return [] }
            return [ChatItem(id: id, seq: event.seq, role: .system, blocks: blocks, time: event.time)]

        default:
            return []
        }
    }
}

// MARK: - 流式生成中的消息

/// 一个正在生成的块
struct LiveBlock: Equatable, Identifiable {
    enum Kind { case text, reasoning, tool }

    let index: Int
    var kind: Kind
    var text: String = ""
    var toolName: String?

    var id: Int { index }
}

/// `assistant-stream` 的折叠结果
struct LiveMessage: Equatable {
    var attemptId: String = ""
    var blocks: [LiveBlock] = []

    var isEmpty: Bool { blocks.allSatisfy { $0.text.isEmpty } }
    var plainText: String { blocks.map(\.text).joined() }

    var textBlocks: [LiveBlock] { blocks.filter { $0.kind == .text } }
    var reasoningText: String {
        blocks.filter { $0.kind == .reasoning }.map(\.text).joined()
    }

    /// 应用一个 chunk；返回是否发生了变化
    mutating func apply(_ chunk: JSONValue) {
        let type = chunk["type"]?.stringValue ?? ""
        let index = chunk["index"]?.intValue ?? 0

        switch type {
        case "block-start":
            let blockType = chunk["blockType"]?.stringValue ?? "text"
            let kind: LiveBlock.Kind
            switch blockType {
            case "reasoning": kind = .reasoning
            case "tool-call": kind = .tool
            default: kind = .text
            }
            blocks.removeAll { $0.index == index }
            blocks.append(LiveBlock(index: index, kind: kind))
            blocks.sort { $0.index < $1.index }

        case "text-delta":
            append(text: chunk["text"]?.stringValue ?? "", at: index, kind: .text)

        case "reasoning-delta":
            append(text: chunk["text"]?.stringValue ?? "", at: index, kind: .reasoning)

        case "tool-call-delta":
            // 工具参数增量，客户端不逐字展示，只标记存在
            if !blocks.contains(where: { $0.index == index }) {
                blocks.append(LiveBlock(index: index, kind: .tool))
                blocks.sort { $0.index < $1.index }
            }
            if let name = chunk["name"]?.stringValue,
               let position = blocks.firstIndex(where: { $0.index == index }) {
                blocks[position].toolName = name
            }

        case "block-end":
            // 结束时用完整值校准一次，避免丢帧
            if let block = chunk["block"] {
                if let text = block["text"]?.stringValue,
                   let position = blocks.firstIndex(where: { $0.index == index }) {
                    blocks[position].text = text
                }
            }

        case "usage", "finish":
            break

        default:
            break
        }
    }

    private mutating func append(text: String, at index: Int, kind: LiveBlock.Kind) {
        guard !text.isEmpty else { return }
        if let position = blocks.firstIndex(where: { $0.index == index }) {
            if blocks[position].kind != kind {
                blocks[position].kind = kind
            }
            blocks[position].text += text
        } else {
            var block = LiveBlock(index: index, kind: kind)
            block.text = text
            blocks.append(block)
            blocks.sort { $0.index < $1.index }
        }
    }
}

// MARK: - 会话进度（实时任务进程）

struct TodoItem: Equatable, Identifiable {
    let content: String
    let status: String

    var id: String { content }
    var isDone: Bool { status == "completed" }
    var isActive: Bool { status == "in_progress" }
}

struct JobInfo: Equatable, Identifiable {
    let jobId: String
    let kind: String
    let label: String
    let startedAt: Date
    var finishedAt: Date?
    var status: String?

    var id: String { jobId }
    var isRunning: Bool { status == nil }
}

/// 从事件流里提炼出来的「这个会话正在干什么」
struct SessionProgress: Equatable {
    var turn: Int = 0
    var step: Int = 0
    var isTurnActive: Bool = false
    var todos: [TodoItem] = []
    var jobs: [JobInfo] = []
    var pendingApproval: Bool = false
    var pendingQuestion: Bool = false
    var lastReasoningPreview: String = ""
    var modelLabel: String?
    /// 回合结束原因：completed / aborted / max-tokens / blocked / error
    var lastTurnEndReason: String?

    static let empty = SessionProgress()

    var activeJobs: [JobInfo] { jobs.filter { $0.isRunning } }
    var needsAttention: Bool { pendingApproval || pendingQuestion }

    var summary: String? {
        if pendingQuestion { return "等待你回答" }
        if pendingApproval { return "等待你审批" }
        if isTurnActive {
            let base = turn > 0 ? "第 \(turn) 轮" + (step > 0 ? " · 步骤 \(step)" : "") : "处理中"
            if let job = activeJobs.first { return "\(base) · 运行中：\(job.kind)" }
            return base
        }
        return nil
    }

    mutating func apply(_ event: SessionWireEvent) {
        let data = event.data
        switch event.type {
        case "turn/start":
            isTurnActive = true
            turn = data["turn"]?.intValue ?? turn
            step = 0
            lastTurnEndReason = nil

        case "turn/end":
            isTurnActive = false
            step = 0
            jobs = []
            pendingApproval = false
            pendingQuestion = false
            lastTurnEndReason = data["reason"]?["kind"]?.stringValue

        case "step/start":
            turn = data["turn"]?.intValue ?? turn
            step = data["step"]?.intValue ?? step

        case "step/end":
            step = data["step"]?.intValue ?? step

        case "todo/write":
            if let arr = data["todos"]?.arrayValue {
                todos = arr.compactMap { t in
                    guard let c = t["content"]?.stringValue else { return nil }
                    return TodoItem(content: c, status: t["status"]?.stringValue ?? "pending")
                }
            }

        case "job/registered":
            guard let id = data["jobId"]?.stringValue else { return }
            let ms = data["startedAt"]?.doubleValue ?? 0
            let job = JobInfo(
                jobId: id,
                kind: data["kind"]?.stringValue ?? "job",
                label: data["label"]?.stringValue ?? "",
                startedAt: Date(timeIntervalSince1970: ms > 1e12 ? ms / 1000 : ms),
                finishedAt: nil, status: nil
            )
            if let idx = jobs.firstIndex(where: { $0.jobId == id }) {
                jobs[idx] = job
            } else {
                jobs.append(job)
                if jobs.count > 80 { jobs.removeFirst(jobs.count - 80) }
            }

        case "job/settled":
            guard let id = data["jobId"]?.stringValue else { return }
            if let idx = jobs.firstIndex(where: { $0.jobId == id }) {
                jobs[idx].status = data["status"]?.stringValue ?? "completed"
                let ms = data["finishedAt"]?.doubleValue ?? 0
                jobs[idx].finishedAt = Date(timeIntervalSince1970: ms > 1e12 ? ms / 1000 : ms)
            }

        case "approval/asked":
            pendingApproval = true
        case "approval/decided":
            pendingApproval = false
        case "question/requested", "question/asked":
            pendingQuestion = true
        case "question/answered", "question/cancelled":
            pendingQuestion = false

        case "model/selection":
            let provider = data["provider"]?.stringValue ?? ""
            let model = data["model"]?.stringValue ?? ""
            modelLabel = model.isEmpty ? nil : (provider.isEmpty ? model : "\(provider)/\(model)")

        case "assistant/message":
            if let content = data["message"]?["content"]?.arrayValue {
                for block in content where block["type"]?.stringValue == "reasoning" {
                    if let t = block["text"]?.stringValue, !t.isEmpty {
                        lastReasoningPreview = String(t.suffix(160))
                    }
                }
            }

        default:
            break
        }
    }
}