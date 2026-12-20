import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/data.dart';
import 'package:litechat/merge.dart';
import 'package:litechat/models.dart';
import 'package:litechat/prompt.dart';
import 'package:litechat/sync_pack.dart';
import 'package:litechat/tools.dart';

AppData sampleData() {
  final data = AppData.empty();
  data.deviceId = 'dev-a';
  data.settings.providers.add(
    Provider(
      id: 'p1',
      name: 'DeepSeek',
      baseUrl: 'https://api.deepseek.com',
      apiKey: 'sk-test',
      model: 'deepseek-chat',
      models: ['deepseek-chat'],
    ),
  );
  data.settings.globalPersonaId = 'persona1';
  data.settings.globalRequirement = '用中文回答';
  data.personas.add(Persona(id: 'persona1', name: '助手', systemPrompt: '你是助理'));
  data.memories.add(MemoryItem(id: 'm1', content: '用户喜欢简洁回答'));
  data.files.add(WorkspaceFile(path: 'notes/a.md', content: 'hello'));
  final c = Conversation(id: 'c1', title: '测试对话');
  c.messages.add(ChatMessage(id: 'u1', role: 'user', content: '你好'));
  c.messages.add(
    ChatMessage(id: 'a1', parentId: 'u1', role: 'assistant', content: '你好！'),
  );
  c.currentLeafId = 'a1';
  data.conversations.add(c);
  return data;
}

void main() {
  group('SyncPack', () {
    test('roundtrip encrypt and decrypt', () async {
      final data = sampleData();
      final bytes = await SyncPack.encode(data, 'secret-pass-123');
      expect(SyncPack.looksLikePack(bytes), isTrue);
      final decoded = await SyncPack.decode(bytes, 'secret-pass-123');
      expect(decoded.conversations.length, 1);
      expect(decoded.conversations.first.messages.length, 2);
      expect(decoded.memories.first.content, '用户喜欢简洁回答');
      expect(decoded.files.first.path, 'notes/a.md');
      expect(decoded.settings.providers.first.apiKey, 'sk-test');
      expect(decoded.settings.globalRequirement, '用中文回答');
    });

    test('wrong password throws', () async {
      final bytes = await SyncPack.encode(sampleData(), 'right-password');
      expect(
        () => SyncPack.decode(bytes, 'wrong-password'),
        throwsA(isA<SyncPackException>()),
      );
    });

    test('includeApiKeys false clears keys in zip', () async {
      final zip = SyncPack.buildZip(sampleData(), includeApiKeys: false);
      final parsed = SyncPack.parseZip(zip);
      expect(parsed.settings.providers.first.apiKey, isEmpty);
    });

    test('zip contains multiple json files', () {
      final zip = SyncPack.buildZip(sampleData());
      final parsed = SyncPack.parseZip(zip);
      expect(parsed.conversations.first.id, 'c1');
      final text = utf8.decode(zip, allowMalformed: true);
      expect(text.contains('manifest.json'), isTrue);
      expect(text.contains('memory.json'), isTrue);
      expect(text.contains('conversations/c1.json'), isTrue);
    });

    test('looksLikePack rejects random bytes', () {
      expect(SyncPack.looksLikePack(Uint8List.fromList([1, 2, 3])), isFalse);
      expect(SyncPack.looksLikePack(Uint8List(100)), isFalse);
    });
  });

  group('MergeEngine', () {
    test('takes newer conversation and keeps both messages', () {
      final local = sampleData();
      final remote = sampleData();
      remote.conversations.first.messages.add(
        ChatMessage(id: 'u2', parentId: 'a1', role: 'user', content: '远端新消息'),
      );
      remote.conversations.first.currentLeafId = 'u2';
      remote.conversations.first.updatedAt = nowMs() + 1000;
      final merged = MergeEngine.merge(local, remote);
      final c = merged.conversations.first;
      expect(c.messages.any((m) => m.id == 'u2'), isTrue);
      expect(c.currentLeafId, 'u2');
    });

    test('tombstone prevents resurrection', () {
      final local = sampleData();
      final remote = sampleData();
      local.conversations.clear();
      local.tombstones
        ..markDeleted('conversations', 'c1', nowMs() + 100)
        ..markDeleted('messages', 'u1', nowMs() + 100)
        ..markDeleted('messages', 'a1', nowMs() + 100);
      final merged = MergeEngine.merge(local, remote);
      expect(merged.conversations, isEmpty);
    });

    test('branch messages from both sides are preserved', () {
      final local = sampleData();
      local.conversations.first.messages.add(
        ChatMessage(
          id: 'a1b',
          parentId: 'u1',
          role: 'assistant',
          content: '本地另一分支',
        ),
      );
      final remote = sampleData();
      remote.conversations.first.messages.add(
        ChatMessage(
          id: 'a1c',
          parentId: 'u1',
          role: 'assistant',
          content: '远端分支',
        ),
      );
      final merged = MergeEngine.merge(local, remote);
      final c = merged.conversations.first;
      expect(c.messages.length, 4);
      expect(c.siblingsOf(c.messages.firstWhere((m) => m.id == 'a1')).length, 3);
    });

    test('file deletion via tombstone respected', () {
      final local = sampleData();
      local.files.clear();
      local.tombstones.markDeleted('files', 'notes/a.md', nowMs() + 1);
      final remote = sampleData();
      final merged = MergeEngine.merge(local, remote);
      expect(merged.files, isEmpty);
    });

    test('identical data compares equal regardless of order', () {
      final a = sampleData();
      final b = sampleData();
      // 两次 sampleData() 的 nowMs() 可能相差几毫秒，先对齐时间戳再比较。
      b.settings.updatedAt = a.settings.updatedAt;
      for (var i = 0; i < b.settings.providers.length; i++) {
        b.settings.providers[i].updatedAt = a.settings.providers[i].updatedAt;
      }
      for (var i = 0; i < b.personas.length; i++) {
        b.personas[i].updatedAt = a.personas[i].updatedAt;
      }
      for (var i = 0; i < b.memories.length; i++) {
        b.memories[i].createdAt = a.memories[i].createdAt;
        b.memories[i].updatedAt = a.memories[i].updatedAt;
      }
      for (var i = 0; i < b.files.length; i++) {
        b.files[i].updatedAt = a.files[i].updatedAt;
      }
      final bc = b.conversations.first;
      final ac = a.conversations.first;
      bc.createdAt = ac.createdAt;
      bc.updatedAt = ac.updatedAt;
      for (var i = 0; i < bc.messages.length; i++) {
        bc.messages[i].createdAt = ac.messages[i].createdAt;
        bc.messages[i].updatedAt = ac.messages[i].updatedAt;
      }
      b.conversations.first.messages = b.conversations.first.messages.reversed.toList();
      b.settings.providers = b.settings.providers.reversed.toList();
      b.personas = b.personas.reversed.toList();
      b.files = b.files.reversed.toList();
      expect(
        jsonEncode(a.toJsonForCompare()),
        jsonEncode(b.toJsonForCompare()),
      );
    });

    test('settings API key preserved when remote omits it', () {
      final local = sampleData();
      final remote = sampleData();
      remote.settings.providers.first.apiKey = '';
      remote.settings.providers.first.updatedAt = nowMs() + 999;
      remote.settings.updatedAt = nowMs() + 999;
      final merged = MergeEngine.merge(local, remote);
      expect(merged.settings.providers.first.apiKey, 'sk-test');
    });
  });

  group('Prompt', () {
    test('includes persona, requirement, memory and files', () {
      final data = sampleData();
      final conv = data.conversations.first;
      final prompt = buildSystemPrompt(data, conv);
      expect(prompt.contains('你是助理'), isTrue);
      expect(prompt.contains('用中文回答'), isTrue);
      expect(prompt.contains('用户喜欢简洁回答'), isTrue);
      expect(prompt.contains('notes/a.md'), isTrue);
    });

    test('temporary persona overrides global', () {
      final data = sampleData();
      data.personas.add(
        Persona(id: 'persona2', name: '临时', systemPrompt: '你是临时角色'),
      );
      final conv = data.conversations.first;
      conv
        ..tempPersonaEnabled = true
        ..tempPersonaId = 'persona2'
        ..tempRequirementEnabled = true
        ..tempRequirement = '只回答一个字';
      final prompt = buildSystemPrompt(data, conv);
      expect(prompt.contains('你是临时角色'), isTrue);
      expect(prompt.contains('你是助理'), isFalse);
      expect(prompt.contains('只回答一个字'), isTrue);
    });
  });

  group('Conversation branches', () {
    test('pathTo and deleteSubtree', () {
      final c = Conversation(id: 'c', title: 't');
      c.messages.addAll([
        ChatMessage(id: 'u1', role: 'user', content: 'q'),
        ChatMessage(id: 'a1', parentId: 'u1', role: 'assistant', content: '1'),
        ChatMessage(id: 'u2', parentId: 'a1', role: 'user', content: 'q2'),
        ChatMessage(id: 'a2', parentId: 'u2', role: 'assistant', content: '2'),
        ChatMessage(id: 'a1b', parentId: 'u1', role: 'assistant', content: 'alt'),
      ]);
      c.currentLeafId = 'a2';
      expect(c.pathTo('a2').map((e) => e.id).toList(), ['u1', 'a1', 'u2', 'a2']);
      expect(c.siblingsOf(c.messageById('a1')!).length, 2);
      c.deleteSubtree('u2');
      expect(c.messageById('u2'), isNull);
      expect(c.messageById('a2'), isNull);
      expect(c.currentLeafId, 'a1');
    });

    test('siblings and leafOf', () {
      final c = Conversation(id: 'c', title: 't');
      c.messages.addAll([
        ChatMessage(id: 'u1', role: 'user', content: 'q', createdAt: 1),
        ChatMessage(id: 'a1', parentId: 'u1', role: 'assistant', content: '1', createdAt: 2),
        ChatMessage(id: 'a2', parentId: 'u1', role: 'assistant', content: '2', createdAt: 3),
      ]);
      expect(c.siblingsOf(c.messageById('a1')!).length, 2);
      expect(c.leafOf('a1'), 'a1');
    });
  });

  group('Tools', () {
    test('memory and file tools', () async {
      final data = sampleData();
      final registry = ToolRegistry(data);
      final save = await registry.execute(
        'save_memory',
        jsonEncode({'content': '新记忆', 'tags': ['偏好']}),
      );
      expect(save.changed, isTrue);
      expect(data.memories.length, 2);
      final search = await registry.execute(
        'search_memory',
        jsonEncode({'query': '新记忆'}),
      );
      expect(search.text.contains('新记忆'), isTrue);
      final write = await registry.execute(
        'write_file',
        jsonEncode({'path': 'notes/b.md', 'content': '内容B'}),
      );
      expect(write.changed, isTrue);
      final read = await registry.execute(
        'read_file',
        jsonEncode({'path': 'notes/b.md'}),
      );
      expect(read.text.contains('内容B'), isTrue);
      final list = await registry.execute('list_files', '{}');
      expect(list.text.contains('notes/b.md'), isTrue);
      final del = await registry.execute(
        'delete_file',
        jsonEncode({'path': 'notes/b.md'}),
      );
      expect(del.changed, isTrue);
      expect(data.files.length, 1);
    });
  });
}
