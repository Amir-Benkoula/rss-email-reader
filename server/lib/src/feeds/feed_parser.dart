import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:xml/xml.dart';

import '../html_utils.dart';
import 'dates.dart';

const _nsAtom = 'http://www.w3.org/2005/Atom';
const _nsContent = 'http://purl.org/rss/1.0/modules/content/';
const _nsDc = 'http://purl.org/dc/elements/1.1/';
const _nsRss1 = 'http://purl.org/rss/1.0/';
const _nsRdf = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
const _nsMedia = 'http://search.yahoo.com/mrss/';

const _rssNs = {null, _nsRss1};
const _atomNs = {null, _nsAtom};

/// Maximum number of entries kept from a single document.
const maxItemsPerFeed = 200;

class FeedFormatException implements Exception {
  FeedFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ParsedFeed {
  ParsedFeed({this.title, this.siteUrl, required this.items});
  final String? title;
  final String? siteUrl;
  final List<ParsedItem> items;
}

class ParsedItem {
  ParsedItem({
    required this.guid,
    required this.title,
    this.url,
    this.author,
    this.contentHtml,
    this.summary,
    this.published,
  });

  final String guid;
  final String title;
  final String? url;
  final String? author;
  final String? contentHtml;

  /// Plain-text excerpt shown in lists.
  final String? summary;
  final DateTime? published;
}

/// Parses an RSS 2.0, RSS 1.0 (RDF) or Atom document. Relative links are
/// resolved against [feedUrl].
ParsedFeed parseFeed(String text, {String? feedUrl}) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(
      text.trimLeft(),
      entityMapping: const XmlDefaultEntityMapping.html5(),
    );
  } on XmlException catch (e) {
    throw FeedFormatException('Document XML invalide (${e.message}).');
  } on StateError {
    throw FeedFormatException('Document vide.');
  }

  final XmlElement root;
  try {
    root = document.rootElement;
  } on StateError {
    throw FeedFormatException('Document vide.');
  }
  final base = feedUrl == null ? null : Uri.tryParse(feedUrl);

  switch (root.localName) {
    case 'rss':
      final channel = _child(root, 'channel', _rssNs);
      if (channel == null) throw FeedFormatException('Flux RSS sans <channel>.');
      return _parseRss(channel, channel.childElements, base);
    case 'RDF':
      final channel = _child(root, 'channel', _rssNs);
      return _parseRss(channel, root.childElements, base);
    case 'feed':
      return _parseAtom(root, base);
    default:
      throw FeedFormatException(
          "Ce document n'est pas un flux RSS ou Atom (<${root.localName}>).");
  }
}

// ---------------------------------------------------------------- RSS

ParsedFeed _parseRss(
    XmlElement? channel, Iterable<XmlElement> itemParent, Uri? base) {
  final items = itemParent
      .where((e) => e.localName == 'item' && _rssNs.contains(e.namespaceUri))
      .take(maxItemsPerFeed)
      .map((e) => _parseRssItem(e, base))
      .toList();
  return ParsedFeed(
    title: _plainTitle(_text(_child(channel, 'title', _rssNs))),
    siteUrl: _resolve(base, _text(_child(channel, 'link', _rssNs))),
    items: items,
  );
}

ParsedItem _parseRssItem(XmlElement item, Uri? base) {
  final guidElement = _child(item, 'guid', _rssNs);
  final guid = _text(guidElement);
  final guidIsLink =
      guidElement?.getAttribute('isPermaLink')?.toLowerCase() != 'false';

  var link = _text(_child(item, 'link', _rssNs));
  if (link == null && guid != null && guidIsLink && guid.startsWith('http')) {
    link = guid;
  }
  link ??= item.getAttribute('about', namespaceUri: _nsRdf);
  link = _resolve(base, link);

  final description = _html(_child(item, 'description', _rssNs));
  final encoded = _html(_child(item, 'encoded', {_nsContent}));
  var content = encoded ?? description;
  content = _withThumbnail(content, _thumbnail(item, base));

  final published = parseFeedDate(_text(_child(item, 'pubDate', _rssNs))) ??
      parseFeedDate(_text(_child(item, 'date', {_nsDc})));

  return _buildItem(
    guid: guid,
    rawTitle: _plainTitle(_text(_child(item, 'title', _rssNs))),
    url: link,
    author: _text(_child(item, 'creator', {_nsDc})) ??
        _text(_child(item, 'author', _rssNs)),
    content: content,
    summarySource: description ?? encoded,
    published: published,
  );
}

// --------------------------------------------------------------- Atom

ParsedFeed _parseAtom(XmlElement feed, Uri? base) {
  final feedAuthor = _atomAuthor(feed);
  final items = _children(feed, 'entry', _atomNs)
      .take(maxItemsPerFeed)
      .map((e) => _parseAtomEntry(e, base, feedAuthor))
      .toList();
  return ParsedFeed(
    title: _atomTitle(_child(feed, 'title', _atomNs)),
    siteUrl: _atomLink(feed, base),
    items: items,
  );
}

ParsedItem _parseAtomEntry(XmlElement entry, Uri? base, String? feedAuthor) {
  final summary = _atomHtml(_child(entry, 'summary', _atomNs));
  var content = _atomHtml(_child(entry, 'content', _atomNs)) ?? summary;

  // YouTube and other media feeds keep the description in <media:group>.
  final group = _child(entry, 'group', {_nsMedia});
  final mediaDescription = _text(_child(group, 'description', {_nsMedia}));
  if (content == null && mediaDescription != null) {
    content = plainTextToHtml(mediaDescription);
  }
  content = _withThumbnail(
      content, _thumbnail(entry, base) ?? _thumbnail(group, base));

  return _buildItem(
    guid: _text(_child(entry, 'id', _atomNs)),
    rawTitle: _atomTitle(_child(entry, 'title', _atomNs)),
    url: _atomLink(entry, base),
    author: _atomAuthor(entry) ?? feedAuthor,
    content: content,
    summarySource: summary ??
        content ??
        (mediaDescription == null ? null : plainTextToHtml(mediaDescription)),
    published: parseFeedDate(_text(_child(entry, 'published', _atomNs))) ??
        parseFeedDate(_text(_child(entry, 'updated', _atomNs))) ??
        parseFeedDate(_text(_child(entry, 'date', {_nsDc}))),
  );
}

String? _atomLink(XmlElement element, Uri? base) {
  String? fallback;
  for (final link in _children(element, 'link', _atomNs)) {
    final href = link.getAttribute('href');
    if (href == null || href.trim().isEmpty) continue;
    final rel = link.getAttribute('rel') ?? 'alternate';
    if (rel != 'alternate') continue;
    final type = link.getAttribute('type');
    if (type == null || type.contains('html')) return _resolve(base, href);
    fallback ??= href;
  }
  return _resolve(base, fallback);
}

String? _atomAuthor(XmlElement element) {
  final names = _children(element, 'author', _atomNs)
      .map((a) => _text(_child(a, 'name', _atomNs)))
      .nonNulls
      .toList();
  return names.isEmpty ? null : names.join(', ');
}

String? _atomTitle(XmlElement? element) {
  if (element == null) return null;
  final type = element.getAttribute('type') ?? 'text';
  if (type == 'html' || type == 'xhtml') {
    return _nullIfEmpty(htmlToText(_atomHtml(element) ?? ''));
  }
  return _nullIfEmpty(normalizeText(element.innerText));
}

String? _atomHtml(XmlElement? element) {
  if (element == null) return null;
  final type = (element.getAttribute('type') ?? 'text').toLowerCase();
  if (type == 'xhtml') {
    final div = element.childElements.firstOrNull;
    final nodes = div != null && div.localName == 'div'
        ? div.children
        : element.children;
    return _nullIfEmpty(nodes.map((n) => n.toXmlString()).join().trim());
  }
  final text = element.innerText.trim();
  if (text.isEmpty) return null;
  if (type == 'text' || type == 'text/plain') {
    // Plenty of feeds declare "text" but send HTML anyway.
    return RegExp(r'<[a-zA-Z][^>]*>').hasMatch(text)
        ? text
        : plainTextToHtml(text);
  }
  return text;
}

// ------------------------------------------------------------- shared

ParsedItem _buildItem({
  required String? guid,
  required String? rawTitle,
  required String? url,
  required String? author,
  required String? content,
  required String? summarySource,
  required DateTime? published,
}) {
  final summaryText = summarySource == null ? '' : htmlToText(summarySource);
  final title = rawTitle ??
      (summaryText.isNotEmpty ? truncateText(summaryText, 90) : '(sans titre)');
  final id = guid ??
      url ??
      sha1
          .convert(utf8.encode(
              '$title|${published?.toIso8601String()}|${summaryText.length > 200 ? summaryText.substring(0, 200) : summaryText}'))
          .toString();
  return ParsedItem(
    guid: id,
    title: title,
    url: url,
    author: author == null ? null : _nullIfEmpty(normalizeText(author)),
    contentHtml: content == null ? null : sanitizeHtml(content),
    summary: summaryText.isEmpty ? null : truncateText(summaryText),
    published: published,
  );
}

final _inlineTag = RegExp(
    r'</?(?:a|b|i|em|strong|span|br|sup|sub|code|small|mark|q|s|u)\b[^>]*>',
    caseSensitive: false);

/// RSS titles are plain text, but many feeds put (sometimes double-escaped)
/// HTML in them.
String? _plainTitle(String? title) {
  if (title == null) return null;
  final cleaned = (title.contains('&') || _inlineTag.hasMatch(title))
      ? htmlToText(title)
      : normalizeText(title);
  return _nullIfEmpty(cleaned);
}

String? _thumbnail(XmlElement? element, Uri? base) {
  if (element == null) return null;
  final thumb = _child(element, 'thumbnail', {_nsMedia})?.getAttribute('url');
  if (thumb != null) return _resolve(base, thumb);
  for (final media in _children(element, 'content', {_nsMedia})) {
    final type = media.getAttribute('type') ?? '';
    if (media.getAttribute('medium') == 'image' || type.startsWith('image/')) {
      return _resolve(base, media.getAttribute('url'));
    }
  }
  for (final enclosure in _children(element, 'enclosure', _rssNs)) {
    if ((enclosure.getAttribute('type') ?? '').startsWith('image/')) {
      return _resolve(base, enclosure.getAttribute('url'));
    }
  }
  return null;
}

String? _withThumbnail(String? content, String? thumbnail) {
  if (thumbnail == null) return content;
  if (content != null && content.contains('<img')) return content;
  final image = '<p><img src="${escapeHtml(thumbnail)}" alt=""></p>';
  return content == null ? image : '$image\n$content';
}

/// Inner HTML of an RSS element: its text, or its markup when a feed embeds
/// unescaped XHTML.
String? _html(XmlElement? element) {
  if (element == null) return null;
  final value = element.childElements.isNotEmpty
      ? element.children.map((n) => n.toXmlString()).join()
      : element.innerText;
  return _nullIfEmpty(value.trim());
}

Iterable<XmlElement> _children(
        XmlElement? parent, String localName, Set<String?> namespaces) =>
    parent == null
        ? const []
        : parent.childElements.where((e) =>
            e.localName == localName && namespaces.contains(e.namespaceUri));

XmlElement? _child(
        XmlElement? parent, String localName, Set<String?> namespaces) =>
    _children(parent, localName, namespaces).firstOrNull;

String? _text(XmlElement? element) =>
    element == null ? null : _nullIfEmpty(element.innerText.trim());

String? _nullIfEmpty(String? value) =>
    (value == null || value.isEmpty) ? null : value;

String? _resolve(Uri? base, String? href) {
  if (href == null) return null;
  final trimmed = href.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;
  if (uri.hasScheme || base == null) return uri.toString();
  return base.resolveUri(uri).toString();
}
