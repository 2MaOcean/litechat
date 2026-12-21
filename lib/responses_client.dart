import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'models.dart';

/// OpenAI Responses API 客户端，用于 ChatGPT 订阅（Codex）账号。
///
/// ChatGPT 订阅访问的是 `https://chatgpt.com/backend-api/codex/responses`，
/// 使用 Responses 请求格式（input 数组 / 扁平工具定义），并需要
/// `chatgpt-account-id` 与 `originator` 请求头。只在订阅模式下使用。
class ResponsesClient {
  ResponsesClient({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static String endpointFor(String baseUrl) {
    var base = baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) base = 'https://chatgpt.com/backend-api/codex';
    final lower = base.toLowerCase();
    if (lower.endsWith('/responses')) return base;
    return '$base/responses';
  }

  List<Map<String, dynamic>> convertInput(List<Map<String, dynamic>> messages) {
    final out = <Map<String, dynamic>>[];
    for (final m in messages) {
      final role = m['role'];
      if (role == 'system' || role == 'developer') continue;
      if (role == 'user') {
        final content = m['content'];
        final parts = <Map<String, dynamic>>[];
        if (content is String) {
          parts.add({'type': 'input_text', 'text': content});
        } else if (content is List) {
          for (final p in content) {
            if (p is! Map) continue;
            if (p['type'] == 'text') {
              parts.add({'type': 'input_text', 'text': p['text']?.toString() ?? ''});
            } else if (p['type'] == 'image_url') {
              final url = p['image_url'] is Map
                  ? (p['image_url'] as Map)['url']?.toString() ?? ''
                  : '';
              if (url.isNotEmpty) {
                parts.add({'type': 'input_image', 'image_url': url});
              }
            } else if (p['type'] == 'input_audio') {
              parts.add({
                'type': 'input_text',
                'text': '音频附件：ChatGPT 订阅接口不支持音频输入，请告知用户改用文字或图片。',
              });
            }
          }
        }
        out.add({'role': 'user', 'content': parts});
      } else if (role == 'assistant') {
        final content = m['content'];
        if (content is String && content.trim().isNotEmpty) {
          out.add({
            'role': 'assistant',
            'content': [
              {'type': 'output_text', 'text': content},
            ],
          });
        }
        final toolCalls = m['tool_calls'];
        if (toolCalls is List) {
          for (final call in toolCalls) {
            if (call is! Map) continue;
            final fn = call['function'] is Map ? call['function'] as Map : const {};
            var args = fn['arguments'];
            if (args is Map) args = jsonEncode(args);
            out.add({
              'type': 'function_call',
              'call_id': call['id']?.toString() ?? newId(),
              'name': fn['name']?.toString() ?? '',
              'arguments': args?.toString() ?? '{}',
            });
          }
        }
      } else if (role == 'tool') {
        out.add({
          'type': 'function_call_output',
          'call_id': m['tool_call_id']?.toString() ?? '',
          'output': m['content']?.toString() ?? '',
        });
      }
    }
    return out;
  }

  static List<Map<String, dynamic>> convertTools(List<Map<String, dynamic>> tools) {
    final out = <Map<String, dynamic>>[];
    for (final t in tools) {
      final fn = t['function'];
      if (fn is! Map) continue;
      out.add({
        'type': 'function',
        'name': fn['name']?.toString() ?? '',
        'description': fn['description']?.toString() ?? '',
        'parameters': fn['parameters'] is Map
            ? fn['parameters']
            : {'type': 'object', 'properties': <String, dynamic>{}},
      });
    }
    return out;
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
    String? accountId,
  }) async {
    final token = (accessToken ?? provider.apiKey).trim();
    if (token.isEmpty) throw ApiException('请先登录 ChatGPT 订阅账号');
    final systemParts = <String>[];
    for (final m in messages) {
      if (m['role'] == 'system' || m['role'] == 'developer') {
        final c = m['content'];
        if (c is String && c.trim().isNotEmpty) systemParts.add(c);
      }
    }
    final effort = reasoningEffort?.trim() ?? '';
    final body = <String, dynamic>{
      'model': model.trim(),
      'input': convertInput(messages),
      'instructions': systemParts.join('\n\n'),
      'stream': true,
      'store': false,
      'parallel_tool_calls': true,
      if (tools != null && tools.isNotEmpty) 'tools': convertTools(tools),
      if (temperature != null) 'temperature': temperature,
      if (maxTokens != null) 'max_output_tokens': maxTokens,
      if (effort.isNotEmpty && effort != 'off' && effort != 'none')
        'reasoning': {'effort': effort, 'summary': 'auto'},
    };
    if (provider.baseUrl.trim().isEmpty) {
      // 默认订阅端点
    }
    final request = http.Request('POST', Uri.parse(endpointFor(provider.baseUrl)));
    request.headers.addAll({
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      'Authorization': 'Bearer $token',
      'OpenAI-Beta': 'responses=experimental',
      'originator': 'codex_cli_rs',
      'version': '0.179.0',
      if ((accountId ?? '').trim().isNotEmpty)
        'chatgpt-account-id': accountId!.trim(),
    });
    request.body = jsonEncode(body);
    final result = StreamResult();
    final calls = <String, ToolCallInfo>{};
    final callOrder = <String>[];
    final argBuffers = <String, StringBuffer>{};
    var sawChunk = false;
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
    var partial = '';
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
      final done = Completer<void>();
      void handleLine(String line) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith(':')) return;
        if (!trimmed.startsWith('data:')) return;
        final data = trimmed.substring(5).trim();
        if (data.isEmpty || data == '[DONE]') return;
        dynamic decoded;
        try {
          decoded = jsonDecode(data);
        } catch (_) {
          return;
        }
        if (decoded is! Map) return;
        final type = decoded['type']?.toString() ?? '';
        if (type == 'response.output_text.delta') {
          final text = decoded['delta']?.toString() ?? '';
          if (text.isNotEmpty) {
            result.content += text;
            sawChunk = true;
            onDelta?.call(StreamDelta(text, ''));
          }
        } else if (type == 'response.reasoning_summary_text.delta' ||
            type == 'response.reasoning_text.delta') {
          final text = decoded['delta']?.toString() ?? '';
          if (text.isNotEmpty) {
            result.reasoning += text;
            sawChunk = true;
            onDelta?.call(StreamDelta('', text));
          }
        } else if (type == 'response.output_item.added') {
          final item = decoded['item'];
          if (item is Map && item['type'] == 'function_call') {
            final id = item['call_id']?.toString() ?? item['id']?.toString() ?? newId();
            calls[id] = ToolCallInfo(
              id: id,
              name: item['name']?.toString() ?? '',
              arguments: '',
            );
            callOrder.add(id);
            argBuffers[id] = StringBuffer();
          }
        } else if (type == 'response.function_call_arguments.delta') {
          final id = decoded['call_id']?.toString() ??
              decoded['item_id']?.toString() ??
              '';
          final buf = argBuffers[id];
          if (buf != null) buf.write(decoded['delta']?.toString() ?? '');
        } else if (type == 'response.function_call_arguments.done') {
          final id = decoded['call_id']?.toString() ?? '';
          final buf = argBuffers[id];
          if (buf != null && decoded['arguments'] is String) {
            buf
              ..clear()
              ..write(decoded['arguments']);
          }
        } else if (type == 'response.output_item.done') {
          final item = decoded['item'];
          if (item is Map && item['type'] == 'function_call') {
            final id = item['call_id']?.toString() ?? item['id']?.toString() ?? '';
            final call = calls[id];
            if (call != null) {
              if (item['name'] is String) call.name = item['name'] as String;
              if (item['arguments'] is String) call.arguments = item['arguments'] as String;
            }
          }
        } else if (type == 'response.completed') {
          final response = decoded['response'];
          if (response is Map) {
            if (response['usage'] is Map) {
              final u = response['usage'] as Map;
              result.usage = {
                'prompt_tokens': u['input_tokens'],
                'completion_tokens': u['output_tokens'],
                'total_tokens': u['total_tokens'],
              };
            }
            if (response['status'] is String) {
              result.finishReason = response['status'] as String;
            }
          }
          if (!done.isCompleted) done.complete();
        } else if (type == 'response.failed' || type == 'error') {
          String msg = 'ChatGPT 订阅接口返回错误';
          final err = decoded['error'] ?? (decoded['response'] is Map
              ? (decoded['response'] as Map)['error']
              : null);
          if (err is Map && err['message'] != null) msg = err['message'].toString();
          if (!done.isCompleted) done.completeError(ApiException(msg));
        }
      }

      sub = res.stream.listen(
        (bytes) {
          if (cancelled) return;
          partial += utf8.decode(bytes, allowMalformed: true);
          while (true) {
            final idx = partial.indexOf('\n');
            if (idx < 0) break;
            var line = partial.substring(0, idx);
            if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
            partial = partial.substring(idx + 1);
            handleLine(line);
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
      if (partial.trim().isNotEmpty) handleLine(partial);
      if (cancelled) throw ApiException('已停止生成');
      if (!sawChunk && result.content.isEmpty && callOrder.isEmpty && result.reasoning.isEmpty) {
        throw ApiException('接口没有返回任何数据，请检查订阅登录或模型名称');
      }
      for (final id in callOrder) {
        final call = calls[id]!;
        call.arguments = argBuffers[id]?.toString() ?? call.arguments;
        result.toolCalls.add(call);
      }
      return result;
    } on ApiException {
      rethrow;
    } catch (e) {
      if (cancelled) throw ApiException('已停止生成');
      throw ApiException('请求失败：$e');
    }
  }

  String _errorMessage(String body, int status) {
    try {
      final json = jsonDecode(body);
      if (json is Map) {
        if (json['error'] is Map) {
          final msg = (json['error'] as Map)['message'];
          if (msg != null) return msg.toString();
        }
        if (json['detail'] != null) return json['detail'].toString();
      }
    } catch (_) {}
    return body.isNotEmpty ? body : '请求失败（HTTP $status）';
  }
}
