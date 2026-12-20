import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/sync/onedrive_auth.dart';
import 'package:litechat/sync/onedrive_web.dart';
import 'package:litechat/sync/remote.dart';

void main() {
  test('web login builds PKCE authorize url', () {
    final auth = OneDriveAuth();
    final login = auth.startWebLogin(clientId: 'cid', tenant: 'common');
    final uri = Uri.parse(login.authorizeUrl);
    expect(uri.host, 'login.microsoftonline.com');
    expect(uri.path, '/common/oauth2/v2.0/authorize');
    expect(uri.queryParameters['client_id'], 'cid');
    expect(uri.queryParameters['response_type'], 'code');
    expect(uri.queryParameters['code_challenge_method'], 'S256');
    expect(
      uri.queryParameters['redirect_uri'],
      OneDriveAuth.defaultWebRedirectUri,
    );
    final expected = base64Url
        .encode(sha256.convert(utf8.encode(login.codeVerifier)).bytes)
        .replaceAll('=', '');
    expect(uri.queryParameters['code_challenge'], expected);
    expect(login.codeVerifier.length, greaterThanOrEqualTo(43));
    expect(uri.queryParameters['state'], login.state);
  });

  test('web login rejects empty client id', () {
    expect(
      () => OneDriveAuth().startWebLogin(clientId: '  ', tenant: 'common'),
      throwsA(isA<RemoteSyncException>()),
    );
  });

  test('redirect detection ignores localhost port but requires path', () {
    const redirect = 'http://localhost:53682/callback';
    expect(
      OneDriveAuth.isRedirectUri(
        'http://localhost:12345/callback?code=x',
        redirect,
      ),
      isTrue,
    );
    expect(
      OneDriveAuth.isRedirectUri(
        'http://127.0.0.1:12345/callback?code=x',
        redirect,
      ),
      isTrue,
    );
    expect(
      OneDriveAuth.isRedirectUri('https://login.microsoftonline.com', redirect),
      isFalse,
    );
    expect(
      OneDriveAuth.isRedirectUri('http://localhost:1/other', redirect),
      isFalse,
    );
  });

  test('callback code parsing validates state and errors', () {
    const state = 'abc';
    expect(
      OneDriveAuth.parseAuthorizationCode(
        'http://localhost:53682/callback?code=xyz&state=abc',
        expectedState: state,
      ),
      'xyz',
    );
    expect(
      () => OneDriveAuth.parseAuthorizationCode(
        'http://localhost:53682/callback?code=xyz&state=wrong',
        expectedState: state,
      ),
      throwsA(isA<RemoteSyncException>()),
    );
    expect(
      () => OneDriveAuth.parseAuthorizationCode(
        'http://localhost:53682/callback?error=access_denied'
        '&error_description=user+denied&state=abc',
        expectedState: state,
      ),
      throwsA(
        isA<RemoteSyncException>().having(
          (e) => e.message,
          'message',
          contains('user denied'),
        ),
      ),
    );
    expect(
      () => OneDriveAuth.parseAuthorizationCode(
        'http://localhost:53682/callback?state=abc',
        expectedState: state,
      ),
      throwsA(isA<RemoteSyncException>()),
    );
  });

  test('system browser login receives callback on loopback', () async {
    final auth = OneDriveAuth();
    final result = await startSystemBrowserWebLogin(
      prepare: (redirectUri) async => auth.startWebLogin(
        clientId: 'cid',
        tenant: 'common',
        redirectUri: redirectUri,
      ),
      openBrowser: (authorize) async {
        final redirect = Uri.parse(authorize.queryParameters['redirect_uri']!);
        final state = authorize.queryParameters['state']!;
        unawaited(
          Future<void>(() async {
            final socket = await Socket.connect(
              redirect.host,
              redirect.port,
            );
            socket.write(
              'GET /callback?code=code123&state=$state HTTP/1.1\r\n'
              'Host: localhost\r\nConnection: close\r\n\r\n',
            );
            await socket.flush();
            await socket.drain<void>();
            socket.destroy();
          }),
        );
        return true;
      },
    );
    expect(result.code, 'code123');
    expect(result.login.state, isNotEmpty);
  });

  _appendTokenTests();

  test('system browser login can be cancelled', () async {
    final auth = OneDriveAuth();
    final cancel = Completer<void>();
    final future = startSystemBrowserWebLogin(
      prepare: (redirectUri) async => auth.startWebLogin(
        clientId: 'cid',
        tenant: 'common',
        redirectUri: redirectUri,
      ),
      openBrowser: (authorize) async {
        scheduleMicrotask(cancel.complete);
        return true;
      },
      cancel: cancel.future,
    );
    await expectLater(future, throwsA(isA<OneDriveCancelled>()));
  });
}

// 追加：授权码换取令牌

void _appendTokenTests() {
  test('exchangeCode posts PKCE fields and parses tokens', () async {
    late http.Request captured;
    final auth = OneDriveAuth(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'access_token': 'acc',
            'refresh_token': 'ref',
            'expires_in': 3600,
          }),
          200,
        );
      }),
    );
    final tokens = await auth.exchangeCode(
      clientId: 'cid',
      tenant: 'common',
      code: 'the-code',
      codeVerifier: 'verifier',
      redirectUri: 'http://localhost/callback',
    );
    expect(captured.method, 'POST');
    expect(captured.url.path, '/common/oauth2/v2.0/token');
    expect(captured.bodyFields['grant_type'], 'authorization_code');
    expect(captured.bodyFields['client_id'], 'cid');
    expect(captured.bodyFields['code'], 'the-code');
    expect(captured.bodyFields['code_verifier'], 'verifier');
    expect(captured.bodyFields['redirect_uri'], 'http://localhost/callback');
    expect(captured.bodyFields['scope'], 'Files.ReadWrite.AppFolder offline_access');
    expect(tokens.accessToken, 'acc');
    expect(tokens.refreshToken, 'ref');
    expect(tokens.expiresAt, greaterThan(DateTime.now().millisecondsSinceEpoch));
  });

  test('exchangeCode surfaces server error description', () async {
    final auth = OneDriveAuth(
      client: MockClient((request) async {
        return http.Response(
          jsonEncode({
            'error': 'invalid_grant',
            'error_description': 'AADSTS70000: bad code',
          }),
          400,
        );
      }),
    );
    await expectLater(
      auth.exchangeCode(
        clientId: 'cid',
        tenant: 'common',
        code: 'x',
        codeVerifier: 'v',
        redirectUri: 'http://localhost/callback',
      ),
      throwsA(
        isA<RemoteSyncException>().having(
          (e) => e.message,
          'message',
          contains('AADSTS70000'),
        ),
      ),
    );
  });

  test('web login rejects malformed tenant', () {
    expect(
      () => OneDriveAuth().startWebLogin(clientId: 'cid', tenant: '../evil'),
      throwsA(isA<RemoteSyncException>()),
    );
  });
}
