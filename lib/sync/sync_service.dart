import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../data.dart';
import '../merge.dart';
import '../models.dart';
import '../secrets.dart';
import '../sync_pack.dart';
import 'conflict.dart';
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

  /// 上次成功同步时的对话版本（id → updatedAt），用于判断双方是否都改过。
  Future<Map<String, int>> readBaseline() async {
    final raw = await secrets.read(SecretStore.syncBaselineKey);
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0),
        );
      }
    } catch (_) {}
    return <String, int>{};
  }

  Future<void> saveBaseline(AppData data) async {
    final map = <String, dynamic>{
      for (final c in data.conversations) c.id: c.updatedAt,
    };
    await secrets.write(SecretStore.syncBaselineKey, jsonEncode(map));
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
  ///
  /// 如果同一对话在本地和云端都被修改过（相对上次成功同步的基线），
  /// 且内容确实不同，会抛出 [SyncConflictException]，由界面询问用户如何处理；
  /// 用户选择后调用返回的 resolve 继续完成同步。
  Future<SyncResult> sync(
    String password, {
    String backend = '',
    bool includeApiKeys = true,
    Map<String, SyncConflictChoice>? conflictChoices,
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
      final Uint8List? remoteBytes = await remote.download();
      AppData? remoteData;
      if (remoteBytes != null && remoteBytes.isNotEmpty) {
        if (!SyncPack.looksLikePack(remoteBytes)) {
          throw SyncException('云端文件不是 LiteChat 同步包');
        }
        remoteData = await SyncPack.decode(remoteBytes, password);
      }
      final baseline = await readBaseline();
      if (remoteData != null && conflictChoices == null) {
        final conflicts = _detectConflicts(local, remoteData, baseline);
        if (conflicts.isNotEmpty) {
          throw SyncConflictException(conflicts, (choices) async {
            return sync(
              password,
              backend: label,
              includeApiKeys: includeApiKeys,
              conflictChoices: choices,
            );
          });
        }
      }
      final choiceCodes = <String, String>{
        for (final e in (conflictChoices ?? const {}).entries)
          e.key: e.value.name,
      };
      final merged = remoteData == null
          ? local
          : MergeEngine.merge(
              local,
              remoteData,
              conversationChoices: choiceCodes,
            );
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
      await saveBaseline(merged);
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
      if (e is SyncConflictException) rethrow;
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

  /// 找出本地和云端都相对基线有改动、且内容确实不同的对话。
  List<ConversationConflict> _detectConflicts(
    AppData local,
    AppData remote,
    Map<String, int> baseline,
  ) {
    final localById = {for (final c in local.conversations) c.id: c};
    final remoteById = {for (final c in remote.conversations) c.id: c};
    final conflicts = <ConversationConflict>[];
    for (final id in localById.keys) {
      final a = localById[id]!;
      final b = remoteById[id];
      if (b == null) continue;
      final base = baseline[id];
      // 没有基线（例如首次同步）时无法判断谁改过，按普通合并（新者胜出），
      // 不误报冲突。成功同步后会记录基线，之后的双方修改才会触发冲突。
      if (base == null) continue;
      final localChanged = a.updatedAt > base;
      final remoteChanged = b.updatedAt > base;
      if (!localChanged || !remoteChanged) continue;
      final localHash = _conversationHash(a);
      final remoteHash = _conversationHash(b);
      if (localHash == remoteHash) continue;
      conflicts.add(
        ConversationConflict(
          conversationId: id,
          title: a.title.isEmpty ? '未命名对话' : a.title,
          localUpdatedAt: a.updatedAt,
          remoteUpdatedAt: b.updatedAt,
          localPreview: _preview(a),
          remotePreview: _preview(b),
          localMessageCount: a.messages.length,
          remoteMessageCount: b.messages.length,
          localHash: localHash,
          remoteHash: remoteHash,
        ),
      );
    }
    return conflicts;
  }

  static String _conversationHash(Conversation c) {
    final json = c.toJson();
    // 忽略只影响时间顺序的字段，避免两台设备仅因时间戳不同而误报。
    json.remove('updatedAt');
    return sha256.convert(utf8.encode(jsonEncode(json))).toString();
  }

  static String _preview(Conversation c) {
    final leaf = c.messageById(c.currentLeafId) ??
        (c.messages.isEmpty ? null : c.messages.last);
    final text = leaf?.content.trim() ?? '';
    if (text.isEmpty) return '（没有文本内容）';
    final flat = text.replaceAll(RegExp(r'\s+'), ' ');
    return flat.length > 80 ? '${flat.substring(0, 80)}…' : flat;
  }

  bool remoteBinaryMissing(Uint8List? bytes) => bytes == null;

  bool _dataEquivalent(AppData a, AppData b) {
    return jsonEncode(_comparable(a)) == jsonEncode(_comparable(b));
  }

  /// 比较是否“需要上传”时，忽略仅属于本机、不随同步传播的设置字段，
  /// 否则两台设备这些值不同会导致每轮同步都判定有变化、反复上传。
  static Map<String, dynamic> _comparable(AppData data) {
    final json = data.toJsonForCompare();
    final settings = json['settings'];
    if (settings is Map) {
      settings.remove('lanSyncEnabled');
      settings.remove('lanSyncPort');
      settings.remove('lanServerUrl');
    }
    return json;
  }
}
