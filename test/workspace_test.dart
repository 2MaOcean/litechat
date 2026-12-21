import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'dart:io';

import 'package:litechat/data.dart';
import 'package:litechat/secrets.dart';
import 'package:litechat/state.dart';
import 'package:litechat/image_gen.dart';
import 'package:litechat/models.dart';
import 'package:litechat/prompt.dart';
import 'package:litechat/sync_pack.dart';
import 'package:litechat/tools.dart';
import 'package:litechat/workspace_files.dart';

import 'core_test.dart' show sampleData;

Future<Uint8List> _encode(AppData data) =>
    SyncPack.encode(data, 'workspace-pass');

Future<AppData> _decode(List<int> bytes) =>
    SyncPack.decode(Uint8List.fromList(bytes), 'workspace-pass');

void main() {
  _controllerTests();
  group('WorkspaceFile binary', () {
    test('text and binary files round-trip through JSON', () {
      final text = WorkspaceFile(path: 'a.txt', content: 'hello', mime: 'text/plain');
      expect(text.isBinary, isFalse);
      expect(text.isText, isTrue);
      expect(text.size, 5);
      final back = WorkspaceFile.fromJson(text.toJson());
      expect(back.content, 'hello');

      final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      final bin = WorkspaceFile(
        path: 'pic.png',
        dataBase64: base64Encode(bytes),
        mime: 'image/png',
      );
      expect(bin.isBinary, isTrue);
      expect(bin.isImage, isTrue);
      expect(bin.isText, isFalse);
      expect(bin.size, 5);
      final backBin = WorkspaceFile.fromJson(bin.toJson());
      expect(base64Decode(backBin.dataBase64), bytes);
      expect(backBin.mime, 'image/png');
    });

    test('workspaceFileFromBytes stores text as content and binary as base64', () {
      final text = workspaceFileFromBytes(
        path: 'logs/app.log',
        bytes: utf8.encode('错误日志\nline 2'),
      );
      expect(text.isBinary, isFalse);
      expect(text.content, '错误日志\nline 2');
      expect(text.mime, 'text/plain');

      final noExt = workspaceFileFromBytes(
        path: 'LICENSE',
        bytes: utf8.encode('MIT License'),
      );
      expect(noExt.isBinary, isFalse);
      expect(noExt.content, 'MIT License');

      final png = workspaceFileFromBytes(
        path: 'pics/a.png',
        bytes: [0x89, 0x50, 0x4E, 0x47, 0x00, 0x00],
      );
      expect(png.isBinary, isTrue);
      expect(png.mime, 'image/png');

      final wav = workspaceFileFromBytes(
        path: 'voice.wav',
        bytes: [0x52, 0x49, 0x46, 0x46, 0x00],
      );
      expect(wav.isBinary, isTrue);
      expect(wav.isAudio, isTrue);
    });

    test('files over the 10MB limit are rejected', () {
      final big = Uint8List(maxWorkspaceFileBytes + 1);
      expect(
        () => workspaceFileFromBytes(path: 'big.bin', bytes: big),
        throwsA(isA<WorkspaceFileException>()),
      );
    });

    test('text MIME and extension detection', () {
      expect(workspaceMimeForName('a.txt'), 'text/plain');
      expect(workspaceMimeForName('a.log'), 'text/plain');
      expect(workspaceMimeForName('Dockerfile'), 'application/octet-stream');
      expect(workspaceMimeForName('a.png'), 'image/png');
      expect(workspaceMimeForName('a.mp4'), 'video/mp4');
    });

    test('workspaceFileAsAttachment preserves kind and bytes', () {
      final file = WorkspaceFile(
        path: 'pics/a.png',
        dataBase64: base64Encode([9, 8, 7]),
        mime: 'image/png',
      );
      final att = workspaceFileAsAttachment(file);
      expect(att, isNotNull);
      expect(att!.kind, 'image');
      expect(att.name, 'a.png');
      expect(base64Decode(att.dataBase64), [9, 8, 7]);
    });
  });

  group('Workspace binary sync', () {
    test('binary file survives sync pack encode/decode', () async {
      final data = AppData.empty();
      data.files.add(
        WorkspaceFile(
          path: 'pics/a.png',
          dataBase64: base64Encode([1, 2, 3, 4]),
          mime: 'image/png',
        ),
      );
      final bytes = await _encode(data);
      final decoded = await _decode(bytes);
      final file = decoded.fileByPath('pics/a.png');
      expect(file, isNotNull);
      expect(file!.isBinary, isTrue);
      expect(base64Decode(file.dataBase64), [1, 2, 3, 4]);
    });
  });

  group('Text attachment detection', () {
    test('isTextFile matches txt, log, no extension and code files', () {
      MessageAttachment make(String name, String mime, {String kind = 'file'}) =>
          MessageAttachment(id: 'a', kind: kind, mime: mime, name: name);
      expect(make('notes.txt', 'text/plain').isTextFile, isTrue);
      expect(make('app.log', 'application/octet-stream').isTextFile, isTrue);
      expect(make('README', 'application/octet-stream').isTextFile, isTrue);
      expect(make('data.json', 'application/json').isTextFile, isTrue);
      expect(make('main.dart', 'application/octet-stream').isTextFile, isTrue);
      expect(make('pic.png', 'image/png').isTextFile, isFalse);
      expect(make('clip.mp4', 'video/mp4').isTextFile, isFalse);
      expect(make('sound.wav', 'audio/wav').isTextFile, isFalse);
      expect(make('doc.pdf', 'application/pdf').isTextFile, isFalse);
      expect(make('x.txt', 'text/plain', kind: 'image').isTextFile, isFalse);
    });
  });

  group('Text attachment prompt', () {
    test('text file content is inlined for the model', () {
      final data = sampleData();
      final conv = data.conversations.first;
      final msg = ChatMessage(
        id: 'u_text',
        parentId: conv.currentLeafId,
        role: 'user',
        content: '看看这个',
        attachments: [
          MessageAttachment(
            id: 'a1',
            kind: 'file',
            mime: 'text/plain',
            name: 'notes.txt',
            dataBase64: base64Encode(utf8.encode('第一行\n第二行')),
            size: 13,
          ),
        ],
      );
      conv.messages.add(msg);
      final api = buildApiMessages(data, conv, path: [msg]);
      final last = api.last;
      final parts = last['content'] as List;
      final text = parts
          .whereType<Map>()
          .map((e) => e['text']?.toString() ?? '')
          .join('\n');
      expect(text, contains('notes.txt'));
      expect(text, contains('第一行'));
      expect(text, contains('第二行'));
    });

    test('long text attachments are truncated', () {
      final big = 'x' * (maxInlineTextAttachmentChars + 100);
      final msg = ChatMessage(
        id: 'u',
        role: 'user',
        content: 'read',
        attachments: [
          MessageAttachment(
            id: 'a',
            kind: 'file',
            mime: 'text/plain',
            name: 'big.log',
            dataBase64: base64Encode(utf8.encode(big)),
          ),
        ],
      );
      final data = AppData.empty();
      final conv = Conversation(id: 'c', title: 't');
      conv.messages.add(msg);
      conv.currentLeafId = msg.id;
      data.conversations.add(conv);
      final api = buildApiMessages(data, conv, path: [msg]);
      final parts = api.last['content'] as List;
      final joined = parts
          .whereType<Map>()
          .map((e) => e['text']?.toString() ?? '')
          .join();
      expect(joined.length, lessThan(big.length));
      expect(joined, contains('已截断'));
    });
  });

  group('New workspace tools', () {
    test('current-time tool is always available in schemas', () {
      final data = sampleData();
      final registry = ToolRegistry(data);
      final names = registry
          .schemas(memory: false, files: false, web: false)
          .map((s) => ((s['function'] as Map)['name']) as String)
          .toList();
      expect(names, contains('current-time'));
      expect(names, isNot(contains('show-file')));
    });

    test('generate-image schema is only added when available', () {
      final data = sampleData();
      final registry = ToolRegistry(data);
      final names = registry
          .schemas(memory: false, files: true, image: false)
          .map((s) => ((s['function'] as Map)['name']) as String)
          .toList();
      expect(names, isNot(contains('generate-image')));
    });

    test('current-time returns a date and UTC', () async {
      final data = sampleData();
      final registry = ToolRegistry(data);
      final out = await registry.execute('current-time', '{}');
      expect(out.text, contains('当前本地时间'));
      expect(out.text, contains('UTC'));
    });

    test('show-file returns the image as an attachment', () async {
      final data = sampleData();
      data.files.add(
        WorkspaceFile(
          path: 'pics/cat.png',
          dataBase64: base64Encode([1, 2, 3]),
          mime: 'image/png',
        ),
      );
      final registry = ToolRegistry(data);
      final out = await registry.execute('show-file', '{"path":"pics/cat.png"}');
      expect(out.text, contains('pics/cat.png'));
      expect(out.attachments.length, 1);
      expect(out.attachments.first.kind, 'image');
    });

    test('show-file rejects missing file and oversized file', () async {
      final data = sampleData();
      data.files.add(
        WorkspaceFile(
          path: 'big.bin',
          dataBase64: base64Encode(Uint8List(6 * 1024 * 1024 + 1)),
          mime: 'application/octet-stream',
        ),
      );
      final registry = ToolRegistry(data);
      await expectLater(
        registry.execute('show-file', '{"path":"none.png"}'),
        throwsA(isA<ToolException>()),
      );
      await expectLater(
        registry.execute('show-file', '{"path":"big.bin"}'),
        throwsA(isA<ToolException>()),
      );
    });

    test('generate-image tool saves to workspace and returns attachment', () async {
      final data = sampleData();
      final registry = ToolRegistry(
        data,
        generateImage: (prompt) async => GeneratedImage(
          bytes: Uint8List.fromList([7, 7, 7]),
          mime: 'image/png',
          text: 'done',
        ),
      );
      final schema = registry.schemas(
        memory: false,
        files: true,
        image: true,
      );
      expect(
        schema.any(
          (s) => ((s['function'] as Map)['name']) == 'generate-image',
        ),
        isTrue,
      );
      final out = await registry.execute(
        'generate-image',
        '{"prompt":"a cat","path":"pics/cat.png"}',
      );
      expect(data.fileByPath('pics/cat.png'), isNotNull);
      expect(out.changed, isTrue);
      expect(out.attachments.length, 1);
      expect(base64Decode(out.attachments.first.dataBase64), [7, 7, 7]);
    });

    test('generate-image without callback explains how to configure', () async {
      final data = sampleData();
      final registry = ToolRegistry(data);
      await expectLater(
        registry.execute('generate-image', '{"prompt":"x"}'),
        throwsA(
          isA<ToolException>().having(
            (e) => e.message,
            'message',
            contains('生图'),
          ),
        ),
      );
    });

    test('binary workspace file cannot be overwritten by write_file', () async {
      final data = sampleData();
      data.files.add(
        WorkspaceFile(
          path: 'pics/a.png',
          dataBase64: base64Encode([1]),
          mime: 'image/png',
        ),
      );
      final registry = ToolRegistry(data);
      await expectLater(
        registry.execute(
          'write_file',
          jsonEncode({'path': 'pics/a.png', 'content': 'x'}),
        ),
        throwsA(isA<ToolException>()),
      );
      final read = await registry.execute(
        'read_file',
        jsonEncode({'path': 'pics/a.png'}),
      );
      expect(read.text, contains('二进制'));
    });

    test('ls-file lists binary files as bytes', () async {
      final data = sampleData();
      data.files.add(
        WorkspaceFile(
          path: 'pics/a.png',
          dataBase64: base64Encode([1, 2, 3]),
          mime: 'image/png',
        ),
      );
      final registry = ToolRegistry(data);
      final ls = await registry.execute('ls-file', '{}');
      expect(ls.text, contains('pics/a.png'));
      expect(ls.text, contains('图片'));
    });
  });
}

// ---------- Controller-level workspace tests ----------
class _MemorySecrets extends SecretStore {
  _MemorySecrets(Directory dir) : super(dir);
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

Future<ChatController> _controllerFor() async {
  final dir = await Directory.systemTemp.createTemp('lc_ws');
  final store = LocalStore(dir);
  final controller = ChatController(
    store: store,
    secrets: _MemorySecrets(dir),
  );
  controller.data = AppData.empty();
  controller.data.deviceId = 'test';
  return controller;
}

void _controllerTests() {
  group('Workspace folders and queue', () {
    test('create folder stores all parent paths', () async {
      final controller = await _controllerFor();
      await controller.createWorkspaceFolder('notes/2026/q1');
      expect(controller.data.folders, containsAll(['notes', 'notes/2026', 'notes/2026/q1']));
    });

    test('rename folder updates files and nested folders', () async {
      final controller = await _controllerFor();
      await controller.createWorkspaceFolder('docs/old');
      await controller.saveWorkspaceFile(
        WorkspaceFile(
          path: 'docs/old/a.png',
          dataBase64: base64Encode([1, 2, 3]),
          mime: 'image/png',
        ),
      );
      await controller.renameWorkspaceFolder('docs', 'papers');
      expect(controller.data.fileByPath('docs/old/a.png'), isNull);
      final moved = controller.data.fileByPath('papers/old/a.png');
      expect(moved, isNotNull);
      expect(moved!.isBinary, isTrue);
      expect(controller.data.folders, containsAll(['papers', 'papers/old']));
      expect(controller.data.folders, isNot(contains('docs')));
      expect(controller.data.folders.any((d) => d.startsWith('docs/')), isFalse);
    });

    test('delete folder removes files, nested folders and marks tombstones', () async {
      final controller = await _controllerFor();
      await controller.createWorkspaceFolder('docs/sub');
      await controller.saveWorkspaceFile(
        WorkspaceFile(path: 'docs/sub/a.txt', content: 'hi'),
      );
      await controller.deleteWorkspaceFolder('docs');
      expect(controller.data.files, isEmpty);
      expect(controller.data.folders, isEmpty);
      expect(controller.data.tombstones.files['docs/sub/a.txt'], isNotNull);
      expect(controller.data.tombstones.files['dir:docs/sub'], isNotNull);
    });

    test('rename workspace file keeps binary data and writes tombstones', () async {
      final controller = await _controllerFor();
      final file = WorkspaceFile(
        path: 'pics/cat.png',
        dataBase64: base64Encode([1, 2, 3]),
        mime: 'image/png',
      );
      await controller.saveWorkspaceFile(file);
      await controller.renameWorkspaceFile(file, 'dog.png');
      expect(controller.data.fileByPath('pics/cat.png'), isNull);
      final moved = controller.data.fileByPath('pics/dog.png');
      expect(moved, isNotNull);
      expect(moved!.isImage, isTrue);
      expect(base64Decode(moved.dataBase64), [1, 2, 3]);
      expect(controller.data.tombstones.files['pics/cat.png'], isNotNull);
    });

    test('queued attachments are handed to the conversation once', () async {
      final controller = await _controllerFor();
      final a = MessageAttachment(
        id: 'a',
        kind: 'file',
        mime: 'text/plain',
        name: 'x.txt',
        dataBase64: base64Encode([1]),
      );
      await controller.queueAttachmentForConversation('c1', a);
      expect(controller.takeQueuedAttachments('c1').single.id, 'a');
      expect(controller.takeQueuedAttachments('c1'), isEmpty);
    });
  });
}
