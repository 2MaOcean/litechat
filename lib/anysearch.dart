import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// AnySearch API 异常（网络、鉴权、额度、参数等）。
class AnySearchException implements Exception {
  AnySearchException(this.message);
  final String message;
  @override
  String toString() => message;
}

class AnySearchResult {
  AnySearchResult({
    required this.title,
    required this.url,
    this.snippet = '',
    this.content = '',
    this.publishedAt = '',
  });

  final String title;
  final String url;
  final String snippet;
  final String content;
  final String publishedAt;
}

class AnySearchResponse {
  AnySearchResponse({
    required this.results,
    this.requestId = '',
    this.totalResults = 0,
    this.searchTimeMs = 0,
    this.usedAccount = false,
  });

  final List<AnySearchResult> results;
  final String requestId;
  final int totalResults;
  final int searchTimeMs;
  final bool usedAccount;
}

class AnySearchExtract {
  AnySearchExtract({
    required this.url,
    required this.title,
    required this.content,
    this.requestId = '',
    this.usedAccount = false,
  });

  final String url;
  final String title;
  final String content;
  final String requestId;
  final bool usedAccount;
}

/// AnySearch（api.anysearch.com）客户端。
/// - 不配置 API Key 时使用匿名额度；
/// - 配置 Key 后发送 `Authorization: Bearer <key>`，使用账号额度。
class AnySearchClient {
  AnySearchClient({
    http.Client? client,
    this.baseUrl = defaultBaseUrl,
    this.apiKey,
  }) : _client = client ?? http.Client();

  static const String defaultBaseUrl = 'https://api.anysearch.com';
  final http.Client _client;
  final String baseUrl;
  final Future<String?> Function()? apiKey;

  static const String anonymousExhaustedHint =
      'AnySearch 匿名免费额度已用完。可以稍后再试（每日 00:00 UTC 重置），'
      '或在「设置 → 联网搜索」中填写 AnySearch API Key 使用账号额度。';

  Future<String?> _resolveKey() async {
    final resolver = apiKey;
    return resolver == null ? null : await resolver();
  }

  Map<String, String> _headers(String? key) => {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    if (key != null && key.trim().isNotEmpty)
      'Authorization': 'Bearer ${key.trim()}',
  };

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body, {
    required int timeoutSeconds,
  }) async {
    final key = await _resolveKey();
    http.Response res;
    try {
      res = await _client
          .post(_uri(path), headers: _headers(key), body: jsonEncode(body))
          .timeout(Duration(seconds: timeoutSeconds));
    } on TimeoutException {
      throw AnySearchException('AnySearch 请求超时，请检查网络后重试');
    } catch (e) {
      throw AnySearchException('AnySearch 网络请求失败：$e');
    }
    if (res.statusCode == 402) {
      throw AnySearchException(
        key != null && key.trim().isNotEmpty
            ? 'AnySearch 账号额度已用完，请在 anysearch.com 控制台查看用量或升级套餐'
            : anonymousExhaustedHint,
      );
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw AnySearchException(
        key != null && key.trim().isNotEmpty
            ? 'AnySearch API Key 无效、已过期或没有权限，请在设置中检查或重新填写'
            : 'AnySearch 拒绝访问（401/403）',
      );
    }
    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      json = decoded is Map
          ? decoded.map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{};
    } catch (_) {
      throw AnySearchException(
        'AnySearch 返回了无法解析的内容（HTTP ${res.statusCode}）',
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg = json['message'] ?? json['error_message'] ?? json['error'];
      throw AnySearchException(
        'AnySearch 请求失败（HTTP ${res.statusCode}）：${msg ?? '未知错误'}',
      );
    }
    final code = json['code'];
    if (code is num && code != 0) {
      final msg = json['message'] ?? json['error_message'] ?? json['error'];
      throw AnySearchException('AnySearch 请求失败：${msg ?? 'code=$code'}');
    }
    return json;
  }

  /// 通用 / 垂直搜索。tag 与 params 为可选的 AnySearch 高级字段。
  Future<AnySearchResponse> search({
    required String query,
    int maxResults = 5,
    String? tag,
    Map<String, dynamic>? params,
    String? zone,
    String? language,
    String format = 'markdown',
    bool includeContent = true,
    int timeoutSeconds = 45,
  }) async {
    if (query.trim().isEmpty) {
      throw AnySearchException('搜索关键词不能为空');
    }
    // 注意：AnySearch 的 /v1/search 没有 include_content 参数，
    // 正文由服务端在可用时随结果返回；这里只发送服务端支持的字段。
    final body = <String, dynamic>{
      'query': query.trim(),
      'max_results': maxResults.clamp(1, 10),
      if (tag != null && tag.trim().isNotEmpty) 'tag': tag.trim(),
      if (params != null && params.isNotEmpty) 'params': params,
      if (zone != null && zone.trim().isNotEmpty) 'zone': zone.trim(),
      if (language != null && language.trim().isNotEmpty)
        'language': language.trim(),
      if (format.isNotEmpty) 'format': format,
    };
    final json = await _post('/v1/search', body, timeoutSeconds: timeoutSeconds);
    final data = json['data'];
    final rawResults = data is Map && data['results'] is List
        ? data['results'] as List
        : const <dynamic>[];
    final results = <AnySearchResult>[];
    for (final raw in rawResults) {
      if (raw is! Map) continue;
      final m = raw.map((k, v) => MapEntry(k.toString(), v));
      final url = (m['url'] as String? ?? '').trim();
      if (url.isEmpty) continue;
      final title = (m['title'] as String? ?? '').trim();
      results.add(
        AnySearchResult(
          title: title.isEmpty ? Uri.tryParse(url)?.host ?? url : title,
          url: url,
          snippet: (m['snippet'] as String? ?? '').trim(),
          content: includeContent ? (m['content'] as String? ?? '').trim() : '',
          publishedAt: (m['published_at'] as String? ?? '').trim(),
        ),
      );
    }
    final metadata = data is Map && data['metadata'] is Map
        ? (data['metadata'] as Map).map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    final key = await _resolveKey();
    return AnySearchResponse(
      results: results,
      requestId: (json['request_id'] as String? ?? '').trim(),
      totalResults: metadata['total_results'] is num
          ? (metadata['total_results'] as num).toInt()
          : results.length,
      searchTimeMs: metadata['search_time_ms'] is num
          ? (metadata['search_time_ms'] as num).toInt()
          : 0,
      usedAccount: key != null && key.trim().isNotEmpty,
    );
  }

  /// 抓取并清洗一个公开网页（Markdown/文本）。
  Future<AnySearchExtract> extract({
    required String url,
    int timeoutSeconds = 45,
  }) async {
    final cleaned = url.trim();
    if (cleaned.isEmpty) throw AnySearchException('网页地址不能为空');
    final json = await _post(
      '/v1/extract',
      {'url': cleaned},
      timeoutSeconds: timeoutSeconds,
    );
    final data = json['data'];
    final m = data is Map
        ? data.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    final key = await _resolveKey();
    return AnySearchExtract(
      url: (m['url'] as String? ?? cleaned).trim(),
      title: (m['title'] as String? ?? '').trim(),
      content: (m['content'] as String? ?? '').trim(),
      requestId: (json['request_id'] as String? ?? '').trim(),
      usedAccount: key != null && key.trim().isNotEmpty,
    );
  }
}
