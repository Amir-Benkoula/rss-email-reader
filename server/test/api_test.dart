import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:veille_server/veille_server.dart';

const password = 'motdepasse-de-test';

/// Small local web server publishing feeds, with ETag support.
class FeedServer {
  late HttpServer _server;
  final requests = <String>[];
  var rssItems = 2;

  String get base => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      requests.add(request.uri.path);
      final response = request.response;
      switch (request.uri.path) {
        case '/feed.xml':
          final etag = '"v$rssItems"';
          if (request.headers.value('if-none-match') == etag) {
            response.statusCode = 304;
          } else {
            response.headers
              ..contentType = ContentType('application', 'rss+xml', charset: 'utf-8')
              ..set('etag', etag);
            response.write(_rss(rssItems));
          }
        case '/page.html':
          response.headers.contentType = ContentType.html;
          response.write('<html><head><link rel="alternate" '
              'type="application/atom+xml" href="/atom.xml"></head></html>');
        case '/atom.xml':
          response.headers.contentType = ContentType('application', 'atom+xml');
          response.write('''<feed xmlns="http://www.w3.org/2005/Atom">
<title>Atom du site</title><link href="/" rel="alternate"/>
<entry><id>a1</id><title>Entrée</title><link href="/a1"/>
<updated>${DateTime.now().toUtc().toIso8601String()}</updated></entry></feed>''');
        default:
          response.statusCode = 404;
      }
      await response.close();
    });
  }

  Future<void> stop() => _server.close(force: true);

  String _rss(int count) {
    final now = DateTime.now().toUtc();
    final items = List.generate(count, (i) {
      final date = HttpDate.format(now.subtract(Duration(hours: i)));
      return '<item><title>Article $i</title><link>$base/article/$i</link>'
          '<guid>id-$i</guid><pubDate>$date</pubDate>'
          '<description>Résumé $i</description></item>';
    }).join();
    final old = HttpDate.format(now.subtract(const Duration(days: 30)));
    return '<?xml version="1.0" encoding="utf-8"?><rss version="2.0"><channel>'
        '<title>Flux de test</title><link>$base/</link>$items'
        '<item><title>Vieil article</title><guid>old</guid><pubDate>$old</pubDate></item>'
        '</channel></rss>';
  }
}

/// Fake Microsoft identity platform + Graph.
class FakeMicrosoft {
  final calls = <String>[];
  var refreshCount = 0;
  var revoked = false;
  var folderExists = true;
  String? lastAuthBody;

  late final client = MockClient((request) async {
    calls.add('${request.method} ${request.url.host}${request.url.path}');
    if (request.url.host == 'login.microsoftonline.com') {
      final fields = Uri.splitQueryString(request.body);
      lastAuthBody = request.body;
      if (fields['client_secret'] != 'secret') return _json({'error': 'invalid_client'}, 401);
      if (fields['grant_type'] == 'authorization_code') {
        if (fields['code'] != 'good-code' || (fields['code_verifier'] ?? '').length < 43) {
          return _json({'error': 'invalid_grant', 'error_description': 'bad code'}, 400);
        }
        return _json({
          'access_token': 'access-1',
          'refresh_token': 'refresh-1',
          'expires_in': 3600,
        });
      }
      if (fields['grant_type'] == 'refresh_token') {
        if (revoked) {
          return _json({'error': 'invalid_grant', 'error_description': 'AADSTS70000: revoked'}, 400);
        }
        refreshCount++;
        return _json({
          'access_token': 'access-${refreshCount + 1}',
          'refresh_token': 'refresh-${refreshCount + 1}',
          'expires_in': 3600,
        });
      }
    }
    if (request.url.host == 'graph.microsoft.com') {
      if (!(request.headers['Authorization'] ?? '').startsWith('Bearer access-')) {
        return _json({'error': {'code': 'InvalidAuthenticationToken', 'message': 'no'}}, 401);
      }
      final path = request.url.path;
      if (path == '/v1.0/me') {
        return _json({'displayName': 'Amir', 'mail': null, 'userPrincipalName': 'moi@outlook.fr'});
      }
      if (path == '/v1.0/me/mailFolders') {
        expect(request.url.query, contains("displayName%20eq%20'Newsletters'"));
        return _json({
          'value': folderExists ? [{'id': 'FOLDER1', 'displayName': 'Newsletters'}] : [],
        });
      }
      if (path == '/v1.0/me/mailFolders/inbox/childFolders') return _json({'value': []});
      if (path == '/v1.0/me/mailFolders/FOLDER1/messages') {
        expect(request.headers['Prefer'], contains('html'));
        if (!request.url.query.contains('skiptoken')) {
          return _json({
            'value': [
              _message('m1', 'news@lettre.example', 'La Lettre', 'Numéro 1', const Duration(hours: 1)),
              _message('m2', 'NEWS@lettre.example', 'La Lettre', 'Numéro 2', const Duration(days: 10)),
            ],
            '@odata.nextLink':
                'https://graph.microsoft.com/v1.0/me/mailFolders/FOLDER1/messages?%24skiptoken=abc',
          });
        }
        return _json({
          'value': [_message('m3', 'hello@other.example', 'Other', 'Bonjour', const Duration(hours: 2))],
        });
      }
    }
    return http.Response('not found', 404);
  });

  static Map<String, Object?> _message(
          String id, String address, String name, String subject, Duration age) =>
      {
        'id': 'graph-$id',
        'internetMessageId': '<$id@example>',
        'subject': subject,
        'from': {'emailAddress': {'address': address, 'name': name}},
        'receivedDateTime': DateTime.now().toUtc().subtract(age).toIso8601String(),
        'bodyPreview': '͏ ‌ Aperçu de $subject',
        'body': {
          'contentType': 'html',
          'content': '<html><body><p>Contenu $subject</p>'
              '<img src="https://track.example/o.gif" width="1" height="1"></body></html>',
        },
        'webLink': 'https://outlook.live.com/owa/?ItemID=$id',
      };

  static http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body), status,
      headers: {'content-type': 'application/json'});
}

class TestApp {
  TestApp({MicrosoftConfig? microsoft, http.Client? outlookClient})
      : config = Config(
          appPassword: password,
          publicUrl: 'http://localhost:8080',
          microsoft: microsoft,
        ) {
    store = Store.open(':memory:');
    final client = http.Client();
    outlook = OutlookService(
        store: store, config: config, client: outlookClient ?? client);
    feeds = FeedService(store: store, fetcher: FeedFetcher(client), outlook: outlook);
    handler = Api(config: config, store: store, feeds: feeds, outlook: outlook).handler;
  }

  final Config config;
  late final Store store;
  late final OutlookService outlook;
  late final FeedService feeds;
  late final Handler handler;
  String? token;

  Future<({int status, dynamic json, Response raw})> call(
    String method,
    String path, {
    Object? body,
    Map<String, String> headers = const {},
    bool auth = true,
  }) async {
    final response = await handler(Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
      headers: {
        if (auth && token != null) 'authorization': 'Bearer $token',
        if (body != null) 'content-type': 'application/json',
        ...headers,
      },
    ));
    final text = await response.readAsString();
    final isJson = response.headers['content-type']?.contains('json') ?? false;
    return (
      status: response.statusCode,
      json: isJson && text.isNotEmpty ? jsonDecode(text) : text,
      raw: response,
    );
  }

  Future<void> login() async {
    final r = await call('POST', '/api/auth/login', body: {'password': password}, auth: false);
    expect(r.status, 200);
    token = r.json['token'] as String;
  }
}

void main() {
  late FeedServer feedServer;

  setUp(() async {
    feedServer = FeedServer();
    await feedServer.start();
  });
  tearDown(() => feedServer.stop());

  group('authentication', () {
    test('health is public, the rest needs a session', () async {
      final app = TestApp();
      expect((await app.call('GET', '/api/health')).status, 200);
      final denied = await app.call('GET', '/api/feeds');
      expect(denied.status, 401);
      expect(denied.json['error'], contains('reconnectez'));
    });

    test('wrong password is refused, then rate limited', () async {
      final app = TestApp();
      for (var i = 0; i < 10; i++) {
        final r = await app.call('POST', '/api/auth/login', body: {'password': 'faux'});
        expect(r.status, 401);
      }
      final r = await app.call('POST', '/api/auth/login', body: {'password': password});
      expect(r.status, 429);
    });

    test('login then logout', () async {
      final app = TestApp();
      await app.login();
      expect((await app.call('GET', '/api/feeds')).status, 200);
      expect((await app.call('POST', '/api/auth/logout')).status, 200);
      expect((await app.call('GET', '/api/feeds')).status, 401);
    });

    test('CORS allows localhost origins only', () async {
      final app = TestApp();
      final ok = await app.call('OPTIONS', '/api/feeds',
          headers: {'origin': 'http://localhost:51234'}, auth: false);
      expect(ok.status, 204);
      expect(ok.raw.headers['access-control-allow-origin'], 'http://localhost:51234');
      final ko = await app.call('OPTIONS', '/api/feeds',
          headers: {'origin': 'https://evil.example'}, auth: false);
      expect(ko.status, 403);
    });
  });

  group('feeds and items', () {
    test('add a feed, list, read, star, mark all read', () async {
      final app = TestApp();
      await app.login();

      final added = await app.call('POST', '/api/feeds',
          body: {'url': '${feedServer.base}/feed.xml', 'category': 'Tests'});
      expect(added.status, 201, reason: '${added.json}');
      expect(added.json['title'], 'Flux de test');
      expect(added.json['unreadCount'], 2); // the 30-day-old item is read
      final feedId = added.json['id'] as int;

      final dup = await app.call('POST', '/api/feeds', body: {'url': '${feedServer.base}/feed.xml'});
      expect(dup.status, 409);

      var list = await app.call('GET', '/api/items?unread=1');
      expect((list.json['items'] as List).map((i) => i['title']), ['Article 0', 'Article 1']);
      final first = (list.json['items'] as List).first as Map;
      expect(first['feedTitle'], 'Flux de test');
      expect(first['kind'], 'rss');
      expect(first.containsKey('content'), isFalse);

      final detail = await app.call('GET', '/api/items/${first['id']}');
      expect(detail.json['content'], contains('Résumé 0'));

      final patched = await app.call('PATCH', '/api/items/${first['id']}',
          body: {'isRead': true, 'isStarred': true});
      expect(patched.json['isRead'], isTrue);
      expect(patched.json['isStarred'], isTrue);
      expect((await app.call('PATCH', '/api/items/9999', body: {'isRead': true})).status, 404);

      final starred = await app.call('GET', '/api/items?starred=true');
      expect((starred.json['items'] as List), hasLength(1));

      final byCategory = await app.call('GET', '/api/items?category=Tests');
      expect((byCategory.json['items'] as List), hasLength(3));

      // Paging.
      final page1 = await app.call('GET', '/api/items?limit=2');
      expect((page1.json['items'] as List), hasLength(2));
      final page2 = await app.call('GET',
          '/api/items?limit=2&cursor=${Uri.encodeComponent(page1.json['nextCursor'] as String)}');
      expect((page2.json['items'] as List).single['title'], 'Vieil article');
      expect(page2.json['nextCursor'], isNull);

      // New item after the list was read: "mark all read" leaves it alone.
      final maxId = page1.json['maxId'] as int;
      feedServer.rssItems = 3;
      final report = await app.call('POST', '/api/refresh');
      expect(report.json['done'], isTrue);
      expect(report.json['newItems'], 1);
      final marked = await app.call('POST', '/api/items/mark-read',
          body: {'feedId': feedId, 'maxId': maxId});
      expect(marked.json['updated'], 1);
      list = await app.call('GET', '/api/items?unread=1');
      expect((list.json['items'] as List).map((i) => i['title']), ['Article 2']);

      // Unchanged feed: conditional request, nothing new.
      final again = await app.call('POST', '/api/refresh');
      expect(again.json['newItems'], 0);

      final feeds = await app.call('GET', '/api/feeds');
      expect((feeds.json['feeds'] as List).single['unreadCount'], 1);

      expect((await app.call('DELETE', '/api/feeds/$feedId')).status, 204);
      expect(app.store.countItems(), 0);
    });

    test('a web page is resolved to the feed it advertises', () async {
      final app = TestApp();
      await app.login();
      final added = await app.call('POST', '/api/feeds', body: {'url': '${feedServer.base}/page.html'});
      expect(added.status, 201, reason: '${added.json}');
      expect(added.json['url'], '${feedServer.base}/atom.xml');
      expect(added.json['title'], 'Atom du site');
      expect(added.json['siteUrl'], '${feedServer.base}/');
    });

    test('broken feeds are reported', () async {
      final app = TestApp();
      await app.login();
      final r = await app.call('POST', '/api/feeds', body: {'url': '${feedServer.base}/nope'});
      expect(r.status, 422);
      expect(r.json['error'], contains('404'));
    });

    test('OPML import, export and background fetch', () async {
      final app = TestApp();
      await app.login();
      final opml = '''<opml version="2.0"><body>
<outline text="Veille"><outline text="Test" xmlUrl="${feedServer.base}/feed.xml"/>
<outline text="Cassé" xmlUrl="${feedServer.base}/broken.xml"/></outline>
</body></opml>''';
      final r = await app.call('POST', '/api/opml', body: {'opml': opml});
      expect(r.json, {'added': 2, 'skipped': 0});
      final again = await app.call('POST', '/api/opml', body: {'opml': opml});
      expect(again.json, {'added': 0, 'skipped': 2});

      // The import fetches the new feeds in the background.
      late List feeds;
      for (var i = 0; i < 100; i++) {
        feeds = (await app.call('GET', '/api/feeds')).json['feeds'] as List;
        if (feeds.every((f) => f['lastFetchedAt'] != null || f['lastError'] != null)) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      // Titles from the OPML file are kept.
      final ok = feeds.firstWhere((f) => f['title'] == 'Test');
      final broken = feeds.firstWhere((f) => f['title'] == 'Cassé');
      expect(ok['category'], 'Veille');
      expect(ok['unreadCount'], 2);
      expect(broken['lastError'], contains('404'));

      final export = await app.call('GET', '/api/opml');
      expect(export.raw.headers['content-type'], contains('opml'));
      expect(parseOpml(export.json as String).map((f) => f.category).toSet(), {'Veille'});

      expect((await app.call('POST', '/api/opml', body: {'opml': '<rss/>'})).status, 422);
    });
  });

  group('Outlook', () {
    MicrosoftConfig microsoft() =>
        MicrosoftConfig(clientId: 'client-id', clientSecret: 'secret', tenant: 'common');

    test('not configured', () async {
      final app = TestApp();
      await app.login();
      final status = await app.call('GET', '/api/outlook/status');
      expect(status.json['configured'], isFalse);
      expect((await app.call('POST', '/api/outlook/connect')).status, 409);
    });

    test('connect, sync, refresh token, disconnect', () async {
      final fake = FakeMicrosoft();
      final app = TestApp(microsoft: microsoft(), outlookClient: fake.client);
      await app.login();

      final connect = await app.call('POST', '/api/outlook/connect');
      final authorize = Uri.parse(connect.json['url'] as String);
      expect(authorize.host, 'login.microsoftonline.com');
      expect(authorize.path, '/common/oauth2/v2.0/authorize');
      expect(authorize.queryParameters['redirect_uri'],
          'http://localhost:8080/api/outlook/callback');
      expect(authorize.queryParameters['scope'], contains('Mail.Read'));
      expect(authorize.queryParameters['code_challenge_method'], 'S256');
      final state = authorize.queryParameters['state']!;

      // A forged state is refused.
      final forged = await app.call('GET', '/api/outlook/callback?code=good-code&state=forged', auth: false);
      expect(forged.status, 400);

      final callback = await app.call(
          'GET', '/api/outlook/callback?code=good-code&state=$state', auth: false);
      expect(callback.status, 200, reason: '${callback.json}');
      expect(callback.json, contains('moi@outlook.fr'));
      // The state can only be used once.
      final replay = await app.call(
          'GET', '/api/outlook/callback?code=good-code&state=$state', auth: false);
      expect(replay.status, 400);

      // Let the background sync started by the callback finish.
      for (var i = 0; i < 50 && app.store.countItems() == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final sync = await app.call('POST', '/api/outlook/sync');
      expect(sync.status, 200, reason: '${sync.json}');
      expect(sync.json['connected'], isTrue);
      expect(sync.json['account'], 'moi@outlook.fr');
      expect(sync.json['lastError'], isNull);

      final feeds = (await app.call('GET', '/api/feeds')).json['feeds'] as List;
      final newsletters = feeds.where((f) => f['kind'] == 'newsletter').toList();
      expect(newsletters.map((f) => f['title']).toSet(), {'La Lettre', 'Other'});
      expect(newsletters.map((f) => f['url']).toSet(),
          {'mailto:news@lettre.example', 'mailto:hello@other.example'});

      final items = (await app.call('GET', '/api/items?kind=newsletter')).json['items'] as List;
      expect(items.map((i) => i['title']).toSet(), {'Numéro 1', 'Numéro 2', 'Bonjour'});
      final first = items.firstWhere((i) => i['title'] == 'Numéro 1');
      expect(first['summary'], 'Aperçu de Numéro 1');
      expect(first['url'], startsWith('https://outlook.live.com/'));
      // Older than a week on the first sync: stored as read.
      expect(items.firstWhere((i) => i['title'] == 'Numéro 2')['isRead'], isTrue);
      final detail = await app.call('GET', '/api/items/${first['id']}');
      expect(detail.json['content'], contains('Contenu Numéro 1'));
      expect(detail.json['content'], isNot(contains('o.gif')));

      // Expired access token: refreshed, and the new refresh token kept.
      final tokens = app.store.getJsonSetting('outlook.tokens')!;
      app.store.setJsonSetting('outlook.tokens', {
        ...tokens,
        'expiresAt': DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String(),
      });
      expect((await app.call('POST', '/api/outlook/sync')).status, 200);
      expect(fake.refreshCount, 1);
      expect(fake.lastAuthBody, contains('refresh_token=refresh-1'));
      expect(app.store.getJsonSetting('outlook.tokens')!['refreshToken'], 'refresh-2');
      expect(app.store.countItems(), 3, reason: 'no duplicates');

      // Missing folder.
      fake.folderExists = false;
      final missing = await app.call('POST', '/api/outlook/sync');
      expect(missing.status, 502);
      expect(missing.json['error'], contains('introuvable'));
      fake.folderExists = true;

      // Revoked consent: the account must be connected again.
      fake.revoked = true;
      app.store.setJsonSetting('outlook.tokens', {
        ...app.store.getJsonSetting('outlook.tokens')!,
        'expiresAt': DateTime.now().toUtc().toIso8601String(),
      });
      final revoked = await app.call('POST', '/api/outlook/sync');
      expect(revoked.status, 502);
      final status = await app.call('GET', '/api/outlook/status');
      expect(status.json['connected'], isFalse);
      expect(status.json['lastError'], contains('reconnectez'));

      // Changing folder and disconnecting.
      final settings = await app.call('PUT', '/api/outlook/settings', body: {'folder': 'Lettres'});
      expect(settings.json['folder'], 'Lettres');
      final disconnected = await app.call('POST', '/api/outlook/disconnect');
      expect(disconnected.json['connected'], isFalse);
      expect(disconnected.json['account'], isNull);
    });
  });

  group('store', () {
    test('category filter includes sub-categories and escapes LIKE', () {
      final store = Store.open(':memory:');
      int feed(String url, String? category) =>
          store.insertFeed(kind: kindRss, title: url, url: url, category: category);
      final items = [ParsedItem(guid: 'g', title: 't', published: DateTime.utc(2024))];
      store.insertItems(feed('a', 'Tech'), items);
      store.insertItems(feed('b', 'Tech / IA'), items);
      store.insertItems(feed('c', 'Technique'), items);
      store.insertItems(feed('d', '100%_x'), items);
      store.insertItems(feed('e', '100%_x / y'), items);
      store.insertItems(feed('f', '1000_x / y'), items);
      int count(String category) =>
          store.listItems(ItemFilter(category: category)).items.length;
      expect(count('Tech'), 2);
      expect(count('Tech / IA'), 1);
      expect(count('100%_x'), 2);
    });

    test('future dates are clamped and duplicates ignored', () {
      final store = Store.open(':memory:');
      final id = store.insertFeed(kind: kindRss, title: 'x', url: 'x');
      final future = DateTime.now().toUtc().add(const Duration(days: 10));
      final item = ParsedItem(guid: 'g', title: 't', published: future);
      expect(store.insertItems(id, [item, item]), 1);
      final stored = store.listItems(const ItemFilter()).items.single;
      expect(stored.publishedAt.isBefore(future), isTrue);
    });

    test('sessions', () {
      final store = Store.open(':memory:');
      final token = store.createSession();
      expect(store.isValidSession(token), isTrue);
      expect(store.isValidSession('${token}x'), isFalse);
      store.deleteSession(token);
      expect(store.isValidSession(token), isFalse);
    });
  });

  test('Config.load resolves paths against the base directory', () {
    final dir = Directory.systemTemp.createTempSync('veille');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/.env').writeAsStringSync('APP_PASSWORD="from file 123"\n');
    final noWeb = Config.load(environment: {}, baseDir: dir.path);
    expect(noWeb.appPassword, 'from file 123');
    expect(noWeb.dbPath, '${dir.path}${Platform.pathSeparator}data/veille.db');
    expect(noWeb.webDir, isNull);

    Directory('${dir.path}/web').createSync();
    File('${dir.path}/web/index.html').writeAsStringSync('<html></html>');
    final withWeb = Config.load(environment: {'DB_PATH': '/abs/x.db'}, baseDir: dir.path);
    expect(withWeb.webDir, '${dir.path}${Platform.pathSeparator}web');
    expect(withWeb.dbPath, '/abs/x.db');

    final missing = Directory.systemTemp.createTempSync('veille-empty');
    addTearDown(() => missing.deleteSync(recursive: true));
    expect(
      () => Config.load(environment: {}, baseDir: missing.path),
      throwsA(isA<ConfigException>().having((e) => e.missingPassword, 'missingPassword', isTrue)),
    );
  });

  test('Config.load validates and reads values', () {
    expect(() => Config.load(environment: {}, envFile: '/nonexistent'),
        throwsA(isA<ConfigException>()));
    final config = Config.load(environment: {
      'APP_PASSWORD': 'longenough',
      'PORT': '9000',
      'MS_CLIENT_ID': 'id',
      'MS_CLIENT_SECRET': 'secret',
      'PUBLIC_URL': 'https://veille.example/',
      'CORS_ORIGINS': 'https://a.example, https://b.example',
    }, envFile: '/nonexistent');
    expect(config.port, 9000);
    expect(config.microsoft?.tenant, 'common');
    expect(config.outlookRedirectUri, 'https://veille.example/api/outlook/callback');
    expect(config.corsOrigins, ['https://a.example', 'https://b.example']);
  });
}
