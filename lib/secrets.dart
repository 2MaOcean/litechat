import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

/// 敏感信息存储：全部集中保存在应用数据目录下的 `key.json`（0600 权限）。
///
/// 结构：
/// ```json
/// {
///   "version": 1,
///   "keys": { "sync_password": "...", "anysearch_api_key": "..." }
/// }
/// ```
/// 旧版本把这些键放在系统安全存储（Keychain / Keystore / libsecret）与
/// `secrets.json` 中；首次读取时会尽量迁移到 `key.json` 并清理旧项。
/// 注意：key.json 是明文文件，依赖系统对应用私有目录的保护。
class SecretStore {
  SecretStore(this.dir);

  final Directory dir;
  Map<String, String>? _cache;
  Map<String, int> _meta = <String, int>{};
  Map<String, int> _removed = <String, int>{};
  Future<void>? _loading;
  FlutterSecureStorage? _secureStorage;
  bool _secureUnavailable = false;

  static const String syncPasswordKey = 'sync_password';
  static const String webDavPasswordKey = 'webdav_password';
  static const String oneDriveTokensKey = 'onedrive_tokens';
  static const String lastSyncKey = 'last_sync_ms';
  static const String anySearchKey = 'anysearch_api_key';
  static const String openAiOAuthKey = 'openai_oauth_tokens';
  static const String claudeOAuthKey = 'claude_oauth_tokens';
  static const String imageApiKey = 'image_api_key';
  static const String syncBaselineKey = 'sync_baseline';
  static const String syncManifestKey = 'sync_manifest';

  /// 各服务商 API Key 在 key.json 中的键名前缀，后接服务商 id。
  static const String providerKeyPrefix = 'provider_api_key:';
  static String providerKey(String id) => '$providerKeyPrefix$id';

  File get keyFile => File(p.join(dir.path, 'key.json'));

  /// 旧版本的本地明文备份（仅用于迁移）。
  File get _legacyFile => File(p.join(dir.path, 'secrets.json'));

  /// 为了兼容旧测试：始终使用 key.json。
  Future<bool> get usingFallback async => true;

  Future<Map<String, String>> _keys() async {
    if (_cache != null) return _cache!;
    _loading ??= _load();
    await _loading;
    return _cache!;
  }

  Future<void> _load() async {
    final map = <String, String>{};
    try {
      if (await keyFile.exists()) {
        final decoded = jsonDecode(await keyFile.readAsString());
        final keys = decoded is Map ? decoded['keys'] : decoded;
        if (keys is Map) {
          keys.forEach((k, v) {
            if (v != null) map[k.toString()] = v.toString();
          });
        }
        if (decoded is Map && decoded['meta'] is Map) {
          (decoded['meta'] as Map).forEach((k, v) {
            if (v is num) _meta[k.toString()] = v.toInt();
          });
        }
        if (decoded is Map && decoded['removed'] is Map) {
          (decoded['removed'] as Map).forEach((k, v) {
            if (v is num) _removed[k.toString()] = v.toInt();
          });
        }
      }
    } catch (_) {
      // key.json 损坏时保留原文件，避免覆盖用户密钥；本次以空表继续。
    }
    _cache = map;
    // 尝试迁移旧的 secrets.json（一次性）。
    if (map.isEmpty) {
      await _migrateLegacyFile(map);
    }
    _cache = map;
  }

  Future<void> _migrateLegacyFile(Map<String, String> into) async {
    try {
      if (!await _legacyFile.exists()) return;
      final decoded = jsonDecode(await _legacyFile.readAsString());
      if (decoded is! Map) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      decoded.forEach((k, v) {
        if (v != null) {
          into[k.toString()] = v.toString();
          _meta[k.toString()] = now;
        }
      });
      await _saveKeys(into);
      try {
        await _legacyFile.rename('${_legacyFile.path}.migrated');
      } catch (_) {}
    } catch (_) {}
  }

  FlutterSecureStorage? get _storage {
    if (_secureUnavailable) return null;
    try {
      _secureStorage ??= const FlutterSecureStorage(
        aOptions: AndroidOptions(),
        mOptions: MacOsOptions(usesDataProtectionKeychain: false),
      );
      return _secureStorage;
    } catch (_) {
      _secureUnavailable = true;
      return null;
    }
  }

  Future<String?> _readSecure(String key) async {
    final s = _storage;
    if (s == null) return null;
    try {
      return await s.read(key: key);
    } catch (_) {
      _secureUnavailable = true;
      return null;
    }
  }

  Future<void> _deleteSecure(String key) async {
    final s = _storage;
    if (s == null) return;
    try {
      await s.delete(key: key);
    } catch (_) {
      _secureUnavailable = true;
    }
  }

  Future<void> _saveKeys(Map<String, String> keys) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final content = jsonEncode({
      'version': 1,
      'app': 'LiteChat',
      'updatedAt': now,
      'keys': keys,
      'meta': _meta,
      'removed': _removed,
    });
    final tmp = File('${keyFile.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(keyFile.path);
    try {
      await Process.run('chmod', ['600', keyFile.path]);
    } catch (_) {}
  }

  Future<String?> read(String key) async {
    final keys = await _keys();
    final value = keys[key];
    if (value != null) return value;
    // 兼容旧版本：从系统安全存储迁移到 key.json，并删除旧项。
    final legacy = await _readSecure(key);
    if (legacy != null) {
      keys[key] = legacy;
      _meta[key] = DateTime.now().millisecondsSinceEpoch;
      _removed.remove(key);
      await _saveKeys(keys);
      await _deleteSecure(key);
      return legacy;
    }
    return null;
  }

  Future<void> write(String key, String value) async {
    final keys = await _keys();
    keys[key] = value;
    _meta[key] = DateTime.now().millisecondsSinceEpoch;
    _removed.remove(key);
    await _saveKeys(keys);
    // 删除系统安全存储中的旧副本，避免两处不一致。
    await _deleteSecure(key);
  }

  Future<void> delete(String key) async {
    final keys = await _keys();
    final existed = keys.remove(key) != null;
    if (existed || _meta.containsKey(key)) {
      _meta.remove(key);
      _removed[key] = DateTime.now().millisecondsSinceEpoch;
    }
    await _saveKeys(keys);
    await _deleteSecure(key);
  }

  /// 每个 key 的最近修改时间（毫秒）。
  Future<Map<String, int>> keyMeta() async {
    await _keys();
    return Map<String, int>.from(_meta);
  }

  /// 已删除 key 的删除时间（毫秒）。
  Future<Map<String, int>> removedMeta() async {
    await _keys();
    return Map<String, int>.from(_removed);
  }

  /// 直接应用一组 key 修改（用于同步合并），不改变文件级更新时间以外的语义。
  Future<void> applyEntries({
    required Map<String, String> set,
    required Map<String, int> setAt,
    required Map<String, int> removeAt,
  }) async {
    final keys = await _keys();
    set.forEach((key, value) {
      final at = setAt[key] ?? 0;
      final current = _meta[key] ?? 0;
      final removedAt = _removed[key] ?? 0;
      if (at >= current && at >= removedAt) {
        keys[key] = value;
        _meta[key] = at;
        _removed.remove(key);
      }
    });
    removeAt.forEach((key, at) {
      final current = _meta[key] ?? 0;
      final removedAt = _removed[key] ?? 0;
      if (at >= current && at >= removedAt) {
        keys.remove(key);
        _meta.remove(key);
        _removed[key] = at;
      }
    });
    await _saveKeys(keys);
  }

  /// 可跨设备同步的 key 名（不含同步密码 / 网盘密码 / 登录令牌）。
  static bool isPortableKey(String key) =>
      key.startsWith(providerKeyPrefix) ||
      key == anySearchKey ||
      key == imageApiKey;

  /// 导出可同步的 key 条目（供版本库的 key.json 使用）。
  Future<Map<String, dynamic>> exportPortable() async {
    final keys = await _keys();
    final outKeys = <String, String>{};
    final outMeta = <String, int>{};
    final outRemoved = <String, int>{};
    keys.forEach((k, v) {
      if (isPortableKey(k)) {
        outKeys[k] = v;
        // 老数据没有时间戳时用 1（仍大于 0）保证条目不会在合并时被忽略。
        outMeta[k] = _meta[k] ?? 1;
      }
    });
    _removed.forEach((k, v) {
      if (isPortableKey(k)) outRemoved[k] = v;
    });
    return {
      'version': 1,
      'keys': outKeys,
      'meta': outMeta,
      'removed': outRemoved,
    };
  }

  /// 导出所有键与值（包含密钥，仅用于备份 / 测试；不要外发）。
  Future<Map<String, String>> exportAll() async =>
      Map<String, String>.from(await _keys());

  /// 列出所有键名（不返回内容）。
  Future<List<String>> listKeys() async => (await _keys()).keys.toList();

  /// 清空全部密钥（危险操作，需要用户确认）。
  Future<void> clearAll() async {
    _cache = <String, String>{};
    _meta = <String, int>{};
    _removed = <String, int>{};
    await _saveKeys(_cache!);
  }
}
