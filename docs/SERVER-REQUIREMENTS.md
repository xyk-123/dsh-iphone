# 服务端要求与配置

客户端只是前端，所有智能都在服务端。这份文档说明 **DSH 服务端需要满足什么条件**、
**怎么配**，以及客户端会访问哪些端点。

> 文中所有地址、域名、端口都是示例占位值，请替换成你自己的。

---

## 1. 版本要求

| 项目 | 要求 |
|---|---|
| DeepSeek Harness | **0.2.2-rc.5**（已验证版本） |
| Node.js | ≥ 22（rc.5 的运行时要求） |
| 操作系统 | Linux（要用 CPU/内存指标的话），macOS 也可但指标不可用 |

客户端按 rc.5 的 **Typert Remote** 契约实现。如果是更早的版本（0.1.x / 0.2.0），
接口路径与参数形态都不同，**不能直接用**；更新版本可能字段有变，需要对照
`DSHClient/Core/DSHAPI.swift` 调整。

---

## 2. 必需的 profile bundles

服务端要跑在 **web** profile 上，并至少启用这两个 bundle：

```jsonc
// <DSH_HOME>/profiles/web/package.json
{
  "name": "dsh-profile-web",
  "dsh": {
    "profile": {
      "bundles": [
        "@deepseek-ai/dsh-base",      // 基础能力：会话、Agent、模型、工具
        "@deepseek-ai/dsh-web-app"    // Web 运行时：HTTP 服务 + /api 路由 + WebSocket
      ]
    }
  }
}
```

`@deepseek-ai/dsh-web-app` 是必须的 —— 它提供客户端依赖的一切：
HTTP RPC（`/api/<ns>/<method>`）、WebSocket 多路复用（`/api/remote.mux`）、
文件读取（`/api/file`）。

### 客户端用到的能力 → 由哪个包提供

| 客户端功能 | 服务端能力 | 提供方 |
|---|---|---|
| 会话列表 / 分页 / 发消息 | `session/*` | `dsh-base` + `dsh-api-session-controller` |
| 实时跟随 / 快照 | `session/follow` | `dsh-api-session-controller` |
| 会话列表实时状态 | `session/control` | `dsh-api-session-controller` |
| 工作区分组 | `workspace/follow` | `dsh-api-workspace-controller` |
| 工作区文件浏览 | `workspaceFiles/list` | `dsh-api-workspace-files` |
| 聊天图片 | `session/attachment` | `dsh-attachment` / `dsh-attachment-local` |
| 跨服务端中转 | `fileUploads/upload` | `dsh-file-uploads` |
| 审批 / 提问卡片 | `$events` + `$events/result` | `dsh-api-gateway` |
| Agent 预设 | `agentPresets/list` / `read` | `dsh-agent-preset-registry` |
| 服务端 CPU / 内存 | `GET /api/file?path=/proc/*` | `dsh-web-app` |

以上都在 `dsh-base` + `dsh-web-app` 里，**不需要额外装插件**。

### 可选插件

这些**不是必需的**，装了也不影响：

```jsonc
"@deepseek-ai/dsh-experimental-plugin-market-bundle",  // 插件市场
"@deepseek-ai/dsh-experimental-auto-review",           // 自动评审
"dsh-pocket",                                          // 手机网页版（与本项目无关，可共存）
"dsh-remote", "dsh-anywhere",                          // 远程访问类
```

> ⚠️ 客户端的「工作区文件浏览」依赖服务端能读文件。
> 如果你装了会限制文件访问的沙箱插件，请确认 `/api/file` 仍可用。

---

## 3. 网络与端口

### 最小可用拓扑

```
手机 ──HTTPS:443──▶ nginx ──▶ 127.0.0.1:18890 (dsh web)
                        └──▶ 127.0.0.1:18891 (登录网关，可选)
```

| 端口 | 用途 | 是否对外 |
|---|---|---|
| `18890` | `dsh web` 的 HTTP 服务 | ❌ 只监听本机，由反代接入 |
| `18891` | 登录网关（自建，可选） | ❌ 只监听本机 |
| `443` | nginx HTTPS | ✅ 对外 |
| `80` | nginx HTTP（跳转/签发证书） | ✅ 对外 |

也可以不用 nginx，让 `dsh web` 直接监听内网端口（`http://192.168.1.10:18890`），
适合纯局域网使用。但**公网必须上 HTTPS**，否则 Cookie 与凭据都是明文。

### 反向代理必须支持 WebSocket

客户端有一条长连接 `wss://<host>/api/remote.mux`，反代必须正确升级，
并且**关掉缓冲、拉长超时**，否则会出现「连上了但收不到推送」。

nginx 关键片段：

```nginx
# 把 Connection 头按需改写：WebSocket 升级时传 upgrade，普通请求保持 close
# （不这么写，后端会把带 Connection: upgrade 的普通 GET 误判为升级请求并回 426）
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name your-server.example.com;

    ssl_certificate     /etc/letsencrypt/live/your-server.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/your-server.example.com/privkey.pem;

    # WebSocket 多路复用：必须放行升级、禁用缓冲、加长超时
    location /api/remote.mux {
        proxy_pass http://127.0.0.1:18890;
        proxy_http_version 1.1;
        proxy_set_header Upgrade    $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host       $host;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering    off;
    }

    # 一元 RPC 与文件读取
    location /api/ {
        proxy_pass http://127.0.0.1:18890;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_read_timeout 300s;
        proxy_buffering off;          # 大文件下载更顺
        client_max_body_size 64m;     # 跨服务端中转上传附件用
    }

    location / {
        proxy_pass http://127.0.0.1:18890;
        proxy_http_version 1.1;
        proxy_set_header Upgrade    $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host       $host;
    }
}
```

> `client_max_body_size` 很关键：跨服务端中转会把文件 base64 后 POST 上来，
> 太小会直接 413。默认 1MB 肯定不够。

---

## 4. 认证（可选，但公网强烈建议）

客户端支持两种服务端：

### A. 带登录网关（推荐）

自建一个极简认证网关挂在反代上，客户端按下面的契约登录：

```http
POST /dsh_login
Content-Type: application/json

{"username":"<账号>","password":"<密码>","next":"/"}
```

成功：

```http
HTTP/1.1 200
Set-Cookie: dsh_session=<token>; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=2592000

{"ok":true,"username":"<账号>","next":"/","expiresInSeconds":2592000}
```

失败：

| 场景 | HTTP | body |
|---|---|---|
| 密码错误 | 401 | `{"ok":false,"error":"账号或密码错误"}` |
| 缺字段 | 400 | `{"ok":false,"error":"请输入账号和密码"}` |
| 尝试过多 | 429 | `{"ok":false,"error":"尝试次数过多，请稍后再试","locked":true}` |

客户端行为：

- 用**独立 URLSession**，关闭系统 Cookie 存储，自己解析 `Set-Cookie` 里的 `dsh_session`
- 之后所有 HTTP 请求与 WebSocket 握手都手动带 `Cookie: dsh_session=…`
- 收到 **302 / 401 / 403** 判定为登录失效，自动重新登录
- **404** 判定为路径错误（服务端版本不匹配）

**怎么设密码**：密码存在 `htpasswd` 文件里，改密码就是改它。

```bash
# 创建或修改账号（apr1 / bcrypt 都可以）
htpasswd -b /etc/nginx/.htpasswd <账号> '<新密码>'

# 验证
htpasswd -vb /etc/nginx/.htpasswd <账号> '<新密码>'
```

**会话多久过期**：由网关签发的 Cookie 有效期决定，示例是 30 天。
客户端本身不存密码明文以外的会话状态 —— 密码存在本机 SQLite，Cookie 只在内存里，
每次启动重新登录。

### B. 不开认证（仅限内网）

如果服务端直接暴露在局域网且不要密码，客户端**也能用**：
登录接口返回 404 时会自动进入「免认证模式」，后续请求不带 Cookie。

> 但这样等于把能执行代码的 DSH 开放给整个网段，公网上绝对不要这么干。

---

## 5. 客户端会访问的全部端点

用于配置白名单 / 排查 404。

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/dsh_login` | 登录（可选，无认证时不存在） |
| POST | `/api/session/list` | 会话清单 |
| POST | `/api/session/page` | 历史分页 |
| POST | `/api/session/prompt` | 发消息 |
| POST | `/api/session/cancel` | 中断 |
| POST | `/api/session/create` | 新建会话 |
| POST | `/api/session/rename` | 重命名 |
| POST | `/api/session/state` | 运行状态 |
| POST | `/api/session/attachment` | 图片字节 |
| POST | `/api/session/modelCatalog` | 模型目录 |
| POST | `/api/session/selectModel` | 切换模型 |
| POST | `/api/workspace/archiveSession` | 归档 |
| POST | `/api/workspace/unarchiveSession` | 恢复 |
| POST | `/api/workspace/pinSession` | 置顶 |
| POST | `/api/workspace/unpinSession` | 取消置顶 |
| POST | `/api/workspaceFiles/list` | 目录列举 |
| POST | `/api/fileUploads/upload` | 上传附件（跨服务端中转） |
| POST | `/api/agentPresets/list` | 预设列表 |
| POST | `/api/agentPresets/read` | 预设 YAML |
| POST | `/api/$events/result` | 回复审批/提问 |
| GET | `/api/file?path=<绝对路径>` | 读文件（图片、`/proc` 指标） |
| WS | `/api/remote.mux` | 所有长连接订阅 |

长连接上打开的 endpoint：`session/follow`、`session/control`、
`session/observeProjections`、`workspace/follow`、`$events`。

---

## 6. 其它服务端设置

### 会话搜索

客户端的搜索是**本地过滤**（对标题 / 目录 / 预设做匹配）。
服务端的 `session/search` 在部分部署里被配置为关闭（会话查询索引 `openAt: never`），
客户端不依赖它，所以关不关都行。

### 权限预设

客户端会把 Agent 请求的审批原样展示给用户。服务端的权限预设（如
`read-only` / `workspace-write` / `danger-full-access`）决定 Agent 能干什么，
以及会弹多少审批 —— 这是服务端配置，客户端只负责显示。

### 模型

客户端从 `session/modelCatalog` 读服务端的模型目录，不自己维护列表。
服务端配了哪些 provider，手机上就能选哪些。

### 文件大小限制

跨服务端中转会把文件整段读进内存再上传。服务端侧要放开：

- nginx `client_max_body_size`（建议 ≥ 64m）
- DSH 自身的附件大小限制（在 `dsh-attachment` 的配置里）

---

## 7. 排错速查

| 现象 | 原因 |
|---|---|
| 登录 401 | 密码错 |
| 登录 400 | 请求体不是 JSON，或缺字段 |
| 登录 404 | 该部署没有登录网关（客户端会转免认证模式） |
| RPC 404 | 路径不是 `namespace/method`，或服务端版本不对 |
| RPC 302 | Cookie 缺失/过期 |
| RPC 200 但 `ok:false` | 业务错误，看 `error.code` |
| WS 握手 101 | 正常 |
| WS 502 | 路径错（例如还配着旧的 `/api/events.mux`），或反代没配升级 |
| 连上了但收不到推送 | 反代开了 `proxy_buffering`，或 `proxy_read_timeout` 太短 |
| 上传 413 | `client_max_body_size` 太小 |
| CPU / 内存显示「不可用」 | 非 Linux 服务端，没有 `/proc` |