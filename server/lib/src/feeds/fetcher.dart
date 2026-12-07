import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import 'feed_parser.dart';

const userAgent = 'Veille/0.1 (lecteur RSS personnel)';
const _maxBytes = 15 * 1024 * 1024;

class FetchException implements Exception {
  FetchException(this.message);
  final String message;
  @override
  String toString() => message;
}

sealed class FetchResult {}

class NotModified extends FetchResult {}

class Fetched extends FetchResult {
  Fetched({
    required this.body,
    required this.contentType,
    this.etag,
    this.lastModified,
  });
  final String body;
  final String contentType;
  final String? etag;
  final String? lastModified;

  bool get looksLikeHtml {
    if (contentType.contains('html') && !contentType.contains('xml')) {
      return true;
    }
    final start = body.trimLeft().toLowerCase();
    return start.startsWith('<!doctype html') || start.startsWith('<html');
  }
}

/// Downloads feeds, with conditional requests and charset detection.
class FeedFetcher {
  FeedFetcher(this._client, {this.timeout = const Duration(seconds: 25)});

  final http.Client _client;
  final Duration timeout;

  Future<FetchResult> fetch(String url,
      {String? etag, String? lastModified}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw FetchException('Adresse invalide : $url');
    }
    final request = http.Request('GET', uri)
      ..headers.addAll({
        'User-Agent': userAgent,
        'Accept': 'application/rss+xml, application/atom+xml, '
            'application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5',
        'If-None-Match': ?etag,
        'If-Modified-Since': ?lastModified,
      });

    final http.StreamedResponse response;
    final List<int> bytes;
    try {
      response = await _client.send(request).timeout(timeout);
      if (response.statusCode == 304) return NotModified();
      bytes = await _readLimited(response.stream).timeout(timeout);
    } on TimeoutException {
      throw FetchException('Le serveur ne répond pas (délai dépassé).');
    } on FetchException {
      rethrow;
    } catch (e) {
      throw FetchException('Connexion impossible : $e');
    }

    if (response.statusCode >= 400) {
      throw FetchException('Erreur HTTP ${response.statusCode}.');
    }
    final contentType = response.headers['content-type'] ?? '';
    return Fetched(
      body: decodeBody(bytes, contentType),
      contentType: contentType.toLowerCase(),
      etag: response.headers['etag'],
      lastModified: response.headers['last-modified'],
    );
  }

  /// Fetches [url] and parses it as a feed. When [url] is a web page, the
  /// feed it advertises (`<link rel="alternate">`) is used instead.
  Future<({String url, ParsedFeed feed, Fetched response})> fetchFeed(
      String url) async {
    final fetched = _expectBody(await fetch(url));
    try {
      return (url: url, feed: parseFeed(fetched.body, feedUrl: url), response: fetched);
    } on FeedFormatException {
      if (!fetched.looksLikeHtml) rethrow;
      final discovered = discoverFeeds(fetched.body, url);
      if (discovered.isEmpty) {
        throw FeedFormatException(
            "Aucun flux RSS ou Atom n'a été trouvé à cette adresse.");
      }
      final feedUrl = discovered.first;
      final feedResponse = _expectBody(await fetch(feedUrl));
      return (
        url: feedUrl,
        feed: parseFeed(feedResponse.body, feedUrl: feedUrl),
        response: feedResponse,
      );
    }
  }

  Fetched _expectBody(FetchResult result) => switch (result) {
        Fetched() => result,
        NotModified() => throw FetchException('Réponse inattendue (304).'),
      };

  Future<List<int>> _readLimited(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
      if (builder.length > _maxBytes) {
        throw FetchException('Document trop volumineux.');
      }
    }
    return builder.takeBytes();
  }
}

/// Finds the feeds advertised by an HTML page.
List<String> discoverFeeds(String html, String pageUrl) {
  final base = Uri.parse(pageUrl);
  final document = html_parser.parse(html);
  final urls = <String>[];
  for (final link in document.querySelectorAll('link')) {
    final rel = (link.attributes['rel'] ?? '').toLowerCase().split(' ');
    final type = (link.attributes['type'] ?? '').toLowerCase();
    final href = link.attributes['href'];
    if (href == null || !rel.contains('alternate')) continue;
    if (type.contains('rss') || type.contains('atom') || type == 'application/feed+json') {
      if (type.contains('json')) continue; // JSON Feed is not supported
      final resolved = base.resolve(href.trim()).toString();
      if (!urls.contains(resolved)) urls.add(resolved);
    }
  }
  return urls;
}

/// Decodes a response body using the charset of the Content-Type header,
/// or else the one declared in the XML prolog, or else UTF-8.
String decodeBody(List<int> bytes, String contentType) {
  var charset = RegExp(r'charset\s*=\s*"?([\w.:-]+)', caseSensitive: false)
      .firstMatch(contentType)
      ?.group(1);
  if (charset == null) {
    final head = latin1.decode(bytes.take(300).toList(), allowInvalid: true);
    charset = RegExp(r'''<\?xml[^>]*encoding\s*=\s*["']([\w.:-]+)''',
            caseSensitive: false)
        .firstMatch(head)
        ?.group(1);
  }
  switch (charset?.toLowerCase()) {
    case 'windows-1252' || 'cp1252':
      return _decodeWindows1252(bytes);
    case 'iso-8859-1' || 'latin1' || 'latin-1' || 'iso-8859-15':
      return latin1.decode(bytes, allowInvalid: true);
    case 'us-ascii' || 'ascii':
      return ascii.decode(bytes, allowInvalid: true);
    default:
      var text = utf8.decode(bytes, allowMalformed: true);
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      return text;
  }
}

// Characters 0x80-0x9F of windows-1252 (the rest matches latin-1).
const _cp1252 = [
  0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, //
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
  0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
];

String _decodeWindows1252(List<int> bytes) => String.fromCharCodes(
    bytes.map((b) => b >= 0x80 && b <= 0x9F ? _cp1252[b - 0x80] : b));
