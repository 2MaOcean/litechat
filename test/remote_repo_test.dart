import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:litechat/sync/remote.dart';
import 'package:litechat/sync/remote_repo.dart';

void main() {
  group('WebDavRepo', () {
    test('get / put / delete a file under the base directory', () async {
      final files = <String, Uint8List>{};
      final client = MockClient.streaming((request, bodyStream) async {
        final path = request.url.path;
        if (request.method == 'PUT') {
          final chunks = <int>[];
          await for (final c in bodyStream) {
            chunks.addAll(c);
          }
          files[path] = Uint8List.fromList(chunks);
          return http.StreamedResponse(const Stream.empty(), 201);
        }
        if (request.method == 'GET') {
          final data = files[path];
          if (data == null) {
            return http.StreamedResponse(const Stream.empty(), 404);
          }
          return http.StreamedResponse(Stream.value(data), 200);
        }
        if (request.method == 'DELETE') {
          final existed = files.remove(path) != null;
          return http.StreamedResponse(const Stream.empty(), existed ? 204 : 404);
        }
        if (request.method == 'MKCOL') {
          return http.StreamedResponse(const Stream.empty(), 201);
        }
        return http.StreamedResponse(const Stream.empty(), 405);
      });

      final repo = WebDavRepo(
        baseUrl: 'https://nas.example.com/dav/litechat/',
        username: 'u',
        password: 'p',
        client: client,
      );
      expect(await repo.getFile('manifest.json'), isNull);
      final bytes = Uint8List.fromList([1, 2, 3]);
      await repo.putFile('objects/o_abc', bytes);
      expect(files['/dav/litechat/objects/o_abc'], bytes);
      expect(await repo.getFile('objects/o_abc'), bytes);
      await repo.deleteFile('objects/o_abc');
      expect(await repo.getFile('objects/o_abc'), isNull);
      await repo.deleteFile('objects/o_missing');
    });

    test('basic auth header uses username and password', () async {
      String? auth;
      final client = MockClient((request) async {
        auth = request.headers['Authorization'];
        return http.Response('', 404);
      });
      final repo = WebDavRepo(
        baseUrl: 'https://nas.example.com/dav/',
        username: 'user',
        password: 'pass',
        client: client,
      );
      expect(await repo.getFile('manifest.json'), isNull);
      expect(auth, 'Basic ${base64Encode(utf8.encode('user:pass'))}');
    });

    test('maps auth failures to RemoteSyncException', () async {
      final client = MockClient((request) async => http.Response('', 401));
      final repo = WebDavRepo(
        baseUrl: 'https://nas.example.com/dav/',
        username: 'u',
        password: 'bad',
        client: client,
      );
      expect(
        () => repo.getFile('manifest.json'),
        throwsA(isA<RemoteSyncException>()),
      );
    });
  });

  group('OneDriveRepo', () {
    test('uses approot path for a file and adds content suffix', () async {
      final requests = <String>[];
      final client = MockClient.streaming((request, bodyStream) async {
        requests.add('${request.method} ${request.url}');
        if (request.method == 'PUT') {
          await bodyStream.drain<void>();
          return http.StreamedResponse(const Stream.empty(), 201);
        }
        if (request.method == 'DELETE') {
          return http.StreamedResponse(const Stream.empty(), 204);
        }
        return http.StreamedResponse(const Stream.empty(), 404);
      });
      final repo = OneDriveRepo(
        clientId: 'cid',
        tenant: 'common',
        getAccessToken: () async => 'token',
        onRefreshToken: (_) async {},
        client: client,
      );
      await repo.putFile(
        'objects/o_abc',
        Uint8List.fromList([1, 2, 3]),
      );
      expect(
        requests.single,
        'PUT https://graph.microsoft.com/v1.0/me/drive/special/approot:/objects/o_abc/content',
      );
      await repo.deleteFile('manifest.json');
      expect(
        requests.last,
        'DELETE https://graph.microsoft.com/v1.0/me/drive/special/approot:/manifest.json',
      );
    });

    test('creates parent folders when writing an object under objects/', () async {
      final calls = <String>[];
      var putAttempts = 0;
      final client = MockClient.streaming((request, bodyStream) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'PUT') {
          putAttempts++;
          await bodyStream.drain<void>();
          // 第一次因为父目录不存在失败，创建目录后重试成功。
          return http.StreamedResponse(
            const Stream.empty(),
            putAttempts == 1 ? 404 : 201,
          );
        }
        if (request.method == 'POST' && request.url.path.endsWith('/children')) {
          return http.StreamedResponse(const Stream.empty(), 201);
        }
        return http.StreamedResponse(const Stream.empty(), 404);
      });
      final repo = OneDriveRepo(
        clientId: 'cid',
        tenant: 'common',
        getAccessToken: () async => 'token',
        onRefreshToken: (_) async {},
        client: client,
      );
      await repo.putFile('objects/o_abc', Uint8List.fromList([9]));
      expect(putAttempts, 2);
      expect(
        calls.any((c) => c.startsWith('POST ') && c.endsWith('/children')),
        isTrue,
      );
    });

    test('maps 401 to a clear login-again message', () async {
      final client = MockClient((request) async => http.Response('', 401));
      final repo = OneDriveRepo(
        clientId: 'cid',
        tenant: 'common',
        getAccessToken: () async => 'expired',
        onRefreshToken: (_) async {},
        client: client,
      );
      expect(
        () => repo.getFile('manifest.json'),
        throwsA(
          isA<RemoteSyncException>().having(
            (e) => e.message,
            'message',
            contains('重新登录'),
          ),
        ),
      );
    });
  });
}
