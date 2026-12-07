import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

class ApiException implements Exception {
  ApiException(this.status, this.message);

  /// HTTP status, or null when the server could not be reached.
  final int? status;
  final String message;

  bool get isUnauthorized => status == 401;

  @override
  String toString() => message;
}

/// Client of the Veille server API.
class ApiClient {
  ApiClient(String baseUrl, {this.token, http.Client? client})
      : baseUrl = normalizeBaseUrl(baseUrl),
        _http = client ?? http.Client();

  final String baseUrl;
  String? token;
  final http.Client _http;

  static String normalizeBaseUrl(String url) {
    var value = url.trim();
    if (value.isEmpty) return value;
    if (!value.contains('://')) value = 'http://$value';
    return value.replaceAll(RegExp(r'/+$'), '');
  }

  // ------------------------------------------------------------- session

  Future<String> login(String password) async {
    final json = await _send('POST', '/api/auth/login', body: {'password': password});
    return json['token'] as String;
  }

  Future<void> logout() => _send('POST', '/api/auth/logout');

  // --------------------------------------------------------------- feeds

  Future<List<Feed>> feeds() async {
    final json = await _send('GET', '/api/feeds');
    return [
      for (final feed in json['feeds'] as List) Feed.fromJson(feed as Map<String, dynamic>),
    ];
  }

  Future<Feed> addFeed(String url, {String? category}) async {
    final json = await _send('POST', '/api/feeds', body: {
      'url': url,
      if (category != null && category.trim().isNotEmpty) 'category': category.trim(),
    });
    return Feed.fromJson(json as Map<String, dynamic>);
  }

  Future<Feed> updateFeed(int id, {String? title, String? category}) async {
    final json = await _send('PATCH', '/api/feeds/$id', body: {
      'title': ?title,
      'category': ?category,
    });
    return Feed.fromJson(json as Map<String, dynamic>);
  }

  Future<void> deleteFeed(int id) => _send('DELETE', '/api/feeds/$id');

  Future<({int added, int skipped})> importOpml(String opml) async {
    final json = await _send('POST', '/api/opml', body: {'opml': opml});
    return (added: json['added'] as int, skipped: json['skipped'] as int);
  }

  // --------------------------------------------------------------- items

  Future<ItemPage> items(Selection selection,
      {required bool unreadOnly, String? cursor, int limit = 50}) async {
    final json = await _send('GET', '/api/items', query: {
      ...selection.query(unreadOnly: unreadOnly),
      'cursor': ?cursor,
      'limit': '$limit',
    });
    return ItemPage(
      [for (final item in json['items'] as List) Item.fromJson(item as Map<String, dynamic>)],
      json['nextCursor'] as String?,
      json['maxId'] as int? ?? 0,
    );
  }

  Future<Item> item(int id) async =>
      Item.fromJson(await _send('GET', '/api/items/$id') as Map<String, dynamic>);

  Future<void> updateItem(int id, {bool? read, bool? starred}) =>
      _send('PATCH', '/api/items/$id', body: {
        'isRead': ?read,
        'isStarred': ?starred,
      });

  Future<int> markAllRead(Selection selection, {int? maxId}) async {
    final json = await _send('POST', '/api/items/mark-read', body: {
      ...selection.query(unreadOnly: false),
      'maxId': ?maxId,
    });
    return json['updated'] as int;
  }

  /// Asks the server to fetch every feed now. Returns the number of new
  /// items, or null when the refresh goes on in the background.
  Future<int?> refresh() async {
    final json = await _send('POST', '/api/refresh', timeout: const Duration(seconds: 60));
    return json['done'] == true ? json['newItems'] as int? : null;
  }

  // ------------------------------------------------------------- outlook

  Future<OutlookStatus> outlookStatus() async => OutlookStatus.fromJson(
      await _send('GET', '/api/outlook/status') as Map<String, dynamic>);

  Future<String> outlookConnectUrl() async =>
      (await _send('POST', '/api/outlook/connect'))['url'] as String;

  Future<OutlookStatus> outlookDisconnect() async => OutlookStatus.fromJson(
      await _send('POST', '/api/outlook/disconnect') as Map<String, dynamic>);

  Future<OutlookStatus> outlookSetFolder(String folder) async =>
      OutlookStatus.fromJson(await _send('PUT', '/api/outlook/settings',
          body: {'folder': folder}) as Map<String, dynamic>);

  Future<(int, OutlookStatus)> outlookSync() async {
    final json = await _send('POST', '/api/outlook/sync',
        timeout: const Duration(seconds: 90)) as Map<String, dynamic>;
    return (json['added'] as int? ?? 0, OutlookStatus.fromJson(json));
  }

  // ------------------------------------------------------------ plumbing

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (baseUrl.isEmpty) throw ApiException(null, "Adresse du serveur manquante.");
    final uri = Uri.parse('$baseUrl$path')
        .replace(queryParameters: (query == null || query.isEmpty) ? null : query);
    final request = http.Request(method, uri)..headers['Accept'] = 'application/json';
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }

    final http.Response response;
    try {
      response = await http.Response.fromStream(
          await _http.send(request).timeout(timeout));
    } on TimeoutException {
      throw ApiException(null, 'Le serveur ne répond pas.');
    } catch (_) {
      throw ApiException(null, 'Impossible de joindre le serveur ($baseUrl).');
    }

    final text = utf8.decode(response.bodyBytes, allowMalformed: true);
    Object? json;
    if (text.isNotEmpty) {
      try {
        json = jsonDecode(text);
      } on FormatException {
        json = null;
      }
    }
    if (response.statusCode >= 400) {
      final message = json is Map && json['error'] is String
          ? json['error'] as String
          : 'Erreur du serveur (${response.statusCode}).';
      throw ApiException(response.statusCode, message);
    }
    if (json == null && response.statusCode != 204 && text.isNotEmpty) {
      throw ApiException(response.statusCode,
          "Réponse inattendue : est-ce bien l'adresse du serveur Veille ?");
    }
    return json;
  }
}
