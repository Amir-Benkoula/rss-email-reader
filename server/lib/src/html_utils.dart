import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

const _blockTags = {
  'address', 'article', 'aside', 'blockquote', 'br', 'dd', 'div', 'dl', //
  'dt', 'figcaption', 'figure', 'footer', 'h1', 'h2', 'h3', 'h4', 'h5',
  'h6', 'header', 'hr', 'li', 'main', 'nav', 'ol', 'p', 'pre', 'section',
  'table', 'td', 'th', 'tr', 'ul',
};

const _skippedTextTags = {'script', 'style', 'noscript', 'head', 'title'};

const _removedTags = {
  'script', 'noscript', 'style', 'iframe', 'object', 'embed', 'form', //
  'input', 'button', 'select', 'textarea', 'frame', 'frameset', 'applet',
  'base', 'meta', 'link', 'title',
};

// Invisible characters newsletters use to pad their preview text.
final _invisible = RegExp(
    r'[\u00ad\u034f\u061c\u115f\u1160\u17b4\u17b5'
    r'\u180e\u200b-\u200f\u202a-\u202e\u2060-\u2064\u3164\ufeff\uffa0]');
final _spaces = RegExp(r'\s+');

/// Collapses whitespace and removes invisible padding characters.
String normalizeText(String text) =>
    text.replaceAll(_invisible, '').replaceAll(_spaces, ' ').trim();

/// Converts an HTML fragment to plain text (block elements become spaces).
String htmlToText(String input) {
  if (!input.contains('<') && !input.contains('&')) return normalizeText(input);
  final buffer = StringBuffer();
  void walk(Node node) {
    if (node is Text) {
      buffer.write(node.data);
    } else if (node is Element) {
      final tag = node.localName;
      if (_skippedTextTags.contains(tag)) return;
      final block = _blockTags.contains(tag);
      if (block) buffer.write(' ');
      node.nodes.forEach(walk);
      if (block) buffer.write(' ');
    } else {
      node.nodes.forEach(walk);
    }
  }

  walk(html_parser.parseFragment(input));
  return normalizeText(buffer.toString());
}

/// Truncates [text] to at most [max] characters, on a word boundary.
String truncateText(String text, [int max = 300]) {
  if (text.length <= max) return text;
  var cut = text.lastIndexOf(' ', max - 1);
  if (cut < max ~/ 2) cut = max - 1;
  return '${text.substring(0, cut).trimRight()}…';
}

String escapeHtml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// Turns plain text (a text-only email for instance) into simple HTML.
String plainTextToHtml(String text) {
  final paragraphs = text.replaceAll('\r\n', '\n').split(RegExp(r'\n\s*\n'));
  return paragraphs
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .map((p) => '<p>${escapeHtml(p).replaceAll('\n', '<br>')}</p>')
      .join('\n');
}

/// Removes active content, hidden blocks and tracking pixels from an HTML
/// document or fragment, and returns the content of its body.
String sanitizeHtml(String input) {
  final document = html_parser.parse(input);
  final body = document.body;
  if (body == null) return '';

  // Elements inside a removed subtree are still visited; that is harmless.
  for (final element in body.querySelectorAll('*')) {
    final tag = element.localName;
    if (_removedTags.contains(tag) || _isHidden(element)) {
      element.remove();
      continue;
    }
    if (tag == 'img' && _isTrackingPixel(element)) {
      element.remove();
      continue;
    }
    element.attributes.removeWhere((key, value) {
      final name = key.toString().toLowerCase();
      if (name.startsWith('on')) return true;
      final v = value.trim().toLowerCase();
      return v.startsWith('javascript:') || v.startsWith('vbscript:');
    });
  }
  return body.innerHtml.trim();
}

String _style(Element element) =>
    (element.attributes['style'] ?? '').toLowerCase().replaceAll(' ', '');

bool _isHidden(Element element) {
  final style = _style(element);
  return style.contains('display:none') || style.contains('mso-hide:all');
}

bool _isTrackingPixel(Element img) {
  bool tiny(String? value) {
    if (value == null) return false;
    final number = double.tryParse(value.replaceAll('px', '').trim());
    return number != null && number <= 2;
  }

  if (tiny(img.attributes['width']) && tiny(img.attributes['height'])) {
    return true;
  }
  final style = _style(img);
  final width = RegExp(r'(?:^|;)width:(\d+(?:\.\d+)?)px').firstMatch(style);
  final height = RegExp(r'(?:^|;)height:(\d+(?:\.\d+)?)px').firstMatch(style);
  return width != null &&
      height != null &&
      double.parse(width.group(1)!) <= 2 &&
      double.parse(height.group(1)!) <= 2;
}
