import 'dart:async';
import 'dart:io';

import 'onedrive_auth.dart';
import 'remote.dart';

const String _successPage =
    '<!doctype html><html lang="zh"><head><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width,initial-scale=1">'
    '<title>LiteChat</title></head>'
    '<body style="font-family:-apple-system,Segoe UI,sans-serif;padding:40px;text-align:center">'
    '<h2>登录成功</h2><p>可以关闭此页面，回到 LiteChat 继续同步。</p>'
    '</body></html>';

const String _failedPage =
    '<!doctype html><html lang="zh"><head><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width,initial-scale=1">'
    '<title>LiteChat</title></head>'
    '<body style="font-family:-apple-system,Segoe UI,sans-serif;padding:40px;text-align:center">'
    '<h2>登录未完成</h2><p>请回到 LiteChat 查看错误信息后重试。</p>'
    '</body></html>';

/// 在 Windows / Linux 等没有内置 WebView 的平台上，用系统浏览器完成
/// OneDrive 授权码登录，并通过本机回环地址接收回调。
Future<({OneDriveWebLogin login, String code})> startSystemBrowserWebLogin({
  required Future<OneDriveWebLogin> Function(String redirectUri) prepare,
  required Future<bool> Function(Uri uri) openBrowser,
  Future<void>? cancel,
  Duration timeout = const Duration(minutes: 5),
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  StreamSubscription<HttpRequest>? subscription;
  try {
    final login = await prepare('http://localhost:${server.port}/callback');
    final completer = Completer<String>();
    // 取消/超时后回调可能才到，提前消费可能出现的错误，避免未处理异常
    completer.future.ignore();
    subscription = server.listen((request) async {
      if (request.uri.path != '/callback') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      var ok = false;
      try {
        final callback = Uri(
          scheme: 'http',
          host: 'localhost',
          port: server.port,
          path: request.uri.path,
          query: request.uri.hasQuery ? request.uri.query : null,
        );
        final code = OneDriveAuth.parseAuthorizationCode(
          callback.toString(),
          expectedState: login.state,
        );
        ok = true;
        if (!completer.isCompleted) completer.complete(code);
      } catch (e) {
        if (!completer.isCompleted) completer.completeError(e);
      }
      request.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'text/html; charset=utf-8',
      );
      request.response.write(ok ? _successPage : _failedPage);
      await request.response.close();
    });

    final opened = await openBrowser(Uri.parse(login.authorizeUrl));
    if (!opened) {
      throw RemoteSyncException('无法打开系统浏览器');
    }

    final cancelWaiter = Completer<String?>();
    if (cancel != null) {
      unawaited(
        cancel.then((_) {
          if (!cancelWaiter.isCompleted) cancelWaiter.complete(null);
        }),
      );
    }
    String? code;
    try {
      code = await Future.any<String?>([
        completer.future.then<String?>((value) => value),
        cancelWaiter.future,
      ]).timeout(timeout);
    } on TimeoutException {
      throw RemoteSyncException('登录超时，请重新登录');
    }
    if (code == null) throw OneDriveCancelled();
    return (login: login, code: code);
  } finally {
    await subscription?.cancel();
    await server.close(force: true);
  }
}
