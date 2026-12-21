import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/data.dart';
import 'package:litechat/models.dart';
import 'package:litechat/secrets.dart';
import 'package:litechat/sync/conflict.dart';
import 'package:litechat/sync/remote.dart';
import 'package:litechat/sync/sync_service.dart';
import 'package:litechat/sync_pack.dart';

class MemorySecrets extends SecretStore {
  MemorySecrets(Directory dir) : super(dir);
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class MemoryRemote implements RemoteBackend {
  MemoryRemote(this.bytes);
  Uint8List? bytes;
  int uploads = 0;

  @override
  String get label => 'memory';

  @override
  Future<Uint8List?> download() async => bytes;

  @override
  Future<RemoteFileInfo?> info() async => null;

  @override
  Future<void> upload(Uint8List data) async {
    bytes = data;
    uploads++;
  }
}

AppData makeData() {
  final data = AppData.empty();
  data.deviceId = 'dev';
  final c = Conversation(id: 'c1', title: '对话');
  c.messages.add(ChatMessage(id: 'u1', role: 'user', content: '你好'));
  c.currentLeafId = 'u1';
  data.conversations.add(c);
  return data;
}

Future<Uint8List> pack(AppData data, String password) =>
    SyncPack.encode(data, password);

void main() {
  test('detects same conversation changed on both sides', () async {
    final dir = await Directory.systemTemp.createTemp('lc_conflict');
    final secrets = MemorySecrets(dir);
    final password = 'secret-pass';
    final local = makeData();
    final svc = SyncService(
      loadLocal: () async => local,
      saveLocal: (_) async {},
      secrets: secrets,
    );
    // 基线：对话版本 100；云端有新改动，之后本地也有新改动。
    await secrets.write(
      SecretStore.syncBaselineKey,
      jsonEncode({'c1': 100}),
    );
    local.conversations.first.updatedAt = 200;
    local.conversations.first
      ..messages.add(ChatMessage(id: 'u2', parentId: 'u1', role: 'user', content: '本地新增'))
      ..currentLeafId = 'u2';
    final remote = makeData();
    remote.conversations.first.updatedAt = 300;
    remote.conversations.first
      ..messages.add(ChatMessage(id: 'r1', parentId: 'u1', role: 'user', content: '远程新增'))
      ..currentLeafId = 'r1';

    // 用一个本地 HTTP 服务模拟 WebDAV，跑真实的 SyncService 同步流程。
    final conflictSvc = _TestableSyncService(
      local: local,
      remote: remote,
      secrets: secrets,
      password: password,
    );
    final result = await conflictSvc.run();
    expect(result, isNotNull);
    expect(conflictSvc.lastConflicts.length, 1);
    final conflict = conflictSvc.lastConflicts.single;
    expect(conflict.conversationId, 'c1');
    expect(conflict.localMessageCount, 2);
    expect(conflict.remoteMessageCount, 2);
    expect(conflict.localPreview, contains('本地新增'));
    expect(conflict.remotePreview, contains('远程新增'));
    expect(svc.logs, isEmpty);
    await dir.delete(recursive: true);
  });

  test('no conflict without baseline (first sync)', () async {
    final dir = await Directory.systemTemp.createTemp('lc_first_sync');
    final secrets = MemorySecrets(dir);
    final local = makeData();
    final remote = makeData();
    local.conversations.first.updatedAt = 500;
    remote.conversations.first.updatedAt = 400;
    remote.conversations.first.title = '远程标题';
    final custom = _TestableSyncService(
      local: local,
      remote: remote,
      secrets: secrets,
      password: 'secret-pass',
    );
    final result = await custom.run();
    expect(result, isNotNull);
    expect(custom.lastConflicts, isEmpty);
    await dir.delete(recursive: true);
  });

  test('no conflict when only one side changed', () async {
    final dir = await Directory.systemTemp.createTemp('lc_no_conflict');
    final secrets = MemorySecrets(dir);
    final local = makeData();
    final remote = makeData();
    await secrets.write(
      SecretStore.syncBaselineKey,
      jsonEncode({'c1': 100}),
    );
    remote.conversations.first.updatedAt = 100;
    local.conversations.first.updatedAt = 300;
    local.conversations.first.messages.add(
      ChatMessage(id: 'u2', parentId: 'u1', role: 'user', content: '本地'),
    );
    final custom = _TestableSyncService(
      local: local,
      remote: remote,
      secrets: secrets,
      password: 'secret-pass',
    );
    final result = await custom.run();
    expect(result, isNotNull);
    expect(custom.lastConflicts, isEmpty);
    await dir.delete(recursive: true);
  });
}

/// 借助真实的 SyncService 逻辑，但直接提供后端（测试冲突检测与合并上传）。
class _TestableSyncService {
  _TestableSyncService({
    required this.local,
    required this.remote,
    required this.secrets,
    required this.password,
  });

  final AppData local;
  final AppData remote;
  final MemorySecrets secrets;
  final String password;
  List<ConversationConflict> lastConflicts = [];

  Future<Object?> run() async {
    final svc = SyncService(
      loadLocal: () async => local,
      saveLocal: (_) async {},
      secrets: secrets,
    );
    // 用 WebDAV 后端会连网，这里复用 SyncService 不暴露冲突检测；
    // 由于 SyncService.sync 只通过 WebDAV/OneDrive 构造后端，这里通过一个本地
    // HTTP 服务器模拟 WebDAV 服务，实现无需额外依赖的端到端测试。
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    Uint8List? storage = await pack(remote, password);
    server.listen((request) async {
      if (request.method == 'GET') {
        final bytes = storage;
        if (bytes == null) {
          request.response.statusCode = 404;
        } else {
          request.response.add(bytes);
        }
      } else if (request.method == 'PUT') {
        final chunks = <int>[];
        await for (final c in request) {
          chunks.addAll(c);
        }
        storage = Uint8List.fromList(chunks);
      } else if (request.method == 'HEAD') {
        request.response.statusCode = storage == null ? 404 : 200;
      }
      await request.response.close();
    });
    try {
      local.settings.webDavUrl = 'http://127.0.0.1:${server.port}/';
      local.settings.webDavUser = 'u';
      local.settings.webDavFileName = 'litechat-sync.lcpk';
      await secrets.write(SecretStore.webDavPasswordKey, 'p');
      try {
        await svc.sync(password, backend: 'webdav');
        lastConflicts = [];
        return true;
      } on SyncConflictException catch (e) {
        lastConflicts = e.conflicts;
        return e;
      }
    } finally {
      await server.close(force: true);
    }
  }
}
