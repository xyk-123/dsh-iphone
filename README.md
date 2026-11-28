# DSH iPhone Client（dsh-iphone）

**一个原生 iOS 客户端，连接多个 DeepSeek Harness 服务端。**

用 SwiftUI 写的，没有第三方依赖。可以在手机上管理多个 DSH 服务端的会话、实时看 Agent 跑任务、
接收通知、在服务端之间搬运文件。

```
iOS 16+ · SwiftUI · URLSession WebSocket · SQLite · 无第三方依赖
```

> **想直接用？** 点这里下载现成的包 → **[DSHClient-2.0.0-unsigned.ipa](https://github.com/xyk-123/dsh-iphone/raw/main/DSHClient-2.0.0-unsigned.ipa)**（3.2 MB）
> 用 [Sideloadly](https://sideloadly.io/) 签一下就能装 —— 见下方[直接安装](#直接安装推荐给只是想用的)。

<p align="center">
  <img src="home.png" width="330" alt="消息列表">
  &nbsp;&nbsp;
  <img src="settings.png" width="330" alt="设置">
</p>

<p align="center">
  <sub>会话按工作区分组 · 每条会话显示轮次/步数 · 每类提醒可单独开关</sub>
</p>

---

## 为什么做这个

DeepSeek Harness 本身是个能在服务器上跑 Agent 的框架，网页端体验完整，但手机上有几个痛点：

- 打开网页要扫码 / 输地址，切来切去很烦
- 后台跑任务时人不在电脑前，不知道跑完没有
- 一个客户端只能连一个服务端，多台机器要装多个 App

这个项目针对这三点做了原生实现：多服务端并存、实时事件流、本地缓存离线可读、
任务完成与待确认提醒、以及跨服务端的文件中转。

---

## 功能

### 多服务端

- 任意添加多个 DSH 服务端，各自独立登录、独立连接
- 启动时全部同时建连（通知需要覆盖所有服务端）
- 默认服务端用黄色标记，启动自动连接；长按可切换
- 地址写法宽松：`example.com`、`192.168.1.10:8080`、`http://1.2.3.4:3000` 都能识别
  - 不写协议时：公网域名按 `https`，内网/本机按 `http`

### 会话

- 按**工作区分组**显示，结构对齐 DSH 网页端侧栏
- 运行中的工作区与会话显示**绿色循环箭头**
- 本地搜索（标题 / 目录 / 预设 / 会话 ID）
- 置顶、归档 / 恢复、重命名、长按菜单
- 每个工作区标题上的 **⊕** 可直接在该目录下新建会话（先选 Agent 预设）

### 聊天

- **QQ 风格双向气泡**：自己的消息右对齐主题色，Agent 回复左对齐
- **进入即最新**：直接订阅 `session/follow`，首帧快照就是最新一批
- **历史连续向前翻**：用 `beforeSeq` 游标翻页，不跳页不缺页
- **流式输出**：逐字渲染，思考过程可折叠
- **工具调用卡片**：参数与结果可展开，`tool/call` 与 `tool/result` 按 callId 合成一行
- **图片**：相册选图（自动压缩）、历史图片懒加载、全屏缩放、复制链接
- **模型切换**：13 组 provider，支持 reasoning effort 档位
- **队列提示**、**中断任务**、**回到底部**
- **统计栏**：轮/步、LLM 与工具耗时、首 token、tok/s、缓存命中、上下文压力

### 审批与交互式提问

Agent 请求审批或提问时，会话底部会弹出操作卡片：

- 审批：批准 / 拒绝 / 总是允许，可补充说明
- 计划评审：批准
- 多选 / 单选 / 自由输入

数据来自 `$events` 流的 waterfall 帧，应答通过 `$events/result` 回给服务端。

### 通知

| 场景 | 机制 | 时效 |
|---|---|---|
| App 在前台 | `session/control` 投影流实时判断 | 立刻 |
| 刚退到后台 | WebSocket 尚在 | 立刻 |
| 后台较久 | `BGAppRefreshTask` 系统择机唤醒 | 尽力而为，可能延迟 |

- 任务完成、需要用户确认时推送
- 点击通知直接跳到对应会话
- 已读状态落盘，App 重启后仍能补发

> iOS 上没有常驻后台连接，**真正的即时推送需要服务端通过 APNs 下发**。
> 本项目采用「前台实时 + 后台尽力补发」的折中方案。

### 离线

- 会话列表与消息都缓存在 SQLite
- 断网时能看到最后一次同步的内容，顶部有离线提示
- 重连成功后自动刷新

### 跨服务端文件中转（@）

在 A 的会话里直接说：

```
把 /home/user/files/x.png 发送到 @B服务端:/home/user/inbox/
```

**由客户端把文件从 A 搬到 B** —— 不需要告诉 Agent 对方的 IP、端口、账号密码。

---

## 环境要求

### 客户端

| 项目 | 要求 |
|---|---|
| macOS | 13+ |
| Xcode | 15+（开发时用 Xcode 27.2 / iOS 27.2 SDK 验证） |
| iOS | 16.0+ |
| 设备 | iPhone / iPad（arm64 真机） |

### 服务端

| 项目 | 要求 |
|---|---|
| DeepSeek Harness | **0.2.2-rc.5**（已验证版本，早期版本接口不兼容） |
| Node.js | ≥ 22 |
| 必需 bundle | `@deepseek-ai/dsh-base`、`@deepseek-ai/dsh-web-app` |
| 必需能力 | HTTP RPC + WebSocket 多路复用 + `/api/file` 读取 |
| 反向代理 | 必须支持 WebSocket 升级、关闭 buffering、`client_max_body_size ≥ 64m` |
| 认证 | 可选。有登录网关最好；没有的话客户端自动进入免认证模式 |

**完整配置说明见 [docs/SERVER-REQUIREMENTS.md](docs/SERVER-REQUIREMENTS.md)** ——
里面写了最小 profile 配置、nginx 反代示例、密码与端口设置、完整端点白名单和排错表。

> 文档里所有地址、域名、端口都是占位示例，请替换成你自己的。

---

## 直接安装（推荐给只是想用的）

仓库根目录已经带了打好的包：

**[⬇ 下载 DSHClient-2.0.0-unsigned.ipa](https://github.com/xyk-123/dsh-iphone/raw/main/DSHClient-2.0.0-unsigned.ipa)** — 3.2 MB，未签名，arm64 真机

这是一个**未签名**的 IPA —— 需要你用 **Sideloadly** 用自己的 Apple ID 现场签名后安装。

> 也可以从 [Releases 页面](https://github.com/xyk-123/dsh-iphone/releases) 下载 ——
> 那边是每个版本固定的永久地址，不会随仓库更新失效。

### 用 Sideloadly 安装

Sideloadly 官网：**<https://sideloadly.io/>**（Windows / macOS 都有）

1. **手机开启开发者模式**（iOS 16+ 必须）
   ```
   设置 → 隐私与安全性 → 开发者模式 → 打开 → 重启手机
   ```
2. **数据线连接 Mac/PC**，手机上点「信任此电脑」
   （必须是数据线，很多充电线不带数据）
3. **打开 Sideloadly**，把 [DSHClient-2.0.0-unsigned.ipa](https://github.com/xyk-123/dsh-iphone/raw/main/DSHClient-2.0.0-unsigned.ipa) 拖进窗口
4. **填 Apple ID**（免费账号就行，不需要开发者账号；开了双重认证会要验证码）
5. **选设备 → 点 Start**，等它签名并安装
6. **装完信任证书**
   ```
   设置 → 通用 → VPN与设备管理 → 开发者 App → 你的 Apple ID → 信任
   ```
7. 回到桌面打开 **DSH 客户端**，点「连接」→ `+` 添加你的服务端

### 注意事项

| 事项 | 说明 |
|---|---|
| 免费 Apple ID 的包 **7 天过期** | 到期 App 会闪退，用 Sideloadly 重装同一个 IPA 即可，本地数据不丢 |
| 同时最多 3 个自签 App | 免费账号限制，超了要先删一个 |
| Bundle ID 冲突 | Sideloadly 窗口里可以改 Bundle ID，加个后缀就行 |
| 第一次打开是空的 | 出于安全，仓库里的包**不含任何预置服务器**，需要自己填 |

> 想自己改代码重新打包？看下面的「构建」章节。

---

## 构建

```bash
git clone https://github.com/xyk-123/dsh-iphone.git
cd dsh-iphone

# 只验证编译（不签名）
xcodebuild -project DSHClient.xcodeproj -scheme DSHClient \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

### 打成可安装的 IPA

```bash
bash build_unsigned_ipa.sh
# 产物: dist/DSHClient-<版本>-unsigned.ipa
```

产物在 `dist/` 下，是**未签名**包，安装方式见上面的
[用 Sideloadly 安装](#用-sideloadly-安装)。

想用自己的证书直接装，也可以用 Xcode 跑：打开 `DSHClient.xcodeproj`，
Signing & Capabilities 选 Team，连接真机 ⌘R。

---

## 首次使用

1. 打开 App →「连接」页 → 右上角 `+`
2. 填服务器地址、账号、密码
3. 保存后自动登录并连接
4. 到「消息」页就能看到会话

服务器有两种形态，客户端都支持：

- **带登录网关**：填账号密码，客户端换 `dsh_session` Cookie
- **裸跑 dsh web（无认证）**：`/dsh_login` 返回 404 时自动进入免认证模式，
  账号密码随便填也能进 —— 但请只在纯内网这么用

配置方法（密码、端口、TLS、反向代理）见
[docs/SERVER-REQUIREMENTS.md](docs/SERVER-REQUIREMENTS.md)。

---

## 架构

```
SwiftUI Views
   │  @Published / ObservableObject
   ▼
Stores  (AppState · SessionListViewModel · ChatViewModel · FleetMonitor · ServerMetricsStore)
   │  async/await                        ▲ AsyncThrowingStream
   ▼                                     │
HTTPRPC (一元调用)                     MuxClient (WebSocket 多路复用)
   │  POST /api/<ns>/<method>            │  wss://…/api/remote.mux
   └──────────────┬─────────────────────┘
                  ▼
          DSH Host (0.2.2-rc.5)
```

### 两条通道

服务端有两种调用方式，本项目都用到了：

1. **一元调用走 HTTP**：`POST /api/<namespace>/<method>`
2. **长连接订阅走 WebSocket**：一条 `/api/remote.mux` 承载所有逻辑流

```
客户端 → 服务端
  {type:"open",   streamId, endpoint, payload}   // 开一条逻辑流
  {type:"item",   streamId, value?}
  {type:"end",    streamId}
  {type:"cancel", streamId}

服务端 → 客户端
  {type:"item",   streamId, value?}
  {type:"error",  streamId, error:{code,message,details}}
  {type:"end",    streamId}
```

### 用到的主要接口

| 接口 | 用途 |
|---|---|
| `session/list` | 会话清单（形参是 `_request`） |
| `session/follow` | 实时事件流（首帧是快照） |
| `session/page` | 历史分页（`beforeSeq` 向前翻） |
| `session/control` | 全量会话投影（所有会话的运行状态） |
| `session/prompt` / `cancel` / `rename` / `create` | 发消息与基本操作 |
| `session/state` / `observeProjections` | 运行状态与统计 |
| `session/attachment` | 聊天图片字节 |
| `workspace/follow` | 工作区与会话归属 |
| `workspaceFiles/list` | 工作区文件浏览 |
| `fileUploads/upload` | 文件上传（跨服务端中转） |
| `agentPresets/list` / `read` | Agent 预设 |
| `$events` + `$events/result` | 审批 / 提问的 waterfall 往返 |

### 关键实现细节

**参数包装**：`payload` 里必须恰好一个 `args` 对象，且字段名要和 Host 方法形参一致：
多数是 `{args:{request:{…}}}`，`session/list` 是 `{args:{_request:{}}}`，无参方法 `{args:{}}`。

**登录**：`POST /dsh_login`，请求体是 JSON（`username` / `password` / `next`），
成功后服务端下发 `dsh_session` Cookie。这个 Cookie 要显式保存并同时用于 HTTP 和 WebSocket 握手
—— 不依赖 `HTTPCookieStorage`，行为才可预测。

**`/api/file`**：能读服务端任意文件，`GET /api/file?path=<绝对路径>`。
第一次会 302 补一个 `v=<版本>` 参数做缓存校验；自动跟随重定向会丢自定义 Cookie，
所以客户端手写了一次跟随。

**服务端指标**：CPU / 内存直接读 `/proc/stat`、`/proc/meminfo`、`/proc/loadavg`
自己算，**服务端不需要任何改造**（非 Linux 服务端会显示不可用）。

---

## 目录结构

```
DSHClient/
├── App/              入口、根视图、全局状态、主题色
├── Core/             网络与存储核心
│   ├── HTTPRPC           一元调用传输层
│   ├── MuxClient         WebSocket 多路复用
│   ├── DSHAPI            接口封装
│   ├── AuthService       登录与 Cookie
│   ├── ServerConnection  单服务端连接生命周期
│   ├── RemoteEventsClient 审批/提问的事件流
│   ├── FleetMonitor      多服务端值守与通知触发
│   ├── ServerMetricsStore 服务端 CPU/内存采集
│   ├── CrossServerBridge 跨服务端文件中转
│   ├── SQLiteDatabase    sqlite3 封装
│   ├── AppDatabase       建表与缓存
│   ├── ImageStore        图片磁盘缓存
│   ├── NotificationService 本地通知
│   └── BackgroundRefresher 后台刷新
├── Models/           数据模型与纯解析逻辑
└── Features/
    ├── Servers/      服务端列表、编辑
    ├── Sessions/     会话列表、新建、服务器信息
    ├── Chat/         聊天、气泡、图片、审批卡、文件浏览
    ├── Settings/     设置
    ├── Deco/         像素小鲸鱼背景彩蛋
    └── Common/       通用组件
```

---

## 开发

### 代码风格

- 纯 SwiftUI + async/await，不引入第三方库
- 解析逻辑尽量写成**纯函数**，方便在没有设备的情况下单测
  （例如 `ProcParser`、`CrossServerBridge.parse`、`FleetMonitor.transitions`）
- 注释用中文，解释「为什么这么做」而不是「这行做了什么」

### 无设备验证

很多逻辑可以脱离真机验证：

```bash
# 把模型层 + 核心层编成命令行程序，用真实服务端数据跑
swiftc -O Models/*.swift Core/HTTPRPC.swift Core/MuxClient.swift \
       Core/DSHAPI.swift Core/AuthService.swift your_harness.swift -o /tmp/run
/tmp/run
```

UI 布局可以用 `ImageRenderer` 离屏渲染成 PNG 检查，不需要模拟器。

### 提交前检查

```bash
# 1. 编译通过
xcodebuild -project DSHClient.xcodeproj -scheme DSHClient \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# 2. 没有警告
# 3. 没有硬编码的服务器地址 / 账号 / 密码
grep -rn "password\s*=\s*\"" DSHClient/ || echo "OK"
```

---

## 已知限制

- **不做真正的推送**：需要服务端支持 APNs，当前是前台实时 + 后台尽力补发
- **没有终端 / 文件编辑**：定位是聊天与任务查看，完整的开发操作请用网页端
- **搜索是本地过滤**：服务端的 `session/search` 在部分部署中被关闭
- **非 Linux 服务端没有 CPU/内存指标**：读不到 `/proc`
- **跨服务端中转需要目标端有 Agent 在线**：文件最终由目标 Agent 落盘
- **iPad 是单列布局**

---

## 协议参考

本项目按 DSH 0.2.2-rc.5 的 Typert Remote 契约实现。所有接口形状都来自实际抓包与真实请求验证，
不是猜测。若你的服务端版本不同，可能需要调整 `DSHAPI.swift` 里的端点名与参数。

---

## 关键词 / Keywords

`dsh-iphone` · `dsh-client` · `DSH iPhone 客户端` · `DeepSeek Harness` · `DSH` · `DSH 客户端` · `iOS 原生客户端` ·
`SwiftUI` · `多服务端` · `实时任务进度` · `离线缓存` · `任务通知` · `跨服务端中转` ·
`服务端监控` · `Sideloadly` · `self-hosted` · `AI Agent 客户端`

> **本项目是独立客户端，不是 DSH 插件。**
> 它通过 DSH 的远程接口（HTTP RPC + WebSocket 多路复用）连接你的服务端，
> 不注入任何代码到 DSH 运行时里。如果你在找的是往 DSH 里加功能的插件，
> 本项目不是 —— 但两者可以同时使用。

---

## License

MIT，见 [LICENSE](LICENSE)。

本项目与 DeepSeek 官方无关，是一个第三方客户端实现。
使用时请遵守你所在环境的安全要求 —— DSH 能在服务器上执行代码，把它的凭据交给任何客户端前请自行评估风险。

---

## 反馈与建议

有建议、优化想法或使用问题，欢迎邮件联系：

**2771391294@qq.com**

也欢迎直接提 Issue / Pull Request。