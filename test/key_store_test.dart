import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/data.dart';
import 'package:litechat/models.dart';
import 'package:litechat/secrets.dart';
import 'package:litechat/sync/encrypted_file.dart';
import 'package:litechat/sync/key_entries.dart';
import 'package:litechat/sync/repo_snapshot.dart';

AppData sample() {
  final data = AppData.empty();
  data.deviceId = 'dev';
  final c = Conversation(id: 'c1', title: '对话');
  c.messages.add(ChatMessage(id: 'u1', role: 'user', content: '你好'));
  c.currentLeafId = 'u1';
  data.conversations.add(c);
  data.files.add(
    WorkspaceFile(path: 'notes/a.txt', content: 'hello'),
  );
  return data;
}

void main() {
  group('SecretStore', () {
    test('stores every key in key.json and reads it back', () async {
      final dir = await Directory.systemTemp.createTemp('lc_key');
      final store = SecretStore(dir);
      await store.write(SecretStore.providerKey('p1'), 'sk-1');
      await store.write(SecretStore.syncPasswordKey, 'sync-pass');
      expect(await store.read(SecretStore.providerKey('p1')), 'sk-1');

      final file = File('${dir.path}/key.json');
      expect(await file.exists(), isTrue);
      final decoded = jsonDecode(await file.readAsString()) as Map;
      expect((decoded['keys'] as Map)['provider_api_key:p1'], 'sk-1');
      expect((decoded['keys'] as Map)['sync_password'], 'sync-pass');
      expect(await File('${dir.path}/secrets.json').exists(), isFalse);

      // 重新打开（模拟下次启动）仍然可读。
      final again = SecretStore(dir);
      expect(await again.read(SecretStore.providerKey('p1')), 'sk-1');
      await again.delete(SecretStore.providerKey('p1'));
      expect(await again.read(SecretStore.providerKey('p1')), isNull);
      expect(await again.listKeys(), contains(SecretStore.syncPasswordKey));
      await dir.delete(recursive: true);
    });

    test('migrates legacy secrets.json into key.json', () async {
      final dir = await Directory.systemTemp.createTemp('lc_key_legacy');
      await File('${dir.path}/secrets.json').writeAsString(
        jsonEncode({'anysearch_api_key': 'as-old', 'webdav_password': 'dav'}),
      );
      final store = SecretStore(dir);
      expect(await store.read(SecretStore.anySearchKey), 'as-old');
      final keyFile = File('${dir.path}/key.json');
      expect(await keyFile.exists(), isTrue);
      final decoded = jsonDecode(await keyFile.readAsString()) as Map;
      expect((decoded['keys'] as Map)['webdav_password'], 'dav');
      await dir.delete(recursive: true);
    });

    test('portable export excludes link and cloud passwords', () async {
      final dir = await Directory.systemTemp.createTemp('lc_key_portable');
      final store = SecretStore(dir);
      await store.write(SecretStore.providerKey('p1'), 'sk-portable');
      await store.write(SecretStore.anySearchKey, 'as');
      await store.write(SecretStore.imageApiKey, 'img');
      await store.write(SecretStore.syncPasswordKey, 'sync');
      await store.write(SecretStore.webDavPasswordKey, 'dav');
      await store.write(SecretStore.openAiOAuthKey, 'tokens');
      final portable = PortableKeyEntries.fromJson(await store.exportPortable());
      expect(portable.keys.keys, containsAll([
        SecretStore.providerKey('p1'),
        SecretStore.anySearchKey,
        SecretStore.imageApiKey,
      ]));
      expect(portable.keys, isNot(contains(SecretStore.syncPasswordKey)));
      expect(portable.keys, isNot(contains(SecretStore.webDavPasswordKey)));
      expect(portable.keys, isNot(contains(SecretStore.openAiOAuthKey)));
      await dir.delete(recursive: true);
    });

    test('merges key entries by latest write or delete time', () {
      final local = PortableKeyEntries(
        keys: {'provider_api_key:p1': 'old', 'provider_api_key:p2': 'local'},
        meta: {'provider_api_key:p1': 100, 'provider_api_key:p2': 300},
        removed: {},
      );
      final remote = PortableKeyEntries(
        keys: {'provider_api_key:p1': 'new'},
        meta: {'provider_api_key:p1': 200},
        removed: {'provider_api_key:p2': 250, 'provider_api_key:p3': 50},
      );
      final merged = mergePortableKeys(local, remote);
      expect(merged.keys['provider_api_key:p1'], 'new');
      // p2 的删除（250）早于本地写入（300）→ 保留本地。
      expect(merged.keys['provider_api_key:p2'], 'local');
      // p3 只有远端删除记录。
      expect(merged.removed['provider_api_key:p3'], 50);
    });
  });

  group('EncryptedFile', () {
    test('roundtrip, wrong password and unique ciphertext', () async {
      final plain = Uint8List.fromList(utf8.encode('hello litechat'));
      final a = await EncryptedFile.encrypt(plain, 'pass-123');
      final b = await EncryptedFile.encrypt(plain, 'pass-123');
      expect(EncryptedFile.looksLikeEncryptedFile(a), isTrue);
      expect(a, isNot(equals(b)));
      expect(await EncryptedFile.decrypt(a, 'pass-123'), plain);
      expect(
        () => EncryptedFile.decrypt(a, 'wrong'),
        throwsA(isA<Exception>()),
      );
    });

    test('aad binds the file to its logical path', () async {
      final plain = Uint8List.fromList(utf8.encode('settings'));
      final bytes = await EncryptedFile.encrypt(
        plain,
        'pass',
        aad: utf8.encode('settings.json'),
      );
      expect(
        await EncryptedFile.decrypt(
          bytes,
          'pass',
          aad: utf8.encode('settings.json'),
        ),
        plain,
      );
      expect(
        () => EncryptedFile.decrypt(
          bytes,
          'pass',
          aad: utf8.encode('memory.json'),
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('object name is stable for same input and hidden without password', () async {
      final namer = await ObjectNamer.create('pass');
      final x = await namer.oidFor(utf8.encode('hello'));
      final y = await namer.oidFor(utf8.encode('hello'));
      expect(x, y);
      expect(x.length, 64);
      final other = await ObjectNamer.create('other');
      expect(await other.oidFor(utf8.encode('hello')), isNot(x));
    });
  });

  group('SyncSnapshot', () {
    test('splits data into per-conversation / per-workspace files', () async {
      final snap = await buildSyncSnapshot(sample());
      expect(snap.files.keys, containsAll([
        'settings.json',
        'personas.json',
        'memory.json',
        'files.json',
        'tombstones.json',
        'conversations/c1.json',
        'workspace/notes/a.txt',
      ]));
      expect(utf8.decode(snap.files['workspace/notes/a.txt']!), 'hello');
      expect(snap.files.containsKey('key.json'), isFalse);
    });

    test('only the changed conversation hash changes', () async {
      final data = sample();
      final before = (await buildSyncSnapshot(data)).hashes;
      data.conversations.first
        ..messages.add(
          ChatMessage(id: 'u2', parentId: 'u1', role: 'user', content: '新'),
        )
        ..currentLeafId = 'u2';
      final after = (await buildSyncSnapshot(data)).hashes;
      expect(after['conversations/c1.json'], isNot(before['conversations/c1.json']));
      expect(after['settings.json'], before['settings.json']);
      expect(after['workspace/notes/a.txt'], before['workspace/notes/a.txt']);
      expect(after['tombstones.json'], before['tombstones.json']);
    });

    test('binary workspace files round-trip through the snapshot', () async {
      final data = sample();
      data.files.add(
        WorkspaceFile(
          path: 'img/a.png',
          dataBase64: base64Encode([1, 2, 3, 250]),
          mime: 'image/png',
        ),
      );
      final snap = await buildSyncSnapshot(data);
      // 快照里保存解码后的原始字节，不做 base64 二次包装。
      expect(snap.files['workspace/img/a.png'], [1, 2, 3, 250]);
      final restored = await decodeSyncSnapshot(
        snap,
        (path) async => snap.files[path],
      );
      final file = restored.files.firstWhere((f) => f.path == 'img/a.png');
      expect(file.isBinary, isTrue);
      expect(base64Decode(file.dataBase64), [1, 2, 3, 250]);
    });

    test('key.json is included only when requested', () async {
      final entries = PortableKeyEntries(
        keys: {SecretStore.providerKey('p1'): 'sk'},
        meta: {SecretStore.providerKey('p1'): 10},
        removed: {},
      );
      final withKeys = await buildSyncSnapshot(
        sample(),
        keyEntries: entries,
      );
      expect(withKeys.files.containsKey('key.json'), isTrue);
      final parsed = portableKeysFromSnapshot(withKeys)!;
      expect(parsed.keys[SecretStore.providerKey('p1')], 'sk');
      final without = await buildSyncSnapshot(sample());
      expect(without.files.containsKey('key.json'), isFalse);
    });
  });
}
