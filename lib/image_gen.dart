import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;


class ImageGenException implements Exception {
  ImageGenException(this.message);
  final String message;
  @override
  String toString() => message;
}

class GeneratedImage {
  GeneratedImage({required this.bytes, required this.mime, this.text = ''});
  final Uint8List bytes;
  final String mime;
  final String text;
}

/// 生图：Gemini（generateContent 返回 inlineData 图片）与 OpenAI 兼容
/// images/generations（b64_json）。接口不可用或有差异时给出清晰的错误。
class ImageGenerator {
  ImageGenerator({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const String geminiBase = 'https://generativelanguage.googleapis.com';

  /// Gemini：POST /v1beta/models/{model}:generateContent?key=API_KEY
  /// 默认模型 gemini-2.5-flash-image（Nano Banana）。
  Future<GeneratedImage> gemini({
    required String apiKey,
    required String prompt,
    String model = 'gemini-2.5-flash-image',
    String baseUrl = '',
    String? referenceImageBase64,
    String referenceImageMime = 'image/png',
    int timeoutSeconds = 120,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) throw ImageGenException('请先在「设置 → 生图」中填写 Gemini API Key');
    final m = model.trim().isEmpty ? 'gemini-2.5-flash-image' : model.trim();
    var base = baseUrl.trim().isEmpty ? geminiBase : baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final uri = Uri.parse('$base/v1beta/models/$m:generateContent');
    final parts = <Map<String, dynamic>>[
      {'text': prompt},
      if (referenceImageBase64 != null && referenceImageBase64.isNotEmpty)
        {
          'inlineData': {
            'mimeType': referenceImageMime,
            'data': referenceImageBase64,
          },
        },
    ];
    final body = <String, dynamic>{
      'contents': [
        {'role': 'user', 'parts': parts},
      ],
      'generationConfig': {
        'responseModalities': ['TEXT', 'IMAGE'],
      },
    };
    http.Response res;
    try {
      res = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': key,
            },
            body: jsonEncode(body),
          )
          .timeout(Duration(seconds: timeoutSeconds));
    } catch (e) {
      throw ImageGenException('连接 Gemini 失败：$e');
    }
    Map<String, dynamic> json = <String, dynamic>{};
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        json = decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final err = json['error'];
      final msg = err is Map ? err['message'] : json['message'];
      final status = res.statusCode;
      if (status == 400 && '$msg'.toLowerCase().contains('api key')) {
        throw ImageGenException('Gemini API Key 无效，请检查设置');
      }
      throw ImageGenException(
        'Gemini 生图失败（HTTP $status）：${msg ?? res.reasonPhrase ?? '请检查模型名称与图片权限'}',
      );
    }
    final promptFeedback = json['promptFeedback'];
    if (promptFeedback is Map && promptFeedback['blockReason'] != null) {
      throw ImageGenException('提示词被安全策略拦截：${promptFeedback['blockReason']}');
    }
    final candidates = json['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      throw ImageGenException('Gemini 没有返回图片（可能是安全策略或模型不支持图片）');
    }
    final candidate = candidates.first;
    if (candidate is! Map) {
      throw ImageGenException('Gemini 返回格式不正确');
    }
    final finish = candidate['finishReason'];
    if (finish != null && finish != 'STOP' && finish != 'MAX_TOKENS') {
      throw ImageGenException('Gemini 未生成图片：$finish');
    }
    final content = candidate['content'];
    final partsOut = content is Map && content['parts'] is List
        ? content['parts'] as List
        : const [];
    final text = StringBuffer();
    for (final part in partsOut) {
      if (part is! Map) continue;
      final inline = part['inlineData'];
      if (inline is Map && inline['data'] is String) {
        final data = inline['data'] as String;
        if (data.isNotEmpty) {
          return GeneratedImage(
            bytes: base64Decode(data),
            mime: (inline['mimeType'] as String?) ?? 'image/png',
            text: text.toString(),
          );
        }
      }
      if (part['text'] is String) text.writeln(part['text']);
    }
    throw ImageGenException(
      'Gemini 没有返回图片，只返回了文字：${text.toString().trim().isEmpty ? '（无）' : text.toString().trim()}',
    );
  }

  /// OpenAI 兼容：POST {base}/images/generations
  Future<GeneratedImage> openAiCompatible({
    required String apiKey,
    required String prompt,
    String model = 'gpt-image-1',
    String baseUrl = '',
    String? referenceImageBase64,
    int timeoutSeconds = 120,
  }) async {
    if (apiKey.trim().isEmpty) throw ImageGenException('请先在设置中填写生图 API Key');
    var base = baseUrl.trim();
    if (base.isEmpty) base = 'https://api.openai.com';
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (!base.endsWith('/v1')) {
      final uri = Uri.tryParse(base);
      final path = (uri?.path ?? '').toLowerCase();
      if (!RegExp(r'/v\d+').hasMatch(path)) {
        base = '$base/v1';
      }
    }
    final uri = Uri.parse('$base/images/generations');
    final body = <String, dynamic>{
      'model': model.trim().isEmpty ? 'gpt-image-1' : model.trim(),
      'prompt': prompt,
      'n': 1,
      'size': '1024x1024',
    };
    http.Response res;
    try {
      res = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${apiKey.trim()}',
            },
            body: jsonEncode(body),
          )
          .timeout(Duration(seconds: timeoutSeconds));
    } catch (e) {
      throw ImageGenException('连接生图接口失败：$e');
    }
    Map<String, dynamic> json = <String, dynamic>{};
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        json = decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final err = json['error'];
      final msg = err is Map
          ? err['message']
          : err is String
          ? err
          : json['message'];
      throw ImageGenException(
        '生图失败（HTTP ${res.statusCode}）：${msg ?? res.reasonPhrase ?? '请检查模型与接口地址'}',
      );
    }
    final data = json['data'];
    if (data is! List || data.isEmpty || data.first is! Map) {
      throw ImageGenException('接口没有返回图片数据');
    }
    final item = data.first as Map;
    final b64 = item['b64_json'];
    if (b64 is String && b64.isNotEmpty) {
      return GeneratedImage(bytes: base64Decode(b64), mime: 'image/png');
    }
    final url = item['url'];
    if (url is String && url.isNotEmpty) {
      try {
        final imageRes = await _client
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 60));
        if (imageRes.statusCode >= 200 && imageRes.statusCode < 300) {
          return GeneratedImage(
            bytes: Uint8List.fromList(imageRes.bodyBytes),
            mime: imageRes.headers['content-type'] ?? 'image/png',
          );
        }
      } catch (_) {}
      throw ImageGenException('接口返回了图片地址，但下载失败：$url');
    }
    throw ImageGenException('接口没有返回图片数据');
  }

  Future<GeneratedImage> generate({
    required String provider,
    required String apiKey,
    required String prompt,
    required String baseUrl,
    required String model,
    String? referenceImageBase64,
    String referenceImageMime = 'image/png',
  }) {
    if (provider == 'gemini') {
      return gemini(
        apiKey: apiKey,
        prompt: prompt,
        model: model.isEmpty ? 'gemini-2.5-flash-image' : model,
        baseUrl: baseUrl,
        referenceImageBase64: referenceImageBase64,
        referenceImageMime: referenceImageMime,
      );
    }
    return openAiCompatible(
      apiKey: apiKey,
      prompt: prompt,
      model: model.isEmpty ? 'gpt-image-1' : model,
      baseUrl: baseUrl,
      referenceImageBase64: referenceImageBase64,
    );
  }
}
