import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'models.dart';

/// Claude 原生 Messages API（流式）。支持扩展思考、工具调用、图片与 PDF。
/// [oauthBeta] 为 true 时按 Claude Code 订阅登录的要求携带 beta 头。
class AnthropicMessagesClient {
  AnthropicMessagesClient({http.Client? client})
    : _client = client ?? http.Client();

  final http.Client _client;

  static String endpointFor(String baseUrl) {
    var base = baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) base = 'https://api.anthropic.com';
    final lower = base.toLowerCase();
    if (lower.endsWith('/v1/messages')) return base;
    if (lower.endsWith('/v1')) return '$base/messages';
    return '$base/v1/messages';
  }

  List<Map<String, dynamic>> convertMessages(
    List<Map<String, dynamic>> openAiMessages, {
    required bool oauthSubscription,
  }) {
    // OpenAI 的 system 消息合并为 Anthropic 顶层 system 字段；连续同角色消息合并。
    final systemParts = <String>[];
    final out = <Map<String, dynamic>>[];
    void add(String role, List<Map<String, dynamic>> blocks) {
      if (blocks.isEmpty) return;
      if (out.isNotEmpty && out.last['role'] == role) {
        (out.last['content'] as List).addAll(blocks);
      } else {
        out.add({'role': role, 'content': blocks});
      }
    }

    for (final m in openAiMessages) {
      final role = m['role'];
      if (role == 'system' || role == 'developer') {
        final content = m['content'];
        if (content is String && content.trim().isNotEmpty) {
          systemParts.add(content);
        }
        continue;
      }
      if (role == 'user') {
        final content = m['content'];
        final blocks = <Map<String, dynamic>>[];
        if (content is String) {
          blocks.add({'type': 'text', 'text': content});
        } else if (content is List) {
          for (final part in content) {
            if (part is! Map) continue;
            final type = part['type'];
            if (type == 'text') {
              blocks.add({'type': 'text', 'text': part['text']?.toString() ?? ''});
            } else if (type == 'image_url') {
              final url = part['image_url'] is Map
                  ? (part['image_url'] as Map)['url']?.toString() ?? ''
                  : '';
              final parsed = _parseDataUrl(url);
              if (parsed != null) {
                blocks.add({
                  'type': 'image',
                  'source': {
                    'type': 'base64',
                    'media_type': parsed.$1,
                    'data': parsed.$2,
                  },
                });
              }
            } else if (type == 'input_audio') {
              final labels = '音频附件：当前 Claude 接口不支持音频输入，'
                  '请告知用户改用文字或图片。';
              blocks.add({'type': 'text', 'text': labels});
            }
          }
        }
        add('user', blocks);
        continue;
      }
      if (role == 'assistant') {
        final blocks = <Map<String, dynamic>>[];
        final reasoning = m['reasoning'] as String? ?? '';
        final signature = m['_thinking_signature'] as String? ?? '';
        if (reasoning.isNotEmpty && signature.isNotEmpty) {
          blocks.add({
            'type': 'thinking',
            'thinking': reasoning,
            'signature': signature,
          });
        }
        final content = m['content'];
        if (content is String && content.trim().isNotEmpty) {
          blocks.add({'type': 'text', 'text': content});
        }
        final toolCalls = m['tool_calls'];
        if (toolCalls is List) {
          for (final call in toolCalls) {
            if (call is! Map) continue;
            final fn = call['function'] is Map ? call['function'] as Map : const {};
            var args = fn['arguments'];
            Map<String, dynamic> input = <String, dynamic>{};
            if (args is String && args.trim().isNotEmpty) {
              try {
                final decoded = jsonDecode(args);
                if (decoded is Map) {
                  input = decoded.map((k, v) => MapEntry(k.toString(), v));
                }
              } catch (_) {}
            } else if (args is Map) {
              input = args.map((k, v) => MapEntry(k.toString(), v));
            }
            blocks.add({
              'type': 'tool_use',
              'id': call['id']?.toString() ?? newId(),
              'name': fn['name']?.toString() ?? '',
              'input': input,
            });
          }
        }
        add('assistant', blocks);
        continue;
      }
      if (role == 'tool') {
        final id = m['tool_call_id']?.toString() ?? '';
        final content = m['content'];
        final text = content is String ? content : '$content';
        add('user', [
          {
            'type': 'tool_result',
            'tool_use_id': id,
            'content': text,
          },
        ]);
      }
    }
    return out;
  }

  static (String, String)? _parseDataUrl(String url) {
    final idx = url.indexOf('base64,');
    if (!url.startsWith('data:') || idx < 0) return null;
    var mime = url.substring(5, idx);
    if (mime.contains(';')) mime = mime.split(';').first;
    final data = url.substring(idx + 7);
    if (data.isEmpty) return null;
    return (mime.isEmpty ? 'image/png' : mime, data);
  }

  static List<Map<String, dynamic>> convertTools(List<Map<String, dynamic>> tools) {
    final out = <Map<String, dynamic>>[];
    for (final t in tools) {
      final fn = t['function'];
      if (fn is! Map) continue;
      final params = fn['parameters'];
      out.add({
        'name': fn['name']?.toString() ?? '',
        'description': fn['description']?.toString() ?? '',
        'input_schema': params is Map
            ? params
            : {'type': 'object', 'properties': <String, dynamic>{}},
      });
    }
    return out;
  }

  /// 获取 Claude 可用模型（GET /v1/models）。
  Future<List<String>> listModels(Provider provider, {String? accessToken}) async {
    final oauth = provider.authMode == 'claude-oauth';
    final token = (oauth ? (accessToken ?? provider.apiKey) : provider.apiKey)
        .trim();
    if (token.isEmpty) throw ApiException('请先配置 Claude 登录或 API Key');
    var base = provider.baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) base = 'https://api.anthropic.com';
    if (base.toLowerCase().endsWith('/v1')) base = base.substring(0, base.length - 3);
    final uri = Uri.parse('$base/v1/models?limit=100');
    final res = await _client
        .get(
          uri,
          headers: {
            'anthropic-version': '2023-06-01',
            if (oauth) 'Authorization': 'Bearer $token',
            if (!oauth) 'x-api-key': token,
            if (oauth) 'anthropic-beta': 'claude-code-20250219,oauth-2025-04-20',
          },
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiException(
        _errorMessage(res.body, res.statusCode),
        statusCode: res.statusCode,
      );
    }
    final json = jsonDecode(res.body);
    final list = <String>[];
    if (json is Map && json['data'] is List) {
      for (final item in json['data'] as List) {
        if (item is Map && item['id'] is String) {
          list.add(item['id'] as String);
        }
      }
    }
    list.sort();
    return list;
  }

  Future<StreamResult> streamChat({
    required Provider provider,
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    void Function(StreamDelta delta)? onDelta,
    Future<void>? cancelSignal,
    double? temperature,
    double? topP,
    int? maxTokens,
    String? reasoningEffort,
    String? accessToken,
  }) async {
    final oauth = provider.authMode == 'claude-oauth';
    final token = oauth ? (accessToken ?? provider.apiKey) : provider.apiKey;
    if (token.trim().isEmpty) throw ApiException('请先配置 Claude 登录或 API Key');
    final url = endpointFor(provider.baseUrl);
    final body = <String, dynamic>{
      'model': model.trim(),
      'messages': convertMessages(messages, oauthSubscription: oauth),
      'max_tokens': maxTokens ?? 8192,
      'stream': true,
    };
    final systemParts = <String>[];
    for (final m in messages) {
      if (m['role'] == 'system' || m['role'] == 'developer') {
        final c = m['content'];
        if (c is String && c.isNotEmpty) systemParts.add(c);
      }
    }
    if (oauth) {
      // 订阅令牌按要求只能配合 Claude Code 客户端的系统提示使用。
      systemParts.insert(0, 'You are Claude Code, Anthropic\'s official CLI for Claude.');
    }
    if (systemParts.isNotEmpty) {
      body['system'] = [
        {
          'type': 'text',
          'text': systemParts.join('\n\n'),
        },
      ];
    }
    if (temperature != null) body['temperature'] = temperature;
    if (topP != null) body['top_p'] = topP;
    if (tools != null && tools.isNotEmpty) {
      body['tools'] = convertTools(tools);
    }
    final effort = reasoningEffort?.trim() ?? '';
    if (effort.isNotEmpty && effort != 'off') {
      final budget = switch (effort) {
        'minimal' => 1024,
        'low' => 2048,
        'medium' => 8192,
        _ => 16000,
      };
      body['thinking'] = {'type': 'enabled', 'budget_tokens': budget};
      // 启用思考时 max_tokens 必须大于 budget_tokens
      if ((body['max_tokens'] as int) <= budget) {
        body['max_tokens'] = budget + 2048;
      }
      body.remove('temperature');
      body.remove('top_p');
    }
    final beta = oauth
        ? 'claude-code-20250219,oauth-2025-04-20,interleaved-thinking-2025-05-14'
        : 'interleaved-thinking-2025-05-14';
    final request = http.Request('POST', Uri.parse(url));
    request.headers.addAll({
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      'anthropic-version': '2023-06-01',
      'anthropic-beta': beta,
      if (oauth) 'Authorization': 'Bearer ${token.trim()}',
      if (!oauth) 'x-api-key': token.trim(),
      if (oauth) 'User-Agent': 'claude-cli/2.0.0 (external, cli)',
    });
    request.body = jsonEncode(body);
    final result = StreamResult();
    final blockTypes = <int, String>{};
    final toolByBlock = <int, ToolCallInfo>{};
    final toolInputs = <int, StringBuffer>{};
    final thinking = StringBuffer();
    String signature = '';
    var cancelled = false;
    final cancelCompleter = Completer<void>();
    var cancelSignalled = false;
    cancelSignal?.then((_) {
      if (cancelSignalled) return;
      cancelSignalled = true;
      cancelled = true;
      if (!cancelCompleter.isCompleted) cancelCompleter.complete();
    }).catchError((Object _) {});
    StreamSubscription<List<int>>? sub;
    try {
      final res = await _client
          .send(request)
          .timeout(const Duration(seconds: 60));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final text = await ResBytes.read(res.stream);
        throw ApiException(
          _errorMessage(text, res.statusCode),
          statusCode: res.statusCode,
        );
      }
      final buffer = _SseLines();
      final done = Completer<void>();
      sub = res.stream.listen(
        (bytes) {
          if (cancelled) return;
          for (final line in buffer.add(utf8.decode(bytes, allowMalformed: true))) {
            final doneNow = _handleSseLine(
              line,
              result,
              blockTypes,
              toolByBlock,
              toolInputs,
              thinking,
              (sig) => signature = sig,
              onDelta,
              () {},
            );
            if (doneNow && !done.isCompleted) done.complete();
          }
        },
        onError: (Object e, StackTrace st) {
          if (!done.isCompleted) done.completeError(e, st);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      unawaited(
        cancelCompleter.future.then((_) async {
          try {
            await sub?.cancel();
          } catch (_) {}
        }),
      );
      await Future.any([
        done.future,
        cancelCompleter.future.then((_) {
          if (!done.isCompleted) done.complete();
        }),
      ]);
      for (final line in buffer.flush()) {
        _handleSseLine(
          line,
          result,
          blockTypes,
          toolByBlock,
          toolInputs,
          thinking,
          (sig) => signature = sig,
          onDelta,
          () {},
        );
      }
      if (cancelled) throw ApiException('已停止生成');
      result.reasoning = thinking.toString();
      if (signature.isNotEmpty) result.thinkingSignature = signature;
      final blocks = toolByBlock.keys.toList()..sort();
      result.toolCalls
        ..clear()
        ..addAll(blocks.map((k) => toolByBlock[k]!));
      return result;
    } on ApiException {
      rethrow;
    } catch (e) {
      if (cancelled) throw ApiException('已停止生成');
      throw ApiException('请求失败：$e');
    }
  }

  bool _handleSseLine(
    String line,
    StreamResult result,
    Map<int, String> blockTypes,
    Map<int, ToolCallInfo> toolByBlock,
    Map<int, StringBuffer> toolInputs,
    StringBuffer thinking,
    void Function(String signature) onSignature,
    void Function(StreamDelta delta)? onDelta,
    void Function() onDone,
  ) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith(':')) return false;
    if (trimmed.startsWith('event:')) return trimmed.substring(6).trim() == 'message_stop';
    final data = trimmed.startsWith('data:') ? trimmed.substring(5).trim() : trimmed;
    if (data.isEmpty || data == '[DONE]') return false;
    dynamic decoded;
    try {
      decoded = jsonDecode(data);
    } catch (_) {
      return false;
    }
    if (decoded is! Map) return false;
    final type = decoded['type'];
    if (type == 'error') {
      final err = decoded['error'];
      throw ApiException(
        err is Map ? (err['message']?.toString() ?? 'Claude 接口返回错误') : '$err',
      );
    }
    if (type == 'message_start') {
      final message = decoded['message'];
      if (message is Map && message['usage'] is Map) {
        result.usage = {
          'prompt_tokens': (message['usage'] as Map)['input_tokens'],
          'completion_tokens': (message['usage'] as Map)['output_tokens'],
          'cache_read_input_tokens':
              (message['usage'] as Map)['cache_read_input_tokens'],
          'cache_creation_input_tokens':
              (message['usage'] as Map)['cache_creation_input_tokens'],
        };
      }
      return false;
    }
    if (type == 'content_block_start') {
      final idx = (decoded['index'] as num?)?.toInt() ?? 0;
      final block = decoded['content_block'];
      if (block is Map) {
        final bt = block['type']?.toString() ?? '';
        blockTypes[idx] = bt;
        if (bt == 'tool_use') {
          toolByBlock[idx] = ToolCallInfo(
            id: block['id']?.toString() ?? newId(),
            name: block['name']?.toString() ?? '',
            arguments: '',
          );
          toolInputs[idx] = StringBuffer();
        } else if (bt == 'thinking') {
          final t = block['thinking']?.toString() ?? '';
          if (t.isNotEmpty) {
            thinking.write(t);
            onDelta?.call(StreamDelta('', t));
          }
          final sig = block['signature']?.toString() ?? '';
          if (sig.isNotEmpty) onSignature(sig);
        }
      }
      return false;
    }
    if (type == 'content_block_delta') {
      final idx = (decoded['index'] as num?)?.toInt() ?? 0;
      final delta = decoded['delta'];
      if (delta is! Map) return false;
      final dt = delta['type']?.toString() ?? '';
      if (dt == 'text_delta') {
        final text = delta['text']?.toString() ?? '';
        if (text.isNotEmpty) {
          result.content += text;
          onDelta?.call(StreamDelta(text, ''));
        }
      } else if (dt == 'thinking_delta') {
        final text = delta['thinking']?.toString() ?? '';
        if (text.isNotEmpty) {
          thinking.write(text);
          onDelta?.call(StreamDelta('', text));
        }
      } else if (dt == 'signature_delta') {
        onSignature(delta['signature']?.toString() ?? '');
      } else if (dt == 'input_json_delta') {
        if (toolInputs.containsKey(idx)) {
          final partial = delta['partial_json']?.toString() ?? '';
          toolInputs[idx]!.write(partial);
        }
      }
      return false;
    }
    if (type == 'content_block_stop') {
      final idx = (decoded['index'] as num?)?.toInt() ?? 0;
      final call = toolByBlock[idx];
      if (call != null) {
        call.arguments = toolInputs[idx]!.toString();
      }
      return false;
    }
    if (type == 'message_delta') {
      final delta = decoded['delta'];
      if (delta is Map) {
        final stop = delta['stop_reason'];
        if (stop is String) result.finishReason = stop;
      }
      final usage = decoded['usage'];
      if (usage is Map) {
        result.usage = {
          ...?result.usage,
          'completion_tokens': usage['output_tokens'],
        };
      }
      return false;
    }
    return type == 'message_stop';
  }

  String _errorMessage(String body, int status) {
    try {
      final json = jsonDecode(body);
      if (json is Map && json['error'] is Map) {
        final msg = (json['error'] as Map)['message'];
        if (msg != null) return msg.toString();
      }
    } catch (_) {}
    return body.isNotEmpty ? body : '请求失败（HTTP $status）';
  }
}

class _SseLines {
  String _partial = '';
  List<String> add(String chunk) {
    _partial += chunk;
    final lines = <String>[];
    while (true) {
      final idx = _partial.indexOf('\n');
      if (idx < 0) break;
      var line = _partial.substring(0, idx);
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      lines.add(line);
      _partial = _partial.substring(idx + 1);
    }
    return lines;
  }

  List<String> flush() {
    final rest = _partial.trim();
    _partial = '';
    return rest.isEmpty ? <String>[] : [rest];
  }
}
