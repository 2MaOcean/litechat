import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:litechat/api_client.dart';
import 'package:litechat/models.dart';
import 'package:litechat/prompt.dart';
import 'package:litechat/subscription_auth.dart';
import 'package:litechat/anthropic_client.dart';
import 'package:litechat/responses_client.dart';

import 'core_test.dart' show sampleData;

http.Response sse(List<String> events, {int status = 200}) => http.Response(
  events.map((e) => 'data: $e').join('\n\n'),
  status,
  headers: {'content-type': 'text/event-stream'},
);

ClaudeSubscriptionAuth claudeAuth(http.Client client) =>
    ClaudeSubscriptionAuth(client: client);

OpenAISubscriptionAuth openAiAuth(http.Client client) =>
    OpenAISubscriptionAuth(client: client);

void main() {
  group('Message attachments', () {
    MessageAttachment sampleAttachment() => MessageAttachment(
      id: 'a1',
      kind: 'image',
      mime: 'image/png',
      name: 'x.png',
      dataBase64: 'QUJD',
      size: 3,
    );

    test('message JSON roundtrip keeps attachments and signature', () {
      final m = ChatMessage(
        id: 'm1',
        role: 'user',
        content: 'look',
        attachments: [sampleAttachment()],
      );
      final copy = ChatMessage.fromJson(m.toJson());
      expect(copy.attachments.length, 1);
      expect(copy.attachments.first.mime, 'image/png');
      expect(copy.attachments.first.dataBase64, 'QUJD');
      final a = ChatMessage(
        id: 'a',
        role: 'assistant',
        content: 'hi',
        reasoning: 'think',
        thinkingSignature: 'sig',
      );
      final aCopy = ChatMessage.fromJson(a.toJson());
      expect(aCopy.thinkingSignature, 'sig');
    });

    test('prompt includes image parts and text fallback for audio/video', () {
      final data = sampleData();
      final conv = Conversation(id: 'c2', title: 't');
      conv.messages.add(
        ChatMessage(
          id: 'u',
          role: 'user',
          content: '看看',
          attachments: [
            sampleAttachment(),
            MessageAttachment(
              id: 'a2',
              kind: 'audio',
              mime: 'audio/wav',
              name: 'v.wav',
              dataBase64: 'QUJD',
              size: 3,
            ),
            MessageAttachment(
              id: 'a3',
              kind: 'video',
              mime: 'video/mp4',
              name: 'v.mp4',
              size: 100,
            ),
          ],
        ),
      );
      conv.currentLeafId = 'u';
      final msgs = buildApiMessages(data, conv, path: conv.activePath());
      final user = msgs.firstWhere((m) => m['role'] == 'user');
      final parts = user['content'] as List;
      expect(parts.any((p) => p['type'] == 'image_url'), isTrue);
      expect(parts.any((p) => p['type'] == 'input_audio'), isTrue);
      expect(parts.any((p) => p['type'] == 'text' && '${p['text']}'.contains('视频')), isTrue);
    });

    test('context summary hides older messages and is included in system prompt', () {
      final data = sampleData();
      final conv = Conversation(id: 'c3', title: 't');
      conv.messages.addAll([
        ChatMessage(id: 'u1', role: 'user', content: 'OLD_MESSAGE'),
        ChatMessage(id: 'a1', parentId: 'u1', role: 'assistant', content: 'old answer'),
        ChatMessage(id: 'u2', parentId: 'a1', role: 'user', content: 'NEW_MESSAGE'),
      ]);
      conv.currentLeafId = 'u2';
      conv.contextSummary = 'SUMMARY';
      conv.contextSummaryThrough = 'a1';
      final api = buildApiMessages(data, conv, path: conv.activePath());
      expect(api.first['content'].toString(), contains('SUMMARY'));
      final joined = jsonEncode(api);
      expect(joined, isNot(contains('OLD_MESSAGE')));
      expect(joined, contains('NEW_MESSAGE'));
    });
  });

  group('Subscription OAuth', () {
    test('Claude login builds authorize url and parses pasted code', () {
      final login = ClaudeSubscriptionAuth().startLogin();
      final uri = Uri.parse(login.authorizeUrl);
      expect(uri.queryParameters['client_id'], ClaudeSubscriptionAuth.clientId);
      expect(uri.queryParameters['code_challenge_method'], 'S256');
      expect(uri.queryParameters['redirect_uri'], contains('platform.claude.com'));
      expect(login.verifier.length, greaterThan(40));
      final parsed = ClaudeSubscriptionAuth.parsePastedCode('abc#xyz');
      expect(parsed.code, 'abc');
      expect(parsed.state, 'xyz');
      expect(ClaudeSubscriptionAuth.parsePastedCode('only').code, 'only');
    });

    test('Claude token exchange posts PKCE fields and parses tokens', () async {
      late Map<String, dynamic> body;
      final auth = claudeAuth(
        MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'access_token': 'at',
              'refresh_token': 'rt',
              'expires_in': 3600,
              'account': {'uuid': 'acc', 'plan_type': 'pro'},
            }),
            200,
          );
        }),
      );
      final tokens = await auth.exchangeCode(
        code: 'CODE',
        verifier: 'VERIFIER',
        state: 'state',
      );
      expect(body['grant_type'], 'authorization_code');
      expect(body['code'], 'CODE');
      expect(body['code_verifier'], 'VERIFIER');
      expect(body['client_id'], ClaudeSubscriptionAuth.clientId);
      expect(tokens.accessToken, 'at');
      expect(tokens.refreshToken, 'rt');
      expect(tokens.accountId, 'acc');
      expect(tokens.plan, 'pro');
    });

    test('OpenAI login builds Codex authorize url and extracts account id', () async {
      final login = OpenAISubscriptionAuth().startLogin();
      final uri = Uri.parse(login.authorizeUrl);
      expect(uri.queryParameters['client_id'], OpenAISubscriptionAuth.clientId);
      expect(uri.queryParameters['codex_cli_simplified_flow'], 'true');
      expect(uri.queryParameters['redirect_uri'], contains(':1455'));

      String jwtSegment(Map<String, dynamic> payload) =>
          base64Url.encode(utf8.encode(jsonEncode(payload))).replaceAll('=', '');
      final idToken =
          '${jwtSegment({'alg': 'none'})}.${jwtSegment({
            'https://api.openai.com/auth': {
              'chatgpt_account_id': 'acct-123',
              'chatgpt_plan_type': 'plus',
            },
          })}.sig';
      final auth = openAiAuth(
        MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['code_verifier'], 'v');
          return http.Response(
            jsonEncode({
              'access_token': 'at',
              'refresh_token': 'rt',
              'expires_in': 3600,
              'id_token': idToken,
            }),
            200,
          );
        }),
      );
      final tokens = await auth.exchangeCode(code: 'c', verifier: 'v');
      expect(tokens.accountId, 'acct-123');
      expect(tokens.plan, 'plus');
    });
  });

  group('Anthropic client', () {
    test('convertMessages maps tools and tool results, thinking signature', () {
      final client = AnthropicMessagesClient();
      final converted = client.convertMessages([
        {'role': 'system', 'content': 'sys'},
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'q'},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/png;base64,QUJD'},
            },
            {'type': 'input_audio', 'input_audio': {}},
          ],
        },
        {
          'role': 'assistant',
          'content': 'thinking out',
          'reasoning': 'my thought',
          '_thinking_signature': 'sig',
          'tool_calls': [
            {
              'id': 't1',
              'type': 'function',
              'function': {'name': 'ls-file', 'arguments': '{"path":""}'},
            },
          ],
        },
        {'role': 'tool', 'tool_call_id': 't1', 'content': 'result'},
      ], oauthSubscription: false);
      expect(converted.length, 3);
      expect(converted[0]['role'], 'user');
      final parts = converted[0]['content'] as List;
      expect(parts[1]['type'], 'image');
      expect(parts[1]['source']['data'], 'QUJD');
      expect(parts.any((p) => p['type'] == 'text' && '${p['text']}'.contains('音频')), isTrue);
      final assistant = converted[1]['content'] as List;
      expect(assistant[0]['type'], 'thinking');
      expect(assistant[0]['signature'], 'sig');
      expect(assistant.any((p) => p['type'] == 'tool_use'), isTrue);
      expect(converted[2]['content'][0]['type'], 'tool_result');
      expect(converted[2]['content'][0]['tool_use_id'], 't1');
    });

    test('streamChat handles thinking, text and tool_use SSE', () async {
      final client = AnthropicMessagesClient(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['thinking']['budget_tokens'], 2048);
          expect(body['max_tokens'], greaterThan(2048));
          expect(request.headers['x-api-key'], 'key');
          expect(body['system'], isA<List>());
          expect(body['tools'], isA<List>());
          return http.Response(
            [
              'event: message_start',
              'data: {"type":"message_start","message":{"usage":{"input_tokens":10,"output_tokens":0}}}',
              'event: content_block_start',
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}',
              'event: content_block_delta',
              'data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}',
              'event: content_block_delta',
              'data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig"}}',
              'event: content_block_stop',
              'data: {"type":"content_block_stop","index":0}',
              'event: content_block_start',
              'data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}',
              'event: content_block_delta',
              'data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"hello"}}',
              'event: content_block_stop',
              'data: {"type":"content_block_stop","index":1}',
              'event: content_block_start',
              'data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t1","name":"ls-file"}}',
              'event: content_block_delta',
              'data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"path\\":\\"\\"}"}}',
              'event: content_block_stop',
              'data: {"type":"content_block_stop","index":2}',
              'event: message_delta',
              'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":20}}',
              'event: message_stop',
              'data: {"type":"message_stop"}',
            ].join('\n'),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      final provider = Provider(
        id: 'p',
        name: 'Claude',
        baseUrl: 'https://api.anthropic.com',
        apiKey: 'key',
        format: 'anthropic',
      );
      final result = await client.streamChat(
        provider: provider,
        model: 'claude-sonnet-4',
        messages: [
          {'role': 'system', 'content': 'sys'},
          {'role': 'user', 'content': 'hi'},
        ],
        tools: [
          {
            'type': 'function',
            'function': {'name': 'ls-file', 'description': 'd', 'parameters': {}},
          },
        ],
        reasoningEffort: 'low',
      );
      expect(result.content, 'hello');
      expect(result.reasoning, 'hmm');
      expect(result.thinkingSignature, 'sig');
      expect(result.toolCalls.single.name, 'ls-file');
      expect(result.toolCalls.single.arguments, '{"path":""}');
      expect(result.usage?['prompt_tokens'], 10);
    });
  });

  group('Responses client', () {
    test('convertInput maps multimodal parts and tool calls', () {
      final client = ResponsesClient();
      final input = client.convertInput([
        {'role': 'system', 'content': 'sys'},
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'q'},
            {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,QUJD'}},
            {'type': 'input_audio', 'input_audio': {}},
          ],
        },
        {'role': 'assistant', 'content': 'answer', 'tool_calls': [
          {'id': 't1', 'type': 'function', 'function': {'name': 'ls', 'arguments': '{}'}},
        ]},
        {'role': 'tool', 'tool_call_id': 't1', 'content': 'res'},
      ]);
      expect(input.length, 4);
      final userParts = input[0]['content'] as List;
      expect(userParts[1], {'type': 'input_image', 'image_url': 'data:image/png;base64,QUJD'});
      expect(input[2]['type'], 'function_call');
      expect(input[3]['type'], 'function_call_output');
    });
  });

  group('OpenAI compatibility', () {
    test('streamChat forwards generation parameters and reasoning_effort', () async {
      late Map<String, dynamic> body;
      final client = ChatApiClient(
        client: MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      final provider = Provider(
        id: 'p',
        name: 'OpenAI',
        baseUrl: 'https://api.openai.com',
        apiKey: 'k',
      );
      final result = await client.streamChat(
        provider: provider,
        model: 'gpt-4o',
        messages: [
          {'role': 'user', 'content': 'hi'},
        ],
        temperature: 0.5,
        topP: 0.8,
        maxTokens: 512,
        reasoningEffort: 'high',
      );
      expect(body['temperature'], 0.5);
      expect(body['top_p'], 0.8);
      expect(body['max_tokens'], 512);
      expect(body['reasoning_effort'], 'high');
      expect(result.content, 'ok');
    });
  });

  group('Settings & merge fields', () {
    test('AppSettings and Conversation JSON keep new fields', () {
      final s = AppSettings(
        contextAutoCompress: true,
        contextAutoCompressChars: 12345,
        voiceAutoSpeak: true,
        voiceAutoSend: false,
      );
      final restored = AppSettings.fromJson(s.toJson());
      expect(restored.contextAutoCompress, isTrue);
      expect(restored.contextAutoCompressChars, 12345);
      expect(restored.voiceAutoSpeak, isTrue);
      expect(restored.voiceAutoSend, isFalse);

      final c = Conversation(id: 'c', title: 't');
      c.reasoningEffort = 'high';
      c.temperature = 0.6;
      c.topP = 0.9;
      c.maxTokens = 2048;
      final copy = Conversation.fromJson(c.toJson());
      expect(copy.reasoningEffort, 'high');
      expect(copy.temperature, 0.6);
      expect(copy.topP, 0.9);
      expect(copy.maxTokens, 2048);
    });

    test('Provider JSON keeps format and authMode', () {
      final p = Provider(id: 'p', name: 'n', baseUrl: 'b', format: 'anthropic', authMode: 'claude-oauth');
      final copy = Provider.fromJson(p.toJson());
      expect(copy.format, 'anthropic');
      expect(copy.authMode, 'claude-oauth');
    });
  });
}
