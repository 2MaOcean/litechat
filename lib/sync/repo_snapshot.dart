import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../data.dart';
import '../models.dart';
import 'key_entries.dart';

/// 一份同步快照：把 AppData 拆成一组「逻辑文件」，每个逻辑文件单独加密、
/// 单独存储，修改一个对话只会上传该对话对应的密文文件（git 式增量）。
///
/// 逻辑路径：
/// - settings.json
/// - personas.json
/// - memory.json
/// - files.json（工作区元数据）
/// - workspace/<路径>（工作区每个文件的正文，文本或二进制）
/// - tombstones.json
/// - conversations/<id>.json
/// - key.json（可同步的 API Key 条目，随 syncIncludeKeys 开关）
class SyncSnapshot {
  SyncSnapshot(this.files);

  /// 逻辑路径 → 明文字节。
  final Map<String, Uint8List> files;

  static String sha256Hex(Uint8List bytes) =>
      sha256.convert(bytes).toString();

  Map<String, String> get hashes => {
    for (final e in files.entries) e.key: sha256Hex(e.value),
  };
}

/// 构建同步快照。`keyEntries` 为 null 时表示同步包不包含 API Key。
Future<SyncSnapshot> buildSyncSnapshot(
  AppData data, {
  PortableKeyEntries? keyEntries,
}) async {
  final files = <String, Uint8List>{};
  void putJson(String path, Object? json) {
    files[path] = Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(json)),
    );
  }

  putJson('settings.json', data.settings.toJson());
  putJson(
    'personas.json',
    {'items': data.personas.map((e) => e.toJson()).toList()},
  );
  putJson('memory.json', {'items': data.memories.map((e) => e.toJson()).toList()});
  putJson('files.json', {
    'items': data.files
        .map(
          (f) => {
            'path': f.path,
            'updatedAt': f.updatedAt,
            'mime': f.mime,
            'size': f.size,
            'isBinary': f.isBinary,
          },
        )
        .toList(),
    'folders': data.folders,
  });
  for (final f in data.files) {
    final bytes = f.isBinary
        ? base64Decode(f.dataBase64)
        : Uint8List.fromList(utf8.encode(f.content));
    files['workspace/${f.path}'] = bytes;
  }
  putJson('tombstones.json', data.tombstones.toJson());
  for (final c in data.conversations) {
    putJson('conversations/${c.id}.json', c.toJson());
  }
  if (keyEntries != null) {
    putJson('key.json', keyEntries.toJson());
  }
  return SyncSnapshot(files);
}

/// 用快照 + 正文对象还原 AppData。`readFile` 按逻辑路径返回明文字节。
Future<AppData> decodeSyncSnapshot(
  SyncSnapshot snapshot,
  Future<Uint8List?> Function(String path) readObject,
) async {
  Map<String, dynamic>? json(String path) {
    final bytes = snapshot.files[path];
    if (bytes == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    return null;
  }

  final data = AppData.empty();
  final settings = json('settings.json');
  if (settings != null) data.settings = AppSettings.fromJson(settings);
  final personas = json('personas.json');
  if (personas != null && personas['items'] is List) {
    data.personas = (personas['items'] as List)
        .whereType<Map>()
        .map((e) => Persona.fromJson(e.map((k, v) => MapEntry(k.toString(), v))))
        .toList();
  }
  final memory = json('memory.json');
  if (memory != null && memory['items'] is List) {
    data.memories = (memory['items'] as List)
        .whereType<Map>()
        .map(
          (e) => MemoryItem.fromJson(
            e.map((k, v) => MapEntry(k.toString(), v)),
          ),
        )
        .toList();
  }
  final meta = json('files.json');
  if (meta != null && meta['items'] is List) {
    for (final raw in meta['items'] as List) {
      if (raw is! Map) continue;
      final entry = raw.map((k, v) => MapEntry(k.toString(), v));
      final path = entry['path']?.toString() ?? '';
      if (path.isEmpty) continue;
      final updatedAt = (entry['updatedAt'] as num?)?.toInt() ?? 0;
      final mime = entry['mime']?.toString() ?? '';
      final mimeText = entry['mime']?.toString() ?? '';
      final isBinary = entry['isBinary'] == true ||
          (entry['isBinary'] == null &&
              mimeText.isNotEmpty &&
              !mimeText.startsWith('text/'));
      final obj = await readObject('workspace/$path');
      if (obj == null) continue;
      data.files.add(
        WorkspaceFile(
          path: path,
          content: isBinary ? '' : utf8.decode(obj, allowMalformed: true),
          updatedAt: updatedAt,
          dataBase64: isBinary ? base64Encode(obj) : '',
          mime: mime,
        ),
      );
    }
  }
  if (meta != null && meta['folders'] is List) {
    data.folders = (meta['folders'] as List)
        .whereType<String>()
        .map(AppData.normalizePath)
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
  }
  final tombstones = json('tombstones.json');
  if (tombstones != null) data.tombstones = Tombstones.fromJson(tombstones);
  for (final path in snapshot.files.keys) {
    if (!path.startsWith('conversations/') || !path.endsWith('.json')) continue;
    final j = json(path);
    if (j != null) data.conversations.add(Conversation.fromJson(j));
  }
  for (final c in data.conversations) {
    c.ensureValidLeaf();
  }
  return data;
}

PortableKeyEntries? portableKeysFromSnapshot(SyncSnapshot snapshot) {
  final bytes = snapshot.files['key.json'];
  if (bytes == null) return null;
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is Map) {
      return PortableKeyEntries.fromJson(
        decoded.map((k, v) => MapEntry(k.toString(), v)),
      );
    }
  } catch (_) {}
  return null;
}
