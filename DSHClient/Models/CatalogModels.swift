import Foundation

// MARK: - 模型目录

struct ModelSelection: Equatable, Hashable {
    let provider: String
    let model: String
}

struct ReasoningEffort: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let detail: String?
}

struct CatalogModel: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let detail: String?
    let efforts: [ReasoningEffort]
    let defaultEffort: String?

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue else { return nil }
        self.id = id
        self.name = json["name"]?.stringValue ?? id
        self.detail = json["description"]?.stringValue
        let reasoning = json["reasoning"]
        let rawEfforts = reasoning?["efforts"]?.arrayValue ?? []
        self.efforts = rawEfforts.compactMap { e in
            guard let eid = e["id"]?.stringValue else { return nil }
            return ReasoningEffort(
                id: eid,
                name: e["name"]?.stringValue ?? eid,
                detail: e["description"]?.stringValue
            )
        }
        self.defaultEffort = reasoning?["defaultEffort"]?.stringValue
    }
}

struct ModelProviderGroup: Identifiable, Equatable {
    let id: String
    let name: String
    let models: [CatalogModel]

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue else { return nil }
        self.id = id
        self.name = json["name"]?.stringValue ?? id
        self.models = (json["models"]?.arrayValue ?? []).compactMap { CatalogModel(json: $0) }
    }
}

struct ModelCatalog {
    let defaultSelection: ModelSelection?
    let groups: [ModelProviderGroup]

    init(json: JSONValue) {
        if let d = json["default"], let p = d["provider"]?.stringValue, let m = d["model"]?.stringValue {
            defaultSelection = ModelSelection(provider: p, model: m)
        } else {
            defaultSelection = nil
        }
        groups = (json["groups"]?.arrayValue ?? []).compactMap { ModelProviderGroup(json: $0) }
    }

    var isEmpty: Bool { groups.allSatisfy { $0.models.isEmpty } }
}

// MARK: - Agent 预设

struct PresetEntry: Identifiable, Equatable {
    let id: String
    let order: Int
    let isDefault: Bool

    init(id: String, order: Int = 0, isDefault: Bool = false) {
        self.id = id
        self.order = order
        self.isDefault = isDefault
    }

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue else { return nil }
        self.id = id
        self.order = json["order"]?.intValue ?? 0
        self.isDefault = json["isDefault"]?.boolValue ?? false
    }
}

/// `agentPresets/list` 只返回 id/order/isDefault（没有名称和描述），
/// 这里按官方四个内置预设补中文文案，未知 id 直接显示 id。
enum PresetCatalog {
    struct Display {
        let name: String
        let detail: String
        let icon: String
    }

    static let entries: [String: Display] = [
        "standard": Display(
            name: "标准模式",
            detail: "处理代码、文件和资料，适合大多数任务。Agent 会按需使用检索、编辑和终端等工具。",
            icon: "wand.and.stars"
        ),
        "ptc": Display(
            name: "PTC 模式",
            detail: "包含标准模式的所有能力，更适合批量调用工具，并对结果筛选、整理、统计或汇总。",
            icon: "square.stack.3d.up"
        ),
        "minimal": Display(
            name: "极简模式",
            detail: "Agent 仅使用终端和图片读取工具，适合测试和对比基础表现。",
            icon: "leaf"
        ),
        "cordis": Display(
            name: "创造模式",
            detail: "用对话定制 DSH：让 Agent 编写插件、添加功能，或组合工具与提示词创建自己的模式。",
            icon: "puzzlepiece.extension"
        ),
    ]

    static func displayName(for id: String?) -> String {
        guard let id else { return "默认预设" }
        return entries[id]?.name ?? id
    }

    static func displayDetail(for id: String?) -> String {
        guard let id else { return "" }
        return entries[id]?.detail ?? "自定义预设"
    }

    static func icon(for id: String?) -> String {
        guard let id else { return "cpu" }
        return entries[id]?.icon ?? "cpu"
    }

    /// 服务端拿不到列表时的兜底
    static let fallback: [PresetEntry] = [
        PresetEntry(id: "standard", order: 1, isDefault: true),
        PresetEntry(id: "ptc", order: 2),
        PresetEntry(id: "minimal", order: 3),
        PresetEntry(id: "cordis", order: 4),
    ]
}

// MARK: - 队列项（session/state 的 queue）

struct QueuedItem: Identifiable, Equatable {
    let id: String
    let placement: String   // queued / steering / context
    let text: String

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue else { return nil }
        self.id = id
        self.placement = json["placement"]?.stringValue ?? "queued"
        var text = ""
        if let content = json["content"]?.arrayValue {
            text = content.compactMap { $0["text"]?.stringValue }.joined()
        }
        self.text = text
    }
}