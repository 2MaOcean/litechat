import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

class StreamDelta {
  StreamDelta(this.content, this.reasoning);
  final String content;
  final String reasoning;
}

class ToolCallDelta {
  ToolCallDelta({required this.index, this.id, this.name, this.arguments});
  final int index;
  final String? id;
  final String? name;
  final String? arguments;
}

class StreamResult {
  String content = '';
  String reasoning = '';
  String thinkingSignature = '';
  String? finishReason;
  Map<String, dynamic>? usage;
  final List<ToolCallInfo> toolCalls = [];
}

/// OpenAI 兼容 Chat Completions 客户端（流式）。
class ChatApiClient {
  ChatApiClient({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static String normalizeBaseUrl(String baseUrl) {
    var base = baseUrl.trim();
    if (base.isEmpty) return '';
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    // 用户可能填了完整的 /chat/completions 或 /v1
    final lower = base.toLowerCase();
    if (lower.endsWith('/chat/completions')) return base;
    // 已带版本号的地址（/v1、/v4、/api/paas/v4、/compatible-mode/v1 等）直接补 /chat/completions
    final uri = Uri.tryParse(base);
    final path = (uri?.path ?? '').toLowerCase();
    if (RegExp(r'/v\d+[a-z0-9]*$').hasMatch(path) ||
        path.endsWith('/openai') ||
        path.endsWith('/compatible-mode')) {
      return '$base/chat/completions';
    }
    return '$base/v1/chat/completions';
  }

  static String modelsUrl(String baseUrl) {
    final chat = normalizeBaseUrl(baseUrl);
    if (chat.endsWith('/chat/completions')) {
      return '${chat.substring(0, chat.length - '/chat/completions'.length)}/models';
    }
    return '$chat/models';
  }

  Map<String, String> _headers(Provider provider) => {
    'Content-Type': 'application/json',
    if (provider.apiKey.trim().isNotEmpty)
      'Authorization': 'Bearer ${provider.apiKey.trim()}',
    'Accept': 'text/event-stream',
  };

  /// 获取模型列表。部分兼容服务不提供 /models，此方法会抛出 ApiException。
  Future<List<String>> listModels(Provider provider) async {
    final url = modelsUrl(provider.baseUrl);
    if (url.isEmpty || provider.baseUrl.trim().isEmpty) {
      throw ApiException('请先填写 Base URL');
    }
    try {
      final res = await _client
          .get(Uri.parse(url), headers: _headers(provider))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw ApiException(_errorMessage(res), statusCode: res.statusCode);
      }
      final json = jsonDecode(res.body);
      final list = <String>[];
      if (json is Map && json['data'] is List) {
        for (final item in json['data'] as List) {
          if (item is Map && item['id'] is String) {
            list.add(item['id'] as String);
          }
        }
      } else if (json is Map && json['models'] is List) {
        for (final item in json['models'] as List) {
          if (item is Map) {
            final id = item['id'] ?? item['name'];
            if (id is String) list.add(id);
          }
        }
      }
      list.sort();
      return list;
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('请求模型列表超时');
    } catch (e) {
      throw ApiException('获取模型列表失败：$e');
    }
  }

  /// 流式对话。工具调用的增量会累积到 [StreamResult.toolCalls]。
  Future<StreamResult> streamChat({
    required Provider provider,
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    void Function(StreamDelta delta)? onDelta,
    void Function(ToolCallDelta delta)? onToolCall,
    Future<void>? cancelSignal,
    double? temperature,
    double? topP,
    int? maxTokens,
    String? reasoningEffort,
  }) async {
    final url = normalizeBaseUrl(provider.baseUrl);
    if (url.isEmpty) {
      throw ApiException('请先在设置中配置 API Base URL');
    }
    if (model.trim().isEmpty) {
      throw ApiException('请先选择模型');
    }
    final body = <String, dynamic>{
      'model': model.trim(),
      'messages': messages,
      'stream': true,
      if (tools != null && tools.isNotEmpty) 'tools': tools,
      if (tools != null && tools.isNotEmpty) 'tool_choice': 'auto',
      if (temperature != null) 'temperature': temperature,
      if (topP != null) 'top_p': topP,
      if (maxTokens != null) 'max_tokens': maxTokens,
      if (reasoningEffort != null && reasoningEffort.isNotEmpty)
        'reasoning_effort': reasoningEffort,
    };
    final requestClient = _client;
    StreamSubscription<List<int>>? sub;
    final result = StreamResult();
    final toolBuffers = <int, ToolCallInfo>{};
    var sawAnyChunk = false;
    var gotDone = false;
    var cancelled = false;
    final cancelCompleter = Completer<void>();
    var cancelSignalled = false;
    cancelSignal?.then((_) {
      if (cancelSignalled) return;
      cancelSignalled = true;
      cancelled = true;
      if (!cancelCompleter.isCompleted) cancelCompleter.complete();
    }).catchError((Object _) {});

    try {
      final req = http.Request('POST', Uri.parse(url));
      req.headers.addAll(_headers(provider));
      req.body = jsonEncode(body);
      // 建立连接与等待响应头最多 60 秒；用户停止时立即中断。
      final res = await requestClient
          .send(req)
          .timeout(const Duration(seconds: 60));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final text = await ResBytes.read(res.stream);
        throw ApiException(
          _errorMessageText(text, res.reasonPhrase),
          statusCode: res.statusCode,
        );
      }
      final contentType = res.headers['content-type'] ?? '';
      if (!contentType.contains('text/event-stream')) {
        // 非流式响应（部分兼容服务忽略 stream 参数）
        final text = await ResBytes.read(res.stream);
        final trimmed = text.trimLeft();
        if (trimmed.startsWith('data:') || trimmed.startsWith('event:')) {
          // 有些兼容服务返回 SSE 但 Content-Type 不准确
          final lineBuffer = _SseLineBuffer();
          for (final line in lineBuffer.add(text)) {
            _processSseLine(line, result, toolBuffers, onDelta, onToolCall,
                () => sawAnyChunk = true, () => gotDone = true);
          }
          for (final line in lineBuffer.flush()) {
            _processSseLine(line, result, toolBuffers, onDelta, onToolCall,
                () => sawAnyChunk = true, () => gotDone = true);
          }
          result.toolCalls.addAll(toolBuffers.values);
          if (!sawAnyChunk && !gotDone) {
            throw ApiException('接口没有返回任何数据，请检查 Base URL 和模型名称');
          }
          return result;
        }
        _parseNonStreamJson(text, result);
        return result;
      }
      final lineBuffer = _SseLineBuffer();
      final completer = Completer<void>();
      sub = res.stream.listen(
        (bytes) {
          if (cancelled) return;
          final text = utf8.decode(bytes, allowMalformed: true);
          for (final line in lineBuffer.add(text)) {
            if (cancelled) return;
            _processSseLine(line, result, toolBuffers, onDelta, onToolCall, () {
              sawAnyChunk = true;
            }, () {
              gotDone = true;
            });
          }
        },
        onError: (Object e, StackTrace st) {
          if (!completer.isCompleted) completer.completeError(e, st);
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );
      // 停止按钮：取消订阅并结束等待
      unawaited(
        cancelCompleter.future.then((_) async {
          try {
            await sub?.cancel();
          } catch (_) {}
        }),
      );
      await Future.any([
        completer.future,
        cancelCompleter.future.then((_) {
          if (!completer.isCompleted) completer.complete();
        }),
      ]);
      if (cancelled) {
        try {
          await sub.cancel();
        } catch (_) {}
        throw ApiException('已停止生成');
      }
      for (final line in lineBuffer.flush()) {
        _processSseLine(line, result, toolBuffers, onDelta, onToolCall, () {
          sawAnyChunk = true;
        }, () {
          gotDone = true;
        });
      }
      if (!sawAnyChunk && !gotDone) {
        throw ApiException('接口没有返回任何数据，请检查 Base URL 和模型名称');
      }
      result.toolCalls.addAll(toolBuffers.values);
      return result;
    } on ApiException {
      rethrow;
    } catch (e) {
      if (cancelled) throw ApiException('已停止生成');
      throw ApiException('请求失败：$e');
    }
  }

  void _processSseLine(
    String line,
    StreamResult result,
    Map<int, ToolCallInfo> toolBuffers,
    void Function(StreamDelta)? onDelta,
    void Function(ToolCallDelta)? onToolCall,
    void Function() onChunk,
    void Function() onDone,
  ) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith(':')) return;
    final data = trimmed.startsWith('data:')
        ? trimmed.substring(5).trim()
        : trimmed;
    if (data.isEmpty) return;
    if (data == '[DONE]') {
      onDone();
      return;
    }
    try {
      _handleChunk(jsonDecode(data), result, toolBuffers, onDelta, onToolCall);
      onChunk();
    } on ApiException {
      // 服务端在流里返回了明确的错误（例如额度不足 / 模型不存在），需要交给上层显示
      rethrow;
    } catch (_) {
      // 忽略无法解析的行；无效信息不会影响最终结果
    }
  }

  void _parseNonStreamJson(String text, StreamResult result) {
    final json = jsonDecode(text);
    if (json is! Map) throw ApiException('接口返回格式不正确');
    if (json['error'] is Map) {
      throw ApiException(_errorFromMap(json['error']));
    }
    final choices = json['choices'];
    if (choices is List && choices.isNotEmpty) {
      final choice = choices.first as Map;
      final message = choice['message'];
      if (message is Map) {
        if (message['content'] is String) {
          result.content = message['content'] as String;
        }
        if (message['reasoning_content'] is String) {
          result.reasoning = message['reasoning_content'] as String;
        }
        if (message['tool_calls'] is List) {
          for (final tc in message['tool_calls'] as List) {
            if (tc is Map) {
              result.toolCalls.add(_toolCallFrom(tc));
            }
          }
        }
      }
      result.finishReason = choice['finish_reason'] as String?;
    }
    if (json['usage'] is Map) {
      result.usage = (json['usage'] as Map).map(
        (k, v) => MapEntry(k.toString(), v),
      );
    }
  }

  ToolCallInfo _toolCallFrom(Map tc) {
    final fn = tc['function'] is Map ? tc['function'] as Map : const {};
    final args = fn['arguments'];
    return ToolCallInfo(
      id: (tc['id'] as String?) ?? newId(),
      name: (fn['name'] as String?) ?? '',
      arguments: args is String ? args : (args == null ? '' : jsonEncode(args)),
    );
  }

  void _handleChunk(
    dynamic decoded,
    StreamResult result,
    Map<int, ToolCallInfo> toolBuffers,
    void Function(StreamDelta)? onDelta,
    void Function(ToolCallDelta)? onToolCall,
  ) {
    if (decoded is! Map) return;
    if (decoded['error'] is Map) {
      throw ApiException(_errorFromMap(decoded['error']));
    }
    if (decoded['usage'] is Map) {
      result.usage = (decoded['usage'] as Map).map(
        (k, v) => MapEntry(k.toString(), v),
      );
    }
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return;
    final choice = choices.first;
    if (choice is! Map) return;
    final finish = choice['finish_reason'];
    if (finish is String) result.finishReason = finish;
    final delta = choice['delta'];
    if (delta is! Map) return;
    final content = delta['content'];
    final reasoning = delta['reasoning_content'] ?? delta['reasoning'];
    if (content is String && content.isNotEmpty) {
      result.content += content;
      onDelta?.call(StreamDelta(content, ''));
    }
    if (reasoning is String && reasoning.isNotEmpty) {
      result.reasoning += reasoning;
      onDelta?.call(StreamDelta('', reasoning));
    }
    final toolCalls = delta['tool_calls'];
    if (toolCalls is List) {
      for (final tc in toolCalls) {
        if (tc is! Map) continue;
        final index = tc['index'] is int ? tc['index'] as int : 0;
        final entry = toolBuffers.putIfAbsent(index, () {
          final fn = tc['function'] is Map ? tc['function'] as Map : const {};
          return ToolCallInfo(
            id: (tc['id'] as String?) ?? newId(),
            name: (fn['name'] as String?) ?? '',
          );
        });
        if ((entry.id.isEmpty) && tc['id'] is String) {
          entry.id = tc['id'] as String;
        }
        final fn = tc['function'];
        if (fn is Map) {
          if (fn['name'] is String && (fn['name'] as String).isNotEmpty) {
            entry.name = fn['name'] as String;
          }
          if (fn['arguments'] is String) {
            final arg = fn['arguments'] as String;
            entry.arguments += arg;
          }
        }
        onToolCall?.call(
          ToolCallDelta(
            index: index,
            id: tc['id'] as String?,
            name: fn is Map ? fn['name'] as String? : null,
            arguments: fn is Map ? fn['arguments'] as String? : null,
          ),
        );
      }
    }
  }

  String _errorMessage(http.Response res) => _errorMessageText(res.body, res.reasonPhrase);

  String _errorMessageText(String body, String? reason) {
    try {
      final json = jsonDecode(body);
      if (json is Map && json['error'] is Map) return _errorFromMap(json['error']);
      if (json is Map && json['error'] is String) return json['error'] as String;
      if (json is Map && json['message'] is String) return json['message'] as String;
    } catch (_) {}
    return body.isNotEmpty ? body : (reason ?? '请求失败');
  }

  String _errorFromMap(dynamic error) {
    if (error is Map) {
      if (error['message'] is String) return error['message'] as String;
      if (error['error'] is Map) return _errorFromMap(error['error']);
      return jsonEncode(error);
    }
    return error.toString();
  }
}

class ResBytes {
  static Future<String> read(Stream<List<int>> stream) async {
    final bytes = <int>[];
    await for (final chunk in stream) {
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}

/// 按行切分 SSE 文本流，兼容 \r\n 以及跨 chunk 的行。
class _SseLineBuffer {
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
