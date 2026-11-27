import Foundation

// MARK: - 交互式提问 / 审批

struct AskOption: Identifiable, Equatable {
    let id: String          // 用 label 当 id（服务端只给 label/description）
    let label: String
    let detail: String?

    init?(json: JSONValue) {
        guard let label = json["label"]?.stringValue else { return nil }
        self.id = label
        self.label = label
        self.detail = json["description"]?.stringValue
    }
}

/// 审批意图（`AskUserQuestionIntent`）
enum AskIntent: Equatable {
    /// 计划评审：只有一个「批准」
    case planReview(approve: String)
    /// 审批：批准 / 拒绝 / 总是允许
    case approval(approve: String, reject: String, always: String?)
    case none

    var isApproval: Bool {
        switch self {
        case .planReview, .approval: return true
        case .none: return false
        }
    }
}

struct AskQuestion: Identifiable, Equatable {
    let id: String
    let question: String
    let detail: String?
    let header: String?
    let options: [AskOption]
    let multiSelect: Bool
    let intent: AskIntent
    /// 审批时给用户看的显示文案（服务端可能给多语言）
    let displayTitle: String?
    let displayDetail: String?
    let approveLabel: String?
    let subjectName: String?

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue else { return nil }
        self.id = id
        self.question = json["question"]?.stringValue ?? ""
        self.detail = json["detail"]?.stringValue
        self.header = json["header"]?.stringValue
        self.options = (json["options"]?.arrayValue ?? []).compactMap { AskOption(json: $0) }
        self.multiSelect = json["multiSelect"]?.boolValue ?? false

        let rawIntent = json["intent"]
        switch rawIntent?["kind"]?.stringValue {
        case "approval":
            self.intent = .approval(
                approve: rawIntent?["approve"]?.stringValue ?? "approve",
                reject: rawIntent?["reject"]?.stringValue ?? "reject",
                always: rawIntent?["always"]?.stringValue
            )
        case "plan-review":
            self.intent = .planReview(approve: rawIntent?["approve"]?.stringValue ?? "approve")
        default:
            self.intent = .none
        }

        let display = rawIntent?["display"]
        self.displayTitle = Self.localized(display?["question"])
            ?? rawIntent?["display"]?["question"]?["zh"]?.stringValue
        self.displayDetail = Self.localized(display?["detail"])
        self.approveLabel = Self.localized(display?["approve"])
        self.subjectName = rawIntent?["subject"]?["name"]?.stringValue
    }

    /// 多语言字段：优先 zh / zh-CN，其次 en，最后取第一个字符串值
    private static func localized(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        if let flat = value.stringValue, !flat.isEmpty { return flat }
        if let object = value.objectValue {
            for key in ["zh", "zh-CN", "zh_CN", "en"] {
                if let text = object[key]?.stringValue, !text.isEmpty { return text }
            }
            for (_, v) in object {
                if let text = v.stringValue, !text.isEmpty { return text }
            }
        }
        return nil
    }

    /// 卡片标题
    var titleText: String {
        if let displayTitle, !displayTitle.isEmpty { return displayTitle }
        if !question.isEmpty { return question }
        return header ?? "需要你确认"
    }

    /// 卡片正文
    var bodyText: String? {
        if let displayDetail, !displayDetail.isEmpty { return displayDetail }
        if let detail, !detail.isEmpty { return detail }
        return nil
    }
}

/// 一次提问请求（可能含多个 question）
struct AskRequest: Equatable {
    let questions: [AskQuestion]
    let agentId: String?
    /// 关联的工具调用；审批卡用它
    let callId: String?

    /// 从 waterfall 的 request 里解析；不是提问就返回 nil
    static func parse(_ request: JSONValue?) -> AskRequest? {
        guard let request else { return nil }
        guard let rawQuestions = request["questions"]?.arrayValue, !rawQuestions.isEmpty else {
            return nil
        }
        let questions = rawQuestions.compactMap { AskQuestion(json: $0) }
        guard !questions.isEmpty else { return nil }
        return AskRequest(
            questions: questions,
            agentId: request["agent"]?["id"]?.stringValue ?? request["agent"]?.stringValue,
            callId: request["wait"]?["callId"]?.stringValue
                ?? request["callId"]?.stringValue
        )
    }

    var isApproval: Bool { questions.contains { $0.intent.isApproval } }
}

/// 单条回答
struct AskAnswerItem: Equatable {
    let id: String
    let selected: [String]
    let custom: String?

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id),
            "selected": .array(selected.map { .string($0) }),
        ]
        if let custom, !custom.isEmpty {
            object["custom"] = .string(custom)
        }
        return .object(object)
    }
}

/// 完整回答批次
struct AskAnswer: Equatable {
    let items: [AskAnswerItem]

    var json: JSONValue {
        .object(["answers": .array(items.map(\.json))])
    }
}

// MARK: - 待处理的远程事件请求

/// 一条需要客户端作答的 waterfall 请求
struct PendingAsk: Identifiable, Equatable {
    let eventId: String
    let event: String
    let agentId: String
    let request: AskRequest
    let receivedAt: Date

    var id: String { eventId }

    /// 一条请求里只有一个问题的情况（最常见）直接取它
    var primaryQuestion: AskQuestion? { request.questions.first }
}