import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_static/shelf_static.dart';

import 'config.dart';
import 'feed_service.dart';
import 'feeds/feed_parser.dart';
import 'html_utils.dart';
import 'outlook/microsoft.dart';
import 'outlook/outlook_service.dart';
import 'store.dart';

final _log = Logger('api');

class ApiError implements Exception {
  ApiError(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

/// Paths reachable without a session.
const _publicPaths = {'api/health', 'api/auth/login', 'api/outlook/callback'};

/// HTTP API of the server, plus the Flutter web build when configured.
class Api {
  Api({
    required this.config,
    required this.store,
    required this.feeds,
    required this.outlook,
  });

  final Config config;
  final Store store;
  final FeedService feeds;
  final OutlookService outlook;
  final _loginFailures = <String, List<DateTime>>{};

  Handler get handler {
    final pipeline = const Pipeline()
        .addMiddleware(_logRequests)
        .addMiddleware(_cors)
        .addMiddleware(_errors)
        .addMiddleware(_auth);

    final cascade = Cascade().add(_router.call);
    final webDir = config.webDir;
    if (webDir != null && Directory(webDir).existsSync()) {
      final files = createStaticHandler(webDir, defaultDocument: 'index.html');
      final index = File('$webDir/index.html');
      return pipeline.addHandler(cascade.add(files).add((request) {
        // Let the Flutter app handle its own routes.
        if (request.url.path.startsWith('api/') || !index.existsSync()) {
          return _notFound(request);
        }
        return Response.ok(index.openRead(),
            headers: {'content-type': 'text/html; charset=utf-8'});
      }).handler);
    }
    return pipeline.addHandler(cascade.handler);
  }

  Router get _router => Router(notFoundHandler: _notFound)
    ..get('/api/health', (Request _) => _json({'ok': true}))
    ..post('/api/auth/login', _login)
    ..post('/api/auth/logout', _logout)
    ..get('/api/feeds', _listFeeds)
    ..post('/api/feeds', _addFeed)
    ..patch('/api/feeds/<id|[0-9]+>', _updateFeed)
    ..delete('/api/feeds/<id|[0-9]+>', _deleteFeed)
    ..get('/api/opml', _exportOpml)
    ..post('/api/opml', _importOpml)
    ..get('/api/items', _listItems)
    ..post('/api/items/mark-read', _markAllRead)
    ..get('/api/items/<id|[0-9]+>', _getItem)
    ..patch('/api/items/<id|[0-9]+>', _updateItem)
    ..post('/api/refresh', _refresh)
    ..get('/api/outlook/status', (Request _) => _json(outlook.status()))
    ..post('/api/outlook/connect', _outlookConnect)
    ..get('/api/outlook/callback', _outlookCallback)
    ..post('/api/outlook/disconnect', _outlookDisconnect)
    ..put('/api/outlook/settings', _outlookSettings)
    ..post('/api/outlook/sync', _outlookSync);

  // ---------------------------------------------------------- handlers

  Future<Response> _login(Request request) async {
    final ip = _clientIp(request);
    final now = DateTime.now();
    final failures = (_loginFailures[ip] ?? [])
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 15));
    if (failures.length >= 10) {
      throw ApiError(429, 'Trop de tentatives. Réessayez dans quelques minutes.');
    }
    final body = await _body(request);
    final password = body['password'];
    if (password is! String || !_sameSecret(password, config.appPassword)) {
      _loginFailures[ip] = failures..add(now);
      throw ApiError(401, 'Mot de passe incorrect.');
    }
    _loginFailures.remove(ip);
    return _json({'token': store.createSession()});
  }

  Response _logout(Request request) {
    final token = _bearer(request);
    if (token != null) store.deleteSession(token);
    return _json({'ok': true});
  }

  Response _listFeeds(Request request) =>
      _json({'feeds': store.listFeeds().map((f) => f.toJson()).toList()});

  Future<Response> _addFeed(Request request) async {
    final body = await _body(request);
    final url = body['url'];
    if (url is! String || url.trim().isEmpty) {
      throw ApiError(400, "Indiquez l'adresse du flux.");
    }
    try {
      final feed = await feeds.addFeed(url, category: body['category'] as String?);
      return _json(feed.toJson(), status: 201);
    } on FeedException catch (e) {
      throw ApiError(e.conflict ? 409 : 422, e.message);
    }
  }

  Future<Response> _updateFeed(Request request, String id) async {
    final feed = _feed(id);
    final body = await _body(request);
    final title = body['title'];
    final category = body['category'];
    store.updateFeed(
      feed.id,
      title: title is String && title.trim().isNotEmpty ? title.trim() : null,
      category: category is String && category.trim().isNotEmpty
          ? category.trim()
          : null,
      clearCategory: body.containsKey('category') &&
          (category == null || (category is String && category.trim().isEmpty)),
    );
    return _json(store.getFeed(feed.id)!.toJson());
  }

  Response _deleteFeed(Request request, String id) {
    store.deleteFeed(_feed(id).id);
    return Response(204);
  }

  Response _exportOpml(Request request) => Response.ok(
        feeds.exportOpml(),
        headers: {
          'content-type': 'text/x-opml; charset=utf-8',
          'content-disposition': 'attachment; filename="veille.opml"',
        },
      );

  Future<Response> _importOpml(Request request) async {
    final body = await _body(request, maxBytes: 5 * 1024 * 1024);
    final opml = body['opml'];
    if (opml is! String || opml.trim().isEmpty) {
      throw ApiError(400, 'Fichier OPML vide.');
    }
    try {
      final result = feeds.importOpml(opml);
      return _json({'added': result.added, 'skipped': result.skipped});
    } on FeedFormatException catch (e) {
      throw ApiError(422, e.message);
    }
  }

  Response _listItems(Request request) {
    final query = request.url.queryParameters;
    final limit = (int.tryParse(query['limit'] ?? '') ?? 50).clamp(1, 200);
    final page = store.listItems(
      _filter(query),
      cursor: query['cursor'],
      limit: limit,
    );
    return _json({
      'items': page.items.map((i) => i.toJson()).toList(),
      'nextCursor': page.nextCursor,
      'maxId': page.maxId,
    });
  }

  Future<Response> _markAllRead(Request request) async {
    final body = await _body(request);
    final updated = store.markAllRead(
      _filter(body.map((k, v) => MapEntry(k, v?.toString() ?? ''))),
      maxId: (body['maxId'] as num?)?.toInt(),
    );
    return _json({'updated': updated});
  }

  Response _getItem(Request request, String id) {
    final item = store.getItem(int.parse(id));
    if (item == null) throw ApiError(404, 'Article introuvable.');
    return _json(item.toJson(withContent: true));
  }

  Future<Response> _updateItem(Request request, String id) async {
    final body = await _body(request);
    final read = body['isRead'];
    final starred = body['isStarred'];
    if ((read != null && read is! bool) || (starred != null && starred is! bool)) {
      throw ApiError(400, 'isRead et isStarred doivent être des booléens.');
    }
    if (!store.updateItem(int.parse(id),
        read: read as bool?, starred: starred as bool?)) {
      throw ApiError(404, 'Article introuvable.');
    }
    return _json(store.getItem(int.parse(id))!.toJson());
  }

  Future<Response> _refresh(Request request) async {
    final run = feeds.refreshAll();
    try {
      final report = await run.timeout(const Duration(seconds: 25));
      return _json({'done': true, ...report.toJson()});
    } on TimeoutException {
      // Still running in the background; the app reloads what is there.
      return _json({'done': false});
    }
  }

  Response _outlookConnect(Request request) {
    try {
      return _json({'url': outlook.startAuthorization().toString()});
    } on MicrosoftException catch (e) {
      throw ApiError(409, e.message);
    }
  }

  Future<Response> _outlookCallback(Request request) async {
    final query = request.url.queryParameters;
    final error = query['error'];
    if (error != null) {
      return _page(
        'Connexion annulée',
        'Microsoft a renvoyé : ${query['error_description'] ?? error}',
        ok: false,
      );
    }
    final code = query['code'];
    final state = query['state'];
    if (code == null || state == null) {
      return _page('Lien invalide', 'Paramètres manquants.', ok: false);
    }
    try {
      final email = await outlook.completeAuthorization(code: code, state: state);
      unawaited(outlook.sync().then((_) {}, onError: (Object e) {
        _log.warning('Première synchronisation Outlook : $e');
      }));
      return _page(
        'Outlook est connecté',
        'Le compte $email est relié. Vous pouvez fermer cet onglet et revenir '
            "dans l'application : les newsletters arrivent dans quelques "
            'instants.',
      );
    } on MicrosoftException catch (e) {
      return _page('Connexion impossible', e.message, ok: false);
    }
  }

  Response _outlookDisconnect(Request request) {
    outlook.disconnect();
    return _json(outlook.status());
  }

  Future<Response> _outlookSettings(Request request) async {
    final body = await _body(request);
    final folder = body['folder'];
    if (folder is! String || folder.trim().isEmpty) {
      throw ApiError(400, 'Indiquez le nom du dossier Outlook.');
    }
    outlook.setFolder(folder);
    return _json(outlook.status());
  }

  Future<Response> _outlookSync(Request request) async {
    if (!outlook.isConnected) {
      throw ApiError(409, "Aucun compte Outlook n'est connecté.");
    }
    try {
      final added = await outlook.sync();
      return _json({'added': added, ...outlook.status()});
    } on MicrosoftException catch (e) {
      throw ApiError(502, e.message);
    }
  }

  // ----------------------------------------------------------- helpers

  FeedRow _feed(String id) {
    final feed = store.getFeed(int.parse(id));
    if (feed == null) throw ApiError(404, 'Flux introuvable.');
    return feed;
  }

  ItemFilter _filter(Map<String, String> query) {
    bool flag(String key) => query[key] == 'true' || query[key] == '1';
    String? text(String key) {
      final value = query[key]?.trim();
      return (value == null || value.isEmpty) ? null : value;
    }

    final kind = text('kind');
    if (kind != null && kind != kindRss && kind != kindNewsletter) {
      throw ApiError(400, 'kind doit valoir rss ou newsletter.');
    }
    return ItemFilter(
      kind: kind,
      feedId: int.tryParse(text('feedId') ?? ''),
      category: text('category'),
      unreadOnly: flag('unread'),
      starredOnly: flag('starred'),
    );
  }

  Future<Map<String, Object?>> _body(Request request,
      {int maxBytes = 256 * 1024}) async {
    final length = request.contentLength;
    if (length != null && length > maxBytes) {
      throw ApiError(413, 'Requête trop volumineuse.');
    }
    final bytes = <int>[];
    await for (final chunk in request.read()) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) throw ApiError(413, 'Requête trop volumineuse.');
    }
    if (bytes.isEmpty) return {};
    try {
      final value = jsonDecode(utf8.decode(bytes));
      if (value is Map<String, Object?>) return value;
    } on FormatException {
      // handled below
    }
    throw ApiError(400, 'Le corps de la requête doit être un objet JSON.');
  }

  Response _notFound(Request request) => request.url.path.startsWith('api/')
      ? _json({'error': 'Ressource introuvable.'}, status: 404)
      : Response.notFound('Not found');

  // -------------------------------------------------------- middleware

  Handler _logRequests(Handler inner) => (request) async {
        final watch = Stopwatch()..start();
        final response = await inner(request);
        // The query string is left out: it can hold OAuth codes.
        _log.fine('${request.method} /${request.url.path} '
            '${response.statusCode} ${watch.elapsedMilliseconds}ms');
        return response;
      };

  Handler _errors(Handler inner) => (request) async {
        try {
          return await inner(request);
        } on ApiError catch (e) {
          return _json({'error': e.message}, status: e.status);
        } catch (e, stack) {
          _log.severe('Erreur sur ${request.method} /${request.url.path}', e, stack);
          return _json({'error': 'Erreur interne du serveur.'}, status: 500);
        }
      };

  Handler _auth(Handler inner) => (request) {
        final path = request.url.path;
        if (request.method == 'OPTIONS' ||
            !path.startsWith('api/') ||
            _publicPaths.contains(path)) {
          return inner(request);
        }
        final token = _bearer(request);
        if (token == null || !store.isValidSession(token)) {
          return _json({'error': 'Session expirée, reconnectez-vous.'}, status: 401);
        }
        return inner(request);
      };

  Handler _cors(Handler inner) => (request) async {
        final origin = request.headers['origin'];
        final allowed = origin != null && _isAllowedOrigin(origin);
        final headers = allowed
            ? {
                'access-control-allow-origin': origin,
                'access-control-allow-methods':
                    'GET, POST, PUT, PATCH, DELETE, OPTIONS',
                'access-control-allow-headers': 'Authorization, Content-Type',
                'access-control-max-age': '600',
                'vary': 'Origin',
              }
            : const <String, String>{};
        if (request.method == 'OPTIONS') {
          return Response(allowed ? 204 : 403, headers: headers);
        }
        final response = await inner(request);
        return response.change(headers: headers);
      };

  bool _isAllowedOrigin(String origin) {
    if (config.corsOrigins.contains('*') || config.corsOrigins.contains(origin)) {
      return true;
    }
    return RegExp(r'^https?://(localhost|127\.0\.0\.1)(:\d+)?$').hasMatch(origin);
  }
}

String? _bearer(Request request) {
  final header = request.headers['authorization'];
  if (header == null || !header.toLowerCase().startsWith('bearer ')) return null;
  final token = header.substring(7).trim();
  return token.isEmpty ? null : token;
}

String _clientIp(Request request) {
  final info = request.context['shelf.io.connection_info'];
  return info is HttpConnectionInfo ? info.remoteAddress.address : 'local';
}

bool _sameSecret(String a, String b) {
  final ha = sha256.convert(utf8.encode(a)).bytes;
  final hb = sha256.convert(utf8.encode(b)).bytes;
  var diff = 0;
  for (var i = 0; i < ha.length; i++) {
    diff |= ha[i] ^ hb[i];
  }
  return diff == 0;
}

Response _json(Object? body, {int status = 200}) => Response(
      status,
      body: jsonEncode(body),
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Response _page(String title, String message, {bool ok = true}) {
  final color = ok ? '#1b7f4b' : '#b3261e';
  return Response(
    ok ? 200 : 400,
    body: '''<!DOCTYPE html>
<html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escapeHtml(title)} – Veille</title>
<style>
body{font-family:system-ui,sans-serif;background:#f5f5f7;color:#1c1b1f;display:flex;
min-height:100vh;align-items:center;justify-content:center;margin:0}
main{background:#fff;border-radius:16px;padding:32px;max-width:440px;box-shadow:0 2px 12px #0001}
h1{font-size:1.3rem;color:$color;margin-top:0}p{line-height:1.5}
</style></head>
<body><main><h1>${escapeHtml(title)}</h1><p>${escapeHtml(message)}</p></main></body></html>''',
    headers: {'content-type': 'text/html; charset=utf-8'},
  );
}
