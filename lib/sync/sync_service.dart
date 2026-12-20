import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../data.dart';
import '../merge.dart';
import '../models.dart';
import '../secrets.dart';
import '../sync_pack.dart';
import 'onedrive_auth.dart';
import 'remote.dart';

class SyncResult {
  SyncResult({
    required this.uploaded,
    required this.downloaded,
    required this.merged,
    this.remoteWasMissing = false,
  });

  final bool uploaded;
  final bool downloaded;
  final bool merged;
  final bool remoteWasMissing;

  String describe() {
    if (remoteWasMissing && uploaded) return '云端没有同步包，已上传本地数据';
    if (!downloaded && !uploaded) return '本地已是最新，无需更新';
    if (downloaded && !uploaded) return '已从云端下载并合并最新数据';
    if (downloaded && uploaded) return '已下载云端数据，合并后上传了本地新改动';
    return '已上传本地改动';
  }
}

class SyncLog {
  SyncLog(this.at, this.message, {this.ok = true, this.backend = ''});
  final int at;
  final String message;
  final bool ok;
  final String backend;
  String get timeLabel {
    final d = DateTime.fromMillisecondsSinceEpoch(at);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.month}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }
}

class SyncException implements Exception {
  SyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 双向同步：下载云端包 → 解密 → 按 updatedAt / 删除标记合并 → 上传合并结果。
class SyncService {
  SyncService({
    required this.loadLocal,
    required this.saveLocal,
    required this.secrets,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final Future<AppData> Function() loadLocal;
  final Future<void> Function(AppData data) saveLocal;
  final SecretStore secrets;
  final http.Client _client;

  /// 最近一次同步日志（会话内）。
  final List<SyncLog> logs = [];

  void _log(String message, {bool ok = true, String backend = ''}) {
    logs.insert(0, SyncLog(nowMs(), message, ok: ok, backend: backend));
    if (logs.length > 30) logs.removeRange(30, logs.length);
  }

  Future<String?> getSyncPassword() async {
    final existing = await secrets.read(SecretStore.syncPasswordKey);
    if (existing != null && existing.isNotEmpty) return existing;
    return null;
  }

  Future<void> saveSyncPassword(String password, {required bool remember}) async {
    if (remember) {
      await secrets.write(SecretStore.syncPasswordKey, password);
    } else {
      await secrets.delete(SecretStore.syncPasswordKey);
    }
  }

  Future<WebDavBackend> webDavBackend(AppSettings settings) async {
    final password = await secrets.read(SecretStore.webDavPasswordKey) ?? '';
    if (settings.webDavUrl.trim().isEmpty) {
      throw SyncException('请先在同步设置中填写 WebDAV 地址');
    }
    return WebDavBackend(
      url: settings.webDavUrl,
      username: settings.webDavUser,
      password: password,
      fileName: settings.webDavFileName.isEmpty
          ? 'litechat-sync.lcpk'
          : settings.webDavFileName,
      client: _client,
    );
  }

  Future<Map<String, dynamic>?> readOneDriveTokens() async {
    final raw = await secrets.read(SecretStore.oneDriveTokensKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    return null;
  }

  Future<OneDriveBackend> oneDriveBackend(AppSettings settings) async {
    final clientId = effectiveOneDriveClientId(settings.oneDriveClientId);
    if (clientId.isEmpty) {
      throw SyncException('尚未配置 OneDrive 应用（客户端）ID');
    }
    final raw = await readOneDriveTokens();
    if (raw == null) {
      throw SyncException('尚未登录 OneDrive 账号');
    }
    var tokens = OneDriveTokens.fromJson(raw);
    final auth = OneDriveAuth(client: _client);
    return OneDriveBackend(
      clientId: clientId,
      tenant: effectiveOneDriveTenant(settings.oneDriveTenant),
      fileName: settings.webDavFileName.isEmpty
          ? 'litechat-sync.lcpk'
          : settings.webDavFileName,
      client: _client,
      getAccessToken: () async {
        if (tokens.accessToken.isNotEmpty &&
            tokens.expiresAt - 60000 > DateTime.now().millisecondsSinceEpoch) {
          return tokens.accessToken;
        }
        if (tokens.refreshToken.isEmpty) {
          throw SyncException('OneDrive 登录已过期，请重新登录');
        }
        tokens = await auth.refresh(
          clientId: clientId,
          tenant: effectiveOneDriveTenant(settings.oneDriveTenant),
          refreshToken: tokens.refreshToken,
        );
        await secrets.write(
          SecretStore.oneDriveTokensKey,
          jsonEncode(tokens.toJson()),
        );
        return tokens.accessToken;
      },
      onRefreshToken: (refresh) async {
        tokens = OneDriveTokens(
          accessToken: tokens.accessToken,
          refreshToken: refresh,
          expiresAt: tokens.expiresAt,
        );
        await secrets.write(
          SecretStore.oneDriveTokensKey,
          jsonEncode(tokens.toJson()),
        );
      },
    );
  }

  /// 完整双向同步。
  Future<SyncResult> sync(
    String password, {
    String backend = '',
    bool includeApiKeys = true,
  }) async {
    if (password.isEmpty) throw SyncException('请输入同步密码');
    final local = await loadLocal();
    final settings = local.settings;
    final useOneDrive = (backend.isEmpty ? settings.syncBackend : backend) == 'onedrive';
    final remote = useOneDrive
        ? await oneDriveBackend(settings)
        : await webDavBackend(settings);
    final label = backend.isEmpty ? settings.syncBackend : backend;
    try {
      Uint8List? remoteBytes = await remote.download();
      AppData? remoteData;
      if (remoteBytes != null && remoteBytes.isNotEmpty) {
        if (!SyncPack.looksLikePack(remoteBytes)) {
          throw SyncException('云端文件不是 LiteChat 同步包');
        }
        remoteData = await SyncPack.decode(remoteBytes, password);
      }
      final merged = remoteData == null
          ? local
          : MergeEngine.merge(local, remoteData);
      // 合并结果比云端多了内容（本地有改动）或云端为空时才上传；
      // 每次加密都会使用新随机数，因此不能比较密文字节判断是否有变化。
      final changed = remoteData == null || !_dataEquivalent(merged, remoteData);
      var uploaded = false;
      if (changed) {
        final mergedBytes = await SyncPack.encode(
          merged,
          password,
          includeApiKeys: includeApiKeys,
        );
        await remote.upload(mergedBytes);
        uploaded = true;
      }
      await saveLocal(merged);
      await secrets.write(SecretStore.lastSyncKey, '${nowMs()}');
      final result = SyncResult(
        uploaded: uploaded,
        downloaded: remoteData != null,
        merged: remoteData != null,
        remoteWasMissing: remoteBinaryMissing(remoteBytes),
      );
      _log(result.describe(), backend: label);
      return result;
    } catch (e) {
      final message = e is SyncException || e is SyncPackException
          ? e.toString()
          : e is RemoteSyncException
          ? e.toString()
          : '同步失败：$e';
      _log(message, ok: false, backend: label);
      if (e is SyncException) rethrow;
      if (e is SyncPackException) throw SyncException(e.message);
      if (e is RemoteSyncException) throw SyncException(e.message);
      throw SyncException(message);
    }
  }

  bool remoteBinaryMissing(Uint8List? bytes) => bytes == null;

  bool _dataEquivalent(AppData a, AppData b) {
    return jsonEncode(a.toJsonForCompare()) == jsonEncode(b.toJsonForCompare());
  }
}
