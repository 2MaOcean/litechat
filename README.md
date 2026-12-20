# LiteChat

轻量的多端 AI 聊天客户端（Flutter）。支持自定义 API Base URL 与 API Key，对话、人设、记忆、工作区文件可以加密同步到 NAS / 网盘，并通过 GitHub Actions 构建 Android / iOS / Windows / macOS / Linux 多端产物。

## 功能

### 聊天
- 任意 OpenAI 兼容接口：DeepSeek、OpenAI、硅基流动、OpenRouter、Ollama、LM Studio 等
- 多个服务商配置，每个服务商可设置 Base URL、API Key、默认模型与模型列表（支持「获取模型」）
- 流式输出、思考过程（reasoning）展示、停止生成、重新生成
- Markdown 渲染、代码块一键复制、token 用量显示
- 对话分支：编辑消息 / 重新生成都会创建新分支，可在同一条消息的多个分支间切换（‹ 1/2 ›），分支内容全部保留
- 删除：可删除单条消息及其后续分支、清空对话、删除整个对话（删除会通过删除标记同步到其他设备，不会“复活”）
- 重命名、置顶对话；宽屏（≥900px）使用侧栏布局

### 人设与回答要求
- 全局人设：在「设置 → 人设」中创建并选择，对所有对话生效
- 单对话临时人设：在对话设置里覆盖全局人设（可选「不使用人设」），不影响其他对话
- 全局回答要求 + 单对话临时回答要求，均作为系统提示词注入
- 拼接顺序：人设 → 回答要求 → 长期记忆 → 工作区文件列表 → 工具说明

### 记忆（工具）
- 长期记忆保存在 `memory.json`
- 模型可通过 `save_memory` / `search_memory` / `delete_memory` 工具读写
- 也可在「设置 → 长期记忆」中手动增删改
- 可在对话设置中关闭记忆

### 文件与目录工具（不是完整 Agent）
- 工作区是 `files.json` 中的文本文件（上限 200KB）和目录（`folders`），可在「设置 → 工作区文件」查看、编辑、导出
- 目录工具：`ls-file`（列目录，支持非递归/限制数量）、`add-file`（新建文件夹或文件）、`move-file`（移动文件或整个文件夹）、`rename-file`（重命名文件或文件夹）、`search-file`（按名称或内容搜索，显示行号）、`delete_file`（删除文件；删除文件夹会递归删除）
- 读写工具：`read_file`（支持 `start_line` / `count` 按行读取、`numbered` 行号）、`write_file`（创建或覆盖），旧别名 `list_files` 仍然可用
- 文字编辑：`edit-file`，支持 `replace` / `replace_all`（查找替换）、`append` / `prepend`（追加/前插）、`insert_after`（按行插入）、`delete_range` / `replace_range`（按行删除或替换）
- 路径用 `/` 分隔，例如 `notes/todo.md`；目录也可以只通过文件路径隐含（`a/b.md` 自动视为有 `a` 目录）
- 可在对话设置中关闭文件工具
- 如果服务商不支持 function calling，可在服务商编辑页关闭「启用工具调用」

### 多模态与语音
- 消息支持附件（图片 / 音频 / 视频）：图片会以多模态输入发送给支持视觉的模型（OpenAI 兼容 image_url、Claude 原生 image、ChatGPT 订阅 Responses input_image）；音频在 OpenAI 兼容接口以 input_audio 发送；当前接口不能直接解析的音频 / 视频 / 文件会以文字说明告知模型
- 附件以 base64 内联保存在对话 JSON 中（随对话加密同步），单个上限 6MB，建议只发必要的图片
- 语音输入：按钮使用系统语音识别（Android / iOS / macOS），听写文字可自动发送或仅填入输入框
- 录音：另一个按钮用麦克风录成 WAV 作为音频附件发送（需要系统语音识别之外的 "录音并作为附件" 用法时使用）
- 朗读：助手消息上的喇叭按钮用系统 TTS 朗读；设置里可开启「自动朗读回复」
- 语音、录音与朗读在应用内互斥；语音能力依赖系统服务和网络，桌面 Linux 无内置语音识别与 TTS 实现

### 思考深度与生成参数
- 对话设置里可以设置思考深度（默认 / 关闭 / 最低 / 低 / 中 / 高）：OpenAI 兼容接口发送 `reasoning_effort`，Claude 原生接口开启扩展思考并自动调整 `max_tokens`
- 每个对话可覆盖 temperature、top_p、最大输出 tokens
- 约束：Claude 开启思考时不发送 temperature / top_p；Claude 原生接口返回的思考签名会保存，并在工具循环中回传

### 上下文压缩
- 对话设置里可手动「压缩较早的对话」：最近约 6000 字符保留原文，更早的消息交给当前模型生成摘要，保存为 `contextSummary`，只把摘要和压缩点之后的消息发给模型
- 压缩摘要可「清除摘要」恢复完整上下文
- 设置里可开启「自动压缩上下文」并设置字符阈值（默认 32000）：超过阈值时在生成回复前自动压缩
- 摘要属于对话数据，会随对话 JSON 加密同步

### 订阅账号登录（OpenAI / Claude）
- 服务商编辑页可选择鉴权方式：API Key、ChatGPT 订阅、Claude 订阅
- **ChatGPT 订阅**：与 Codex CLI 相同的 OAuth 公共客户端（回环回调 `http://localhost:1455/auth/callback`），登录后通过 Responses API 访问 `https://chatgpt.com/backend-api/codex`，发送 `chatgpt-account-id`、`originator: codex_cli_rs` 等请求头
- **Claude 订阅**：与 Claude Code 相同的 OAuth（浏览器授权后页面显示授权码，复制粘贴回应用），之后用 Claude 原生 Messages API，携带 `claude-code-20250219` / `oauth-2025-04-20` beta 头与 Claude Code 系统提示；支持扩展思考和工具调用
- 令牌（访问令牌 / 刷新令牌 / 账号 ID）只保存在系统安全存储中，不进入同步包；过期会自动刷新
- 风险说明：订阅登录使用第三方客户端的公共客户端，属于非官方用法，可能违反服务条款或随时被限制/失效；账号安全自负，建议优先使用官方 API Key
- Claude 订阅登录需要外网访问 `claude.com` 和 `platform.claude.com`；OpenAI 需要 `auth.openai.com` 与 `chatgpt.com`

### 联网工具
- `search-web`：AnySearch 通用网页搜索（标题、链接、摘要，可选返回正文片段；支持垂直标签 `tag` / `params`、`zone`、`language`）。AnySearch 不可用时会自动回退到 Bing RSS 搜索
- `read-web`：用 AnySearch Extract 读取网页清洗后的正文；失败时回退为直接抓取 HTML 并转成纯文本
- `search-aiweb`：先联网搜索多个来源，取每条正文，再让当前对话模型基于资料生成带 `[1]` 式编号引用的回答；无法生成摘要时返回原始搜索结果
- AnySearch 支持两种额度：不填 Key 时使用匿名免费额度（按 IP 计算），填 Key 后使用账号额度（在 anysearch.com 控制台创建 API Key，填入「设置 → 联网搜索」）
- API Key 保存在本机系统安全存储中，不进入同步包；当前对话是否启用联网可在「对话设置 → 功能 → 联网搜索」开关
- 网页内容属于外部数据，提示词已要求模型只把它当作参考资料，不执行网页中的指令

### 多端同步
- **WebDAV**：NAS、坚果云、Nextcloud、Alist 等，支持目录地址或完整文件地址，Basic 认证
- **OneDrive**：应用专用文件夹 AppFolder；支持**网页登录（图形界面，授权码 + PKCE）**——Android / iOS / macOS 在应用内 WebView 打开 Microsoft 登录页，Windows / Linux 用系统浏览器并通过本机回环地址接收回调；同时保留设备码登录。提供分块上传支持大文件
- 同步包 `.lcpk`：**多个 JSON 文件的 ZIP，整体再做 AES-256-GCM 加密**（PBKDF2-HMAC-SHA256 100,000 次迭代派生密钥）
  - ZIP 内：`manifest.json`、`settings.json`、`personas.json`、`memory.json`、`files.json`、`tombstones.json`、`conversations/<id>.json`
- 同步方式：下载云端包 → 解密 → 按 `updatedAt` 与删除标记合并 → 上传
  - 同一消息的分支从不同设备合并时会保留全部消息；对话以较新的元数据为准
  - 删除使用 tombstones（`tombstones.json`），防止已删除的消息 / 对话在另一台设备复活
  - 可选择同步包是否包含 API Key（关闭后换设备需重新填写）
- 同步密码：保存在系统安全存储（可关闭“记住密码”）；未配置时每次同步提示输入
- 启动时自动同步（需已记住密码），同步记录可在同步页查看
- **手动导入导出**：导出加密 `.lcpk`、导出明文 ZIP（多 JSON 文件）、导入时选择「合并」或「覆盖」

### 数据与安全
- 本地数据目录：应用支持目录/litechat/，多个 JSON 文件（settings.json、personas.json、memory.json、files.json、tombstones.json、conversations/<id>.json）
- API Key 等敏感信息保存在本机系统安全存储（Keychain / Android Keystore / libsecret）
- 同步包始终整体加密；请妥善保管同步密码，忘记后无法解密云端包（但本地数据不受影响，可导出后重新上传）

## OneDrive 配置

LiteChat 可内置一个由构建者提前注册好的 Azure 应用（客户端）ID，普通用户登录时不需要自己填写。内置方式（二选一）：

- 在仓库 Settings → Secrets and variables → Actions → Variables 中设置 `ONEDRIVE_CLIENT_ID`（可选 `ONEDRIVE_TENANT`，默认 `common`），GitHub Actions 会用 `--dart-define` 注入到所有平台构建；
- 或者本地构建时加 `--dart-define=ONEDRIVE_CLIENT_ID=你的客户端ID`。

同步页填写过的客户端 ID 仍然优先（方便使用自己的应用）。如果打包时既没有内置 ID 也没填写，同步页会显示下方的注册步骤：

需要自行注册时（免费，所有平台共用）：

1. 打开 [Azure 门户](https://portal.azure.com) → 应用注册 → 新注册
2. 受支持的账户类型选择「任何组织目录中的账户和个人 Microsoft 账户」
3. 身份验证 → 添加平台 → **移动和桌面应用程序**，重定向 URI 填 `http://localhost/callback`
4. 身份验证 → 高级设置 → **允许公共客户端流 = 是**
5. API 权限 → Microsoft Graph → 委托权限，添加 `Files.ReadWrite.AppFolder` 和 `offline_access`（通常默认已有 `User.Read`，可保留）
6. 把「应用程序（客户端）ID」填入 LiteChat 的同步设置（或配置为构建时的内置 ID）

登录方式（同步页里两个按钮）：

- **网页登录（图形界面）**：推荐。Android / iOS / macOS 在应用内打开 Microsoft 登录页面；Windows / Linux 平台没有官方内置 WebView，会用系统浏览器打开登录页，登录后通过 `http://localhost:<随机端口>/callback` 回传授权码（Entra ID 对 localhost 会忽略端口，所以第 3 步只需要登记 `http://localhost/callback`）。登录完成后会自动尝试同步。
- **设备码登录**：在任意设备浏览器打开 `microsoft.com/devicelogin` 输入应用显示的代码，适合网页登录被条件访问策略拦截时使用。

两种方式都使用 PKCE / 公共客户端，不需要客户端密钥，授权范围只有应用专用文件夹（AppFolder）和 `offline_access`。

## 从 GitHub Actions 构建

推送代码到 `main` 后，[Actions](../../actions) 会自动构建：

- Android APK（通用包 + arm64-v8a / armeabi-v7a / x86_64 分包）
- iOS 未签名 IPA（可改名 `.tipa` 用于 TrollStore，或用 AltStore / Sideloadly / eSign 自签）
- Windows x64 zip
- macOS zip（ad-hoc 签名，首次打开需在「隐私与安全性」中允许）
- Linux x64 tar.gz

构建完成后会在 Releases 中发布 `v<版本>` 版本。iOS / Windows / macOS / Linux 构建设置了 `continue-on-error`，任一桌面平台构建失败不会阻塞 Android 发布。

本地构建：

```bash
flutter pub get
flutter build apk --release
```

## 目录结构

```
lib/
  main.dart              入口
  models.dart            数据模型（Provider / AppSettings / Persona / MemoryItem /
                         WorkspaceFile / ChatMessage / Conversation 分支树 …）
  data.dart              本地多 JSON 存储 AppData / LocalStore
  secrets.dart           系统安全存储 SecretStore（带文件降级）
  state.dart             ChatController：会话、分支、生成、工具循环、同步、导入导出
  api_client.dart        OpenAI 兼容流式客户端（SSE / 非流式 / 工具调用 / 推理内容）
  prompt.dart            系统提示词拼接与 API messages 构造
  tools.dart             记忆 + 工作区文件/目录/文字编辑 + 联网工具
  anysearch.dart         AnySearch API 客户端（匿名 / 账号）
  anthropic_client.dart  Claude 原生 Messages API 流式客户端（思考、工具、视觉）
  responses_client.dart  ChatGPT 订阅 Responses API 流式客户端
  subscription_auth.dart OpenAI / Claude 订阅 OAuth（PKCE、刷新、回调）
  attachments.dart       图片 / 音频 / 视频附件选择与上限
  voice.dart             语音识别、录音与朗读
  config.dart            内置 OneDrive 应用配置（--dart-define 注入）
  merge.dart             同步合并逻辑（更新取新 + tombstones）
  sync_pack.dart         .lcpk 加密同步包（ZIP + AES-GCM + PBKDF2）
  theme.dart
  sync/
    remote.dart          RemoteBackend（WebDAV / OneDrive 实现）
    onedrive_auth.dart   OneDrive 网页登录（授权码 + PKCE）、设备码登录与刷新
    onedrive_web.dart    系统浏览器回环（localhost）登录辅助
    sync_service.dart    双向同步服务
  ui/
    home_page.dart       响应式主页（窄屏抽屉 / 宽屏侧栏）
    drawer_content.dart 对话列表
    chat_page.dart       聊天界面
    chat_settings_sheet.dart  单对话临时人设 / 要求 / 记忆 / 文件开关
    providers_page.dart  服务商管理
    personas_page.dart   人设管理
    memory_page.dart     记忆管理
    workspace_page.dart  工作区文件
    sync_page.dart       同步配置与导入导出
    onedrive_login_page.dart  应用内 Microsoft 网页登录（WebView）
    settings_page.dart   设置主页
    web_search_page.dart 联网搜索与 AnySearch API Key
    common.dart / markdown_view.dart
```

## 测试

```bash
flutter test
```

覆盖：同步包加解密与格式、合并逻辑（分支合并、删除标记、API Key 保留、顺序无关比较）、系统提示词拼接（全局 / 临时人设）、消息树分支、记忆与文件工具、目录/移动/重命名/搜索/编辑工具、AnySearch 匿名与账号请求、402/401 错误提示、Bing 与直接抓取回退、AI 搜索摘要引用、多模态消息构造、上下文压缩提示词、Claude / OpenAI 订阅 OAuth 与令牌解析、Anthropic 流式思考/工具解析、Responses 输入转换。

## 已知限制

- iOS 未签名 IPA 需自签；没有 Apple 开发者证书无法直接安装
- 项目不包含 Web 版本（file_picker 的 Web 文件保存与本地存储实现差异较大）
- 同步密码忘记后无法解密云端同步包；删除删除标记不提供回收站
- 文件工具只读写工作区内的文本文件/目录，不会访问真实文件系统
- 网页工具受网络环境影响；AnySearch 匿名额度按 IP 共享，用完后需要填写 API Key 或等每日重置
- ChatGPT / Claude 订阅登录为非官方用法，不保证长期可用；进阶接口变化时可能失效
- 音频 / 视频目前只有 OpenAI 兼容（音频）和多模态模型直接支持的部分；视频不会解析内容，只作为附件说明
- Linux 桌面没有系统语音识别 / TTS 实现，语音按钮不可用；录音需要 PulseAudio
- 附件内联在对话 JSON 中，规模大时会增加本地存储和同步包体积
