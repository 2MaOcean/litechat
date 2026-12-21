import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:litechat/data.dart';
import 'package:litechat/image_gen.dart';
import 'package:litechat/merge.dart';
import 'package:litechat/models.dart';
import 'package:litechat/config.dart';

AppDataWithTwo() {
  final data = AppData.empty();
  data.deviceId = 'a';
  final c = Conversation(id: 'c1', title: '对话', updatedAt: 100);
  c.messages.add(ChatMessage(id: 'u1', role: 'user', content: 'hi'));
  c.currentLeafId = 'u1';
  data.conversations.add(c);
  return data;
}

void main() {
  group('Conversation merge conflict choices', () {
    test('useLocal keeps local version, useRemote keeps remote version', () {
      final local = AppDataWithTwo();
      final remote = AppDataWithTwo();
      remote.conversations.first.title = '远程标题';
      remote.conversations.first.updatedAt = 200;

      final useLocal = MergeEngine.merge(
        local,
        remote,
        conversationChoices: {'c1': 'useLocal'},
      );
      expect(useLocal.conversations.length, 1);
      expect(useLocal.conversations.first.title, '对话');

      final useRemote = MergeEngine.merge(
        local,
        remote,
        conversationChoices: {'c1': 'useRemote'},
      );
      expect(useRemote.conversations.length, 1);
      expect(useRemote.conversations.first.title, '远程标题');
    });

    test('fork keeps local and adds remote copy as a new conversation', () {
      final local = AppDataWithTwo();
      final remote = AppDataWithTwo();
      remote.conversations.first.title = '远程标题';
      remote.conversations.first.updatedAt = 200;
      final forked = MergeEngine.merge(
        local,
        remote,
        conversationChoices: {'c1': 'fork'},
      );
      expect(forked.conversations.length, 2);
      final titles = forked.conversations.map((c) => c.title).toList();
      expect(titles, contains('对话'));
      expect(titles, contains('远程标题（远程分支）'));
      expect(forked.conversations.where((c) => c.id == 'c1').length, 1);
      final copy = forked.conversations.firstWhere(
        (c) => c.title.contains('远程分支'),
      );
      expect(copy.id, isNot('c1'));
      expect(copy.messages.single.content, 'hi');
    });
  });

  group('Device-local settings', () {
    test('LAN server switch and address do not leak from remote', () {
      final local = AppDataWithTwo();
      local.settings
        ..updatedAt = 100
        ..lanSyncEnabled = true
        ..lanSyncPort = 17546
        ..lanServerUrl = '192.168.1.5:17546';
      final remote = AppDataWithTwo();
      remote.settings
        ..updatedAt = 200
        ..lanSyncEnabled = false
        ..lanSyncPort = 12345
        ..lanServerUrl = '10.0.0.8:12345';
      final merged = MergeEngine.merge(local, remote);
      expect(merged.settings.lanSyncEnabled, isTrue);
      expect(merged.settings.lanSyncPort, 17546);
      expect(merged.settings.lanServerUrl, '192.168.1.5:17546');
    });

    test('image provider settings still follow the newer side', () {
      final local = AppDataWithTwo();
      local.settings
        ..updatedAt = 100
        ..imageProvider = 'gemini'
        ..imageModel = 'old-model';
      final remote = AppDataWithTwo();
      remote.settings
        ..updatedAt = 200
        ..imageProvider = 'openai'
        ..imageModel = 'gpt-image-1';
      final merged = MergeEngine.merge(local, remote);
      expect(merged.settings.imageProvider, 'openai');
      expect(merged.settings.imageModel, 'gpt-image-1');
    });
  });

  group('ImageGenerator', () {
    test('Gemini parses inlineData image', () async {
      Uint8List? bytes;
      final client = ImageGenerator(
        client: MockClient((request) async {
          expect(request.url.host, 'generativelanguage.googleapis.com');
          expect(request.url.path, contains('gemini-2.5-flash-image'));
          expect(request.headers['x-goog-api-key'], 'key');
          expect(request.body, contains('"responseModalities":["TEXT","IMAGE"]'));
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'done'},
                      {
                        'inlineData': {
                          'mimeType': 'image/png',
                          'data': base64Encode([1, 2, 3]),
                        },
                      },
                    ],
                  },
                  'finishReason': 'STOP',
                },
              ],
            }),
            200,
          );
        }),
      );
      final image = await client.gemini(apiKey: 'key', prompt: 'cat');
      expect(image.mime, 'image/png');
      expect(image.bytes, [1, 2, 3]);
      expect(image.text, contains('done'));
      bytes = image.bytes;
      expect(bytes, isNotNull);
    });

    test('Gemini reports safety block and missing image', () async {
      final blocked = ImageGenerator(
        client: MockClient((request) async => http.Response(
          jsonEncode({
            'promptFeedback': {'blockReason': 'SAFETY'},
          }),
          200,
        )),
      );
      await expectLater(
        blocked.gemini(apiKey: 'key', prompt: 'x'),
        throwsA(
          isA<ImageGenException>().having(
            (e) => e.message,
            'message',
            contains('安全策略'),
          ),
        ),
      );
      final noImage = ImageGenerator(
        client: MockClient((request) async => http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'cannot draw that'},
                  ],
                },
              },
            ],
          }),
          200,
        )),
      );
      await expectLater(
        noImage.gemini(apiKey: 'key', prompt: 'x'),
        throwsA(isA<ImageGenException>()),
      );
    });

    test('OpenAI compatible parses b64_json', () async {
      final client = ImageGenerator(
        client: MockClient((request) async {
          expect(request.url.path, '/v1/images/generations');
          expect(request.headers['authorization'], 'Bearer key');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['model'], 'gpt-image-1');
          return http.Response(
            jsonEncode({
              'data': [
                {'b64_json': base64Encode([7, 8, 9])},
              ],
            }),
            200,
          );
        }),
      );
      final image = await client.openAiCompatible(apiKey: 'key', prompt: 'cat');
      expect(image.bytes, [7, 8, 9]);
    });

    test('OpenAI compatible surfaces API errors', () async {
      final client = ImageGenerator(
        client: MockClient((request) async => http.Response(
          jsonEncode({
            'error': {'message': 'model not found'},
          }),
          404,
        )),
      );
      await expectLater(
        client.openAiCompatible(apiKey: 'key', prompt: 'cat'),
        throwsA(
          isA<ImageGenException>().having(
            (e) => e.message,
            'message',
            contains('model not found'),
          ),
        ),
      );
    });
  });

  test('public OneDrive client id is available when nothing configured', () {
    expect(effectiveOneDriveClientId(''), kPublicOneDriveClientId);
    expect(kPublicOneDriveClientId, isNotEmpty);
    expect(effectiveOneDriveClientId('custom-id'), 'custom-id');
  });
}
