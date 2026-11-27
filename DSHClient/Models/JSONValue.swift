import Foundation

/// 宽松的 JSON 值容器。
///
/// DSH 服务端的 wire 数据在不同版本间会有字段增减，用强类型模型容易因为
/// 一个可选字段变化就整条消息解析失败。这里用动态 JSON 承载，再按需取值，
/// 保证客户端面对服务端演进时不会「炸掉」。
enum JSONValue: Codable, Equatable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let d = try? c.decode(Double.self) {
            self = .number(d)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? c.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let d):
            // 整数输出成整数，避免出现 1.0 这种服务端不认的形态
            if d.rounded() == d, abs(d) < 9e15 {
                try c.encode(Int64(d))
            } else {
                try c.encode(d)
            }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    // MARK: - 便捷取值

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .number(let d): return Int(d)
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let d): return d
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let d): return d != 0
        default: return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    /// 按路径取值，例如 `json.path("data", "message", "content")`
    func path(_ keys: String...) -> JSONValue? {
        var current: JSONValue? = self
        for k in keys {
            guard let node = current else { return nil }
            if let i = Int(k) {
                current = node[i]
            } else {
                current = node[k]
            }
        }
        return current
    }

    func decode<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func from<T: Encodable>(_ value: T) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}

// MARK: - 便于拼装请求参数

extension Dictionary where Key == String, Value == JSONValue {
    /// 转成 `[String: JSONValue]` 形态的请求 args
    static func args(_ pairs: (String, JSONValue?)...) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for (k, v) in pairs {
            if let v { out[k] = v }
        }
        return out
    }
}

extension JSONValue {
    static func str(_ s: String) -> JSONValue { .string(s) }
    static func num(_ n: Int) -> JSONValue { .number(Double(n)) }
}