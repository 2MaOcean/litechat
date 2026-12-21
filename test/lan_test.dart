import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/sync/lan.dart';

void main() {
  test('LAN server and client exchange an encrypted pack with pairing code', () async {
    final data = Uint8List.fromList(utf8.encode('encrypted-pack-bytes'));
    final received = <List<int>>[];
    final server = LanSyncServer(
      pairingCode: '123456',
      port: 0,
      getPackBytes: () async => data,
      onPutPackBytes: (bytes) async {
        received.add(bytes);
        return 'ok';
      },
    );
    await server.start();
    final status = await server.currentStatus();
    final base = 'http://127.0.0.1:${status.port}';
    try {
      final client = LanSyncClient(baseUrl: base, pairingCode: '123456');
      final fetched = await client.download();
      expect(fetched, equals(data));
      final result = await client.upload([1, 2, 3]);
      expect(result, contains('ok'));
      expect(received.single, [1, 2, 3]);
      client.close();

      final wrong = LanSyncClient(baseUrl: base, pairingCode: '000000');
      await expectLater(wrong.download(), throwsA(isA<LanSyncException>()));
      wrong.close();
    } finally {
      await server.stop();
    }
  });

  test('LAN server replies 404 for other paths and allows repeated start', () async {
    final server = LanSyncServer(
      pairingCode: '111111',
      port: 0,
      getPackBytes: () async => Uint8List(0),
      onPutPackBytes: (_) async => '',
    );
    await server.start();
    await server.start();
    final status = await server.currentStatus();
    final client = HttpClient();
    try {
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${status.port}/other'),
      );
      req.headers.set('x-litechat-code', '111111');
      final res = await req.close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      // 再次绑定同一端口时 shared 会报错，但 stop 后再 start 应成功。
      await server.stop();
      await server.start();
      expect(server.running, isTrue);
    } finally {
      client.close(force: true);
      await server.stop();
    }
  });
}
