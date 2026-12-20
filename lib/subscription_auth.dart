import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'models.dart' show nowMs;

class OAuthException implements Exception {
  OAuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

class OAuthTokens {
  OAuthTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    this.accountId = '',
    this.idToken = '',
    this.plan = '',
  });

  String accessToken;
  String refreshToken;
  int expiresAt;
  String accountId;
  String idToken;
  String plan;

  bool get expired => expiresAt <= 0 || nowMs() >= expiresAt - 60000;

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt,
    'accountId': accountId,
    'idToken': idToken,
    'plan': plan,
  };

  factory OAuthTokens.fromJson(Map<String, dynamic> j) => OAuthTokens(
    accessToken: j['accessToken'] as String? ?? '',
    refreshToken: j['refreshToken'] as String? ?? '',
    expiresAt: (j['expiresAt'] as num?)?.toInt() ?? 0,
    accountId: j['accountId'] as String? ?? '',
    idToken: j['idToken'] as String? ?? '',
    plan: j['plan'] as String? ?? '',
  );
}

String oauthRandom(int bytes) {
  final r = Random.secure();
  return base64UrlEncode(List<int>.generate(bytes, (_) => r.nextInt(256)))
      .replaceAll('=', '');
}

/// 生成 PKCE 的 code_verifier / S256 code_challenge。
({String verifier, String challenge}) oauthPkce() {
  final verifier = oauthRandom(48);
  final digest = sha256.convert(utf8.encode(verifier)).bytes;
  final challenge = base64UrlEncode(digest).replaceAll('=', '');
  return (verifier: verifier, challenge: challenge);
}

String fakeHostUrlOAuthClaim(Map<String, dynamic> claims, List<String> paths) {
  Object? cursor = claims;
  for (final p in paths) {
    if (cursor is Map && cursor[p] != null) {
      cursor = cursor[p];
    } else {
      return '';
    }
  }
  return cursor is String ? cursor : '';
}

/// 解析 JWT 的 payload（不校验签名；令牌来自 HTTPS 的 token 端点）。
Map<String, dynamic> decodeJwtPayload(String jwt) {
  try {
    final parts = jwt.split('.');
    if (parts.length < 2) return <String, dynamic>{};
    var data = parts[1];
    data = data.padRight(data.length + (4 - data.length % 4) % 4, '=');
    final decoded = utf8.decode(base64Url.decode(data));
    final json = jsonDecode(decoded);
    return json is Map
        ? json.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
  } catch (_) {
    return <String, dynamic>{};
  }
}

/// Claude 订阅（Claude Pro / Max）OAuth，用于 Claude Code 的授权流程。
class ClaudeSubscriptionAuth {
  ClaudeSubscriptionAuth({http.Client? client})
    : _client = client ?? http.Client();

  final http.Client _client;

  static const String clientId = '9d1c250a-e61b-44d9-88ed-5944d1962f5e';
  static const String authorizeEndpoint = 'https://claude.com/cai/oauth/authorize';
  static const String redirectUri = 'https://platform.claude.com/oauth/code/callback';
  static const String tokenEndpoint = 'https://platform.claude.com/v1/oauth/token';
  static const String scope =
      'org:create_api_key user:profile user:inference user:sessions:claude_code offline_access';

  /// 生成授权地址与 PKCE 校验码。授权后页面会显示一段 code，用户需要粘贴回来。
  ({String authorizeUrl, String verifier, String state}) startLogin() {
    final pkce = oauthPkce();
    final state = oauthRandom(24);
    final uri = Uri.https('claude.com', '/cai/oauth/authorize', {
      'code': 'true',
      'client_id': clientId,
      'response_type': 'code',
      'redirect_uri': redirectUri,
      'scope': scope,
      'code_challenge': pkce.challenge,
      'code_challenge_method': 'S256',
      'state': state,
    });
    return (authorizeUrl: uri.toString(), verifier: pkce.verifier, state: state);
  }

  /// 用户粘贴的可能是 `code` 或 `code#state`。
  static ({String code, String state}) parsePastedCode(String pasted) {
    final raw = pasted.trim();
    final idx = raw.indexOf('#');
    if (idx < 0) return (code: raw, state: '');
    return (code: raw.substring(0, idx), state: raw.substring(idx + 1));
  }

  Future<OAuthTokens> exchangeCode({
    required String code,
    required String verifier,
    String state = '',
  }) async {
    final body = {
      'grant_type': 'authorization_code',
      'code': code,
      'redirect_uri': redirectUri,
      'client_id': clientId,
      'code_verifier': verifier,
      if (state.isNotEmpty) 'state': state,
    };
    return _tokenRequest(body);
  }

  Future<OAuthTokens> refresh(String refreshToken) async {
    final body = {
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
      'client_id': clientId,
    };
    return _tokenRequest(body);
  }

  Future<OAuthTokens> _tokenRequest(Map<String, String> body) async {
    http.Response res;
    try {
      res = await _client
          .post(
            Uri.parse(tokenEndpoint),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      throw OAuthException('连接 Claude 授权服务失败：$e');
    }
    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(res.body);
      json = decoded is Map
          ? decoded.map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{};
    } catch (_) {
      json = <String, dynamic>{};
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg =
          json['error_description'] ??
          (json['error'] is String ? json['error'] : null) ??
          json['message'] ??
          'HTTP ${res.statusCode}';
      throw OAuthException('Claude 登录失败：$msg');
    }
    final access = json['access_token'] as String? ?? '';
    if (access.isEmpty) throw OAuthException('Claude 登录失败：没有返回 access_token');
    final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 3600;
    final account = json['account'];
    String accountId = '';
    if (account is Map) {
      accountId =
          (account['uuid'] ?? account['id'] ?? account['email'] ?? '').toString();
    }
    return OAuthTokens(
      accessToken: access,
      refreshToken: json['refresh_token'] as String? ?? '',
      expiresAt: nowMs() + expiresIn * 1000,
      accountId: accountId,
      plan: (json['account'] is Map
              ? (json['account'] as Map)['plan_type']?.toString()
              : null) ??
          '',
    );
  }
}

/// OpenAI（ChatGPT Plus / Pro）订阅 OAuth，使用 Codex 的公共客户端与回环回调。
class OpenAISubscriptionAuth {
  OpenAISubscriptionAuth({http.Client? client})
    : _client = client ?? http.Client();

  final http.Client _client;

  static const String clientId = 'app_EMoamEEZ73f0CkXaXp7hrann';
  static const String authorizeEndpoint = 'https://auth.openai.com/oauth/authorize';
  static const String tokenEndpoint = 'https://auth.openai.com/oauth/token';
  static const String redirectUri = 'http://localhost:1455/auth/callback';
  static const int callbackPort = 1455;
  static const String scope = 'openid profile email offline_access';

  ({String authorizeUrl, String verifier, String state}) startLogin() {
    final pkce = oauthPkce();
    final state = oauthRandom(24);
    final uri = Uri.https('auth.openai.com', '/oauth/authorize', {
      'response_type': 'code',
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'scope': scope,
      'code_challenge': pkce.challenge,
      'code_challenge_method': 'S256',
      'state': state,
      'id_token_add_organizations': 'true',
      'codex_cli_simplified_flow': 'true',
      'originator': 'codex_cli_rs',
    });
    return (authorizeUrl: uri.toString(), verifier: pkce.verifier, state: state);
  }

  Future<OAuthTokens> exchangeCode({
    required String code,
    required String verifier,
  }) => _tokenRequest({
    'grant_type': 'authorization_code',
    'code': code,
    'redirect_uri': redirectUri,
    'client_id': clientId,
    'code_verifier': verifier,
  });

  Future<OAuthTokens> refresh(String refreshToken) => _tokenRequest({
    'grant_type': 'refresh_token',
    'refresh_token': refreshToken,
    'client_id': clientId,
    'scope': 'openid profile email offline_access',
  });

  Future<OAuthTokens> _tokenRequest(Map<String, String> body) async {
    http.Response res;
    try {
      res = await _client
          .post(
            Uri.parse(tokenEndpoint),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      throw OAuthException('连接 OpenAI 授权服务失败：$e');
    }
    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(res.body);
      json = decoded is Map
          ? decoded.map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{};
    } catch (_) {
      json = <String, dynamic>{};
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg =
          json['error_description'] ??
          (json['error'] is Map
              ? (json['error'] as Map)['message']
              : json['error']) ??
          json['message'] ??
          'HTTP ${res.statusCode}';
      throw OAuthException('OpenAI 登录失败：$msg');
    }
    final access = json['access_token'] as String? ?? '';
    if (access.isEmpty) throw OAuthException('OpenAI 登录失败：没有返回 access_token');
    final idToken = json['id_token'] as String? ?? '';
    var accountId = '';
    String? plan;
    if (idToken.isNotEmpty) {
      final claims = decodeJwtPayload(idToken);
      final authClaims = claims['https://api.openai.com/auth'];
      if (authClaims is Map) {
        accountId = authClaims['chatgpt_account_id']?.toString() ?? '';
        plan = authClaims['chatgpt_plan_type']?.toString();
      }
      accountId = (accountId.isEmpty ? claims['chatgpt_account_id']?.toString() : accountId) ?? '';
      plan ??= claims['chatgpt_plan_type']?.toString();
      if (accountId.isEmpty) {
        final orgs = claims['organizations'];
        if (orgs is List && orgs.isNotEmpty && orgs.first is Map) {
          accountId = (orgs.first as Map)['id']?.toString() ?? '';
        }
      }
    }
    if (accountId.isEmpty) {
      final accessClaims = decodeJwtPayload(access);
      final authClaims = accessClaims['https://api.openai.com/auth'];
      if (authClaims is Map) {
        accountId = authClaims['chatgpt_account_id']?.toString() ?? '';
      }
    }
    final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 3600;
    return OAuthTokens(
      accessToken: access,
      refreshToken: json['refresh_token'] as String? ?? '',
      expiresAt: nowMs() + expiresIn * 1000,
      accountId: accountId,
      idToken: idToken,
      plan: plan ?? '',
    );
  }
}

/// 用系统浏览器打开 [authorizeUrl]，在本地回环端口接收回调，返回授权码。

/// 在本地回环端口接收 OAuth 回调，返回授权码与 state。
Future<({String code, String state})> receiveOAuthCallback({
  required String path,
  required int port,
  required String expectedState,
  Future<void>? cancel,
  Duration timeout = const Duration(minutes: 5),
}) async {
  HttpServer server;
  try {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  } catch (e) {
    throw OAuthException('无法监听本机端口 $port（可能被占用）：$e');
  }
  final completer = Completer<({String code, String state})>();
  completer.future.ignore();
  final sub = server.listen((request) async {
    if (request.uri.path != path) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    try {
      final error = request.uri.queryParameters['error'];
      final code = request.uri.queryParameters['code'] ?? '';
      final state = request.uri.queryParameters['state'] ?? '';
      if (error != null) {
        final desc = request.uri.queryParameters['error_description'] ?? error;
        throw OAuthException('授权失败：$desc');
      }
      if (code.isEmpty) throw OAuthException('授权回调没有 code');
      if (expectedState.isNotEmpty && state != expectedState) {
        throw OAuthException('授权回调的 state 不匹配，请重新登录');
      }
      if (!completer.isCompleted) {
        completer.complete((code: code, state: state));
      }
      request.response.headers.contentType = ContentType.html;
      request.response.write(
        '<!doctype html><meta charset="utf-8"><title>LiteChat</title>'
        '<body style="font-family:sans-serif;padding:40px;text-align:center">'
        '<h2>登录成功</h2><p>可以关闭此页面，回到 LiteChat。</p></body>',
      );
      await request.response.close();
    } catch (e) {
      if (!completer.isCompleted) completer.completeError(e);
      request.response.headers.contentType = ContentType.html;
      request.response.write(
        '<!doctype html><meta charset="utf-8"><title>LiteChat</title>'
        '<body style="font-family:sans-serif;padding:40px;text-align:center">'
        '<h2>登录未完成</h2><p>请回到 LiteChat 查看错误信息。</p></body>',
      );
      await request.response.close();
    }
  });
  try {
    return await Future.any([
      completer.future,
      if (cancel != null)
        cancel.then((_) => throw OAuthException('已取消登录')),
      Future<({String code, String state})>.delayed(timeout, () {
        throw OAuthException('登录超时，请重新登录');
      }),
    ]);
  } finally {
    await sub.cancel();
    await server.close(force: true);
  }
}
