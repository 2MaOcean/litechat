import 'dart:math';

int nowMs() => DateTime.now().millisecondsSinceEpoch;

final Random _random = Random();

String newId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_random.nextInt(0x7fffffff).toRadixString(36)}';

String _str(dynamic v, [String fallback = '']) => v is String ? v : fallback;
int _int(dynamic v, [int fallback = 0]) =>
    v is int ? v : (v is num ? v.toInt() : fallback);
bool _bool(dynamic v, [bool fallback = false]) => v is bool ? v : fallback;
Map<String, dynamic> _map(dynamic v) => v is Map
    ? v.map((key, value) => MapEntry(key.toString(), value))
    : <String, dynamic>{};
List<String> _strList(dynamic v) =>
    v is List ? v.whereType<String>().toList() : <String>[];

/// 模型服务商配置。一个服务商对应一个 Base URL 和一组模型。
class Provider {
  Provider({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.apiKey = '',
    this.model = '',
    List<String>? models,
    this.toolsEnabled = true,
    int? updatedAt,
  }) : models = models ?? <String>[],
       updatedAt = updatedAt ?? nowMs();

  String id;
  String name;
  String baseUrl;
  String apiKey;

  /// 默认模型（新建对话时使用）。
  String model;
  List<String> models;

  /// 是否向模型发送工具（记忆 / 工作区文件）。部分兼容服务不支持 function calling，可关闭。
  bool toolsEnabled;
  int updatedAt;

  factory Provider.fromJson(Map<String, dynamic> j) => Provider(
    id: _str(j['id'], newId()),
    name: _str(j['name'], '未命名服务'),
    baseUrl: _str(j['baseUrl']),
    apiKey: _str(j['apiKey']),
    model: _str(j['model']),
    models: _strList(j['models']),
    toolsEnabled: _bool(j['toolsEnabled'], true),
    updatedAt: _int(j['updatedAt'], nowMs()),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'apiKey': apiKey,
    'model': model,
    'models': models,
    'toolsEnabled': toolsEnabled,
    'updatedAt': updatedAt,
  };

  Provider clone() => Provider.fromJson(toJson());
}

/// 全局设置。设备私有的密钥（网盘令牌、WebDAV 密码、同步密码）不在这里，
/// 它们保存在系统安全存储中，不会进入同步包。
class AppSettings {
  AppSettings({
    this.schema = 1,
    int? updatedAt,
    this.activeProviderId,
    this.globalPersonaId,
    this.globalRequirement = '',
    List<Provider>? providers,
    this.themeMode = 'system',
    this.autoSync = true,
    this.rememberSyncPassword = true,
    this.syncIncludeKeys = true,
    this.syncBackend = 'webdav',
    this.oneDriveClientId = '',
    this.oneDriveTenant = 'common',
    this.webDavUrl = '',
    this.webDavUser = '',
    this.webDavFileName = 'litechat-sync.lcpk',
  }) : updatedAt = updatedAt ?? nowMs(),
       providers = providers ?? <Provider>[];

  int schema;
  int updatedAt;
  String? activeProviderId;
  String? globalPersonaId;
  String globalRequirement = '';
  List<Provider> providers;
  String themeMode; // system / light / dark

  bool autoSync;
  bool rememberSyncPassword;

  /// 同步包中是否包含 API Key。
  bool syncIncludeKeys;

  String syncBackend; // webdav / onedrive
  String oneDriveClientId;
  String oneDriveTenant; // common / consumers / organizations / 租户 ID
  String webDavUrl;
  String webDavUser;
  String webDavFileName;

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
    schema: _int(j['schema'], 1),
    updatedAt: _int(j['updatedAt'], nowMs()),
    activeProviderId: j['activeProviderId'] is String
        ? j['activeProviderId'] as String
        : null,
    globalPersonaId: j['globalPersonaId'] is String
        ? j['globalPersonaId'] as String
        : null,
    globalRequirement: _str(j['globalRequirement']),
    providers: (j['providers'] is List)
        ? (j['providers'] as List)
              .whereType<Map>()
              .map((e) => Provider.fromJson(_map(e)))
              .toList()
        : <Provider>[],
    themeMode: _str(j['themeMode'], 'system'),
    autoSync: _bool(j['autoSync'], true),
    rememberSyncPassword: _bool(j['rememberSyncPassword'], true),
    syncIncludeKeys: _bool(j['syncIncludeKeys'], true),
    syncBackend: _str(j['syncBackend'], 'webdav'),
    oneDriveClientId: _str(j['oneDriveClientId']),
    oneDriveTenant: _str(j['oneDriveTenant'], 'common'),
    webDavUrl: _str(j['webDavUrl']),
    webDavUser: _str(j['webDavUser']),
    webDavFileName: _str(j['webDavFileName'], 'litechat-sync.lcpk'),
  );

  Map<String, dynamic> toJson() => {
    'schema': schema,
    'updatedAt': updatedAt,
    'activeProviderId': activeProviderId,
    'globalPersonaId': globalPersonaId,
    'globalRequirement': globalRequirement,
    'providers': providers.map((e) => e.toJson()).toList(),
    'themeMode': themeMode,
    'autoSync': autoSync,
    'rememberSyncPassword': rememberSyncPassword,
    'syncIncludeKeys': syncIncludeKeys,
    'syncBackend': syncBackend,
    'oneDriveClientId': oneDriveClientId,
    'oneDriveTenant': oneDriveTenant,
    'webDavUrl': webDavUrl,
    'webDavUser': webDavUser,
    'webDavFileName': webDavFileName,
  };

  AppSettings clone() => AppSettings.fromJson(toJson());

  /// 比较用：忽略更新时间。
  Map<String, dynamic> toJsonForCompare() {
    final json = toJson();
    json.remove('updatedAt');
    if (json['providers'] is List) {
      for (final p in json['providers'] as List) {
        if (p is Map) p.remove('updatedAt');
      }
    }
    return json;
  }
}

class Persona {
  Persona({
    required this.id,
    required this.name,
    required this.systemPrompt,
    int? updatedAt,
  }) : updatedAt = updatedAt ?? nowMs();

  String id;
  String name;
  String systemPrompt;
  int updatedAt;

  factory Persona.fromJson(Map<String, dynamic> j) => Persona(
    id: _str(j['id'], newId()),
    name: _str(j['name'], '未命名'),
    systemPrompt: _str(j['systemPrompt']),
    updatedAt: _int(j['updatedAt'], nowMs()),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'systemPrompt': systemPrompt,
    'updatedAt': updatedAt,
  };

  Persona clone() => Persona.fromJson(toJson());
}

class MemoryItem {
  MemoryItem({
    required this.id,
    required this.content,
    List<String>? tags,
    int? createdAt,
    int? updatedAt,
  }) : tags = tags ?? <String>[],
       createdAt = createdAt ?? nowMs(),
       updatedAt = updatedAt ?? nowMs();

  String id;
  String content;
  List<String> tags;
  int createdAt;
  int updatedAt;

  factory MemoryItem.fromJson(Map<String, dynamic> j) => MemoryItem(
    id: _str(j['id'], newId()),
    content: _str(j['content']),
    tags: _strList(j['tags']),
    createdAt: _int(j['createdAt'], nowMs()),
    updatedAt: _int(j['updatedAt'], nowMs()),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'content': content,
    'tags': tags,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  MemoryItem clone() => MemoryItem.fromJson(toJson());
}

class WorkspaceFile {
  WorkspaceFile({required this.path, required this.content, int? updatedAt})
    : updatedAt = updatedAt ?? nowMs();

  String path;
  String content;
  int updatedAt;

  factory WorkspaceFile.fromJson(Map<String, dynamic> j) => WorkspaceFile(
    path: _str(j['path']),
    content: _str(j['content']),
    updatedAt: _int(j['updatedAt'], nowMs()),
  );

  Map<String, dynamic> toJson() => {
    'path': path,
    'content': content,
    'updatedAt': updatedAt,
  };

  WorkspaceFile clone() => WorkspaceFile.fromJson(toJson());
}

/// 删除标记。用时间戳判断删除是否比某个版本更新，避免同步时“复活”已删除内容。
class Tombstones {
  Tombstones({
    Map<String, int>? conversations,
    Map<String, int>? files,
    Map<String, int>? memory,
    Map<String, int>? personas,
    Map<String, int>? messages,
    Map<String, int>? providers,
  }) : conversations = conversations ?? <String, int>{},
       files = files ?? <String, int>{},
       memory = memory ?? <String, int>{},
       personas = personas ?? <String, int>{},
       messages = messages ?? <String, int>{},
       providers = providers ?? <String, int>{};

  Map<String, int> conversations;
  Map<String, int> files;
  Map<String, int> memory;
  Map<String, int> personas;
  Map<String, int> messages;
  Map<String, int> providers;

  factory Tombstones.fromJson(Map<String, dynamic> j) {
    Map<String, int> read(dynamic v) {
      final m = _map(v);
      return m.map((k, val) => MapEntry(k, _int(val)));
    }

    return Tombstones(
      conversations: read(j['conversations']),
      files: read(j['files']),
      memory: read(j['memory']),
      personas: read(j['personas']),
      messages: read(j['messages']),
      providers: read(j['providers']),
    );
  }

  Map<String, dynamic> toJson() => {
    'conversations': conversations,
    'files': files,
    'memory': memory,
    'personas': personas,
    'messages': messages,
    'providers': providers,
  };

  /// 文件夹删除标记也放在 files 里（key 为 `dir:<path>`），同步时会自然合并。

  Tombstones clone() => Tombstones.fromJson(toJson());

  static void mergeMap(Map<String, int> into, Map<String, int> other) {
    other.forEach((key, value) {
      if (!into.containsKey(key) || (into[key] ?? 0) < value) {
        into[key] = value;
      }
    });
  }

  /// 文件夹以 `dir:<path>` 记录删除标记，与普通文件标记区分开。
  static String folderKey(String path) => 'dir:$path';

  bool isFolderDeleted(String path) {
    final deletedAt = files[folderKey(path)];
    return deletedAt != null;
  }

  void markFolderDeleted(String path, int at) {
    final key = folderKey(path);
    if (!files.containsKey(key) || (files[key] ?? 0) < at) {
      files[key] = at;
    }
  }

  void clearFolderDeleted(String path) {
    files.remove(folderKey(path));
  }

  void merge(Tombstones other) {
    mergeMap(conversations, other.conversations);
    mergeMap(files, other.files);
    mergeMap(memory, other.memory);
    mergeMap(personas, other.personas);
    mergeMap(messages, other.messages);
    mergeMap(providers, other.providers);
  }

  Map<String, int> mapFor(String type) => switch (type) {
    'conversations' => conversations,
    'files' => files,
    'memory' => memory,
    'personas' => personas,
    'messages' => messages,
    'providers' => providers,
    _ => <String, int>{},
  };

  bool isDeleted(String type, String id, int updatedAt) {
    final t = mapFor(type)[id];
    return t != null && t >= updatedAt;
  }

  void markDeleted(String type, String id, int at) {
    final map = mapFor(type);
    if (!map.containsKey(id) || (map[id] ?? 0) < at) {
      map[id] = at;
    }
  }
}

class ToolCallInfo {
  ToolCallInfo({
    required this.id,
    required this.name,
    this.arguments = '',
    this.result = '',
    this.isError = false,
  });

  String id;
  String name;
  String arguments;
  String result;
  bool isError;

  factory ToolCallInfo.fromJson(Map<String, dynamic> j) => ToolCallInfo(
    id: _str(j['id'], newId()),
    name: _str(j['name']),
    arguments: _str(j['arguments']),
    result: _str(j['result']),
    isError: _bool(j['isError']),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'arguments': arguments,
    'result': result,
    'isError': isError,
  };

  ToolCallInfo clone() => ToolCallInfo.fromJson(toJson());
}

class ChatMessage {
  ChatMessage({
    required this.id,
    this.parentId,
    required this.role,
    this.content = '',
    this.reasoning = '',
    this.toolCallId,
    List<ToolCallInfo>? toolCalls,
    List<String>? attachments,
    this.error,
    this.providerId,
    this.model,
    Map<String, dynamic>? usage,
    int? createdAt,
    int? updatedAt,
  }) : toolCalls = toolCalls ?? <ToolCallInfo>[],
       attachments = attachments ?? <String>[],
       usage = usage,
       createdAt = createdAt ?? nowMs(),
       updatedAt = updatedAt ?? createdAt ?? nowMs();

  String id;
  String? parentId;
  String role; // user / assistant / tool
  String content;
  String reasoning;
  String? toolCallId;
  List<ToolCallInfo> toolCalls;
  List<String> attachments;
  String? error;
  String? providerId;
  String? model;
  Map<String, dynamic>? usage;
  int createdAt;
  int updatedAt;

  bool get isUser => role == 'user';
  bool get isAssistant => role == 'assistant';
  bool get isTool => role == 'tool';

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
    id: _str(j['id'], newId()),
    parentId: j['parentId'] is String ? j['parentId'] as String : null,
    role: _str(j['role'], 'user'),
    content: _str(j['content']),
    reasoning: _str(j['reasoning']),
    toolCallId: j['toolCallId'] is String ? j['toolCallId'] as String : null,
    toolCalls: (j['toolCalls'] is List)
        ? (j['toolCalls'] as List)
              .whereType<Map>()
              .map((e) => ToolCallInfo.fromJson(_map(e)))
              .toList()
        : <ToolCallInfo>[],
    attachments: _strList(j['attachments']),
    error: j['error'] is String ? j['error'] as String : null,
    providerId: j['providerId'] is String ? j['providerId'] as String : null,
    model: j['model'] is String ? j['model'] as String : null,
    usage: j['usage'] is Map ? _map(j['usage']) : null,
    createdAt: _int(j['createdAt'], nowMs()),
    updatedAt: _int(j['updatedAt'], _int(j['createdAt'], nowMs())),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'parentId': parentId,
    'role': role,
    'content': content,
    'reasoning': reasoning,
    'toolCallId': toolCallId,
    'toolCalls': toolCalls.map((e) => e.toJson()).toList(),
    'attachments': attachments,
    'error': error,
    'providerId': providerId,
    'model': model,
    'usage': usage,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  ChatMessage clone() => ChatMessage.fromJson(toJson());
}

/// 一个对话是一棵消息树：每条消息有 parentId，currentLeafId 指向当前选中的分支末端。
class Conversation {
  Conversation({
    required this.id,
    this.title = '新对话',
    List<ChatMessage>? messages,
    this.currentLeafId,
    int? createdAt,
    int? updatedAt,
    this.providerId,
    this.model,
    this.pinned = false,
    this.useMemory = true,
    this.useFiles = true,
    this.useWeb = true,
    this.tempPersonaEnabled = false,
    this.tempPersonaId,
    this.tempRequirementEnabled = false,
    this.tempRequirement = '',
  }) : messages = messages ?? <ChatMessage>[],
       createdAt = createdAt ?? nowMs(),
       updatedAt = updatedAt ?? nowMs();

  String id;
  String title;
  List<ChatMessage> messages;
  String? currentLeafId;
  int createdAt;
  int updatedAt;
  String? providerId;
  String? model;
  bool pinned;
  bool useMemory;
  bool useFiles;

  /// 是否允许联网工具（read-web / search-web / search-aiweb）。
  bool useWeb;

  /// 单对话临时人设：开启后使用 tempPersonaId（null 表示不使用人设），
  /// 覆盖全局默认人设，仅对当前对话生效。
  bool tempPersonaEnabled;
  String? tempPersonaId;

  /// 单对话临时回答要求，覆盖全局回答要求。
  bool tempRequirementEnabled;
  String tempRequirement;

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
    id: _str(j['id'], newId()),
    title: _str(j['title'], '新对话'),
    messages: (j['messages'] is List)
        ? (j['messages'] as List)
              .whereType<Map>()
              .map((e) => ChatMessage.fromJson(_map(e)))
              .toList()
        : <ChatMessage>[],
    currentLeafId: j['currentLeafId'] is String
        ? j['currentLeafId'] as String
        : null,
    createdAt: _int(j['createdAt'], nowMs()),
    updatedAt: _int(j['updatedAt'], nowMs()),
    providerId: j['providerId'] is String ? j['providerId'] as String : null,
    model: j['model'] is String ? j['model'] as String : null,
    pinned: _bool(j['pinned']),
    useMemory: _bool(j['useMemory'], true),
    useFiles: _bool(j['useFiles'], true),
    useWeb: _bool(j['useWeb'], true),
    tempPersonaEnabled: _bool(j['tempPersonaEnabled']),
    tempPersonaId: j['tempPersonaId'] is String
        ? j['tempPersonaId'] as String
        : null,
    tempRequirementEnabled: _bool(j['tempRequirementEnabled']),
    tempRequirement: _str(j['tempRequirement']),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'messages': messages.map((e) => e.toJson()).toList(),
    'currentLeafId': currentLeafId,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'providerId': providerId,
    'model': model,
    'pinned': pinned,
    'useMemory': useMemory,
    'useFiles': useFiles,
    'useWeb': useWeb,
    'tempPersonaEnabled': tempPersonaEnabled,
    'tempPersonaId': tempPersonaId,
    'tempRequirementEnabled': tempRequirementEnabled,
    'tempRequirement': tempRequirement,
  };

  Conversation clone() => Conversation.fromJson(toJson());

  ChatMessage? messageById(String? id) {
    if (id == null) return null;
    for (final m in messages) {
      if (m.id == id) return m;
    }
    return null;
  }

  List<String> childIdsOf(String? parentId) => [
    for (final m in messages)
      if (m.parentId == parentId) m.id,
  ];

  /// 从根到 [leafId] 的路径（包含 leaf）。
  List<ChatMessage> pathTo(String? leafId) {
    final byId = {for (final m in messages) m.id: m};
    final result = <ChatMessage>[];
    String? cursor = leafId;
    final guard = <String>{};
    while (cursor != null && byId.containsKey(cursor) && guard.add(cursor)) {
      final m = byId[cursor]!;
      result.add(m);
      cursor = m.parentId;
    }
    return result.reversed.toList();
  }

  List<ChatMessage> activePath() => pathTo(currentLeafId);

  /// [nodeId] 子树中最近创建的叶子节点。
  String leafOf(String nodeId) {
    final children = <String, List<ChatMessage>>{};
    for (final m in messages) {
      if (m.parentId != null) {
        children.putIfAbsent(m.parentId!, () => []).add(m);
      }
    }
    final leaves = <ChatMessage>[];
    void visit(ChatMessage m) {
      final kids = children[m.id];
      if (kids == null || kids.isEmpty) {
        leaves.add(m);
      } else {
        for (final k in kids) {
          visit(k);
        }
      }
    }

    final root = messageById(nodeId);
    if (root == null) return nodeId;
    visit(root);
    if (leaves.isEmpty) return nodeId;
    leaves.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return leaves.last.id;
  }

  /// 同一父节点下、同角色的兄弟分支（用于分支切换）。
  List<ChatMessage> siblingsOf(ChatMessage message) => [
    for (final m in messages)
      if (m.parentId == message.parentId && m.role == message.role) m,
  ];

  void deleteSubtree(String messageId) {
    final doomed = <String>{};
    void collect(String id) {
      if (!doomed.add(id)) return;
      for (final m in messages) {
        if (m.parentId == id) collect(m.id);
      }
    }

    final target = messageById(messageId);
    if (target == null) return;
    collect(messageId);
    final wasActive = currentLeafId != null && _isAncestorOrSelf(
      messageId,
      currentLeafId!,
    );
    messages.removeWhere((m) => doomed.contains(m.id));
    if (wasActive) {
      String? next = target.parentId;
      if (next != null && messageById(next) == null) next = null;
      if (next == null) {
        // 还有其他根分支时，选择最近的一个叶子
        final remaining = messages;
        if (remaining.isNotEmpty) {
          final parents = {for (final m in messages) if (m.parentId != null) m.parentId!};
          final leaves = messages.where((m) => !parents.contains(m.id)).toList()
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
          next = leaves.isEmpty ? null : leaves.last.id;
        }
      }
      currentLeafId = next;
    }
  }

  bool _isAncestorOrSelf(String ancestorId, String nodeId) {
    String? cursor = nodeId;
    final guard = <String>{};
    while (cursor != null && guard.add(cursor)) {
      if (cursor == ancestorId) return true;
      cursor = messageById(cursor)?.parentId;
    }
    return false;
  }

  /// 如果当前叶子失效，自动落到最近的消息叶子。
  void ensureValidLeaf() {
    if (messageById(currentLeafId) != null) return;
    if (messages.isEmpty) {
      currentLeafId = null;
      return;
    }
    final parents = {for (final m in messages) if (m.parentId != null) m.parentId!};
    final leaves = messages.where((m) => !parents.contains(m.id)).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    currentLeafId = leaves.isEmpty ? messages.last.id : leaves.last.id;
  }

  ChatMessage? get lastActiveMessage {
    final path = activePath();
    return path.isEmpty ? null : path.last;
  }

  ChatMessage? get lastUserMessage {
    final path = activePath();
    for (final m in path.reversed) {
      if (m.isUser) return m;
    }
    return null;
  }
}
