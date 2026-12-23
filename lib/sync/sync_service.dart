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
import 'encrypted_file.dart';
import 'key_entries.dart';
import 'onedrive_auth.dart';
import 'remote.dart';
import 'remote_repo.dart';
import 'repo_snapshot.dart';

class SyncResult {
  SyncResult({
    required this.uploaded,
    required this.downloaded,
    required this.merged,
    this.remoteWasMissing = false,
    this.uploadedFiles = 0,
    this.downloadedFiles = 0,
    this.deletedFiles = 0,
  });

  final bool uploaded;

  /// 是否从云端的提交中读取了数据（无论文件是否都已缓存）。
  final bool downloaded;
  final bool merged;
  final bool remoteWasMissing;

  /// 本次新上传 / 新下载 / 删除的密文文件数。
  final int uploadedFiles;
  final int downloadedFiles;
  final int deletedFiles;

  String describe() {
    if (remoteWasMissing && uploaded) return '云端还没有数据，已创建版本库并上传本地数据';
    if (!downloaded && !uploaded) return '本地已是最新，无需更新';
    final parts = <String>[];
    if (uploadedFiles > 0) parts.add('上传 ${uploadedFiles} 个文件');
    if (downloadedFiles > 0) parts.add('下载 ${downloadedFiles} 个文件');
    if (deletedFiles > 0) parts.add('清理 ${deletedFiles} 个旧文件');
    if (downloaded && !uploaded) {
      return '已从云端下载最新版本${parts.isEmpty ? '' : '（${parts.join('，')}）'}';
    }
    if (downloaded && uploaded) {
      return '已合并云端更新${parts.isEmpty ? '' : '（${parts.join('，')}）'}';
    }
    return '已上传本地改动${parts.isEmpty ? '' : '（${parts.join('，')}）'}';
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

/// Git 式同步：云端保存 manifest.json（文件清单 + 内容哈希）与 objects/<名字>
/// （每个逻辑文件单独 AES-GCM 加密的密文）。每次同步只下载缺失的对象、
/// 只上传变化的文件，不再替换 zip 整包。
///
/// 对象名与密码绑定（HMAC），云端即使看到文件名也无法离线确认内容。
/// 旧版 .lcpk 整包仍可通过手动导入读取。
class SyncService {
  SyncService({
    required this.loadLocal,
    required this.saveLocal,
    required this.secrets,
    http.Client? client,
    this.repoFactory,
  }) : _client = client ?? http.Client();

  /// 测试注入：根据设置与后端类型返回仓库实现。
  final Future<RemoteRepo> Function(AppSettings settings, String backend)?
  repoFactory;

  final Future<AppData> Function() loadLocal;
  final Future<void> Function(AppData data) saveLocal;
  final SecretStore secrets;
  final http.Client _client;

  static const String manifestName = 'manifest.json';
  static const String _objectsDir = 'objects/';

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

  Future<WebDavRepo> webDavRepo(AppSettings settings) async {
    final password = await secrets.read(SecretStore.webDavPasswordKey) ?? '';
    if (settings.webDavUrl.trim().isEmpty) {
      throw SyncException('请先在同步设置中填写 WebDAV 地址');
    }
    var base = settings.webDavUrl.trim();
    // 兼容旧设置：如果填写的是单个 .lcpk 文件地址，则取其所在目录作为仓库目录。
    if (base.toLowerCase().endsWith('.lcpk')) {
      base = base.substring(0, base.lastIndexOf('/') + 1);
    }
    return WebDavRepo(
      baseUrl: base,
      username: settings.webDavUser,
      password: password,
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

  Future<OneDriveRepo> oneDriveRepo(AppSettings settings) async {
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
    final tenant = effectiveOneDriveTenant(settings.oneDriveTenant);
    return OneDriveRepo(
      clientId: clientId,
      tenant: tenant,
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
          tenant: tenant,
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

  Future<RemoteRepo> _repoFor(
    AppSettings settings,
    String backend,
  ) async {
    final factory = repoFactory;
    if (factory != null) return factory(settings, backend);
    return backend == 'onedrive'
        ? oneDriveRepo(settings)
        : webDavRepo(settings);
  }

  /// 完整双向同步。
  ///
  /// 同一对话在本地和云端都被修改过（相对上次同步基线）且内容不同，会抛出
  /// [SyncConflictException]，由界面询问用户如何处理。
  Future<SyncResult> sync(
    String password, {
    String backend = '',
    bool includeApiKeys = true,
    Map<String, SyncConflictChoice>? conflictChoices,
  }) async {
    if (password.isEmpty) throw SyncException('请输入同步密码');
    final local = await loadLocal();
    final settings = local.settings;
    final label = backend.isEmpty ? settings.syncBackend : backend;
    final repo = await _repoFor(settings, label);
    try {
      final localKeys = PortableKeyEntries.fromJson(
        await secrets.exportPortable(),
      );
      final localSnapshot = await buildSyncSnapshot(
        local,
        keyEntries: includeApiKeys ? localKeys : null,
      );

      final remoteManifest = await _readRemoteManifest(repo, password);
      if (remoteManifest == null) {
        // 云端还没有 manifest：检查是否有旧版 .lcpk，若有则先导入再继续。
        final legacy = await _tryLegacyPack(
          repo,
          password,
          settings.webDavFileName,
        );
        if (legacy != null) {
          // 旧包的 API Key 在 settings.json 里；迁移到 key.json。
          if (includeApiKeys) {
            for (final p in legacy.settings.providers) {
              if (p.apiKey.trim().isNotEmpty) {
                await secrets.write(
                  SecretStore.providerKey(p.id),
                  p.apiKey.trim(),
                );
              }
            }
          }
          final merged = MergeEngine.merge(local, legacy);
          await saveLocal(merged);
          await _uploadSnapshot(
            repo,
            merged,
            password: password,
            includeApiKeys: includeApiKeys,
            baseManifest: null,
          );
          await saveBaseline(merged);
          await secrets.write(SecretStore.syncManifestKey, '');
          await secrets.write(SecretStore.lastSyncKey, '${nowMs()}');
          final result = SyncResult(
            uploaded: true,
            downloaded: true,
            merged: true,
            uploadedFiles: 0,
          );
          _log('已把旧版 .lcpk 同步包迁移为版本库：${result.describe()}', backend: label);
          return result;
        }
        // 全新仓库：上传全部对象与 manifest。
        final upload = await _uploadSnapshot(
          repo,
          local,
          password: password,
          includeApiKeys: includeApiKeys,
          baseManifest: null,
        );
        await saveLocal(local);
        await saveBaseline(local);
        await secrets.write(SecretStore.syncManifestKey, upload.manifestHash);
        await secrets.write(SecretStore.lastSyncKey, '${nowMs()}');
        final result = SyncResult(
          uploaded: true,
          downloaded: false,
          merged: false,
          remoteWasMissing: true,
          uploadedFiles: upload.uploaded,
        );
        _log(result.describe(), backend: label);
        return result;
      }

      // 下载本次 manifest 需要、且本地缓存没有的对象。
      final remoteData = await _materialize(
        repo,
        remoteManifest,
        password,
        localSnapshot: localSnapshot,
      );
      final remote = remoteData.data;
      // 可同步的 key 条目：云端 key.json 与本地 key.json 合并。
      final remoteKeys = remoteData.keys;
      final mergedKeys = mergePortableKeys(localKeys, remoteKeys);
      if (includeApiKeys && remoteKeys != null) {
        // 把远端带来、且比本地更新的 key 应用到 key.json。
        final remoteWinsSet = <String, String>{};
        final remoteWinsMeta = <String, int>{};
        final remoteWinsRemove = <String, int>{};
        for (final key in mergedKeys.keys.keys) {
          final localAt = localKeys.meta[key] ?? 0;
          final localDel = localKeys.removed[key] ?? 0;
          final remoteAt = remoteKeys.meta[key] ?? 0;
          if (remoteAt > localAt && remoteAt > localDel) {
            remoteWinsSet[key] = mergedKeys.keys[key]!;
            remoteWinsMeta[key] = mergedKeys.meta[key] ?? remoteAt;
          }
        }
        for (final key in mergedKeys.removed.keys) {
          final localAt = localKeys.meta[key] ?? 0;
          final localDel = localKeys.removed[key] ?? 0;
          final remoteDel = remoteKeys.removed[key] ?? 0;
          if (remoteDel > localDel && remoteDel > localAt) {
            remoteWinsRemove[key] = mergedKeys.removed[key] ?? remoteDel;
          }
        }
        if (remoteWinsSet.isNotEmpty || remoteWinsRemove.isNotEmpty) {
          await secrets.applyEntries(
            set: remoteWinsSet,
            setAt: remoteWinsMeta,
            removeAt: remoteWinsRemove,
          );
        }
      } else if (includeApiKeys && remoteKeys == null) {
        // 云端本就没有 key.json（之前关闭了同步 Key），不做处理。
      }

      final baseline = await readBaseline();
      if (conflictChoices == null) {
        final conflicts = _detectConflicts(local, remote, baseline);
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
      final merged = MergeEngine.merge(
        local,
        remote,
        conversationChoices: choiceCodes,
      );
      // 把合并后的可同步 key 条目写回 key.json，供下次构建快照和本机使用。
      if (includeApiKeys) {
        await secrets.applyEntries(
          set: mergedKeys.keys,
          setAt: mergedKeys.meta,
          removeAt: mergedKeys.removed,
        );
      }
      final mergedSnapshot = await buildSyncSnapshot(
        merged,
        keyEntries: includeApiKeys ? mergedKeys : null,
      );
      if (!includeApiKeys) {
        // 关闭 API Key 同步时不把本地 Key 上传，也不删除云端已有的 key.json。
        final remoteKeyBytes = remoteData.snapshot.files['key.json'];
        if (remoteKeyBytes != null) {
          mergedSnapshot.files['key.json'] = remoteKeyBytes;
        }
      }

      // 只上传哈希不同的新对象 + 新 manifest。
      final upload = await _uploadSnapshot(
        repo,
        merged,
        password: password,
        includeApiKeys: includeApiKeys,
        baseManifest: remoteManifest,
        snapshot: mergedSnapshot,
      );
      // 合并结果与本地不同（远端带来了新改动，或冲突已按选择处理）时，
      // 才需要写回磁盘并让界面重新加载。
      final mergedChanged =
          jsonEncode(merged.toJsonForCompare()) !=
          jsonEncode(local.toJsonForCompare());
      if (mergedChanged) await saveLocal(merged);
      await saveBaseline(merged);
      await secrets.write(SecretStore.syncManifestKey, upload.manifestHash);
      await secrets.write(SecretStore.lastSyncKey, '${nowMs()}');
      final changed = upload.uploaded > 0 || upload.manifestChanged;
      final result = SyncResult(
        uploaded: changed,
        downloaded: mergedChanged,
        merged: true,
        uploadedFiles: upload.uploaded,
        downloadedFiles: remoteData.downloaded,
        deletedFiles: upload.deleted,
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

  Future<SyncManifest?> _readRemoteManifest(
    RemoteRepo repo,
    String password,
  ) async {
    final bytes = await repo.getFile(manifestName);
    if (bytes == null) return null;
    // 旧版 WebDAV 服务器 / 同步包只有 litechat-sync.lcpk；某些 WebDAV 会对不存在的
    // 路径返回目录页，因此这里对无法识别的 manifest 也当作“没有版本库”处理，
    // 交由 _tryLegacyPack 尝试迁移。
    if (SyncPack.looksLikePack(bytes)) return null;
    // manifest.json 本身也加密，防止云端看到文件清单。
    final String plain;
    try {
      final decrypted = await EncryptedFile.decrypt(bytes, password);
      plain = utf8.decode(decrypted);
    } on SyncPackException catch (e) {
      // 有些 WebDAV 对不存在的路径返回目录索引（HTML）：它不是 LCF1 密文，
      // 视为「没有版本库」。真正的 manifest 是 LCF1 密文，解密失败说明
      // 密码错误或文件损坏，不能当作空仓库覆盖。
      if (EncryptedFile.looksLikeEncryptedFile(bytes)) {
        throw SyncException(e.message);
      }
      return null;
    }
    try {
      return SyncManifest.decode(plain);
    } catch (e) {
      throw SyncException('云端 manifest 已损坏：$e');
    }
  }

  Future<AppData?> _tryLegacyPack(
    RemoteRepo repo,
    String password,
    String legacyFileName,
  ) async {
    // 兼容旧版：目录里的 litechat-sync.lcpk（或用户自定义文件名）导入后迁移。
    final names = <String>{
      if (legacyFileName.trim().isNotEmpty && !legacyFileName.endsWith('.lcpk'))
        '${legacyFileName.trim()}.lcpk',
      if (legacyFileName.trim().isNotEmpty && legacyFileName.endsWith('.lcpk'))
        legacyFileName.trim(),
      'litechat-sync.lcpk',
    };
    for (final name in names) {
      final bytes = await repo.getFile(name);
      if (bytes == null || bytes.isEmpty) continue;
      if (!SyncPack.looksLikePack(bytes)) continue;
      return SyncPack.decode(bytes, password);
    }
    return null;
  }

  Future<({
    AppData data,
    PortableKeyEntries? keys,
    int downloaded,
    SyncSnapshot snapshot,
  })>
  _materialize(
    RemoteRepo repo,
    SyncManifest manifest,
    String password, {
    SyncSnapshot? localSnapshot,
  }) async {
    final namer = await ObjectNamer.create(password);
    var downloaded = 0;
    final snapshotFiles = <String, Uint8List>{};
    final localHashes = localSnapshot?.hashes ?? const <String, String>{};
    for (final entry in manifest.files.values) {
      if (entry.deleted) continue;
      // 本地已有相同内容（同路径同哈希）时直接复用，不重复下载密文。
      final localBytes = localSnapshot?.files[entry.path];
      if (localBytes != null && localHashes[entry.path] == entry.sha256) {
        snapshotFiles[entry.path] = localBytes;
        continue;
      }
      // 仓库对象名 = HMAC(密码, 明文 sha256)，与密码绑定。
      final oid = await namer.oidFor([...entry.sha256.codeUnits]);
      final bytes = await repo.getFile('${_objectsDir}o_$oid');
      if (bytes == null) {
        throw SyncException('云端对象缺失：${entry.path}');
      }
      final clear = await EncryptedFile.decrypt(bytes, password);
      // 校验内容哈希（防止 manifest 被篡改指向别的对象）。
      final actual = SyncSnapshot.sha256Hex(clear);
      if (actual != entry.sha256) {
        throw SyncException('云端对象校验失败：${entry.path}');
      }
      snapshotFiles[entry.path] = clear;
      downloaded++;
    }
    final snapshot = SyncSnapshot(snapshotFiles);
    final data = await decodeSyncSnapshot(snapshot, (path) async {
      return snapshot.files[path];
    });
    final keys = portableKeysFromSnapshot(snapshot);
    return (
      data: data,
      keys: keys,
      downloaded: downloaded,
      snapshot: snapshot,
    );
  }

  Future<({int uploaded, int deleted, String manifestHash, bool manifestChanged})>
  _uploadSnapshot(
    RemoteRepo repo,
    AppData data, {
    required String password,
    required bool includeApiKeys,
    required SyncManifest? baseManifest,
    SyncSnapshot? snapshot,
  }) async {
    // 收集本机可同步的 key 条目
    final keys = includeApiKeys
        ? PortableKeyEntries.fromJson(await secrets.exportPortable())
        : null;
    final snap =
        snapshot ?? await buildSyncSnapshot(data, keyEntries: keys);
    final namer = await ObjectNamer.create(password);
    final oldHashes = <String, String>{
      for (final f in baseManifest?.files.values ?? const <SyncManifestFile>[])
        if (!f.deleted) f.path: f.sha256,
    };
    final oldEntries = <String, SyncManifestFile>{
      for (final f in baseManifest?.files.values ?? const <SyncManifestFile>[])
        if (!f.deleted) f.path: f,
    };
    final newFiles = <String, SyncManifestFile>{};
    var uploaded = 0;
    for (final entry in snap.files.entries) {
      final hash = SyncSnapshot.sha256Hex(entry.value);
      final oid = await namer.oidFor([...hash.codeUnits]);
      final objName = '${_objectsDir}o_$oid';
      final unchanged = oldHashes[entry.key] == hash;
      if (!unchanged) {
        final encrypted = await EncryptedFile.encrypt(entry.value, password);
        await repo.putFile(objName, encrypted);
        uploaded++;
      }
      newFiles[entry.key] = SyncManifestFile(
        path: entry.key,
        sha256: hash,
        size: entry.value.length,
        updatedAt: unchanged
            ? oldEntries[entry.key]?.updatedAt ?? nowMs()
            : nowMs(),
      );
    }
    // 判断除了对象之外，清单本身是否有变化（新增 / 删除文件或文件内容变化）。
    final sameFileSet = baseManifest != null &&
        newFiles.length == baseManifest.files.values.where((f) => !f.deleted).length &&
        newFiles.entries.every(
          (e) => baseManifest.files[e.key]?.sha256 == e.value.sha256,
        );
    if (sameFileSet) {
      // 没有变化：不重写 manifest，避免无意义的上传。
      return (
        uploaded: uploaded,
        deleted: 0,
        manifestHash: SyncSnapshot.sha256Hex(
          Uint8List.fromList(utf8.encode(baseManifest.encode())),
        ),
        manifestChanged: false,
      );
    }
    final manifest = SyncManifest(
      version: (baseManifest?.version ?? 0) + 1,
      parent: baseManifest == null
          ? ''
          : SyncSnapshot.sha256Hex(
              Uint8List.fromList(utf8.encode(baseManifest.encode())),
            ),
      generatedAt: nowMs(),
      deviceId: data.deviceId,
      files: newFiles,
    );
    final manifestPlain = Uint8List.fromList(utf8.encode(manifest.encode()));
    final manifestBytes = await EncryptedFile.encrypt(manifestPlain, password);
    final manifestHash = SyncSnapshot.sha256Hex(manifestPlain);
    // 先提交新 manifest（新对象已经上传），再删除不再被引用的旧对象；
    // 中途失败时远端仍指向完整的一组对象，不会出现悬空引用。
    await repo.putFile(manifestName, manifestBytes);
    final desiredOids = <String>{};
    for (final f in newFiles.values) {
      desiredOids.add(await namer.oidFor([...f.sha256.codeUnits]));
    }
    final oldOids = <String>{};
    for (final f in baseManifest?.files.values ?? const <SyncManifestFile>[]) {
      if (f.deleted) continue;
      final still = newFiles.values.any((n) => n.sha256 == f.sha256);
      if (!still) oldOids.add(await namer.oidFor([...f.sha256.codeUnits]));
    }
    var deleted = 0;
    for (final oid in oldOids) {
      if (desiredOids.contains(oid)) continue;
      try {
        await repo.deleteFile('${_objectsDir}o_$oid');
        deleted++;
      } catch (_) {}
    }
    return (
      uploaded: uploaded,
      deleted: deleted,
      manifestHash: manifestHash,
      manifestChanged: true,
    );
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
      if (base == null) continue;
      final localChanged = a.updatedAt > base;
      final remoteChanged = b.updatedAt > base;
      if (!localChanged || !remoteChanged) continue;
      final localHash = conversationHash(a);
      final remoteHash = conversationHash(b);
      if (localHash == remoteHash) continue;
      conflicts.add(
        ConversationConflict(
          conversationId: id,
          title: a.title.isEmpty ? '未命名对话' : a.title,
          localUpdatedAt: a.updatedAt,
          remoteUpdatedAt: b.updatedAt,
          localPreview: conversationPreview(a),
          remotePreview: conversationPreview(b),
          localMessageCount: a.messages.length,
          remoteMessageCount: b.messages.length,
          localHash: localHash,
          remoteHash: remoteHash,
        ),
      );
    }
    return conflicts;
  }

  static String conversationHash(Conversation c) {
    final json = c.toJson();
    json.remove('updatedAt');
    return sha256.convert(utf8.encode(jsonEncode(json))).toString();
  }

  static String conversationPreview(Conversation c) {
    final leaf = c.messageById(c.currentLeafId) ??
        (c.messages.isEmpty ? null : c.messages.last);
    final text = leaf?.content.trim() ?? '';
    if (text.isEmpty) return '（没有文本内容）';
    final flat = text.replaceAll(RegExp(r'\s+'), ' ');
    return flat.length > 80 ? '${flat.substring(0, 80)}…' : flat;
  }
}
