import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 局域网同步：一台设备作为主机启动 HTTP 服务，同一 Wi-Fi 下的其他设备
/// 通过应用里显示的「主机地址 + 配对码」连接，交换加密后的同步包。
///
/// 传输的是与云盘相同的 .lcpk 密文，解密仍需要同步密码，因此中间人无法直接
/// 读取内容。配对码用于阻止同一局域网内未授权的设备随意拉取密文。
class LanSyncException implements Exception {
  LanSyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

class LanSyncStatus {
  LanSyncStatus({
    this.running = false,
    this.port = 0,
    this.addresses = const [],
    this.pairingCode = '',
  });
  final bool running;
  final int port;
  final List<String> addresses;
  final String pairingCode;
}

class LanSyncServer {
  LanSyncServer({
    required this.pairingCode,
    required this.getPackBytes,
    required this.onPutPackBytes,
    this.port = 17546,
  });

  /// 6 位数字配对码，客户端请求时需要携带。
  final String pairingCode;

  /// 返回当前的加密同步包（.lcpk 密文）。
  final Future<Uint8List> Function() getPackBytes;

  /// 收到客户端的同步包密文：解密、合并后保存，返回结果文本。
  final Future<String> Function(Uint8List bytes) onPutPackBytes;

  final int port;
  HttpServer? _server;

  bool get running => _server != null;

  Future<LanSyncStatus> currentStatus() async {
    final server = _server;
    if (server == null) return LanSyncStatus();
    return LanSyncStatus(
      running: true,
      port: server.port,
      addresses: await localAddresses(),
      pairingCode: pairingCode,
    );
  }

  /// 本机可被局域网访问的 IPv4 地址（排除链路本地地址）。
  static Future<List<String>> localAddresses() async {
    final out = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!ip.startsWith('169.254.')) out.add(ip);
        }
      }
    } catch (_) {}
    return out;
  }

  Future<void> start() async {
    if (_server != null) return;
    HttpServer server;
    try {
      server = await HttpServer.bind(
        InternetAddress.anyIPv4,
        port,
        shared: true,
      );
    } on SocketException {
      // 端口被占用时退回任意可用端口
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0, shared: true);
    }
    _server = server;
    server.listen(_handle, onError: (_) {});
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final res = request.response;
    try {
      if (request.method == 'GET' && request.uri.path == '/ping') {
        _json(res, 200, {
          'name': 'LiteChat',
          'version': 1,
          'needsPairing': true,
        });
        return;
      }
      final code = request.headers.value('x-litechat-code') ?? '';
      if (code != pairingCode) {
        _json(res, 403, {'error': '配对码不正确'});
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/pack') {
        final bytes = await getPackBytes();
        res.statusCode = 200;
        res.headers.contentType = ContentType.binary;
        res.headers.set('x-litechat-modified', '${DateTime.now().toUtc().toIso8601String()}');
        res.add(bytes);
        await res.close();
        return;
      }
      if (request.method == 'PUT' && request.uri.path == '/pack') {
        final builder = BytesBuilder(copy: false);
        var tooBig = false;
        await for (final chunk in request) {
          builder.add(chunk);
          if (builder.length > 64 * 1024 * 1024) {
            tooBig = true;
            break;
          }
        }
        if (tooBig) {
          _json(res, 413, {'error': '同步包过大（超过 64MB）'});
          return;
        }
        final result = await onPutPackBytes(builder.takeBytes());
        _json(res, 200, {'message': result});
        return;
      }
      _json(res, 404, {'error': '没有这个接口'});
    } catch (e) {
      try {
        _json(res, 500, {'error': '$e'});
      } catch (_) {}
    }
  }

  void _json(HttpResponse res, int status, Map<String, dynamic> body) {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    res.close();
  }
}

/// 作为客户端连接局域网主机：拉取 / 推送加密同步包。
class LanSyncClient {
  LanSyncClient({
    required this.baseUrl,
    required this.pairingCode,
    HttpClient? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? HttpClient();

  final String baseUrl;
  final String pairingCode;
  final HttpClient _client;
  final Duration timeout;

  Uri _uri(String path) {
    var base = baseUrl.trim();
    if (base.isEmpty) throw LanSyncException('请先填写局域网主机地址');
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'http://$base';
    }
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return Uri.parse('$base$path');
  }

  Future<Uint8List?> download() async {
    try {
      final req = await _client
          .getUrl(_uri('/pack'))
          .timeout(timeout);
      req.headers.set('x-litechat-code', pairingCode);
      final res = await req.close().timeout(timeout);
      if (res.statusCode == 404) return null;
      if (res.statusCode == 403) {
        throw LanSyncException('配对码不正确，请检查主机屏幕上显示的配对码');
      }
      final bytes = await _readBytes(res);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw LanSyncException('局域网主机返回错误（HTTP ${res.statusCode}）');
      }
      return bytes.isEmpty ? null : Uint8List.fromList(bytes);
    } on LanSyncException {
      rethrow;
    } catch (e) {
      throw LanSyncException('连接局域网主机失败：$e');
    }
  }

  Future<String> upload(List<int> bytes) async {
    try {
      final req = await _client
          .putUrl(_uri('/pack'))
          .timeout(timeout);
      req.headers.set('x-litechat-code', pairingCode);
      req.headers.contentType = ContentType.binary;
      req.add(bytes);
      final res = await req.close().timeout(timeout);
      final text = utf8.decode(await _readBytes(res), allowMalformed: true);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        String msg = text;
        try {
          final j = jsonDecode(text);
          if (j is Map && j['error'] != null) msg = '${j['error']}';
        } catch (_) {}
        throw LanSyncException('推送到局域网主机失败（HTTP ${res.statusCode}）：$msg');
      }
      return text;
    } on LanSyncException {
      rethrow;
    } catch (e) {
      throw LanSyncException('连接局域网主机失败：$e');
    }
  }

  static Future<List<int>> _readBytes(HttpClientResponse res) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
      if (builder.length > 64 * 1024 * 1024) break;
    }
    return builder.takeBytes();
  }

  void close() => _client.close(force: true);
}

/// 生成 6 位数字配对码。
String generateLanPairingCode() {
  final random = Random.secure();
  return (random.nextInt(900000) + 100000).toString();
}
