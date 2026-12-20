import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// 应用的全部可同步数据。
class AppData {
  AppData({
    AppSettings? settings,
    List<Persona>? personas,
    List<MemoryItem>? memories,
    List<Conversation>? conversations,
    List<WorkspaceFile>? files,
    List<String>? folders,
    Tombstones? tombstones,
    this.deviceId = '',
  }) : settings = settings ?? AppSettings(),
       personas = personas ?? <Persona>[],
       memories = memories ?? <MemoryItem>[],
       conversations = conversations ?? <Conversation>[],
       files = files ?? <WorkspaceFile>[],
       folders = folders ?? <String>[],
       tombstones = tombstones ?? Tombstones();

  AppSettings settings;
  List<Persona> personas;
  List<MemoryItem> memories;
  List<Conversation> conversations;
  List<WorkspaceFile> files;

  /// 工作区中的空目录（文件的上级目录可以从文件路径推导出来）。
  List<String> folders;
  Tombstones tombstones;
  String deviceId;

  factory AppData.empty() => AppData();

  Persona? personaById(String? id) {
    if (id == null) return null;
    for (final p in personas) {
      if (p.id == id) return p;
    }
    return null;
  }

  Provider? providerById(String? id) {
    if (id == null) return null;
    for (final p in settings.providers) {
      if (p.id == id) return p;
    }
    return null;
  }

  Provider? get activeProvider {
    final active = providerById(settings.activeProviderId);
    if (active != null) return active;
    return settings.providers.isEmpty ? null : settings.providers.first;
  }

  Conversation? conversationById(String? id) {
    if (id == null) return null;
    for (final c in conversations) {
      if (c.id == id) return c;
    }
    return null;
  }

  WorkspaceFile? fileByPath(String path) {
    final norm = normalizePath(path);
    for (final f in files) {
      if (f.path == norm) return f;
    }
    return null;
  }

  /// 工作区中的所有目录：显式保存的空目录 + 文件路径隐含的上级目录。
  List<String> allFolderPaths() {
    final set = <String>{...folders};
    for (final f in files) {
      final parts = f.path.split('/');
      for (var i = 1; i < parts.length; i++) {
        final dir = parts.sublist(0, i).join('/');
        if (dir.isNotEmpty) set.add(dir);
      }
    }
    set.removeWhere((e) => e.isEmpty);
    final list = set.toList()..sort();
    return list;
  }

  /// 用于判断两个数据是否一致的稳定表示（不含设备 ID 与设置中的更新时间）。
  Map<String, dynamic> toJsonForCompare() {
    List<T> sorted<T>(Iterable<T> items, String Function(T) key) {
      final list = [...items]..sort((a, b) => key(a).compareTo(key(b)));
      return list;
    }

    final convs = sorted(conversations, (e) => e.id).map((c) {
      final json = c.toJson();
      if (json['messages'] is List) {
        final msgs = [...(json['messages'] as List)]
          ..sort((a, b) => ((a as Map)['id'] as String)
              .compareTo((b as Map)['id'] as String));
        json['messages'] = msgs;
      }
      return json;
    }).toList();
    final personaJsons = sorted(personas, (e) => e.id)
        .map((e) => e.toJson())
        .toList();
    final memoryJsons = sorted(memories, (e) => e.id)
        .map((e) => e.toJson())
        .toList();
    final fileJsons = sorted(files, (e) => e.path)
        .map((e) => e.toJson())
        .toList();
    final providerJsons = sorted(
      settings.providers,
      (e) => e.id,
    ).map((e) => e.toJson()).toList();
    return {
      'settings': {...settings.toJsonForCompare(), 'providers': providerJsons},
      'personas': personaJsons,
      'memories': memoryJsons,
      'files': fileJsons,
      'folders': [...folders]..sort(),
      'tombstones': tombstones.toJson(),
      'conversations': convs,
    };
  }

  static String normalizePath(String path) {
    var s = path.replaceAll('\\', '/').trim();
    while (s.startsWith('./')) {
      s = s.substring(2);
    }
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    final parts = <String>[];
    for (final part in s.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(part);
    }
    return parts.join('/');
  }
}

/// 一个设备上的本地存储：数据目录中的多个 JSON 文件。
class LocalStore {
  LocalStore(this.dir);

  final Directory dir;

  static Future<LocalStore> open() async {
    final support = await getApplicationSupportDirectory();
    final d = Directory(p.join(support.path, 'litechat'));
    await d.create(recursive: true);
    return LocalStore(d);
  }

  File _file(String name) => File(p.join(dir.path, name));

  Future<Map<String, dynamic>?> _read(String name) async {
    final f = _file(name);
    if (!await f.exists()) return null;
    try {
      final text = await f.readAsString();
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {
      // 文件损坏时保留备份，避免静默覆盖用户数据
      try {
        await f.copy('${f.path}.broken');
      } catch (_) {}
    }
    return null;
  }

  Future<void> _writeAtomic(String name, String content) async {
    final target = _file(name);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(target.path);
  }

  Future<AppData> load() async {
    final data = AppData.empty();
    final settingsJson = await _read('settings.json');
    if (settingsJson != null) {
      data.settings = AppSettings.fromJson(settingsJson);
    }
    final deviceJson = await _read('device.json');
    data.deviceId =
        (deviceJson?['deviceId'] as String?) ??
        'dev-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final personasJson = await _read('personas.json');
    if (personasJson != null && personasJson['items'] is List) {
      data.personas = (personasJson['items'] as List)
          .whereType<Map>()
          .map((e) => Persona.fromJson(e.map((k, v) => MapEntry(k.toString(), v))))
          .toList();
    }
    final memoryJson = await _read('memory.json');
    if (memoryJson != null && memoryJson['items'] is List) {
      data.memories = (memoryJson['items'] as List)
          .whereType<Map>()
          .map(
            (e) => MemoryItem.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)),
            ),
          )
          .toList();
    }
    final filesJson = await _read('files.json');
    if (filesJson != null && filesJson['items'] is List) {
      data.files = (filesJson['items'] as List)
          .whereType<Map>()
          .map(
            (e) => WorkspaceFile.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)),
            ),
          )
          .toList();
    }
    if (filesJson != null && filesJson['folders'] is List) {
      data.folders = (filesJson['folders'] as List)
          .whereType<String>()
          .map(AppData.normalizePath)
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();
    }
    final tombs = await _read('tombstones.json');
    if (tombs != null) data.tombstones = Tombstones.fromJson(tombs);

    final convDir = Directory(p.join(dir.path, 'conversations'));
    await convDir.create(recursive: true);
    final convFiles = convDir.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.json'),
    );
    for (final f in convFiles) {
      try {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map) {
          final conv = Conversation.fromJson(
            decoded.map((k, v) => MapEntry(k.toString(), v)),
          );
          data.conversations.add(conv);
        }
      } catch (_) {
        try {
          await f.copy('${f.path}.broken');
        } catch (_) {}
      }
    }
    for (final c in data.conversations) {
      c.ensureValidLeaf();
    }
    // 清理已被删除标记覆盖的会话（例如另一设备删除后遗留的文件）
    data.conversations.removeWhere(
      (c) => data.tombstones.isDeleted('conversations', c.id, c.updatedAt),
    );
    return data;
  }

  Future<void> saveMeta(AppData data) async {
    await _writeAtomic('settings.json', jsonEncode(data.settings.toJson()));
    await _writeAtomic(
      'personas.json',
      jsonEncode({'items': data.personas.map((e) => e.toJson()).toList()}),
    );
    await _writeAtomic(
      'memory.json',
      jsonEncode({'items': data.memories.map((e) => e.toJson()).toList()}),
    );
    await _writeAtomic(
      'files.json',
      jsonEncode({
        'items': data.files.map((e) => e.toJson()).toList(),
        'folders': data.folders,
      }),
    );
    await _writeAtomic('tombstones.json', jsonEncode(data.tombstones.toJson()));
    await _writeAtomic('device.json', jsonEncode({'deviceId': data.deviceId}));
  }

  Future<void> saveConversation(Conversation conv) async {
    final convDir = Directory(p.join(dir.path, 'conversations'));
    await convDir.create(recursive: true);
    final target = File(p.join(convDir.path, '${conv.id}.json'));
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(jsonEncode(conv.toJson()), flush: true);
    await tmp.rename(target.path);
  }

  Future<void> deleteConversationFile(String id) async {
    final f = File(p.join(dir.path, 'conversations', '$id.json'));
    if (await f.exists()) await f.delete();
  }

  Future<void> saveAll(AppData data) async {
    await saveMeta(data);
    final wanted = data.conversations.map((c) => '${c.id}.json').toSet();
    final convDir = Directory(p.join(dir.path, 'conversations'));
    await convDir.create(recursive: true);
    for (final entity in convDir.listSync()) {
      if (entity is File && entity.path.endsWith('.json')) {
        final name = p.basename(entity.path);
        if (!wanted.contains(name)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
    for (final c in data.conversations) {
      await saveConversation(c);
    }
  }

  Future<void> saveMemory(List<MemoryItem> memories) async {
    await _writeAtomic(
      'memory.json',
      jsonEncode({'items': memories.map((e) => e.toJson()).toList()}),
    );
  }

  Future<void> saveFiles(
    List<WorkspaceFile> files, [
    List<String> folders = const <String>[],
  ]) async {
    await _writeAtomic(
      'files.json',
      jsonEncode({
        'items': files.map((e) => e.toJson()).toList(),
        'folders': folders,
      }),
    );
  }

  Future<void> savePersonas(List<Persona> personas) async {
    await _writeAtomic(
      'personas.json',
      jsonEncode({'items': personas.map((e) => e.toJson()).toList()}),
    );
  }

  Future<void> saveTombstones(Tombstones tombstones) async {
    await _writeAtomic('tombstones.json', jsonEncode(tombstones.toJson()));
  }
}
