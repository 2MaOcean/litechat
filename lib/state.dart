import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'anysearch.dart';
import 'api_client.dart';
import 'config.dart';
import 'data.dart';
import 'merge.dart';
import 'models.dart';
import 'prompt.dart';
import 'secrets.dart';
import 'sync/onedrive_auth.dart';
import 'sync/sync_service.dart';
import 'sync_pack.dart';
import 'tools.dart';

class ChatController extends ChangeNotifier {
  ChatController({
    required this.store,
    required this.secrets,
    http.Client? client,
  }) : api = ChatApiClient(client: client) {
    syncService = SyncService(
      loadLocal: () async => data,
      saveLocal: (d) async {
        data = d;
        await store.saveAll(d);
      },
      secrets: secrets,
      client: client,
    );
  }

  late final SyncService syncService;
  final LocalStore store;
  final SecretStore secrets;
  final ChatApiClient api;

  AppData data = AppData.empty();
  bool initialized = false;
  bool busy = false;
  String? activeConversationId;
  final Map<String, bool> _generating = {};
  StreamController<void>? _cancelController;
  bool _generatingActive = false;
  String? errorMessage;


  Future<void> init() async {
    data = await store.load();
    initialized = true;
    // 首次启动且没有设备 ID 时生成一个稳定 ID
    if (data.deviceId.isEmpty) {
      data.deviceId = 'dev-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    }
    await store.saveMeta(data);
    notifyListeners();
    if (data.settings.autoSync) {
      unawaited(_autoSync());
    }
  }

  Future<void> _autoSync() async {
    final password = await syncService.getSyncPassword();
    if (password == null || password.isEmpty) return;
    try {
      await syncNow(password, silent: true);
    } catch (_) {}
  }

  // ---------- 数据访问 ----------

  List<Conversation> get conversations {
    final list = [...data.conversations];
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final t = b.updatedAt.compareTo(a.updatedAt);
      return t != 0 ? t : b.createdAt.compareTo(a.createdAt);
    });
    return list;
  }

  Conversation? get activeConversation =>
      data.conversationById(activeConversationId);

  Provider? get activeProvider => data.activeProvider;

  // ---------- 持久化 ----------

  Future<void> saveMeta() async {
    await store.saveMeta(data);
    notifyListeners();
  }

  Future<void> saveConversation(Conversation conv) async {
    conv.updatedAt = nowMs();
    await store.saveConversation(conv);
    notifyListeners();
  }

  Future<void> persistAll() async {
    await store.saveAll(data);
    notifyListeners();
  }

  // ---------- 会话 ----------

  Conversation createConversation({String? providerId, String? model}) {
    final provider = data.providerById(providerId) ?? data.activeProvider;
    final conv = Conversation(
      id: newId(),
      providerId: provider?.id,
      model: model ?? provider?.model,
    );
    data.conversations.add(conv);
    activeConversationId = conv.id;
    unawaited(saveConversation(conv));
    return conv;
  }

  void selectConversation(String? id) {
    activeConversationId = id;
    notifyListeners();
  }

  Future<void> renameConversation(Conversation conv, String title) async {
    conv.title = title.trim().isEmpty ? '新对话' : title.trim();
    await saveConversation(conv);
  }

  Future<void> togglePin(Conversation conv) async {
    conv.pinned = !conv.pinned;
    await saveConversation(conv);
  }

  Future<void> deleteConversation(Conversation conv, {bool deleteRemote = true}) async {
    final index = data.conversations.indexWhere((c) => c.id == conv.id);
    if (index < 0) return;
    data.conversations.removeAt(index);
    if (deleteRemote) {
      data.tombstones.markDeleted('conversations', conv.id, nowMs());
      for (final m in conv.messages) {
        data.tombstones.markDeleted('messages', m.id, nowMs());
      }
    }
    if (activeConversationId == conv.id) {
      activeConversationId = data.conversations.isEmpty
          ? null
          : conversations.first.id;
    }
    await store.deleteConversationFile(conv.id);
    await store.saveMeta(data);
    notifyListeners();
  }

  /// 删除整个对话中的所有消息，保留对话本身。
  Future<void> clearConversation(Conversation conv) async {
    for (final m in conv.messages) {
      data.tombstones.markDeleted('messages', m.id, nowMs());
    }
    conv.messages.clear();
    conv.currentLeafId = null;
    await saveConversation(conv);
  }

  Future<void> updateConversationSettings(
    Conversation conv, {
    String? providerId,
    String? model,
    bool? useMemory,
    bool? useFiles,
    bool? useWeb,
    bool? tempPersonaEnabled,
    String? tempPersonaId,
    bool? tempRequirementEnabled,
    String? tempRequirement,
  }) async {
    if (providerId != null) conv.providerId = providerId;
    if (model != null) conv.model = model;
    if (useMemory != null) conv.useMemory = useMemory;
    if (useFiles != null) conv.useFiles = useFiles;
    if (useWeb != null) conv.useWeb = useWeb;
    if (tempPersonaEnabled != null) conv.tempPersonaEnabled = tempPersonaEnabled;
    if (tempPersonaId != null || tempPersonaEnabled == false) {
      conv.tempPersonaId = tempPersonaId;
    }
    if (tempRequirementEnabled != null) {
      conv.tempRequirementEnabled = tempRequirementEnabled;
    }
    if (tempRequirement != null) conv.tempRequirement = tempRequirement;
    await saveConversation(conv);
  }

  // ---------- 消息与分支 ----------

  ChatMessage? activeLeaf(Conversation conv) =>
      conv.messageById(conv.currentLeafId) ??
      (conv.messages.isEmpty ? null : conv.messages.last);

  /// 发送消息并开始生成。返回新增的用户消息。
  Future<void> sendMessage(Conversation conv, String text) async {
    if (_generatingActive) return;
    if (text.trim().isEmpty) return;
    final provider = data.providerById(conv.providerId) ?? data.activeProvider;
    if (provider == null) {
      errorMessage = '还没有配置模型服务商，请先到设置中添加';
      notifyListeners();
      return;
    }
    if (provider.baseUrl.trim().isEmpty) {
      errorMessage = '${provider.name} 还没有填写 Base URL';
      notifyListeners();
      return;
    }
    final model = (conv.model ?? provider.model).trim();
    if (model.isEmpty) {
      errorMessage = '请先为这个对话选择模型';
      notifyListeners();
      return;
    }
    errorMessage = null;
    final parent = activeLeaf(conv);
    final userMsg = ChatMessage(
      id: newId(),
      parentId: parent?.id,
      role: 'user',
      content: text.trim(),
      model: model,
      providerId: provider.id,
    );
    conv.messages.add(userMsg);
    conv.currentLeafId = userMsg.id;
    if (conv.title == '新对话' || conv.title.trim().isEmpty) {
      final t = text.trim().replaceAll('\n', ' ');
      conv.title = t.length > 24 ? '${t.substring(0, 24)}…' : t;
    }
    await saveConversation(conv);
    await generateReply(conv, provider: provider, model: model);
  }

  /// 重新生成：以指定节点（默认当前叶子）为基准创建新的助手分支。
  Future<void> regenerate(Conversation conv, {String? fromNodeId}) async {
    if (_generatingActive) return;
    final provider = data.providerById(conv.providerId) ?? data.activeProvider;
    if (provider == null) {
      errorMessage = '还没有配置模型服务商';
      notifyListeners();
      return;
    }
    final node = conv.messageById(fromNodeId ?? conv.currentLeafId);
    if (node == null) return;
    // 用户消息：在其后直接生成新回复分支；
    // 助手回复或工具结果：向上找到最近的一条用户消息，再重新生成整轮回复。
    ChatMessage anchor = node;
    if (!anchor.isUser) {
      String? cursor = anchor.parentId;
      final guard = <String>{};
      while (cursor != null && guard.add(cursor)) {
        final candidate = conv.messageById(cursor);
        if (candidate == null) break;
        if (candidate.isUser) {
          anchor = candidate;
          break;
        }
        cursor = candidate.parentId;
      }
    }
    if (!anchor.isUser) return;
    conv.currentLeafId = anchor.id;
    await generateReply(conv, provider: provider, model: conv.model);
  }

  /// 以当前叶子为父节点生成助手回复。工具调用会循环执行并继续请求，
  /// 每一轮都会在消息树中新建节点，形成完整的工具调用链。
  Future<void> generateReply(
    Conversation conv, {
    Provider? provider,
    String? model,
  }) async {
    if (_generatingActive) return;
    final p = provider ?? data.providerById(conv.providerId) ?? data.activeProvider;
    if (p == null) return;
    final modelName = (model ?? conv.model ?? p.model).trim();
    if (modelName.isEmpty) {
      errorMessage = '请先为这个对话选择模型';
      notifyListeners();
      return;
    }
    _generatingActive = true;
    _generating[conv.id] = true;
    var current = ChatMessage(
      id: newId(),
      parentId: conv.currentLeafId,
      role: 'assistant',
      providerId: p.id,
      model: modelName,
    );
    conv.messages.add(current);
    conv.currentLeafId = current.id;
    conv.updatedAt = nowMs();
    final cancel = StreamController<void>();
    _cancelController = cancel;
    notifyListeners();
    await store.saveConversation(conv);

    final registry = ToolRegistry(
      data,
      anySearch: AnySearchClient(
        apiKey: () => secrets.read(SecretStore.anySearchKey),
      ),
      aiComplete: (prompt) async {
        final result = await api.streamChat(
          provider: p,
          model: modelName,
          messages: [
            {'role': 'user', 'content': prompt},
          ],
        );
        return result.content;
      },
    );
    final useAnyTools = conv.useMemory || conv.useFiles || conv.useWeb;
    final tools = p.toolsEnabled
        ? registry.schemas(
            memory: conv.useMemory,
            files: conv.useFiles,
            web: conv.useWeb,
          )
        : <Map<String, dynamic>>[];

    try {
      const maxToolRounds = 6;
      for (var round = 0; ; round++) {
        final path = conv.pathTo(current.id);
        final apiMessages = buildApiMessages(
          data,
          conv,
          path: path.where((m) => m.id != current.id).toList(),
          includeReasoningContent: _isDeepSeek(p),
        );
        final streamed = await api.streamChat(
          provider: p,
          model: modelName,
          messages: sanitizeApiMessages(apiMessages),
          tools: useAnyTools ? tools : null,
          cancelSignal: cancel.stream.first,
          onDelta: (delta) {
            if (delta.content.isNotEmpty) current.content += delta.content;
            if (delta.reasoning.isNotEmpty) {
              current.reasoning += delta.reasoning;
            }
            notifyListeners();
          },
        );
        current.content = streamed.content;
        current.reasoning = streamed.reasoning;
        current.usage = streamed.usage;
        current.updatedAt = nowMs();
        await store.saveConversation(conv);
        notifyListeners();

        if (streamed.toolCalls.isEmpty) break;
        if (round >= maxToolRounds) {
          current.error = '工具调用次数过多，已停止';
          break;
        }
        current.toolCalls = streamed.toolCalls.map((t) => t.clone()).toList();
        await store.saveConversation(conv);
        notifyListeners();

        var changed = false;
        for (final call in current.toolCalls) {
          String result;
          var isError = false;
          try {
            final outcome = await registry.execute(call.name, call.arguments);
            result = outcome.text;
            if (outcome.changed) changed = true;
          } catch (e) {
            result = '工具执行失败：$e';
            isError = true;
          }
          call.result = result;
          call.isError = isError;
          final toolMsg = ChatMessage(
            id: newId(),
            parentId: current.id,
            role: 'tool',
            content: result,
            toolCallId: call.id,
            model: modelName,
            providerId: p.id,
          );
          conv.messages.add(toolMsg);
          conv.currentLeafId = toolMsg.id;
          await store.saveConversation(conv);
        }
        if (changed) {
          await store.saveMemory(data.memories);
          await store.saveFiles(data.files, data.folders);
          await store.saveTombstones(data.tombstones);
        }
        notifyListeners();
        // 下一轮模型回复接在最后一条工具结果之后
        final lastTool = conv.messages.lastWhere(
          (m) => m.isTool && m.parentId == current.id,
        );
        current = ChatMessage(
          id: newId(),
          parentId: lastTool.id,
          role: 'assistant',
          providerId: p.id,
          model: modelName,
        );
        conv.messages.add(current);
        conv.currentLeafId = current.id;
        await store.saveConversation(conv);
      }
    } catch (e) {
      final message = e is ApiException ? e.message : '$e';
      if (message != '已停止生成') current.error = message;
    } finally {
      current.updatedAt = nowMs();
      await store.saveConversation(conv);
      _generatingActive = false;
      _generating.remove(conv.id);
      _cancelController = null;
      if (!cancel.isClosed) await cancel.close();
      notifyListeners();
    }
  }

  bool _isDeepSeek(Provider p) =>
      p.baseUrl.toLowerCase().contains('deepseek');

  void stopGeneration() {
    if (_cancelController != null && !_cancelController!.isClosed) {
      _cancelController!.add(null);
    }
  }

  bool isGenerating(String conversationId) => _generating[conversationId] ?? false;

  bool get generating => _generatingActive;

  /// 删除一条消息及其所有子分支。
  Future<void> deleteMessage(Conversation conv, ChatMessage message) async {
    if (_generatingActive) return;
    // 记录删除标记，防止同步时从其他设备复活
    void mark(String id) {
      data.tombstones.markDeleted('messages', id, nowMs());
      for (final child in conv.messages.where((m) => m.parentId == id)) {
        mark(child.id);
      }
    }

    mark(message.id);
    conv.deleteSubtree(message.id);
    conv.ensureValidLeaf();
    await store.saveTombstones(data.tombstones);
    await saveConversation(conv);
  }

  /// 编辑用户消息：在其后创建一条新的用户分支并重新生成。
  Future<void> editUserMessage(
    Conversation conv,
    ChatMessage message,
    String newText,
  ) async {
    if (_generatingActive) return;
    final provider = data.providerById(conv.providerId) ?? data.activeProvider;
    if (provider == null) return;
    final parent = conv.messageById(message.parentId);
    final edited = ChatMessage(
      id: newId(),
      parentId: parent?.id,
      role: 'user',
      content: newText.trim(),
      model: conv.model ?? provider.model,
      providerId: provider.id,
    );
    conv.messages.add(edited);
    conv.currentLeafId = edited.id;
    await saveConversation(conv);
    await generateReply(conv, provider: provider, model: conv.model);
  }

  /// 在指定的用户消息后创建一条新的分支（复制祖先路径，然后重新生成）。
  Future<void> branchFromUserMessage(
    Conversation conv,
    ChatMessage message, {
    String? newText,
  }) async {
    await editUserMessage(conv, message, newText ?? message.content);
  }

  /// 切换到某条消息所在的兄弟分支，并把 currentLeafId 设为该分支的最新叶子。
  Future<void> switchBranch(Conversation conv, ChatMessage message) async {
    if (_generatingActive) return;
    final siblings = conv.siblingsOf(message);
    if (siblings.length < 2) return;
    conv.currentLeafId = conv.leafOf(message.id);
    await saveConversation(conv);
  }

  /// 跳到某条消息的父节点继续（用于从某个节点重新生成）。
  Future<void> setLeaf(Conversation conv, String? messageId) async {
    if (_generatingActive) return;
    final target = messageId == null
        ? null
        : conv.leafOf(messageId);
    conv.currentLeafId = target;
    if (target == null) conv.ensureValidLeaf();
    await saveConversation(conv);
  }

  // ---------- 对话标题 ----------

  Future<void> autoTitle(Conversation conv) async {
    // 这里不额外调用模型，直接用首条用户消息生成标题；用户可手动重命名。
    if (conv.messages.isEmpty) return;
    final provider = data.providerById(conv.providerId) ?? data.activeProvider;
    if (provider == null) return;
    final firstUser = conv.messages.firstWhere(
      (m) => m.isUser,
      orElse: () => conv.messages.first,
    );
    final text = firstUser.content.trim().replaceAll('\n', ' ');
    conv.title = text.length > 24 ? '${text.substring(0, 24)}…' : text;
    await saveConversation(conv);
  }

  // ---------- 人设 ----------

  Future<void> savePersona(Persona persona) async {
    persona.updatedAt = nowMs();
    final index = data.personas.indexWhere((p) => p.id == persona.id);
    if (index >= 0) {
      data.personas[index] = persona;
    } else {
      data.personas.add(persona);
    }
    await store.savePersonas(data.personas);
    notifyListeners();
  }

  Future<void> deletePersona(Persona persona) async {
    data.personas.removeWhere((p) => p.id == persona.id);
    data.tombstones.markDeleted('personas', persona.id, nowMs());
    if (data.settings.globalPersonaId == persona.id) {
      data.settings.globalPersonaId = null;
    }
    for (final c in data.conversations) {
      if (c.tempPersonaId == persona.id) {
        c.tempPersonaId = null;
        await store.saveConversation(c);
      }
    }
    await store.savePersonas(data.personas);
    await store.saveMeta(data);
    notifyListeners();
  }

  Future<void> setGlobalPersona(String? id) async {
    data.settings.globalPersonaId = id;
    data.settings.updatedAt = nowMs();
    await store.saveMeta(data);
    notifyListeners();
  }

  // ---------- 记忆 ----------

  Future<void> saveMemoryItem(MemoryItem item) async {
    item.updatedAt = nowMs();
    final index = data.memories.indexWhere((m) => m.id == item.id);
    if (index >= 0) {
      data.memories[index] = item;
    } else {
      data.memories.add(item);
    }
    await store.saveMemory(data.memories);
    notifyListeners();
  }

  Future<void> deleteMemoryItem(MemoryItem item) async {
    data.memories.removeWhere((m) => m.id == item.id);
    data.tombstones.markDeleted('memory', item.id, nowMs());
    await store.saveMemory(data.memories);
    await store.saveTombstones(data.tombstones);
    notifyListeners();
  }

  // ---------- 工作区文件 ----------

  Future<void> saveWorkspaceFile(WorkspaceFile file) async {
    // 文件被删除后同名重建时，更新时间必须晚于删除标记，否则同步合并会再次删掉它。
    final deletedAt = data.tombstones.files[file.path] ?? 0;
    final now = nowMs();
    file.updatedAt = now > deletedAt ? now : deletedAt + 1;
    final index = data.files.indexWhere((f) => f.path == file.path);
    if (index >= 0) {
      data.files[index] = file;
    } else {
      data.files.add(file);
    }
    await store.saveFiles(data.files, data.folders);
    notifyListeners();
  }

  Future<void> deleteWorkspaceFile(WorkspaceFile file) async {
    data.files.removeWhere((f) => f.path == file.path);
    data.tombstones.markDeleted('files', file.path, nowMs());
    await store.saveFiles(data.files, data.folders);
    await store.saveTombstones(data.tombstones);
    notifyListeners();
  }

  // ---------- 服务商 ----------

  Future<void> saveProvider(Provider provider) async {
    provider.updatedAt = nowMs();
    final index = data.settings.providers.indexWhere((p) => p.id == provider.id);
    if (index >= 0) {
      data.settings.providers[index] = provider;
    } else {
      data.settings.providers.add(provider);
    }
    if (data.settings.activeProviderId == null) {
      data.settings.activeProviderId = provider.id;
    }
    data.settings.updatedAt = nowMs();
    await store.saveMeta(data);
    notifyListeners();
  }

  Future<void> deleteProvider(Provider provider) async {
    data.settings.providers.removeWhere((p) => p.id == provider.id);
    data.tombstones.markDeleted('providers', provider.id, nowMs());
    if (data.settings.activeProviderId == provider.id) {
      data.settings.activeProviderId = data.settings.providers.isEmpty
          ? null
          : data.settings.providers.first.id;
    }
    data.settings.updatedAt = nowMs();
    await store.saveTombstones(data.tombstones);
    await store.saveMeta(data);
    notifyListeners();
  }

  Future<void> setActiveProvider(String id) async {
    data.settings.activeProviderId = id;
    data.settings.updatedAt = nowMs();
    await store.saveMeta(data);
    notifyListeners();
  }

  Future<void> saveSettings() async {
    data.settings.updatedAt = nowMs();
    await store.saveMeta(data);
    notifyListeners();
  }

  // ---------- 同步 ----------

  Future<SyncResult> syncNow(
    String password, {
    bool silent = false,
    String? backend,
  }) async {
    final result = await syncService.sync(
      password,
      backend: backend ?? data.settings.syncBackend,
      includeApiKeys: data.settings.syncIncludeKeys,
    );
    // 同步包中可能包含新的服务商、对话等，重新加载。
    // 当前页面的 Conversation 对象仍然持有合并前的内存对象，因此把新数据中的
    // 对话回填到对应实例上，避免页面继续显示旧内容。
    await reloadFromDisk(keepActiveConversation: true);
    if (!silent) notifyListeners();
    return result;
  }

  /// 从磁盘重新读取全部数据；如果当前打开的对话还在，沿用其 ID。
  Future<void> reloadFromDisk({bool keepActiveConversation = false}) async {
    final activeId = activeConversationId;
    final activeProvider = data.settings.activeProviderId;
    data = await store.load();
    if (keepActiveConversation &&
        activeId != null &&
        data.conversationById(activeId) != null) {
      activeConversationId = activeId;
    } else if (activeId != null && data.conversationById(activeId) == null) {
      activeConversationId = data.conversations.isEmpty
          ? null
          : conversations.first.id;
    }
    // 如果当前服务商被删除，回退到第一个
    if (activeProvider != null &&
        data.providerById(activeProvider) == null &&
        data.settings.providers.isNotEmpty) {
      data.settings.activeProviderId = data.settings.providers.first.id;
    }
    notifyListeners();
  }

  // ---------- OneDrive 登录 ----------

  Future<DeviceCodeInfo> startOneDriveLogin() async {
    final auth = OneDriveAuth(client: http.Client());
    return auth.startDeviceCode(
      clientId: effectiveOneDriveClientId(data.settings.oneDriveClientId),
      tenant: effectiveOneDriveTenant(data.settings.oneDriveTenant),
    );
  }

  /// 开始网页登录（授权码 + PKCE），返回登录地址和状态。
  OneDriveWebLogin startOneDriveWebLogin({
    String redirectUri = OneDriveAuth.defaultWebRedirectUri,
  }) {
    final auth = OneDriveAuth(client: http.Client());
    return auth.startWebLogin(
      clientId: effectiveOneDriveClientId(data.settings.oneDriveClientId),
      tenant: effectiveOneDriveTenant(data.settings.oneDriveTenant),
      redirectUri: redirectUri,
    );
  }

  /// 用网页登录拿到的授权码换取令牌，并保存到安全存储。
  Future<OneDriveTokens> completeOneDriveWebLogin({
    required OneDriveWebLogin login,
    required String code,
  }) async {
    final auth = OneDriveAuth(client: http.Client());
    final tokens = await auth.exchangeCode(
      clientId: effectiveOneDriveClientId(data.settings.oneDriveClientId),
      tenant: effectiveOneDriveTenant(data.settings.oneDriveTenant),
      code: code,
      codeVerifier: login.codeVerifier,
      redirectUri: login.redirectUri,
    );
    await secrets.write(
      SecretStore.oneDriveTokensKey,
      jsonEncode(tokens.toJson()),
    );
    notifyListeners();
    return tokens;
  }

  Future<OneDriveTokens> waitOneDriveLogin(
    DeviceCodeInfo info, {
    required Future<bool> Function() isCancelled,
  }) async {
    final auth = OneDriveAuth(client: http.Client());
    final tokens = await auth.pollDeviceCode(
      clientId: effectiveOneDriveClientId(data.settings.oneDriveClientId),
      tenant: effectiveOneDriveTenant(data.settings.oneDriveTenant),
      info: info,
      isCancelled: isCancelled,
    );
    await secrets.write(
      SecretStore.oneDriveTokensKey,
      jsonEncode(tokens.toJson()),
    );
    return tokens;
  }

  Future<bool> isOneDriveSignedIn() async {
    final tokens = await syncService.readOneDriveTokens();
    return tokens != null && (tokens['refreshToken'] as String? ?? '').isNotEmpty;
  }

  Future<void> signOutOneDrive() async {
    await secrets.delete(SecretStore.oneDriveTokensKey);
    notifyListeners();
  }

  // ---------- 导入导出 ----------

  Future<Uint8List> exportPack({
    required String password,
    required bool includeApiKeys,
  }) async {
    return SyncPack.encode(
      data,
      password,
      includeApiKeys: includeApiKeys,
    );
  }

  Future<Uint8List> exportPlainZip({required bool includeApiKeys}) async {
    return SyncPack.buildZip(data, includeApiKeys: includeApiKeys);
  }

  /// 手动导入：先解密/解压，再与本地合并。
  Future<String> importPack(Uint8List bytes, {String? password}) async {
    final AppData incoming;
    if (SyncPack.looksLikePack(bytes)) {
      if (password == null || password.isEmpty) {
        throw SyncPackException('这个同步包已加密，请输入密码');
      }
      incoming = await SyncPack.decode(bytes, password);
    } else {
      // 兼容明文 ZIP（含 manifest.json）
      try {
        incoming = SyncPack.parseZip(bytes);
      } catch (e) {
        throw SyncPackException('无法识别这个文件：$e');
      }
    }
    final merged = MergeEngine.merge(data, incoming);
    data = merged;
    await store.saveAll(data);
    if (activeConversationId != null &&
        data.conversationById(activeConversationId) == null) {
      activeConversationId = data.conversations.isEmpty
          ? null
          : conversations.first.id;
    }
    notifyListeners();
    return '已导入并合并：${data.conversations.length} 个对话，${data.memories.length} 条记忆';
  }

  /// 从其他设备/备份恢复：直接用导入数据覆盖本地。
  Future<void> replaceWithImported(AppData incoming) async {
    final deviceId = data.deviceId;
    final merged = incoming.cloneForDevice(deviceId);
    data = merged;
    await store.saveAll(data);
    if (activeConversationId != null &&
        data.conversationById(activeConversationId) == null) {
      activeConversationId = data.conversations.isEmpty
          ? null
          : conversations.first.id;
    }
    notifyListeners();
  }
}

extension on AppData {
  AppData cloneForDevice(String deviceId) {
    final copy = AppData(
      settings: settings.clone(),
      personas: personas.map((e) => e.clone()).toList(),
      memories: memories.map((e) => e.clone()).toList(),
      conversations: conversations.map((e) => e.clone()).toList(),
      files: files.map((e) => e.clone()).toList(),
      tombstones: tombstones.clone(),
      deviceId: deviceId,
    );
    return copy;
  }
}
