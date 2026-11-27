# AGENTS.md

给在这个仓库里工作的 AI Agent 的说明。**先读完再动手。**

---

## 项目是什么

一个原生 iOS 客户端（SwiftUI），连接 **DeepSeek Harness（DSH）** 服务端。
不是独立的 AI 应用 —— 它只是 DSH 的远程前端，所有智能都在服务端。

- Bundle ID：`com.dsh.mobile.client`
- 最低 iOS 16.0，iPhone / iPad 通用
- 无第三方依赖（SQLite 用系统 `libsqlite3`，通过 `-lsqlite3` 链接）

---

## 十条必须知道的约定

1. **不要提交任何服务器地址、账号、密码**。仓库里绝不能出现真实凭据。
   测试代码请用 `example.com` / `192.168.x.x` 这类占位地址。

2. **不要引入第三方依赖**。这个项目刻意保持零依赖：网络用 `URLSession`，
   数据库用系统 `sqlite3`，图片用 `UIImage`/`CoreGraphics`，动画用 `Canvas`。

3. **解析逻辑优先写成纯函数**。例如 `ProcParser.parseStat`、`CrossServerBridge.parse`、
   `FleetMonitor.transitions`。这样能在没有模拟器、没有设备的情况下用命令行验证。

4. **注释写「为什么」，不写「做了什么」**。中文注释，语气直接。

5. **改协议层前先看 `Core/DSHAPI.swift` 顶部的注释**，那里写了参数包装规则。

6. **不要用 `HTTPCookieStorage` 自动管理 Cookie**。登录态是显式保存的 `dsh_session` 字符串，
   要在 HTTP 和 WebSocket 两边手动加。

7. **SwiftUI 的 `objectWillChange` 在赋值之前发出**。需要读取新值时订阅 `$property`（projected value），
   不要在被 `objectWillChange` 触发的闭包里读 `self.property`。

8. **状态只能有一个来源**。「离线」状态从 `connection.phase` 派生，不要再存一份 `isOffline` ——
   之前就是双来源导致界面闪。

9. **UI 改了要离屏渲染验证**。没有模拟器也能用 `ImageRenderer` 把 View 渲成 PNG 看一眼。

10. **提交前必须编译过且零警告**。

---

## 目录导航

| 想改什么 | 去哪 |
|---|---|
| 接口调用 / 参数格式 | `Core/DSHAPI.swift`、`Core/HTTPRPC.swift` |
| WebSocket 多路复用 | `Core/MuxClient.swift` |
| 登录与 Cookie | `Core/AuthService.swift` |
| 连接生命周期 / 重连 | `Core/ServerConnection.swift` |
| 审批提问卡片 | `Core/RemoteEventsClient.swift` + `Features/Chat/QuestionCardsSection.swift` |
| 通知触发规则 | `Core/FleetMonitor.swift`（`transitions` 是纯函数） |
| 后台刷新 | `Core/BackgroundRefresher.swift` |
| 会话列表 / 分组 | `Features/Sessions/SessionListViewModel.swift` |
| 聊天逻辑 | `Features/Chat/ChatViewModel.swift` |
| 消息渲染 / 气泡 | `Features/Chat/ChatBubbleViews.swift`、`MarkdownText.swift` |
| 图片加载 | `Features/Chat/ImageLoaders.swift`、`Core/ImageStore.swift` |
| 跨服务端中转 | `Core/CrossServerBridge.swift` |
| 服务端 CPU/内存 | `Core/ServerMetricsStore.swift` + `Models/ServerMetrics.swift` |
| 缓存与建表 | `Core/AppDatabase.swift`、`Core/SQLiteDatabase.swift` |
| 服务端要求文档 | `docs/SERVER-REQUIREMENTS.md` |

---

## 协议要点（最容易踩的坑）

### 一元调用

```
POST /api/<namespace>/<method>
Content-Type: application/json
Cookie: dsh_session=...

{"type":"client-request","rpcId":"<uuid>","method":"<ns>/<method>",
 "payload":{"args":{...}}}
```

响应：

```
{"type":"server-response","rpcId":"...","result":{"ok":true,"value":{...}}}
{"type":"server-response","rpcId":"...","result":{"ok":false,"error":{...}}}
```

**`args` 的字段名必须和 Host 方法形参名一致**，这是最容易搞错的地方：

- 多数方法：`{"args":{"request":{...}}}`
- `session/list`：`{"args":{"_request":{}}}`
- 无参方法：`{"args":{}}`
- `workspaceFiles/list`：`{"args":{"workspaceFileScopeId":"<sessionId>","path":"..."}}`
- `fileUploads/upload`：`{"args":{"agentId":"<sessionId>","request":{...}}}`

> 猜错参数名时服务端会回 `gateway/arguments-invalid` 并**告诉你缺哪些字段** ——
> 用这个错误信息反推是最快的调试方式。

### 流式订阅

`wss://<host>/api/remote.mux`，一帧一个 JSON 文本。
打开时 `payload: {"args":{...}}`，之后按 `streamId` 收 `item`，直到 `end` 或 `error`。

### 关键端点

| 端点 | 说明 |
|---|---|
| `session/follow` | **打开会话的主路径**，首帧 `snapshot` 是最新一批记录 |
| `session/page` | 历史分页，`beforeSeq` 传当前最早 seq |
| `session/control` | 全量会话投影，会话列表实时性靠它 |
| `$events` | 审批/提问的 waterfall 帧 |
| `$events/result` | 回复 waterfall，`{clientId,eventId,outcome}` |

### 文件与图片

- 读服务器任意文件：`GET /api/file?path=<绝对路径>`（带 Cookie）
  - **第一次会 302 补 `v=<版本>`**，URLSession 自动跟随会丢 Cookie，必须手写一次跟随
- 聊天图片：`session/attachment` 返回 base64
- 上传文件：`fileUploads/upload` → 拿 `receiptId` → 塞进 `session/prompt` 的
  `content: [{type:"text"},{type:"file",receiptId:"..."}]`
  **不绑回执的话目标 Agent 看不到附件**

---

## 常见任务怎么做

### 加一个新接口

1. 先用手写 HTTP 探一次真实响应（构造 `{type,rpcId,method,payload}`）
2. 在 `DSHAPI.swift` 加方法，参数按上面的规则包装
3. 模型在 `Models/` 里写成从 `JSONValue` 解析，字段缺失要有兜底
4. 解析逻辑写成静态纯函数，可单测

### 改通知规则

`Core/FleetMonitor.swift` 的 `transitions(previousRunning:previousPending:running:pending:)`
是纯函数，改它 + 改测试即可。不要直接在 UI 里判断。

### 加一个设置项

`Features/Settings/SettingsView.swift`，用 `@AppStorage` 持久化。

### 改聊天渲染

`Features/Chat/ChatBubbleViews.swift`（气泡与行）和 `MarkdownText.swift`（文本/代码块）。
改完用 `ImageRenderer` 渲染一张图检查。

### 排查「连不上」

按顺序查：

1. `AuthService.login` 是否拿到 `dsh_session`（401 = 密码错，400 = 请求体不对）
2. WebSocket 握手是否 101（302 = Cookie 无效；502 = 路径错）
3. `ServerConnection.phase` 是否到 `.ready`
4. `MuxClient.connect` 的订阅式探活是否通过（它开一条 `workspace/follow` 等首帧）

---

## 构建与验证

```bash
# 编译（不签名）
xcodebuild -project DSHClient.xcodeproj -scheme DSHClient \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# 打未签名 IPA（给 Sideloadly 用）
bash build_unsigned_ipa.sh
```

**无设备验证手法**（这个项目一直在用）：

```bash
# 核心逻辑编成命令行程序，直连真实服务端跑
swiftc -O Models/*.swift \
       Core/AuthService.swift Core/HTTPRPC.swift Core/MuxClient.swift \
       Core/DSHAPI.swift Core/CrossServerBridge.swift \
       /tmp/harness.swift -o /tmp/run
/tmp/run
```

UI 布局用 `ImageRenderer` 离屏渲染 PNG 后用 `read_image` 查看。

---

## 不要做的事

- ❌ 不要提交 `dist/`、`build/`、`DerivedData`
- ❌ 不要在源码里写死服务器地址或凭据
- ❌ 不要为了「功能看起来完整」而伪造成功状态 —— 这个项目的用户明确讨厌假数据
- ❌ 不要在 `Task` 里捕获并修改外层的可变状态而不加 `@MainActor`
- ❌ 不要把长连接放到每个会话各开一条 —— 服务端按连接做投影，多开反而慢

---

## 提交信息格式

```
<类型>: <简述>

类型: feat / fix / perf / refactor / docs / chore
```

例：

```
fix: 重连后 ChatViewModel 仍持有旧 DSHAPI，导致聊天页不恢复
feat: 工作区分组头加 ⊕ 快速新建会话
```