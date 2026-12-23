import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'remote.dart';

/// 远端仓库接口：一个目录下存放多个文件（类似 git 仓库）。
/// 每个逻辑文件一条记录，manifest 记录清单与哈希。
abstract class RemoteRepo {
  /// 读取一个文件；不存在返回 null。
  Future<Uint8List?> getFile(String name);

  /// 写入一个文件（创建或覆盖）。
  Future<void> putFile(String name, Uint8List bytes);

  /// 删除一个文件（不存在时忽略）。
  Future<void> deleteFile(String name);

  /// 列出仓库中的所有文件名（不含子路径时为空）。
  Future<List<String>> listFiles();

  String get label;
}

/// WebDAV 上的仓库：根目录为同步目录，文件直接放在目录下。
/// 文件名为 `manifest.json`、`objects/<hash>`、`conversations/<id>` 等，
/// 对子路径会自动创建父目录（WebDAV 的 PUT 一般会自动创建，否则 MKCOL 再重试）。
class WebDavRepo implements RemoteRepo {
  WebDavRepo({
    required this.baseUrl,
    required this.username,
    required this.password,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final String username;
  final String password;
  final http.Client _client;

  @override
  String get label => 'WebDAV';

  Map<String, String> get _headers {
    final token = base64Encode(utf8.encode('$username:$password'));
    return {'Authorization': 'Basic $token'};
  }

  Uri _uri(String name) {
    var base = baseUrl.trim();
    if (base.isEmpty) throw RemoteSyncException('请先填写 WebDAV 地址');
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final encoded = name
        .split('/')
        .map((part) => Uri.encodeComponent(part))
        .join('/');
    return Uri.parse('$base/$encoded');
  }

  @override
  Future<Uint8List?> getFile(String name) async {
    try {
      final res = await _client
          .get(_uri(name), headers: _headers)
          .timeout(const Duration(seconds: 60));
      if (res.statusCode == 404) return null;
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw RemoteSyncException('WebDAV 认证失败（${res.statusCode}）');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('WebDAV 读取失败：${res.statusCode}');
      }
      return res.bodyBytes;
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('WebDAV 连接失败：$e');
    }
  }

  @override
  Future<void> putFile(String name, Uint8List bytes) async {
    Future<http.Response> put() async {
      final req = http.Request('PUT', _uri(name));
      req.headers.addAll({
        ..._headers,
        'Content-Type': 'application/octet-stream',
      });
      req.bodyBytes = bytes;
      final streamed = await _client
          .send(req)
          .timeout(const Duration(seconds: 120));
      return http.Response.fromStream(streamed);
    }

    try {
      var res = await put();
      if ((res.statusCode == 409 || res.statusCode == 404) &&
          name.contains('/')) {
        await _mkdirParents(name);
        res = await put();
      }
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw RemoteSyncException('WebDAV 认证失败（${res.statusCode}）');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('WebDAV 写入失败：${res.statusCode}');
      }
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('WebDAV 连接失败：$e');
    }
  }

  Future<void> _mkdirParents(String name) async {
    final parts = name.split('/');
    for (var i = 1; i < parts.length; i++) {
      final dir = parts.sublist(0, i).join('/');
      try {
        final req = http.Request('MKCOL', _uri(dir));
        req.headers.addAll(_headers);
        final streamed = await _client
            .send(req)
            .timeout(const Duration(seconds: 30));
        await http.Response.fromStream(streamed);
      } catch (_) {}
    }
  }

  @override
  Future<void> deleteFile(String name) async {
    try {
      final req = http.Request('DELETE', _uri(name));
      req.headers.addAll(_headers);
      final streamed = await _client
          .send(req)
          .timeout(const Duration(seconds: 30));
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode == 404) return;
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw RemoteSyncException('WebDAV 认证失败（${res.statusCode}）');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('WebDAV 删除失败：${res.statusCode}');
      }
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('WebDAV 连接失败：$e');
    }
  }

  @override
  Future<List<String>> listFiles() async {
    // 只列出根目录与已知子目录（objects/、conversations/、workspace/）
    final out = <String>[];
    final dirs = ['', 'objects/', 'conversations/', 'workspace/'];
    for (final dir in dirs) {
      final uri = _uri(dir);
      final req = http.Request('PROPFIND', uri);
      req.headers.addAll({
        ..._headers,
        'Depth': '1',
        'Content-Type': 'application/xml',
      });
      req.body =
          '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>';
      try {
        final streamed = await _client
            .send(req)
            .timeout(const Duration(seconds: 30));
        final res = await http.Response.fromStream(streamed);
        if (res.statusCode < 200 || res.statusCode >= 300) continue;
        final prefix = '${Uri.parse(baseUrl).path}/';
        final regex = RegExp(r'<d:href>([^<]+)</d:href>', caseSensitive: false);
        for (final m in regex.allMatches(res.body)) {
          var href = m.group(1) ?? '';
          try {
            href = Uri.decodeComponent(href);
          } catch (_) {}
          final idx = href.indexOf(prefix);
          final full = idx >= 0 ? href.substring(idx + prefix.length) : href;
          var name = dir.isEmpty ? full : full.replaceFirst(RegExp('^${RegExp.escape(dir)}'), '');
          if (name.endsWith('/')) continue;
          if (name.isEmpty) continue;
          out.add(name);
        }
      } catch (_) {}
    }
    return out.toSet().toList();
  }
}

/// OneDrive 上的仓库（AppFolder 内）。所有文件放在 apps/litechat 下的目录中。
class OneDriveRepo implements RemoteRepo {
  OneDriveRepo({
    required this.clientId,
    required this.tenant,
    required this.getAccessToken,
    required this.onRefreshToken,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String clientId;
  final String tenant;
  final Future<String> Function() getAccessToken;
  final Future<void> Function(String refreshToken) onRefreshToken;
  final http.Client _client;

  static const String graphBase = 'https://graph.microsoft.com/v1.0';

  @override
  String get label => 'OneDrive';

  Map<String, String> _auth(String token) => {'Authorization': 'Bearer $token'};

  Uri _pathUri(String name) {
    final encoded = name
        .split('/')
        .map((part) => Uri.encodeComponent(part))
        .join('/');
    return Uri.parse('$graphBase/me/drive/special/approot:/$encoded');
  }

  /// Graph API 对不存在父目录的 path 写入会失败，需要先逐级创建目录。
  Future<void> _ensureParents(String name, String token) async {
    final parts = name.split('/');
    for (var i = 1; i < parts.length; i++) {
      final parent = parts.sublist(0, i - 1);
      final dir = parts[i - 1];
      try {
        final base = parent.isEmpty
            ? '$graphBase/me/drive/special/approot'
            : '$graphBase/me/drive/special/approot:${parent.join('/')}:';
        final res = await _client
            .post(
              Uri.parse('$base/children'),
              headers: {
                ..._auth(token),
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'name': dir, 'folder': <String, dynamic>{}}),
            )
            .timeout(const Duration(seconds: 30));
        if (res.statusCode == 201 || res.statusCode == 200) continue;
        if (res.statusCode == 409) continue; // 目录已存在
        if (res.statusCode == 401) {
          throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
        }
      } on RemoteSyncException {
        rethrow;
      } catch (_) {}
    }
  }

  @override
  Future<Uint8List?> getFile(String name) async {
    final token = await getAccessToken();
    try {
      final res = await _client
          .get(_pathUri('$name/content'), headers: _auth(token))
          .timeout(const Duration(seconds: 60));
      if (res.statusCode == 404) return null;
      if (res.statusCode == 401) {
        throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('OneDrive 读取失败：${res.statusCode}');
      }
      return res.bodyBytes;
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('OneDrive 连接失败：$e');
    }
  }

  @override
  Future<void> putFile(String name, Uint8List bytes) async {
    final token = await getAccessToken();
    try {
      final req = http.Request('PUT', _pathUri('$name/content'));
      req.headers.addAll({
        ..._auth(token),
        'Content-Type': 'application/octet-stream',
      });
      req.bodyBytes = bytes;
      final streamed = await _client
          .send(req)
          .timeout(const Duration(seconds: 120));
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode == 401) {
        throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
      }
      if (res.statusCode == 404) {
        // 父目录不存在时重新创建再写。
        await _ensureParents(name, token);
        final retry = http.Request('PUT', _pathUri('$name/content'));
        retry.headers.addAll({
          ..._auth(token),
          'Content-Type': 'application/octet-stream',
        });
        retry.bodyBytes = bytes;
        final retryStreamed = await _client
            .send(retry)
            .timeout(const Duration(seconds: 120));
        final retryRes = await http.Response.fromStream(retryStreamed);
        if (retryRes.statusCode == 401) {
          throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
        }
        if (retryRes.statusCode < 200 || retryRes.statusCode >= 300) {
          throw RemoteSyncException('OneDrive 写入失败：${retryRes.statusCode}');
        }
        return;
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('OneDrive 写入失败：${res.statusCode}');
      }
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('OneDrive 连接失败：$e');
    }
  }

  @override
  Future<void> deleteFile(String name) async {
    final token = await getAccessToken();
    try {
      final req = http.Request('DELETE', _pathUri(name));
      req.headers.addAll(_auth(token));
      final streamed = await _client
          .send(req)
          .timeout(const Duration(seconds: 30));
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode == 404) return;
      if (res.statusCode == 401) {
        throw RemoteSyncException('OneDrive 登录已失效，请重新登录');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw RemoteSyncException('OneDrive 删除失败：${res.statusCode}');
      }
    } on RemoteSyncException {
      rethrow;
    } catch (e) {
      throw RemoteSyncException('OneDrive 连接失败：$e');
    }
  }

  @override
  Future<List<String>> listFiles() async {
    // 当前同步不依赖目录列举（manifest 已列出全部对象），保留空实现。
    return const [];
  }
}
