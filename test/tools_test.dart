import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:litechat/anysearch.dart';
import 'package:litechat/data.dart';
import 'package:litechat/models.dart';
import 'package:litechat/tools.dart';

import 'core_test.dart' show sampleData;

ToolRegistry registryFor(
  AppData data, {
  http.Client? client,
  AnySearchClient? anySearch,
  Future<String> Function(String prompt)? aiComplete,
}) => ToolRegistry(
  data,
  httpClient: client,
  anySearch: anySearch,
  aiComplete: aiComplete,
);

void main() {
  group('Workspace tools', () {
    test('ls-file, add-file folder and files', () async {
      final data = sampleData();
      final r = registryFor(data);
      final ls = await r.execute('ls-file', '{}');
      expect(ls.text.contains('notes/a.md'), isTrue);
      expect(ls.text.contains('notes/'), isTrue);

      final folder = await r.execute(
        'add-file',
        jsonEncode({'path': 'docs', 'kind': 'folder'}),
      );
      expect(folder.changed, isTrue);
      expect(data.folders.contains('docs'), isTrue);

      final nested = await r.execute(
        'add-file',
        jsonEncode({'path': 'docs/sub/readme.md', 'content': 'hi'}),
      );
      expect(nested.changed, isTrue);
      expect(data.folders, containsAll(['docs', 'docs/sub']));
      expect(data.fileByPath('docs/sub/readme.md')?.content, 'hi');

      final rootLs = await r.execute('ls-file', '{}');
      expect(rootLs.text.contains('docs/'), isTrue);
      expect(rootLs.text.contains('docs/sub/readme.md'), isTrue);
      final subLs = await r.execute(
        'ls-file',
        jsonEncode({'path': 'docs', 'recursive': false}),
      );
      expect(subLs.text.contains('docs/sub/'), isTrue);
      expect(subLs.text.contains('docs/sub/readme.md'), isFalse);
    });

    test('move-file and rename-file (file + folder)', () async {
      final data = sampleData();
      final r = registryFor(data);
      await r.execute(
        'move-file',
        jsonEncode({'from': 'notes/a.md', 'to': 'archive/a.md'}),
      );
      expect(data.fileByPath('notes/a.md'), isNull);
      expect(data.fileByPath('archive/a.md')?.content, 'hello');
      expect(data.folders.contains('archive'), isTrue);

      await r.execute(
        'rename-file',
        jsonEncode({'path': 'archive/a.md', 'new_name': 'b.md'}),
      );
      expect(data.fileByPath('archive/b.md'), isNotNull);

      await r.execute('add-file', jsonEncode({'path': 'docs/t.md', 'content': 'x'}));
      await r.execute(
        'rename-file',
        jsonEncode({'path': 'docs', 'new_name': 'papers'}),
      );
      expect(data.fileByPath('papers/t.md')?.content, 'x');
      expect(data.fileByPath('docs/t.md'), isNull);
      expect(data.folders.contains('papers'), isTrue);
      expect(data.folders.contains('docs'), isFalse);
      expect(data.allFolderPaths(), isNot(contains('docs')));
    });

    test('move-folder into its own child is rejected', () async {
      final data = sampleData();
      final r = registryFor(data);
      await expectLater(
        r.execute(
          'move-file',
          jsonEncode({'from': 'notes', 'to': 'notes/sub'}),
        ),
        throwsA(isA<ToolException>()),
      );
    });

    test('search-file matches names and contents with line numbers', () async {
      final data = sampleData();
      data.files.add(WorkspaceFile(path: 'docs/guide.md', content: 'line1\nhello world\nline3'));
      final r = registryFor(data);
      final byName = await r.execute(
        'search-file',
        jsonEncode({'query': 'guide', 'name_only': true}),
      );
      expect(byName.text.contains('docs/guide.md'), isTrue);
      final byContent = await r.execute(
        'search-file',
        jsonEncode({'query': 'hello'}),
      );
      expect(byContent.text.contains('docs/guide.md:2'), isTrue);
      final scoped = await r.execute(
        'search-file',
        jsonEncode({'query': 'hello', 'path': 'docs'}),
      );
      expect(scoped.text.contains('docs/guide.md:2'), isTrue);
    });

    test('edit-file replace, replace_all, append, prepend', () async {
      final data = sampleData();
      final r = registryFor(data);
      await r.execute('add-file', jsonEncode({'path': 't.md', 'content': 'a b a'}));
      await r.execute('edit-file', jsonEncode({
        'path': 't.md',
        'operation': 'replace',
        'find': 'a',
        'replace': 'x',
      }));
      expect(data.fileByPath('t.md')!.content, 'x b a');
      await r.execute('edit-file', jsonEncode({
        'path': 't.md',
        'operation': 'replace_all',
        'find': 'a',
        'replace': 'y',
      }));
      expect(data.fileByPath('t.md')!.content, 'x b y');
      await r.execute('edit-file', jsonEncode({
        'path': 't.md',
        'operation': 'append',
        'content': '\nend',
      }));
      expect(data.fileByPath('t.md')!.content, 'x b y\nend');
      await r.execute('edit-file', jsonEncode({
        'path': 't.md',
        'operation': 'prepend',
        'content': 'top\n',
      }));
      expect(data.fileByPath('t.md')!.content, 'top\nx b y\nend');
    });

    test('edit-file line operations', () async {
      final data = sampleData();
      data.files.add(WorkspaceFile(path: 'lines.txt', content: 'l1\nl2\nl3\nl4'));
      final r = registryFor(data);
      await r.execute('edit-file', jsonEncode({
        'path': 'lines.txt',
        'operation': 'insert_after',
        'line': 2,
        'content': 'new',
      }));
      expect(data.fileByPath('lines.txt')!.content, 'l1\nl2\nnew\nl3\nl4');
      await r.execute('edit-file', jsonEncode({
        'path': 'lines.txt',
        'operation': 'delete_range',
        'start_line': 4,
        'end_line': 5,
      }));
      expect(data.fileByPath('lines.txt')!.content, 'l1\nl2\nnew');
      await r.execute('edit-file', jsonEncode({
        'path': 'lines.txt',
        'operation': 'replace_range',
        'start_line': 2,
        'end_line': 3,
        'content': 'L2\nL3',
      }));
      expect(data.fileByPath('lines.txt')!.content, 'l1\nL2\nL3');
    });

    test('read_file range with numbers and missing file errors', () async {
      final data = sampleData();
      data.files.add(WorkspaceFile(path: 'lines.txt', content: 'l1\nl2\nl3\nl4'));
      final r = registryFor(data);
      final partial = await r.execute('read_file', jsonEncode({
        'path': 'lines.txt',
        'start_line': 2,
        'count': 2,
        'numbered': true,
      }));
      expect(partial.text.contains('2: l2'), isTrue);
      expect(partial.text.contains('3: l3'), isTrue);
      expect(partial.text.contains('l4'), isFalse);
      await expectLater(
        r.execute('read_file', jsonEncode({'path': 'nope.md'})),
        throwsA(isA<ToolException>()),
      );
    });

    test('add-file does not overwrite without overwrite flag, delete folder recursively', () async {
      final data = sampleData();
      final r = registryFor(data);
      await expectLater(
        r.execute('add-file', jsonEncode({'path': 'notes/a.md', 'content': 'x'})),
        throwsA(isA<ToolException>()),
      );
      final ok = await r.execute(
        'add-file',
        jsonEncode({'path': 'notes/a.md', 'content': 'x', 'overwrite': true}),
      );
      expect(ok.changed, isTrue);
      expect(data.fileByPath('notes/a.md')?.content, 'x');

      final del = await r.execute(
        'delete_file',
        jsonEncode({'path': 'notes'}),
      );
      expect(del.changed, isTrue);
      expect(data.files, isEmpty);
      expect(data.folders, isNot(contains('notes')));
    });

    test('edit-file rejects too large result and invalid range', () async {
      final data = sampleData();
      final r = registryFor(data);
      await r.execute('add-file', jsonEncode({'path': 'big.md', 'content': 'x'}));
      await expectLater(
        r.execute('edit-file', jsonEncode({
          'path': 'big.md',
          'operation': 'append',
          'content': 'a' * (ToolRegistry.maxFileSize + 1),
        })),
        throwsA(isA<ToolException>()),
      );
      await expectLater(
        r.execute('edit-file', jsonEncode({
          'path': 'big.md',
          'operation': 'delete_range',
          'start_line': 5,
          'end_line': 9,
        })),
        throwsA(isA<ToolException>()),
      );
    });
  });

  group('AnySearchClient', () {
    test('anonymous search sends no Authorization and parses results', () async {
      String? auth;
      final client = AnySearchClient(
        client: MockClient((request) async {
          auth = request.headers['authorization'];
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['query'], 'flutter');
          expect(body['max_results'], 5);
          expect(body['tag'], 'code.doc');
          expect(body['zone'], 'intl');
          expect(body['format'], 'markdown');
          expect(body['params'], {'k': 'v'});
          return http.Response(
            jsonEncode({
              'code': 0,
              'message': 'success',
              'request_id': 'rid',
              'data': {
                'results': [
                  {
                    'title': 'T',
                    'url': 'https://example.com',
                    'snippet': 'S',
                    'content': 'C',
                    'published_at': '2026-01-01',
                  },
                ],
                'metadata': {'total_results': 1, 'search_time_ms': 12},
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final res = await client.search(
        query: 'flutter',
        maxResults: 5,
        tag: 'code.doc',
        params: {'k': 'v'},
        zone: 'intl',
        includeContent: true,
      );
      expect(auth, isNull);
      expect(res.results.single.title, 'T');
      expect(res.results.single.content, 'C');
      expect(res.requestId, 'rid');
      expect(res.usedAccount, isFalse);
      expect(res.searchTimeMs, 12);
    });

    test('account search sends Bearer token', () async {
      String? auth;
      final client = AnySearchClient(
        apiKey: () async => 'as_sk_test',
        client: MockClient((request) async {
          auth = request.headers['authorization'];
          return http.Response(
            jsonEncode({
              'code': 0,
              'data': {'results': [], 'metadata': {}},
            }),
            200,
          );
        }),
      );
      final res = await client.search(query: 'x');
      expect(auth, 'Bearer as_sk_test');
      expect(res.usedAccount, isTrue);
      expect(res.results, isEmpty);
    });

    test('402 anonymous quota gives friendly hint', () async {
      final client = AnySearchClient(
        client: MockClient((request) async => http.Response(
          jsonEncode({'code': -1, 'message': 'Free quota exhausted'}),
          402,
        )),
      );
      await expectLater(
        client.search(query: 'x'),
        throwsA(
          isA<AnySearchException>().having(
            (e) => e.message,
            'message',
            contains('匿名免费额度已用完'),
          ),
        ),
      );
    });

    test('401 account key invalid', () async {
      final client = AnySearchClient(
        apiKey: () async => 'bad',
        client: MockClient((request) async => http.Response('{}', 401)),
      );
      await expectLater(
        client.search(query: 'x'),
        throwsA(
          isA<AnySearchException>().having(
            (e) => e.message,
            'message',
            contains('API Key 无效'),
          ),
        ),
      );
    });

    test('extract parses data', () async {
      final client = AnySearchClient(
        client: MockClient((request) async {
          expect(request.url.path, '/v1/extract');
          return http.Response(
            jsonEncode({
              'code': 0,
              'data': {'url': 'https://example.com', 'title': 'Hi', 'content': 'Body'},
            }),
            200,
          );
        }),
      );
      final ex = await client.extract(url: 'https://example.com');
      expect(ex.title, 'Hi');
      expect(ex.content, 'Body');
    });

    test('search tool with AnySearch returns formatted results', () async {
      final data = sampleData();
      final any = AnySearchClient(
        client: MockClient((request) async {
          if (request.url.path == '/v1/extract') {
            return http.Response(
              jsonEncode({
                'code': 0,
                'data': {
                  'url': 'https://example.com',
                  'title': 'Example Page',
                  'content': 'Readable body',
                },
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'code': 0,
              'data': {
                'results': [
                  {
                    'title': 'Flutter',
                    'url': 'https://flutter.dev',
                    'snippet': 'UI toolkit',
                    'content': 'Full content',
                  },
                ],
                'metadata': {'total_results': 1},
              },
            }),
            200,
          );
        }),
      );
      final r = registryFor(data, anySearch: any);
      final out = await r.execute(
        'search-web',
        jsonEncode({'query': 'flutter', 'include_content': true}),
      );
      expect(out.text.contains('https://flutter.dev'), isTrue);
      expect(out.text.contains('Full content'), isTrue);
      expect(out.changed, isFalse);

      final read = await r.execute(
        'read-web',
        jsonEncode({'url': 'https://example.com'}),
      );
      expect(read.text.contains('Example Page'), isTrue);
      expect(read.text.contains('Readable body'), isTrue);
      expect(read.text.contains('AnySearch Extract'), isTrue);
    });

    test('search-web falls back to Bing RSS when AnySearch quota is exhausted', () async {
      final data = sampleData();
      final any = AnySearchClient(
        client: MockClient((request) async => http.Response('{}', 402)),
      );
      final rss = '''<?xml version="1.0" encoding="utf-8" ?>
<rss version="2.0"><channel>
<item><title>Bing title</title><link>https://bing.example/page</link><description>Bing desc</description></item>
</channel></rss>''';
      final registry = ToolRegistry(
        data,
        anySearch: any,
        httpClient: MockClient((request) async {
          expect(request.url.host, 'www.bing.com');
          expect(request.url.queryParameters['format'], 'rss');
          return http.Response(rss, 200);
        }),
      );
      final out = await registry.execute('search-web', '{"query":"x"}');
      expect(out.text, contains('Bing 搜索'));
      expect(out.text, contains('Bing title'));
      expect(out.text, contains('https://bing.example/page'));
    });

    test('read-web falls back to direct fetch when extract fails', () async {
      final data = sampleData();
      final any = AnySearchClient(
        client: MockClient((request) async => http.Response('{}', 402)),
      );
      final registry = ToolRegistry(
        data,
        anySearch: any,
        httpClient: MockClient((request) async {
          if (request.url.host == 'api.anysearch.com') {
            return http.Response('{}', 402);
          }
          return http.Response(
            '<html><head><title>PageTitle</title></head>'
            '<body><nav>skip me</nav><article><p>Hello &amp; world</p></article>'
            '<script>bad()</script></body></html>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      final out = await registry.execute('read-web', '{"url":"https://example.com/x"}');
      expect(out.text, contains('PageTitle'));
      expect(out.text, contains('Hello & world'));
      expect(out.text, contains('直接抓取'));
      expect(out.text.contains('skip me'), isFalse);
    });

    test('search-aiweb uses model to summarize with citation sources', () async {
      final data = sampleData();
      final any = AnySearchClient(
        client: MockClient((request) async => http.Response(
          jsonEncode({
            'code': 0,
            'data': {
              'results': [
                {'title': 'A', 'url': 'https://a.example', 'snippet': 'sa', 'content': 'ca'},
                {'title': 'B', 'url': 'https://b.example', 'snippet': 'sb', 'content': 'cb'},
              ],
              'metadata': {},
            },
          }),
          200,
        )),
      );
      String? prompt;
      final registry = registryFor(
        data,
        anySearch: any,
        aiComplete: (p) async {
          prompt = p;
          return '答案 [1][2]';
        },
      );
      final out = await registry.execute('search-aiweb', '{"query":"问题"}');
      expect(prompt, contains('问题'));
      expect(prompt, contains('https://a.example'));
      expect(out.text, contains('答案 [1][2]'));
      expect(out.text, contains('[1] A https://a.example'));
      expect(out.text, contains('[2] B https://b.example'));
    });

    test('search-aiweb without aiComplete falls back to raw results', () async {
      final data = sampleData();
      final any = AnySearchClient(
        client: MockClient((request) async => http.Response(
          jsonEncode({
            'code': 0,
            'data': {
              'results': [
                {'title': 'A', 'url': 'https://a.example', 'snippet': 'sa'},
              ],
              'metadata': {},
            },
          }),
          200,
        )),
      );
      final registry = registryFor(data, anySearch: any);
      final out = await registry.execute('search-aiweb', '{"query":"q"}');
      expect(out.text, contains('https://a.example'));
      expect(out.text, contains('无法生成 AI 摘要'));
    });
  });

  group('File tombstones', () {
    test('recreating a deleted file moves updatedAt past the tombstone', () async {
      final data = sampleData();
      final r = registryFor(data);
      await r.execute('write_file', jsonEncode({'path': 'again.md', 'content': 'v1'}));
      await r.execute('delete_file', jsonEncode({'path': 'again.md'}));
      final tomb = data.tombstones.files['again.md'];
      expect(tomb, isNotNull);
      final created = await r.execute(
        'write_file',
        jsonEncode({'path': 'again.md', 'content': 'v2'}),
      );
      expect(created.changed, isTrue);
      final file = data.fileByPath('again.md');
      expect(file, isNotNull);
      expect(file!.updatedAt, greaterThan(tomb!));
    });
  });
}
