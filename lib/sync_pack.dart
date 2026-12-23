import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';

import 'data.dart';
import 'models.dart';

class SyncPackException implements Exception {
  SyncPackException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 同步包：ZIP（多个 JSON 文件）整体再做 AES-256-GCM + PBKDF2 加密。
///
/// 文件布局：
///   [0..3]   "LCPK"
///   [4]      格式版本（当前 1）
///   [5..20]  盐（16 字节）
///   [21..32] 随机数（12 字节）
///   [33..]   密文 + 16 字节 MAC
///
/// ZIP 内：
///   manifest.json
///   settings.json
///   personas.json
///   memory.json
///   files.json
///   tombstones.json
///   conversations/<id>.json（每个对话一个文件）
class SyncPack {
  static const int formatVersion = 1;
  static const int kdfIterations = 100000;
  static const List<int> magic = [0x4c, 0x43, 0x50, 0x4b]; // LCPK
  static const String fileExtension = 'lcpk';

  static Future<Uint8List> encode(
    AppData data,
    String password, {
    bool includeApiKeys = true,
  }) async {
    if (password.isEmpty) {
      throw SyncPackException('同步密码不能为空');
    }
    final zipBytes = buildZip(data, includeApiKeys: includeApiKeys);
    return _encrypt(zipBytes, password);
  }

  static Future<AppData> decode(Uint8List bytes, String password) async {
    final zipBytes = await _decrypt(bytes, password);
    return parseZip(zipBytes);
  }

  /// 不需要密码，用于快速判断一个文件是否是同步包（只看魔数）。
  static bool looksLikePack(Uint8List bytes) {
    if (bytes.length < 34) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[i] != magic[i]) return false;
    }
    return true;
  }

  /// 明文 ZIP（多 JSON 文件）——用于查看或手动导入未经加密的备份。
  static Uint8List buildZip(AppData data, {bool includeApiKeys = true}) {
    final archive = Archive();
    void addJson(String name, Object? json) {
      final f = ArchiveFile.bytes(
        name,
        utf8.encode(const JsonEncoder.withIndent('  ').convert(json)),
      );
      f.compression = CompressionType.deflate;
      archive.add(f);
    }

    final settings = data.settings.toJson();
    if (settings['providers'] is List) {
      // Provider.toJson 不再包含 API Key（统一存 key.json）；手动导出的
      // .lcpk / ZIP 仍按 includeApiKeys 决定是否把内存中的 Key 写进去。
      for (final p in settings['providers'] as List) {
        if (p is Map) {
          final id = p['id']?.toString() ?? '';
          final match = data.settings.providers.where((e) => e.id == id);
          p['apiKey'] = includeApiKeys && match.isNotEmpty
              ? match.first.apiKey
              : '';
        }
      }
    }

    addJson('manifest.json', {
      'format': 'litechat-sync',
      'version': formatVersion,
      'app': 'LiteChat',
      'createdAt': nowMs(),
      'deviceId': data.deviceId,
      'counts': {
        'conversations': data.conversations.length,
        'messages': data.conversations.fold<int>(
          0,
          (sum, c) => sum + c.messages.length,
        ),
        'personas': data.personas.length,
        'memories': data.memories.length,
        'files': data.files.length,
      },
      'includesApiKeys': includeApiKeys,
    });
    addJson('settings.json', settings);
    addJson('personas.json', {
      'items': data.personas.map((e) => e.toJson()).toList(),
    });
    addJson('memory.json', {
      'items': data.memories.map((e) => e.toJson()).toList(),
    });
    addJson('files.json', {
      'items': data.files.map((e) => e.toJson()).toList(),
      'folders': data.folders,
    });
    addJson('tombstones.json', data.tombstones.toJson());
    for (final c in data.conversations) {
      addJson('conversations/${c.id}.json', c.toJson());
    }
    return ZipEncoder().encodeBytes(archive);
  }

  static AppData parseZip(Uint8List zipBytes) {
    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(zipBytes);
    } catch (e) {
      throw SyncPackException('不是有效的同步包（ZIP 解析失败）');
    }
    Map<String, dynamic>? readJson(String name) {
      final file = archive.find(name);
      if (file == null) return null;
      try {
        final decoded = jsonDecode(utf8.decode(file.content));
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {
        throw SyncPackException('同步包中的 $name 已损坏');
      }
      return null;
    }

    final manifest = readJson('manifest.json');
    if (manifest == null || manifest['format'] != 'litechat-sync') {
      throw SyncPackException('不是 LiteChat 同步包');
    }
    final version = manifest['version'];
    if (version is int && version > formatVersion) {
      throw SyncPackException('同步包来自更高版本的 LiteChat（v$version）');
    }

    final data = AppData.empty();
    data.deviceId = (manifest['deviceId'] as String?) ?? '';
    final settings = readJson('settings.json');
    if (settings != null) data.settings = AppSettings.fromJson(settings);
    final personas = readJson('personas.json');
    if (personas != null && personas['items'] is List) {
      data.personas = (personas['items'] as List)
          .whereType<Map>()
          .map((e) => Persona.fromJson(e.map((k, v) => MapEntry(k.toString(), v))))
          .toList();
    }
    final memory = readJson('memory.json');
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
    final files = readJson('files.json');
    if (files != null && files['items'] is List) {
      data.files = (files['items'] as List)
          .whereType<Map>()
          .map(
            (e) => WorkspaceFile.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)),
            ),
          )
          .toList();
    }
    if (files != null && files['folders'] is List) {
      data.folders = (files['folders'] as List)
          .whereType<String>()
          .map(AppData.normalizePath)
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();
    }
    final tombstones = readJson('tombstones.json');
    if (tombstones != null) data.tombstones = Tombstones.fromJson(tombstones);
    for (final name in archive.files.map((f) => f.name)) {
      if (name.startsWith('conversations/') && name.endsWith('.json')) {
        final j = readJson(name);
        if (j != null) data.conversations.add(Conversation.fromJson(j));
      }
    }
    for (final c in data.conversations) {
      c.ensureValidLeaf();
    }
    return data;
  }

  static Future<Uint8List> _encrypt(Uint8List plain, String password) async {
    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = await _deriveKey(password, salt);
    final aes = AesGcm.with256bits();
    final header = <int>[...magic, formatVersion, ...salt, ...nonce];
    final box = await aes.encrypt(
      plain,
      secretKey: key,
      nonce: nonce,
      aad: header,
    );
    final out = BytesBuilder(copy: false)
      ..add(header)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return out.toBytes();
  }

  static Future<Uint8List> _decrypt(Uint8List bytes, String password) async {
    if (password.isEmpty) throw SyncPackException('请输入同步密码');
    if (bytes.length < 4 + 1 + 16 + 12 + 16 || !looksLikePack(bytes)) {
      throw SyncPackException('不是有效的 LiteChat 同步包');
    }
    final version = bytes[4];
    if (version > formatVersion) {
      throw SyncPackException('同步包来自更高版本的 LiteChat');
    }
    final salt = bytes.sublist(5, 21);
    final nonce = bytes.sublist(21, 33);
    final body = bytes.sublist(33);
    final cipher = body.sublist(0, body.length - 16);
    final mac = body.sublist(body.length - 16);
    final header = bytes.sublist(0, 33);
    final key = await _deriveKey(password, salt);
    final aes = AesGcm.with256bits();
    try {
      final clear = await aes.decrypt(
        SecretBox(cipher, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: header,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw SyncPackException('同步密码错误或文件已损坏');
    } catch (e) {
      throw SyncPackException('同步密码错误或文件已损坏');
    }
  }

  static Future<SecretKey> _deriveKey(String password, List<int> salt) async {
    final pbkdf2 = Pbkdf2.hmacSha256(
      iterations: kdfIterations,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(password: password, nonce: salt);
  }

  static List<int> _randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }
}
