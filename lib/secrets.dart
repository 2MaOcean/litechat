import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

/// 敏感信息存储：优先系统安全存储（Keychain / Keystore / libsecret），
/// 不可用时退回到应用数据目录下 0600 权限的本地文件。
class SecretStore {
  SecretStore(this.dir);

  final Directory dir;
  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(),
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  bool _fallback = false;
  Map<String, String>? _cache;

  static const String syncPasswordKey = 'sync_password';
  static const String webDavPasswordKey = 'webdav_password';
  static const String oneDriveTokensKey = 'onedrive_tokens';
  static const String lastSyncKey = 'last_sync_ms';
  static const String anySearchKey = 'anysearch_api_key';
  static const String openAiOAuthKey = 'openai_oauth_tokens';
  static const String claudeOAuthKey = 'claude_oauth_tokens';
  static const String imageApiKey = 'image_api_key';
  static const String syncBaselineKey = 'sync_baseline';

  File get _fallbackFile => File(p.join(dir.path, 'secrets.json'));

  Future<bool> get usingFallback async {
    if (_fallback) return true;
    try {
      await _storage.read(key: '__probe__');
      return false;
    } catch (_) {
      _fallback = true;
      return true;
    }
  }

  Future<Map<String, String>> _loadFallback() async {
    if (_cache != null) return _cache!;
    try {
      if (await _fallbackFile.exists()) {
        final decoded = jsonDecode(await _fallbackFile.readAsString());
        if (decoded is Map) {
          _cache = decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
          return _cache!;
        }
      }
    } catch (_) {}
    _cache = <String, String>{};
    return _cache!;
  }

  Future<void> _saveFallback() async {
    final file = _fallbackFile;
    await file.writeAsString(jsonEncode(_cache ?? {}), flush: true);
    try {
      await Process.run('chmod', ['600', file.path]);
    } catch (_) {}
  }

  Future<String?> read(String key) async {
    try {
      final value = await _storage.read(key: key);
      if (value != null) return value;
      if (_fallback) {
        return (await _loadFallback())[key];
      }
      return null;
    } catch (_) {
      _fallback = true;
      return (await _loadFallback())[key];
    }
  }

  Future<void> write(String key, String value) async {
    try {
      if (!_fallback) {
        await _storage.write(key: key, value: value);
        return;
      }
    } catch (_) {
      _fallback = true;
    }
    final map = await _loadFallback();
    map[key] = value;
    await _saveFallback();
  }

  Future<void> delete(String key) async {
    try {
      if (!_fallback) {
        await _storage.delete(key: key);
        return;
      }
    } catch (_) {
      _fallback = true;
    }
    final map = await _loadFallback();
    map.remove(key);
    await _saveFallback();
  }
}
