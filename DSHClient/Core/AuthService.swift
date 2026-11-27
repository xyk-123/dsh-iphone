import Foundation

/// 登录网关（`/dsh_login`）。
///
/// 关键点（都是踩过的坑）：
///  1. 请求体是 **JSON**，不是表单 —— 用 `application/x-www-form-urlencoded` 会 401。
///  2. 会话凭据是 `dsh_session` Cookie，需要**显式保存**并在每次 HTTP/WS 请求里手动带上。
///     不依赖 `HTTPCookieStorage`：URLSession 对 302 的处理、WebSocket 握手都不可控。
///  3. 302 / 401 / 403 都表示未登录或已过期；429 表示被限速锁定。
@MainActor
final class AuthService {

    private let session: URLSession

    init() {
        // ephemeral + 关闭系统 Cookie 存储，自己管 Cookie
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 45
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    /// 登录并返回可直接用于 `Cookie` 头的 `dsh_session=...`
    func login(server: ServerConfig) async throws -> String {
        guard let base = server.baseURL else { throw AuthError.invalidAddress }
        guard let url = URL(string: base.absoluteString + "/dsh_login") else {
            throw AuthError.invalidAddress
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let body: [String: String] = [
            "username": server.username,
            "password": server.password,
            "next": "/",
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AuthError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AuthError.network("服务端没有返回有效的 HTTP 响应")
        }

        struct LoginPayload: Decodable {
            let ok: Bool?
            let error: String?
            let already: Bool?
        }
        let payload = try? JSONDecoder().decode(LoginPayload.self, from: data)

        switch http.statusCode {
        case 200:
            if let cookie = Self.sessionCookie(from: http) {
                return cookie
            }
            if payload?.already == true {
                throw AuthError.network("服务器认为当前会话已登录，但没有下发新的 Cookie。请稍后重试。")
            }
            // 200 但没下发 Cookie：这个部署没开登录网关，请求被直接放行
            return ""

        case 404:
            // 连 /dsh_login 都不存在，说明服务端裸跑 dsh web，不需要登录
            return ""

        case 401, 403:
            throw AuthError.badCredentials

        case 429:
            throw AuthError.network("尝试次数过多，已被临时锁定，请稍后再试")

        default:
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw AuthError.network("登录失败（HTTP \(http.statusCode)）\(snippet)")
        }
    }

    // MARK: - Cookie 解析

    /// 从响应头里抠出 `dsh_session=...`
    static func sessionCookie(from response: HTTPURLResponse) -> String? {
        if let header = response.value(forHTTPHeaderField: "Set-Cookie"),
           let pair = cookiePair(named: "dsh_session", in: header) {
            return pair
        }
        // 兜底：用 Foundation 的解析器
        if let url = response.url {
            let headers = response.allHeaderFields as? [String: String] ?? [:]
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
            if let cookie = cookies.first(where: { $0.name == "dsh_session" }) {
                return "\(cookie.name)=\(cookie.value)"
            }
        }
        return nil
    }

    private static func cookiePair(named name: String, in header: String) -> String? {
        guard let range = header.range(of: "\(name)=") else { return nil }
        let remainder = header[range.lowerBound...]
        let pair = remainder.prefix { $0 != ";" }
        let text = String(pair).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static let userAgent = "DSHClient/1.0 (iPhone; iOS)"
}

enum AuthError: LocalizedError {
    case invalidAddress
    case badCredentials
    case noCookie
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "服务器地址无效，请检查格式"
        case .badCredentials:
            return "账号或密码错误"
        case .noCookie:
            return "登录成功但没有拿到 dsh_session 凭证，服务端可能未启用登录网关"
        case .network(let msg):
            return msg
        }
    }
}