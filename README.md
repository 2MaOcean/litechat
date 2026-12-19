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

### 简易文件工具（非完整 Agent）
- 工作区是 `files.json` 中的文本文件（上限 200KB），可在「设置 → 工作区文件」查看、编辑、导出
- 模型可用 `list_files` / `read_file` / `write_file` / `delete_file` 工具读写
- 可在对话设置中关闭文件工具
- 如果服务商不支持 function calling，可在服务商编辑页关闭「启用工具调用」

### 多端同步
- **WebDAV**：NAS、坚果云、Nextcloud、Alist 等，支持目录地址或完整文件地址，Basic 认证
- **OneDrive**：设备码登录（应用专用文件夹 AppFolder），无需回调地址；提供分块上传支持大文件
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

OneDrive 使用 Azure 应用注册 + 设备码登录，需要你自行注册一个客户端 ID（免费）：

1. 打开 [Azure 门户](https://portal.azure.com) → 应用注册 → 新注册
2. 受支持的账户类型选择「任何组织目录中的账户和个人 Microsoft 账户」
3. 身份验证 → 高级设置 → **允许公共客户端流 = 是**
4. API 权限 → Microsoft Graph → 委托权限，添加 `Files.ReadWrite.AppFolder` 和 `offline_access`（通常默认已有 `User.Read`，可保留）
5. 把「应用程序（客户端）ID」填入 LiteChat 的同步设置

登录时 LiteChat 会显示设备码，打开提示的网址并输入代码即可完成登录，无需配置回调地址。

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
  tools.dart             记忆 + 工作区文件工具
  merge.dart             同步合并逻辑（更新取新 + tombstones）
  sync_pack.dart         .lcpk 加密同步包（ZIP + AES-GCM + PBKDF2）
  theme.dart
  sync/
    remote.dart          RemoteBackend（WebDAV / OneDrive 实现）
    onedrive_auth.dart   OneDrive 设备码登录与刷新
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
    settings_page.dart   设置主页
    common.dart / markdown_view.dart
```

## 测试

```bash
flutter test
```

覆盖：同步包加解密与格式、合并逻辑（分支合并、删除标记、API Key 保留、顺序无关比较）、系统提示词拼接（全局 / 临时人设）、消息树分支、记忆与文件工具。

## 已知限制

- iOS 未签名 IPA 需自签；没有 Apple 开发者证书无法直接安装
- 项目不包含 Web 版本（file_picker 的 Web 文件保存与本地存储实现差异较大）
- 同步密码忘记后无法解密云端同步包；删除删除标记不提供回收站
- 简易文件工具只读写工作区内的文本文件，不会访问真实文件系统
