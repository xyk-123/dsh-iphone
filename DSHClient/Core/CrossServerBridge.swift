import Foundation

/// 跨服务端文件中转（「客户端当中间人」）。
///
/// 场景：在 A 的会话里说「把 /home/user/files/x.png 发送到 @B的目录」，
/// **由客户端真的把文件从 A 搬到 B**，不需要告诉 Agent 对方的 IP、账号密码。
///
/// 落地链路（已在真实服务器上验证）：
/// ```
/// 1. 从 A 读字节      GET  /api/file?path=<源路径>
/// 2. 传到 B           POST /api/fileUploads/upload  {agentId, request:{name,mediaType,data}}
/// 3. 让 B 的 Agent 落盘 POST /api/session/prompt  content:[{type:text},{type:file,receiptId}]
/// ```
/// 第 3 步必须是「带 file 内容块的 prompt」—— 只有把回执绑进消息，
/// B 的 Agent 才拿得到这个附件。
enum CrossServerBridge {

    /// 解析出来的中转指令
    struct Command: Equatable {
        /// A 上的源文件绝对路径
        let sourcePath: String
        /// 目标服务端
        let targetServerId: String
        let targetServerName: String
        /// B 上的目标路径（目录或以 / 结尾则视为目录）
        let targetPath: String?
        /// @ 里指定的目标会话（可空 = 新建）
        let targetSessionId: String?

        /// 目标文件完整路径
        func resolvedDestination(fileName: String) -> String {
            guard let targetPath, !targetPath.isEmpty else {
                return "/tmp/\(fileName)"
            }
            if targetPath.hasSuffix("/") { return targetPath + fileName }
            // 没有扩展名当作目录
            if (targetPath as NSString).pathExtension.isEmpty {
                return targetPath + "/" + fileName
            }
            return targetPath
        }
    }

    // MARK: - 解析

    /// 从用户输入里解析中转指令。
    ///
    /// 约定写法：
    ///   `把 /src/path/x.png 发送到 @B服务端:/dst/dir/`
    ///   `把 /src/path/x.png 发送到 @B服务端`（目标路径缺省落到 /tmp）
    ///
    /// 返回 nil 表示这不是一条中转指令（按普通消息处理）。
    static func parse(
        _ text: String,
        servers: [ServerConfig],
        currentServerId: String,
        mentionSessionId: String? = nil
    ) -> Command? {
        // 1) 找 @服务端
        guard let mention = findMention(in: text, servers: servers, excluding: currentServerId) else {
            return nil
        }

        // 2) 取 @ 后面紧跟的目标路径（@名字:/path）
        var targetPath: String?
        let afterMention = text[mention.range.upperBound...]
        if afterMention.hasPrefix(":") {
            let token = pathToken(from: afterMention.dropFirst())
            if !token.isEmpty { targetPath = token }
        }

        // 3) 找源路径：文本里第一个绝对路径，且不是 @ 后面的目标路径
        var sourcePath: String?
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "/" {
                let token = pathToken(from: text[cursor...])
                // 从 @ 后面开始的不算源路径（那是目标路径）
                if !token.isEmpty, cursor >= mention.range.upperBound,
                   let targetPath, token == targetPath {
                    // 跳过
                } else if !token.isEmpty, cursor >= mention.range.upperBound,
                          text[text.index(before: cursor)] == ":" {
                    // @X:/path 里的目标路径，跳过
                } else if !token.isEmpty {
                    sourcePath = token
                    break
                }
                cursor = text.index(cursor, offsetBy: max(1, token.count))
                continue
            }
            cursor = text.index(after: cursor)
        }

        guard let sourcePath else { return nil }

        return Command(
            sourcePath: sourcePath,
            targetServerId: mention.server.id,
            targetServerName: mention.server.name,
            targetPath: targetPath,
            targetSessionId: mentionSessionId
        )
    }

    /// 从任意位置截取一段「像路径」的字符。
    ///
    /// 只认 ASCII 的路径字符，遇到中文、标点、空格就停 ——
    /// 「发到 @B:/d/，谢谢」才能正确取到 `/d/`。
    private static func pathToken(from slice: Substring) -> String {
        var result = ""
        for ch in slice {
            guard ch.isASCII,
                  ch.isLetter || ch.isNumber || "/._-~%+=@:".contains(ch) else { break }
            result.append(ch)
        }
        // 去掉结尾的句点（英文句号不该属于路径）
        while result.hasSuffix(".") || result.hasSuffix(":") {
            result.removeLast()
        }
        return result
    }

    private struct MentionHit {
        let server: ServerConfig
        let range: Range<String.Index>
    }

    /// 找 @ + 服务端名（取最长匹配，避免「B」误匹配「B2」）
    private static func findMention(
        in text: String,
        servers: [ServerConfig],
        excluding currentServerId: String
    ) -> MentionHit? {
        let sorted = servers
            .filter { $0.id != currentServerId && !$0.name.isEmpty }
            .sorted { $0.name.count > $1.name.count }

        var best: MentionHit?
        for server in sorted {
            let needle = "@" + server.name
            guard let range = text.range(of: needle) else { continue }
            if let existing = best, existing.server.name.count >= server.name.count { continue }
            best = MentionHit(server: server, range: range)
        }
        return best
    }

    // MARK: - 执行

    struct Result: Equatable {
        let fileName: String
        let bytes: Int
        let destinationPath: String
        let targetServerName: String
        let targetSessionId: String
        let createdSession: Bool
    }

    /// 真正执行中转
    static func transfer(
        command: Command,
        sourceAPI: DSHAPI,
        targetAPI: DSHAPI
    ) async throws -> Result {
        // 1) 从源服务端读字节
        let data: Data
        do {
            data = try await sourceAPI.serverFile(path: command.sourcePath)
        } catch {
            throw BridgeError.sourceReadFailed(error.localizedDescription)
        }
        guard !data.isEmpty else {
            throw BridgeError.emptyFile
        }

        let fileName = (command.sourcePath as NSString).lastPathComponent
        let mediaType = mimeType(for: fileName)

        // 2) 目标会话：指定了就复用，否则新建
        var sessionId = command.targetSessionId
        var created = false
        if sessionId == nil {
            sessionId = try await targetAPI.createSession()
            created = true
        }
        guard let sessionId else {
            throw BridgeError.targetSessionFailed("创建会话失败")
        }

        // 3) 上传到目标服务端
        let uploaded: DSHAPI.UploadedFile
        do {
            uploaded = try await targetAPI.uploadFile(
                agentId: sessionId,
                name: fileName,
                mediaType: mediaType,
                data: data
            )
        } catch {
            throw BridgeError.uploadFailed(error.localizedDescription)
        }

        // 4) 让目标 Agent 落盘（回执必须绑进 prompt，否则它看不到附件）
        let destination = command.resolvedDestination(fileName: fileName)
        let instruction = """
        客户端已通过中转把一个文件传到你这台服务器，作为本条消息的附件。

        请把附件保存到：\(destination)
        如果目录不存在请先创建。保存完成后只回复「已保存到 \(destination)」即可。
        """
        do {
            try await targetAPI.prompt(
                sessionId: sessionId,
                text: instruction,
                fileReceipts: [uploaded.receiptId],
                mode: .queue
            )
        } catch {
            throw BridgeError.deliverFailed(error.localizedDescription)
        }

        return Result(
            fileName: fileName,
            bytes: data.count,
            destinationPath: destination,
            targetServerName: command.targetServerName,
            targetSessionId: sessionId,
            createdSession: created
        )
    }

    // MARK: - 工具

    /// 按扩展名猜 MIME，猜不到就用通用二进制
    static func mimeType(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "pdf": return "application/pdf"
        case "json": return "application/json"
        case "txt", "log", "md": return "text/plain"
        case "zip": return "application/zip"
        case "gz": return "application/gzip"
        case "mp4": return "video/mp4"
        case "mp3": return "audio/mpeg"
        default: return "application/octet-stream"
        }
    }

    /// 人类可读的大小
    static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

enum BridgeError: LocalizedError {
    case sourceReadFailed(String)
    case emptyFile
    case targetSessionFailed(String)
    case uploadFailed(String)
    case deliverFailed(String)

    var errorDescription: String? {
        switch self {
        case .sourceReadFailed(let m): return "读取源文件失败：\(m)"
        case .emptyFile: return "源文件是空的"
        case .targetSessionFailed(let m): return "目标会话不可用：\(m)"
        case .uploadFailed(let m): return "上传到目标服务端失败：\(m)"
        case .deliverFailed(let m): return "投递给目标 Agent 失败：\(m)"
        }
    }
}