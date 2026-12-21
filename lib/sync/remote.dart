import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// 同步后端统一接口：一个同步包文件的下载与上传。
abstract class RemoteBackend {
  /// 云端不存在时返回 null。
  Future<Uint8List?> download();

  Future<void> upload(Uint8List bytes);

  /// 云端文件是否存在 / 基本信息（用于界面展示）。
  Future<RemoteFileInfo?> info();

  String get label;
}

class RemoteFileInfo {
  RemoteFileInfo({this.size, this.modified});
  final int? size;
  final DateTime? modified;
}

class RemoteSyncException implements Exception {
  RemoteSyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

String _errorFromBody(http.Response res) {
  try {
    final body = jsonDecode(res.body);
    if (body is Map) {
      if (body['error'] is Map) {
        final e = body['error'] as Map;
        final msg = e['message'];
        if (msg is String && msg.isNotEmpty) return msg;
      }
      if (body['error_description'] is String) {
        return body['error_description'] as String;
      }
      if (body['error'] is String) return body['error'] as String;
      if (body['message'] is String) return body['message'] as String;
    }
  } catch (_) {}
  return res.reasonPhrase ?? 'HTTP ${res.statusCode}';
}

/// WebDAV（NAS、坚果云、Nextcloud、Alist 等）。支持 http/https，Basic 认证。
class WebDavBackend implements RemoteBackend {
  WebDavBackend({
    required this.url,
    required this.username,
    required this.password,
    required this.fileName,
    http.Client? client,
  }) : _client = client ?? http.Client();

  /// 目录地址（以 / 结尾）或完整的文件地址。
  final String url;
  final String username;
  final String password;
  final String fileName;
  final http.Client _client;

  Uri get fileUri {
    var base = url.trim();
    if (base.isEmpty) {
      throw RemoteSyncException('请先填写 WebDAV 地址');
    }
    if (!base.endsWith('/') && !base.toLowerCase().endsWith('.lcpk')) {
      base = '$base/';
    }
    if (base.toLowerCase().endsWith('.lcpk')) {
      return Uri.parse(base);
    }
    final encoded = Uri.encodeComponent(fileName.isEmpty ? 'litechat-sync.lcpk' : fileName);
    return Uri.parse('$base$encoded');
  }

  @override
  String get label => 'WebDAV';

  Map<String, String> get _headers {
    final token = base64Encode(utf8.encode('$username:$password'));
    return {'Authorization': 'Basic $token'};
  }

  @override
  Future<Uint8List?> download() async {
    try {
      final res = await _client
          .get(fileUri, headers: _headers)
          .timeout(const Duration(seconds: 60));
      if (res.statusCode == 404) return null;
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw RemoteSyncException(
          'WebDAV 认证失败（${res.statusCode}），请检查用户名和密码',
        );
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('WebDAV 下载失败：${_errorFromBody(res)}');
      }
      return res.bodyBytes;
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('WebDAV 连接失败：$e');
    }
  }

  @override
  Future<void> upload(Uint8List bytes) async {
    try {
      final req = http.Request('PUT', fileUri);
      req.headers.addAll({
        ..._headers,
        'Content-Type': 'application/octet-stream',
      });
      req.bodyBytes = bytes;
      final streamed = await _client
          .send(req)
          .timeout(const Duration(seconds: 120));
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw RemoteSyncException(
          'WebDAV 认证失败（${res.statusCode}），请检查用户名和密码',
        );
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('WebDAV 上传失败：${_errorFromBody(res)}');
      }
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('WebDAV 连接失败：$e');
    }
  }

  @override
  Future<RemoteFileInfo?> info() async {
    try {
      final req = http.Request('HEAD', fileUri);
      req.headers.addAll(_headers);
      final streamed = await _client
          .send(req)
          .timeout(const Duration(seconds: 30));
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode == 404) return null;
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw RemoteSyncException('WebDAV 认证失败（${res.statusCode}）');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      return RemoteFileInfo(
        size: int.tryParse(res.headers['content-length'] ?? ''),
        modified: DateTime.tryParse(res.headers['last-modified'] ?? ''),
      );
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('WebDAV 连接失败：$e');
    }
  }
}

/// Microsoft OneDrive（应用专用文件夹 AppFolder，Files.ReadWrite.AppFolder）。
class OneDriveBackend implements RemoteBackend {
  OneDriveBackend({
    required this.clientId,
    required this.tenant,
    required this.fileName,
    required this.getAccessToken,
    required this.onRefreshToken,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String clientId;
  final String tenant;
  final String fileName;

  /// 返回可用的 access token（内部会使用 refresh token 刷新）。
  final Future<String> Function() getAccessToken;

  /// 刷新 token 后回调保存新的 refresh token。
  final Future<void> Function(String refreshToken) onRefreshToken;
  final http.Client _client;

  static const String graphBase = 'https://graph.microsoft.com/v1.0';

  @override
  String get label => 'OneDrive';

  Uri _itemUri([String suffix = '']) {
    final name = Uri.encodeComponent(fileName.isEmpty ? 'litechat-sync.lcpk' : fileName);
    return Uri.parse('$graphBase/me/drive/special/approot:/$name:$suffix');
  }

  Map<String, String> _auth(String token) => {
    'Authorization': 'Bearer $token',
  };

  @override
  Future<Uint8List?> download() async {
    final token = await getAccessToken();
    try {
      final res = await _client
          .get(_itemUri('/content'), headers: _auth(token))
          .timeout(const Duration(seconds: 60));
      if (res.statusCode == 404) return null;
      if (res.statusCode == 401) {
        throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('OneDrive 下载失败：${_errorFromBody(res)}');
      }
      return res.bodyBytes;
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('OneDrive 连接失败：$e');
    }
  }

  @override
  Future<void> upload(Uint8List bytes) async {
    final token = await getAccessToken();
    try {
      // 使用上传会话，支持任意大小（同步包可能超过 4MB 简单上传限制）
      final createReq = http.Request('POST', _itemUri('/createUploadSession'));
      createReq.headers.addAll({
        ..._auth(token),
        'Content-Type': 'application/json',
      });
      createReq.body = jsonEncode({
        'item': {'@microsoft.graph.conflictBehavior': 'replace'},
      });
      final createStreamed = await _client
          .send(createReq)
          .timeout(const Duration(seconds: 60));
      final createRes = await http.Response.fromStream(createStreamed);
      if (createRes.statusCode == 401) {
        throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
      }
      if (createRes.statusCode < 200 || createRes.statusCode >= 300) {
        throw RemoteSyncException(
          'OneDrive 创建上传会话失败：${_errorFromBody(createRes)}',
        );
      }
      final createJson = jsonDecode(createRes.body) as Map;
      final uploadUrl = createJson['uploadUrl'] as String;

      const chunkSize = 320 * 1024 * 10; // 3.2MB，320KiB 的倍数
      var offset = 0;
      http.Response? last;
      while (offset < bytes.length) {
        final end = (offset + chunkSize > bytes.length)
            ? bytes.length
            : offset + chunkSize;
        final chunk = bytes.sublist(offset, end);
        final req = http.Request('PUT', Uri.parse(uploadUrl));
        req.headers.addAll({
          'Content-Range': 'bytes $offset-${end - 1}/${bytes.length}',
          'Content-Type': 'application/octet-stream',
        });
        req.bodyBytes = chunk;
        final streamed = await _client
            .send(req)
            .timeout(const Duration(seconds: 120));
        final res = await http.Response.fromStream(streamed);
        last = res;
        if (res.statusCode == 202) {
          offset = end;
          continue;
        }
        if (res.statusCode >= 200 && res.statusCode < 300) {
          offset = end;
          break;
        }
        throw RemoteSyncException('OneDrive 上传失败：${_errorFromBody(res)}');
      }
      if (last != null && last.statusCode >= 300) {
        throw RemoteSyncException('OneDrive 上传失败：${_errorFromBody(last)}');
      }
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('OneDrive 连接失败：$e');
    }
  }

  @override
  Future<RemoteFileInfo?> info() async {
    final token = await getAccessToken();
    try {
      final res = await _client
          .get(_itemUri(), headers: _auth(token))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode == 404) return null;
      if (res.statusCode == 401) {
        throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('OneDrive 查询失败：${_errorFromBody(res)}');
      }
      final j = jsonDecode(res.body) as Map;
      return RemoteFileInfo(
        size: j['size'] is int ? j['size'] as int : null,
        modified: j['lastModifiedDateTime'] is String
            ? DateTime.tryParse(j['lastModifiedDateTime'] as String)
            : null,
      );
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('OneDrive 连接失败：$e');
    }
  }
}
