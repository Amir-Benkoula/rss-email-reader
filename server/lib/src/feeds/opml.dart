import 'package:xml/xml.dart';

import 'feed_parser.dart' show FeedFormatException;

class OpmlFeed {
  OpmlFeed({required this.url, this.title, this.siteUrl, this.category});
  final String url;
  final String? title;
  final String? siteUrl;

  /// Folder path in the OPML file ("Tech / IA"), or null at the top level.
  final String? category;
}

/// Extracts the feeds of an OPML document, keeping its folders as categories.
List<OpmlFeed> parseOpml(String text) {
  final XmlElement root;
  try {
    root = XmlDocument.parse(
      text.trimLeft(),
      entityMapping: const XmlDefaultEntityMapping.html5(),
    ).rootElement;
  } on XmlException catch (e) {
    throw FeedFormatException('Fichier OPML invalide (${e.message}).');
  } on StateError {
    throw FeedFormatException('Fichier OPML vide.');
  }
  if (root.localName.toLowerCase() != 'opml') {
    throw FeedFormatException("Ce fichier n'est pas un fichier OPML.");
  }
  final body = root.childElements
      .where((e) => e.localName.toLowerCase() == 'body')
      .firstOrNull;
  if (body == null) return [];

  final feeds = <OpmlFeed>[];
  final seen = <String>{};

  void walk(XmlElement element, List<String> path) {
    for (final outline in element.childElements
        .where((e) => e.localName.toLowerCase() == 'outline')) {
      final title = _attr(outline, 'title') ?? _attr(outline, 'text');
      final url = _attr(outline, 'xmlUrl');
      if (url != null) {
        if (seen.add(url)) {
          feeds.add(OpmlFeed(
            url: url,
            title: title,
            siteUrl: _attr(outline, 'htmlUrl'),
            category: path.isEmpty ? null : path.join(' / '),
          ));
        }
        continue;
      }
      walk(outline, title == null ? path : [...path, title]);
    }
  }

  walk(body, const []);
  return feeds;
}

/// Builds an OPML document from feeds (folders come from their category).
String buildOpml(List<OpmlFeed> feeds, {String title = 'Veille'}) {
  final byCategory = <String?, List<OpmlFeed>>{};
  for (final feed in feeds) {
    byCategory.putIfAbsent(feed.category, () => []).add(feed);
  }

  void outline(XmlBuilder builder, OpmlFeed feed) {
    builder.element('outline', attributes: {
      'type': 'rss',
      'text': feed.title ?? feed.url,
      'title': feed.title ?? feed.url,
      'xmlUrl': feed.url,
      if (feed.siteUrl != null) 'htmlUrl': feed.siteUrl!,
    });
  }

  final builder = XmlBuilder()..declaration(encoding: 'UTF-8');
  builder.element('opml', attributes: {'version': '2.0'}, nest: () {
    builder.element('head', nest: () {
      builder.element('title', nest: title);
      builder.element('dateCreated',
          nest: DateTime.now().toUtc().toIso8601String());
    });
    builder.element('body', nest: () {
      for (final feed in byCategory[null] ?? const <OpmlFeed>[]) {
        outline(builder, feed);
      }
      final categories = byCategory.keys.nonNulls.toList()..sort();
      for (final category in categories) {
        builder.element('outline',
            attributes: {'text': category, 'title': category}, nest: () {
          for (final feed in byCategory[category]!) {
            outline(builder, feed);
          }
        });
      }
    });
  });
  return builder.buildDocument().toXmlString(pretty: true);
}

String? _attr(XmlElement element, String name) {
  final lower = name.toLowerCase();
  for (final attribute in element.attributes) {
    if (attribute.localName.toLowerCase() == lower) {
      final value = attribute.value.trim();
      return value.isEmpty ? null : value;
    }
  }
  return null;
}
