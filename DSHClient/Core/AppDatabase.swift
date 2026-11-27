import Foundation

/// 应用数据库：服务端配置、会话缓存、消息缓存。
///
/// 缓存的目的很直接 —— 进入会话时先用本地数据秒出界面，
/// 再用服务端 `session/follow` 的快照覆盖成权威数据。
final class AppDatabase {
    static let shared = AppDatabase()

    private let db: SQLiteDatabase?

    /// 本地缓存是否可用（数据库打不开时为 false，界面上会提示）
    private(set) var isAvailable: Bool = false
    /// 打不开时的原因
    private(set) var openError: String?

    private init() {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DSHClient", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("dsh.sqlite3").path

        var opened: SQLiteDatabase?
        var failure: String?
        do {
            let database = try SQLiteDatabase(path: path)
            try Self.migrate(database)
            opened = database
        } catch {
            // 数据库起不来不应该让 App 直接崩，退回无缓存模式（功能降级但不白屏）
            opened = nil
            failure = error.localizedDescription
        }
        db = opened
        isAvailable = opened != nil
        openError = failure
    }

    /// 测试用：内存库
    init(inMemory: Bool) {
        var opened: SQLiteDatabase?
        if inMemory, let database = try? SQLiteDatabase(path: ":memory:") {
            try? Self.migrate(database)
            opened = database
        }
        db = opened
    }

    // MARK: - Schema

    private static func migrate(_ db: SQLiteDatabase) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS servers (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            raw_address TEXT NOT NULL,
            username TEXT NOT NULL DEFAULT '',
            password TEXT NOT NULL DEFAULT '',
            last_used_at REAL,
            created_at REAL NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            is_default INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS session_meta (
            server_id TEXT NOT NULL,
            session_id TEXT NOT NULL,
            title TEXT,
            cwd TEXT,
            updated_at REAL NOT NULL DEFAULT 0,
            last_seq INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (server_id, session_id)
        );

        CREATE TABLE IF NOT EXISTS cached_events (
            server_id TEXT NOT NULL,
            session_id TEXT NOT NULL,
            seq INTEGER NOT NULL,
            event_type TEXT NOT NULL,
            payload TEXT NOT NULL,
            time REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (server_id, session_id, seq)
        );

        CREATE INDEX IF NOT EXISTS idx_cached_events_session
            ON cached_events (server_id, session_id, seq DESC);

        CREATE TABLE IF NOT EXISTS cached_sessions (
            server_id TEXT NOT NULL,
            session_id TEXT NOT NULL,
            payload TEXT NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (server_id, session_id)
        );

        CREATE TABLE IF NOT EXISTS server_cache (
            server_id TEXT NOT NULL,
            key TEXT NOT NULL,
            value TEXT NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (server_id, key)
        );

        CREATE TABLE IF NOT EXISTS drafts (
            server_id TEXT NOT NULL,
            session_id TEXT NOT NULL,
            text TEXT NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (server_id, session_id)
        );
        """)

        // 老版本数据库补列（CREATE TABLE IF NOT EXISTS 不会加新列）
        let columns = (try? db.query("PRAGMA table_info(servers);")) ?? []
        let hasDefault = columns.contains { $0["name"]?.stringValue == "is_default" }
        if !hasDefault {
            try db.execute("ALTER TABLE servers ADD COLUMN is_default INTEGER NOT NULL DEFAULT 0;")
        }
    }

    // MARK: - 服务端 CRUD

    func loadServers() -> [ServerConfig] {
        guard let db else { return [] }
        guard let rows = try? db.query("""
            SELECT id, name, raw_address, username, password, last_used_at, created_at, sort_order, is_default
            FROM servers ORDER BY sort_order ASC, created_at ASC
            """) else { return [] }

        return rows.compactMap { row in
            guard let id = row["id"]?.stringValue,
                  let name = row["name"]?.stringValue,
                  let addr = row["raw_address"]?.stringValue else { return nil }
            let lastUsed = row["last_used_at"]?.doubleValue
            return ServerConfig(
                id: id,
                name: name,
                rawAddress: addr,
                username: row["username"]?.stringValue ?? "",
                password: row["password"]?.stringValue ?? "",
                lastUsedAt: lastUsed.map { Date(timeIntervalSince1970: $0) },
                createdAt: Date(timeIntervalSince1970: row["created_at"]?.doubleValue ?? 0),
                sortOrder: row["sort_order"]?.intValue ?? 0,
                isDefault: row["is_default"]?.boolValue ?? false
            )
        }
    }

    func saveServer(_ server: ServerConfig) {
        guard let db else { return }
        _ = try? db.run("""
            INSERT INTO servers (id, name, raw_address, username, password, last_used_at, created_at, sort_order, is_default)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                raw_address = excluded.raw_address,
                username = excluded.username,
                password = excluded.password,
                last_used_at = excluded.last_used_at,
                sort_order = excluded.sort_order,
                is_default = excluded.is_default
            """, [
                .text(server.id),
                .text(server.name),
                .text(server.rawAddress),
                .text(server.username),
                .text(server.password),
                server.lastUsedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                .double(server.createdAt.timeIntervalSince1970),
                .int(server.sortOrder),
                .int(server.isDefault ? 1 : 0),
            ])
    }

    func deleteServer(id: String) {
        guard let db else { return }
        _ = try? db.run("DELETE FROM servers WHERE id = ?", [.text(id)])
        _ = try? db.run("DELETE FROM session_meta WHERE server_id = ?", [.text(id)])
        _ = try? db.run("DELETE FROM cached_events WHERE server_id = ?", [.text(id)])
    }

    /// 把某个服务端设为默认（其余取消）
    func setDefaultServer(id: String) {
        guard let db else { return }
        try? db.run("UPDATE servers SET is_default = 0;")
        try? db.run("UPDATE servers SET is_default = 1 WHERE id = ?", [.text(id)])
    }

    func touchServer(id: String) {
        guard let db else { return }
        _ = try? db.run("UPDATE servers SET last_used_at = ? WHERE id = ?",
                    [.double(Date().timeIntervalSince1970), .text(id)])
    }

    // MARK: - 会话元数据

    func sessionTitle(serverId: String, sessionId: String) -> String? {
        guard let db else { return nil }
        guard let rows = try? db.query(
            "SELECT title FROM session_meta WHERE server_id = ? AND session_id = ?",
            [.text(serverId), .text(sessionId)]
        ) else { return nil }
        return rows.first?["title"]?.stringValue
    }

    func saveSessionTitle(serverId: String, sessionId: String, title: String?) {
        guard let db, let title, !title.isEmpty else { return }
        _ = try? db.run("""
            INSERT INTO session_meta (server_id, session_id, title, updated_at, last_seq)
            VALUES (?, ?, ?, ?, 0)
            ON CONFLICT(server_id, session_id) DO UPDATE SET title = excluded.title
            """, [.text(serverId), .text(sessionId), .text(title), .double(Date().timeIntervalSince1970)])
    }

    // MARK: - 事件缓存（本地秒开用）

    /// 批量写入事件缓存
    func cacheEvents(serverId: String, sessionId: String, events: [SessionWireEvent]) {
        guard let db, !events.isEmpty else { return }
        try? db.transaction {
            for event in events {
                guard let payload = encodeEvent(event) else { continue }
                try db.run("""
                    INSERT INTO cached_events (server_id, session_id, seq, event_type, payload, time)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(server_id, session_id, seq) DO UPDATE SET
                        event_type = excluded.event_type,
                        payload = excluded.payload
                    """, [
                        .text(serverId),
                        .text(sessionId),
                        .int(event.seq),
                        .text(event.type),
                        .text(payload),
                        .double(event.time.timeIntervalSince1970),
                    ])
            }
            try db.run("""
                INSERT INTO session_meta (server_id, session_id, updated_at, last_seq)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(server_id, session_id) DO UPDATE SET
                    updated_at = excluded.updated_at,
                    last_seq = MAX(session_meta.last_seq, excluded.last_seq)
                """, [
                    .text(serverId),
                    .text(sessionId),
                    .double(Date().timeIntervalSince1970),
                    .int(events.map(\.seq).max() ?? 0),
                ])
        }
    }

    /// 读取最近 N 条缓存事件（正序返回）
    func cachedEvents(serverId: String, sessionId: String, limit: Int = 80) -> [SessionWireEvent] {
        guard let db else { return [] }
        guard let rows = try? db.query("""
            SELECT payload FROM cached_events
            WHERE server_id = ? AND session_id = ?
            ORDER BY seq DESC LIMIT ?
            """, [.text(serverId), .text(sessionId), .int(limit)]) else { return [] }

        return rows.compactMap { row in
            guard let payload = row["payload"]?.stringValue,
                  let data = payload.data(using: .utf8),
                  let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
            return SessionWireEvent(json: json)
        }.sorted { $0.seq < $1.seq }
    }

    /// 清掉某个会话的缓存（缓存损坏时兜底）
    func clearCache(serverId: String, sessionId: String) {
        guard let db else { return }
        _ = try? db.run("DELETE FROM cached_events WHERE server_id = ? AND session_id = ?",
                    [.text(serverId), .text(sessionId)])
    }

    // MARK: - 草稿

    func saveDraft(serverId: String, sessionId: String, text: String) {
        guard let db else { return }
        if text.isEmpty {
            _ = try? db.run("DELETE FROM drafts WHERE server_id = ? AND session_id = ?",
                        [.text(serverId), .text(sessionId)])
            return
        }
        _ = try? db.run("""
            INSERT INTO drafts (server_id, session_id, text, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(server_id, session_id) DO UPDATE SET
                text = excluded.text, updated_at = excluded.updated_at
            """, [.text(serverId), .text(sessionId), .text(text),
                  .double(Date().timeIntervalSince1970)])
    }

    func draft(serverId: String, sessionId: String) -> String {
        guard let db else { return "" }
        guard let rows = try? db.query(
            "SELECT text FROM drafts WHERE server_id = ? AND session_id = ?",
            [.text(serverId), .text(sessionId)]
        ) else { return "" }
        return rows.first?["text"]?.stringValue ?? ""
    }

    // MARK: - 会话列表缓存（离线可读）

    /// 保存一份会话列表快照（含工作区分组、归档/置顶集合）
    func saveSessionSnapshot(serverId: String, snapshot: SessionCacheModel.Snapshot) {
        guard let db else { return }
        guard let data = try? JSONEncoder().encode(snapshot),
              let text = String(data: data, encoding: .utf8) else { return }
        try? db.run("""
            INSERT INTO server_cache (server_id, key, value, updated_at)
            VALUES (?, 'session_snapshot', ?, ?)
            ON CONFLICT(server_id, key) DO UPDATE SET
                value = excluded.value, updated_at = excluded.updated_at
            """, [.text(serverId), .text(text), .double(Date().timeIntervalSince1970)])
    }

    /// 读取会话列表快照
    func loadSessionSnapshot(serverId: String) -> SessionCacheModel.Snapshot? {
        guard let db else { return nil }
        guard let rows = try? db.query(
            "SELECT value FROM server_cache WHERE server_id = ? AND key = 'session_snapshot'",
            [.text(serverId)]
        ), let text = rows.first?["value"]?.stringValue,
              let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SessionCacheModel.Snapshot.self, from: data)
    }

    /// 最近一次成功同步的时间
    func sessionSnapshotAge(serverId: String) -> Date? {
        guard let db else { return nil }
        guard let rows = try? db.query(
            "SELECT updated_at FROM server_cache WHERE server_id = ? AND key = 'session_snapshot'",
            [.text(serverId)]
        ) else { return nil }
        guard let ts = rows.first?["updated_at"]?.doubleValue else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    /// 某个服务端下所有已缓存的会话 id（离线时至少能列出有内容的会话）
    func cachedSessionIds(serverId: String) -> [String] {
        guard let db else { return [] }
        guard let rows = try? db.query("""
            SELECT session_id, MAX(time) AS last FROM cached_events
            WHERE server_id = ? GROUP BY session_id ORDER BY last DESC
            """, [.text(serverId)]) else { return [] }
        return rows.compactMap { $0["session_id"]?.stringValue }
    }

    // MARK: - 工具

    private func encodeEvent(_ event: SessionWireEvent) -> String? {
        var obj: [String: JSONValue] = [
            "type": .string(event.type),
            "seq": .num(event.seq),
            "time": .number(event.time.timeIntervalSince1970 * 1000),
            "data": event.data,
        ]
        if let op = event.surfaceOp { obj["surfaceOp"] = .string(op) }
        guard let data = try? JSONEncoder().encode(JSONValue.object(obj)) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}