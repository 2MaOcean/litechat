import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/data.dart';
import 'package:litechat/models.dart';
import 'package:litechat/secrets.dart';
import 'package:litechat/sync/conflict.dart';
import 'package:litechat/sync/remote_repo.dart';
import 'package:litechat/sync/sync_service.dart';

/// 同步测试直接用真实 SecretStore：key.json 的写入时间元数据需要真实逻辑。
class MemorySecrets extends SecretStore {
  MemorySecrets(super.dir);
}

/// 内存中的远端仓库：对象名 → 密文字节。
class MemoryRepo implements RemoteRepo {
  final Map<String, Uint8List> files = {};
  int puts = 0;
  int gets = 0;
  int deletes = 0;

  @override
  String get label => 'memory';

  @override
  Future<Uint8List?> getFile(String name) async {
    gets++;
    final b = files[name];
    return b == null ? null : Uint8List.fromList(b);
  }

  @override
  Future<void> putFile(String name, Uint8List bytes) async {
    puts++;
    files[name] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteFile(String name) async {
    deletes++;
    files.remove(name);
  }

  @override
  Future<List<String>> listFiles() async => files.keys.toList();
}

AppData makeData() {
  final data = AppData.empty();
  data.deviceId = 'dev';
  final c = Conversation(id: 'c1', title: '对话');
  c.messages.add(ChatMessage(id: 'u1', role: 'user', content: '你好'));
  c.currentLeafId = 'u1';
  c.updatedAt = 100;
  data.conversations.add(c);
  return data;
}

/// 用另一套 secrets 把 [remote] 作为远端最新版本上传到仓库（不影响本地基线）。
Future<void> seedRemote(
  MemoryRepo repo,
  AppData remote,
  MemorySecrets remoteSecrets,
  String password,
) async {
  final svc = SyncService(
    loadLocal: () async => remote,
    saveLocal: (_) async {},
    secrets: remoteSecrets,
    repoFactory: (_, __) async => repo,
  );
  await svc.sync(password, backend: 'webdav', includeApiKeys: false);
}

void main() {
  late Directory dir;
  late MemorySecrets secrets;
  const password = 'secret-pass';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lc_sync');
    secrets = MemorySecrets(dir);
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  Future<Object?> runLocal(
    MemoryRepo repo,
    AppData local, {
    Map<String, SyncConflictChoice>? choices,
    void Function(AppData saved)? onSave,
  }) async {
    final svc = SyncService(
      loadLocal: () async => local,
      saveLocal: (d) async => onSave?.call(d),
      secrets: secrets,
      repoFactory: (_, __) async => repo,
    );
    try {
      await svc.sync(
        password,
        backend: 'webdav',
        includeApiKeys: false,
        conflictChoices: choices,
      );
      return true;
    } on SyncConflictException catch (e) {
      return e;
    }
  }

  test('detects same conversation changed on both sides', () async {
    final repo = MemoryRepo();
    final remote = makeData();
    remote.conversations.first
      ..updatedAt = 300
      ..messages.add(
        ChatMessage(id: 'r1', parentId: 'u1', role: 'user', content: '远程新增'),
      )
      ..currentLeafId = 'r1';
    await seedRemote(
      repo,
      remote,
      MemorySecrets(await Directory.systemTemp.createTemp('lc_remote_seed')),
      password,
    );

    final local = makeData();
    local.conversations.first
      ..updatedAt = 200
      ..messages.add(
        ChatMessage(id: 'u2', parentId: 'u1', role: 'user', content: '本地新增'),
      )
      ..currentLeafId = 'u2';
    await secrets.write(SecretStore.syncBaselineKey, jsonEncode({'c1': 100}));

    final result = await runLocal(repo, local);
    expect(result, isA<SyncConflictException>());
    final conflict = (result as SyncConflictException).conflicts.single;
    expect(conflict.conversationId, 'c1');
    expect(conflict.localMessageCount, 2);
    expect(conflict.remoteMessageCount, 2);
    expect(conflict.localPreview, contains('本地新增'));
    expect(conflict.remotePreview, contains('远程新增'));
  });

  test('no conflict without baseline (first sync)', () async {
    final repo = MemoryRepo();
    final remote = makeData();
    remote.conversations.first
      ..updatedAt = 300
      ..title = '远程标题';
    await seedRemote(
      repo,
      remote,
      MemorySecrets(await Directory.systemTemp.createTemp('lc_remote_seed2')),
      password,
    );

    final local = makeData();
    local.conversations.first.updatedAt = 500;
    final result = await runLocal(repo, local);
    expect(result, isTrue);
  });

  test('no conflict when only one side changed', () async {
    final repo = MemoryRepo();
    final remote = makeData();
    remote.conversations.first.updatedAt = 100;
    await seedRemote(
      repo,
      remote,
      MemorySecrets(await Directory.systemTemp.createTemp('lc_remote_seed3')),
      password,
    );

    final local = makeData();
    local.conversations.first
      ..updatedAt = 300
      ..messages.add(
        ChatMessage(id: 'u2', parentId: 'u1', role: 'user', content: '本地'),
      );
    await secrets.write(SecretStore.syncBaselineKey, jsonEncode({'c1': 100}));
    final result = await runLocal(repo, local);
    expect(result, isTrue);
  });

  test('only changed conversation object is uploaded, unchanged reused', () async {
    final repo = MemoryRepo();
    final local = makeData();
    // 加第二个对话，用于验证只上传变化的部分。
    final c2 = Conversation(id: 'c2', title: '另一个');
    c2.messages.add(
      ChatMessage(id: 'x1', role: 'user', content: '别动我'),
    );
    c2.currentLeafId = 'x1';
    local.conversations.add(c2);

    final first = await runLocal(repo, local);
    expect(first, isTrue);
    final afterFirst = repo.puts;
    expect(repo.files.keys, contains('manifest.json'));
    expect(
      repo.files.keys.where((k) => k.startsWith('objects/')).length,
      greaterThanOrEqualTo(2),
    );

    // 只改 c1。
    local.conversations.first
      ..updatedAt = nowMs() + 1000
      ..messages.add(
        ChatMessage(id: 'u2', parentId: 'u1', role: 'user', content: '新消息'),
      );
    await runLocal(repo, local);
    // 第二次同步只要上传：变化后的本地快照中，未变化的文件不会重传。
    final second = repo.puts - afterFirst;
    expect(second, lessThan(afterFirst));
    expect(second, greaterThan(0));
  });

  test('sync is a no-op when nothing changed', () async {
    final repo = MemoryRepo();
    final local = makeData();
    await runLocal(repo, local);
    final puts = repo.puts;
    await runLocal(repo, local);
    expect(repo.puts, puts);
    expect(repo.deletes, 0);
  });

  test('portable API keys sync via encrypted key.json but link password does not', () async {
    final repo = MemoryRepo();
    final remoteSecrets =
        MemorySecrets(await Directory.systemTemp.createTemp('lc_remote_keys'));
    final remote = makeData();
    await seedRemote(repo, remote, remoteSecrets, password);

    await secrets.write(
      SecretStore.providerKey('p1'),
      'sk-portable',
    );
    await secrets.write(SecretStore.anySearchKey, 'as-key');
    await secrets.write(SecretStore.syncPasswordKey, 'link-password');
    await secrets.write(SecretStore.webDavPasswordKey, 'dav-password');

    final uploader = SyncService(
      loadLocal: () async => makeData(),
      saveLocal: (_) async {},
      secrets: secrets,
      repoFactory: (_, __) async => repo,
    );
    await uploader.sync(password, backend: 'webdav', includeApiKeys: true);
    final newSecrets =
        MemorySecrets(await Directory.systemTemp.createTemp('lc_remote_keys2'));
    final svc = SyncService(
      loadLocal: () async => makeData(),
      saveLocal: (_) async {},
      secrets: newSecrets,
      repoFactory: (_, __) async => repo,
    );
    await svc.sync(password, backend: 'webdav', includeApiKeys: true);
    expect(await newSecrets.read(SecretStore.providerKey('p1')), 'sk-portable');
    expect(await newSecrets.read(SecretStore.anySearchKey), 'as-key');
    expect(await newSecrets.read(SecretStore.syncPasswordKey), isNull);
    expect(await newSecrets.read(SecretStore.webDavPasswordKey), isNull);
  });

  test('turning API key sync off keeps the remote key.json', () async {
    final repo = MemoryRepo();
    final local = makeData();
    await secrets.write(SecretStore.providerKey('p1'), 'sk-1');
    final svc = SyncService(
      loadLocal: () async => local,
      saveLocal: (_) async {},
      secrets: secrets,
      repoFactory: (_, __) async => repo,
    );
    await svc.sync(password, backend: 'webdav', includeApiKeys: true);

    // 关闭 Key 同步，同时本地新增一个对话（触发 manifest 更新）。
    final extra = Conversation(id: 'c2', title: '新的');
    extra.messages.add(ChatMessage(id: 'x1', role: 'user', content: '新'));
    extra.currentLeafId = 'x1';
    local.conversations.add(extra);
    await svc.sync(password, backend: 'webdav', includeApiKeys: false);

    // 换一台没有 Key 的设备（开启 Key 同步）应当仍能从云端拿到 key.json。
    final freshSecrets = MemorySecrets(
      await Directory.systemTemp.createTemp('lc_remote_keys_kept'),
    );
    final fresh = SyncService(
      loadLocal: () async => makeData(),
      saveLocal: (_) async {},
      secrets: freshSecrets,
      repoFactory: (_, __) async => repo,
    );
    await fresh.sync(password, backend: 'webdav', includeApiKeys: true);
    expect(await freshSecrets.read(SecretStore.providerKey('p1')), 'sk-1');
  });

  test('conflict choices can be resolved through the sync service', () async {
    final repo = MemoryRepo();
    final remote = makeData();
    remote.conversations.first
      ..updatedAt = 300
      ..messages.add(
        ChatMessage(id: 'r1', parentId: 'u1', role: 'user', content: '远程新增'),
      )
      ..currentLeafId = 'r1';
    await seedRemote(
      repo,
      remote,
      MemorySecrets(await Directory.systemTemp.createTemp('lc_remote_fork')),
      password,
    );
    final local = makeData();
    local.conversations.first
      ..updatedAt = 200
      ..messages.add(
        ChatMessage(id: 'u2', parentId: 'u1', role: 'user', content: '本地新增'),
      )
      ..currentLeafId = 'u2';
    await secrets.write(SecretStore.syncBaselineKey, jsonEncode({'c1': 100}));
    AppData? saved;
    final result = await runLocal(
      repo,
      local,
      choices: const {'c1': SyncConflictChoice.fork},
      onSave: (d) => saved = d,
    );
    expect(result, isTrue);
    expect(saved, isNotNull);
    expect(saved!.conversations.length, 2);
    expect(
      saved!.conversations.map((c) => c.title),
      contains('对话（远程分支）'),
    );
    expect(saved!.conversations.first.messages.length, 2);
    expect(saved!.conversations.last.messages.length, 2);
  });
}
