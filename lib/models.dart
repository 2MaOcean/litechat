import 'dart:convert';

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
    this.format = 'openai',
    this.authMode = 'apiKey',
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

  /// 接口格式：openai（OpenAI 兼容 Chat Completions）或 anthropic（Claude 原生 Messages API）。
  String format;

  /// 鉴权方式：apiKey（普通 API Key）/ openai-oauth（ChatGPT 订阅）/ claude-oauth（Claude 订阅）。
  String authMode;
  int updatedAt;

  factory Provider.fromJson(Map<String, dynamic> j) => Provider(
    id: _str(j['id'], newId()),
    name: _str(j['name'], '未命名服务'),
    baseUrl: _str(j['baseUrl']),
    apiKey: _str(j['apiKey']),
    model: _str(j['model']),
    models: _strList(j['models']),
    toolsEnabled: _bool(j['toolsEnabled'], true),
    format: _str(j['format'], 'openai'),
    authMode: _str(j['authMode'], 'apiKey'),
    updatedAt: _int(j['updatedAt'], nowMs()),
  );

  /// 注意：API Key 统一保存在 key.json（SecretStore），不随 settings.json 同步。
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'apiKey': '',
    'model': model,
    'models': models,
    'toolsEnabled': toolsEnabled,
    'format': format,
    'authMode': authMode,
    'updatedAt': updatedAt,
  };

  Provider clone() {
    final copy = Provider.fromJson(toJson());
    copy.apiKey = apiKey;
    return copy;
  }
}

/// 全局设置。设备私有的密钥（网盘令牌、WebDAV 密码、同步密码）不在这里，
/// 它们保存在本机 key.json 中，不会进入同步数据。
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
    this.contextAutoCompress = false,
    this.contextAutoCompressChars = 32000,
    this.voiceAutoSpeak = false,
    this.voiceAutoSend = true,
    this.autoSyncIntervalSeconds = 20,
    this.lanSyncPort = 17546,
    this.imageProvider = 'gemini',
    this.imageBaseUrl = '',
    this.imageModel = '',
    this.lanSyncEnabled = false,
    this.lanServerUrl = '',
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

  /// 当当前分支的上下文字符数超过阈值时，生成回复前自动压缩早期消息。
  bool contextAutoCompress;
  int contextAutoCompressChars;

  /// 语音：自动朗读助手回复；语音识别结束后自动发送。
  bool voiceAutoSpeak;
  bool voiceAutoSend;

  /// 开启自动同步后，后台轮询云端的间隔（秒）；0 表示只在启动时同步一次。
  int autoSyncIntervalSeconds;

  /// 局域网同步服务的端口。
  int lanSyncPort;

  /// 生图：gemini / openai（OpenAI 兼容 images 接口）。
  String imageProvider;
  String imageBaseUrl;
  String imageModel;

  /// 局域网同步：是否作为主机启动 HTTP 服务；以及客户端使用的主机地址。
  bool lanSyncEnabled;
  String lanServerUrl;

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
    contextAutoCompress: _bool(j['contextAutoCompress']),
    contextAutoCompressChars: _int(j['contextAutoCompressChars'], 32000),
    voiceAutoSpeak: _bool(j['voiceAutoSpeak']),
    voiceAutoSend: _bool(j['voiceAutoSend'], true),
    autoSyncIntervalSeconds: _int(j['autoSyncIntervalSeconds'], 20),
    lanSyncPort: _int(j['lanSyncPort'], 17546),
    imageProvider: _str(j['imageProvider'], 'gemini'),
    imageBaseUrl: _str(j['imageBaseUrl']),
    imageModel: _str(j['imageModel']),
    lanSyncEnabled: _bool(j['lanSyncEnabled']),
    lanServerUrl: _str(j['lanServerUrl']),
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
    'contextAutoCompress': contextAutoCompress,
    'contextAutoCompressChars': contextAutoCompressChars,
    'voiceAutoSpeak': voiceAutoSpeak,
    'voiceAutoSend': voiceAutoSend,
    'autoSyncIntervalSeconds': autoSyncIntervalSeconds,
    'lanSyncPort': lanSyncPort,
    'imageProvider': imageProvider,
    'imageBaseUrl': imageBaseUrl,
    'imageModel': imageModel,
    'lanSyncEnabled': lanSyncEnabled,
    'lanServerUrl': lanServerUrl,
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

/// 工作区文件大小上限：文本 200KB（与 maxFileSize 一致），
/// 二进制文件（图片/音频/PDF 等）10MB，随同步包一起传输。
const int maxWorkspaceTextBytes = 200 * 1024;
const int maxWorkspaceBinaryBytes = 10 * 1024 * 1024;

class WorkspaceFile {
  WorkspaceFile({
    required this.path,
    this.content = '',
    int? updatedAt,
    this.dataBase64 = '',
    this.mime = '',
  }) : updatedAt = updatedAt ?? nowMs();

  String path;

  /// 文本内容（二进制文件为空，数据在 dataBase64）。
  String content;
  int updatedAt;

  /// 二进制文件（图片/音频/PDF 等）以 base64 保存，随同步包一起传输。
  String dataBase64;

  /// 二进制文件的 MIME 类型。
  String mime;

  bool get isBinary => dataBase64.isNotEmpty;

  /// 扩展名（不含点），小写；无扩展名返回空串。
  String get extension {
    final base = path.split('/').last;
    final dot = base.lastIndexOf('.');
    if (dot <= 0) return '';
    return base.substring(dot + 1).toLowerCase();
  }

  /// 图片类型：根据扩展名或 MIME 判断。
  bool get isImage {
    final ext = extension;
    return mime.startsWith('image/') ||
        const {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic'}.contains(ext);
  }

  bool get isAudio {
    final ext = extension;
    return mime.startsWith('audio/') ||
        const {'wav', 'mp3', 'm4a', 'ogg', 'flac', 'aac', 'webm', 'opus'}.contains(ext);
  }

  bool get isVideo {
    final ext = extension;
    return mime.startsWith('video/') ||
        const {'mp4', 'mov', 'mkv', 'webm', 'avi', '3gp', 'm4v'}.contains(ext);
  }

  /// 可用文本编辑器打开的文件（无扩展名、txt、log、md、json 等）。
  bool get isText {
    if (isBinary && !mime.startsWith('text/') &&
        !mime.contains('json') &&
        !mime.contains('xml') &&
        !mime.contains('javascript') &&
        !mime.contains('yaml')) {
      return false;
    }
    final ext = extension;
    if (ext.isEmpty) return true;
    const textExts = {
      'txt', 'log', 'md', 'markdown', 'json', 'yaml', 'yml', 'xml', 'csv',
      'ini', 'conf', 'cfg', 'toml', 'dart', 'py', 'js', 'ts', 'java', 'kt',
      'c', 'h', 'cpp', 'go', 'rs', 'sh', 'bat', 'html', 'css', 'sql', 'properties',
    };
    return textExts.contains(ext);
  }

  /// 文件字节大小（文本按 UTF-8 计，二进制按 base64 解码后的精确字节数）。
  int get size {
    if (dataBase64.isEmpty) return utf8.encode(content).length;
    final len = dataBase64.length;
    if (len == 0) return 0;
    var padding = 0;
    if (dataBase64.endsWith('==')) {
      padding = 2;
    } else if (dataBase64.endsWith('=')) {
      padding = 1;
    }
    return (len * 3) ~/ 4 - padding;
  }

  factory WorkspaceFile.fromJson(Map<String, dynamic> j) => WorkspaceFile(
    path: _str(j['path']),
    content: _str(j['content']),
    updatedAt: _int(j['updatedAt'], nowMs()),
    dataBase64: _str(j['dataBase64']),
    mime: _str(j['mime']),
  );

  Map<String, dynamic> toJson() => {
    'path': path,
    'content': content,
    'updatedAt': updatedAt,
    if (dataBase64.isNotEmpty) 'dataBase64': dataBase64,
    if (mime.isNotEmpty) 'mime': mime,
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

/// 消息附件（图片 / 音频 / 视频 / 文件），数据以 base64 内联保存，
/// 随对话 JSON 一起同步（因此有大小限制）。
class MessageAttachment {
  MessageAttachment({
    required this.id,
    required this.kind,
    required this.mime,
    this.name = '',
    this.dataBase64 = '',
    this.size = 0,
    this.durationSeconds = 0,
  });

  String id;
  String kind; // image / audio / video / file
  String mime;
  String name;
  String dataBase64;
  int size;
  int durationSeconds;

  bool get isImage => kind == 'image';
  bool get isAudio => kind == 'audio';
  bool get isVideo => kind == 'video';

  /// 文本类文件附件（txt / log / md / json 等），内容会直接放进上下文。
  bool get isTextFile {
    if (kind != 'file') return false;
    final m = mime.toLowerCase();
    if (m.startsWith('text/') ||
        m.contains('json') ||
        m.contains('xml') ||
        m.contains('yaml') ||
        m.contains('javascript')) {
      return true;
    }
    final lower = name.toLowerCase();
    if (!lower.contains('.')) return true;
    final ext = lower.split('.').last;
    return const {
      'txt', 'log', 'md', 'markdown', 'json', 'csv', 'xml', 'yaml', 'yml',
      'ini', 'conf', 'cfg', 'toml', 'dart', 'py', 'js', 'ts', 'java', 'kt',
      'c', 'h', 'cpp', 'go', 'rs', 'sh', 'bat', 'html', 'css', 'sql',
    }.contains(ext);
  }

  factory MessageAttachment.fromJson(Map<String, dynamic> j) =>
      MessageAttachment(
        id: _str(j['id'], newId()),
        kind: _str(j['kind'], 'image'),
        mime: _str(j['mime'], 'application/octet-stream'),
        name: _str(j['name']),
        dataBase64: _str(j['dataBase64']),
        size: _int(j['size'], 0),
        durationSeconds: _int(j['durationSeconds'], 0),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'mime': mime,
    'name': name,
    'dataBase64': dataBase64,
    'size': size,
    'durationSeconds': durationSeconds,
  };

  MessageAttachment clone() => MessageAttachment.fromJson(toJson());
}

class ChatMessage {
  ChatMessage({
    required this.id,
    this.parentId,
    required this.role,
    this.content = '',
    this.reasoning = '',
    this.thinkingSignature = '',
    this.toolCallId,
    List<ToolCallInfo>? toolCalls,
    List<MessageAttachment>? attachments,
    this.error,
    this.providerId,
    this.model,
    Map<String, dynamic>? usage,
    int? createdAt,
    int? updatedAt,
  }) : toolCalls = toolCalls ?? <ToolCallInfo>[],
       attachments = attachments ?? <MessageAttachment>[],
       usage = usage,
       createdAt = createdAt ?? nowMs(),
       updatedAt = updatedAt ?? createdAt ?? nowMs();

  String id;
  String? parentId;
  String role; // user / assistant / tool
  String content;
  String reasoning;

  /// Claude 扩展思考块的签名（工具调用循环需要原样回传）。
  String thinkingSignature;
  String? toolCallId;
  List<ToolCallInfo> toolCalls;
  List<MessageAttachment> attachments;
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
    thinkingSignature: _str(j['thinkingSignature']),
    toolCallId: j['toolCallId'] is String ? j['toolCallId'] as String : null,
    toolCalls: (j['toolCalls'] is List)
        ? (j['toolCalls'] as List)
              .whereType<Map>()
              .map((e) => ToolCallInfo.fromJson(_map(e)))
              .toList()
        : <ToolCallInfo>[],
    attachments: (j['attachments'] is List)
        ? (j['attachments'] as List)
              .whereType<Map>()
              .map((e) => MessageAttachment.fromJson(_map(e)))
              .toList()
        : <MessageAttachment>[],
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
    'thinkingSignature': thinkingSignature,
    'toolCallId': toolCallId,
    'toolCalls': toolCalls.map((e) => e.toJson()).toList(),
    'attachments': attachments.map((e) => e.toJson()).toList(),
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
    this.reasoningEffort = '',
    this.temperature,
    this.topP,
    this.maxTokens,
    this.contextSummary = '',
    this.contextSummaryThrough,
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

  /// 思考深度：''（不指定，由模型默认）/ off / minimal / low / medium / high。
  String reasoningEffort;

  /// 生成参数（null 表示使用模型默认值）。
  double? temperature;
  double? topP;
  int? maxTokens;

  /// 上下文压缩摘要与摘要覆盖到的最后一条消息 id。
  String contextSummary;
  String? contextSummaryThrough;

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
    reasoningEffort: _str(j['reasoningEffort']),
    temperature: j['temperature'] is num ? (j['temperature'] as num).toDouble() : null,
    topP: j['topP'] is num ? (j['topP'] as num).toDouble() : null,
    maxTokens: j['maxTokens'] is num ? (j['maxTokens'] as num).toInt() : null,
    contextSummary: _str(j['contextSummary']),
    contextSummaryThrough: j['contextSummaryThrough'] is String
        ? j['contextSummaryThrough'] as String
        : null,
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
    'reasoningEffort': reasoningEffort,
    'temperature': temperature,
    'topP': topP,
    'maxTokens': maxTokens,
    'contextSummary': contextSummary,
    'contextSummaryThrough': contextSummaryThrough,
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
