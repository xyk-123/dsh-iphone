import Foundation

/// 一条服务端配置。
///
/// 用户要求把账号密码和服务器名称都存在 SQLite 里，这里照做。
/// 注意：SQLite 是明文存储，App 沙盒之外的备份可能会带走它。
/// 如果将来要更严，可以把 `password` 换成 Keychain 引用，其余字段不动。
struct ServerConfig: Identifiable, Equatable {
    let id: String
    var name: String
    /// 用户填的原始地址，例如 `https://example.com` 或 `192.168.1.10:8080`
    var rawAddress: String
    var username: String
    var password: String
    var lastUsedAt: Date?
    var createdAt: Date
    var sortOrder: Int
    /// 启动后自动连接的默认服务端
    var isDefault: Bool = false

    init(
        id: String = UUID().uuidString,
        name: String,
        rawAddress: String,
        username: String,
        password: String,
        lastUsedAt: Date? = nil,
        createdAt: Date = Date(),
        sortOrder: Int = 0,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.rawAddress = rawAddress
        self.username = username
        self.password = password
        self.lastUsedAt = lastUsedAt
        self.createdAt = createdAt
        self.sortOrder = sortOrder
        self.isDefault = isDefault
    }

    /// 规范化后的基地址，统一成 `scheme://host[:port]`
    var baseURL: URL? { Self.normalizeAddress(rawAddress) }

    /// WebSocket 地址：`ws(s)://host/api/remote.mux`
    var muxURL: URL? {
        guard let base = baseURL,
              var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = (comps.scheme == "https") ? "wss" : "ws"
        comps.path = "/api/remote.mux"
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    var loginURL: URL? {
        guard let base = baseURL else { return nil }
        return base.appendingPathComponent("dsh_login")
    }

    /// 界面上展示的简短地址
    var displayAddress: String {
        guard let base = baseURL else { return rawAddress }
        return base.absoluteString
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    /// 把用户输入的地址补全成合法 URL。
    /// 常见输入：`example.com`、`192.168.1.10`、`http://1.2.3.4:8080`、`localhost:3000`
    static func normalizeAddress(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        // 去掉误粘进来的路径部分
        if let range = s.range(of: "/api/") {
            s = String(s[..<range.lowerBound])
        }
        if s.hasSuffix("/") { s.removeLast() }

        if !s.contains("://") {
            // 本机 / 内网地址默认 http，公网域名默认 https
            let isLocal = s.hasPrefix("localhost")
                || s.hasPrefix("127.")
                || s.hasPrefix("192.168.")
                || s.hasPrefix("10.")
                || s.hasPrefix("172.16.")
                || s.hasPrefix("172.17.")
                || s.hasPrefix("172.18.")
                || s.hasPrefix("172.19.")
                || s.hasPrefix("172.2")
                || s.hasPrefix("172.30.")
                || s.hasPrefix("172.31.")
            s = (isLocal ? "http://" : "https://") + s
        }

        guard var comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty else {
            return nil
        }
        comps.scheme = scheme
        comps.path = ""
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }
}