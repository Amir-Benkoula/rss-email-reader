import 'dart:convert';

import 'package:test/test.dart';
import 'package:veille_server/veille_server.dart';

void main() {
  group('parseFeedDate', () {
    test('RFC 822 with numeric zone', () {
      expect(parseFeedDate('Mon, 02 Dec 2024 10:30:00 +0100'),
          DateTime.utc(2024, 12, 2, 9, 30));
    });
    test('RFC 822 with named zone and no seconds', () {
      expect(parseFeedDate('Tue, 3 Sep 2024 08:05 GMT'),
          DateTime.utc(2024, 9, 3, 8, 5));
      expect(parseFeedDate('Wed, 04 Sep 2024 12:00:00 EDT'),
          DateTime.utc(2024, 9, 4, 16));
    });
    test('RFC 822 without day name, two-digit year, full month', () {
      expect(parseFeedDate('5 March 24 07:00:00 +0000'),
          DateTime.utc(2024, 3, 5, 7));
    });
    test('ISO 8601 / RFC 3339', () {
      expect(parseFeedDate('2024-11-20T18:45:00+02:00'),
          DateTime.utc(2024, 11, 20, 16, 45));
      expect(parseFeedDate('2024-11-20T18:45:00.123Z'),
          DateTime.utc(2024, 11, 20, 18, 45, 0, 123));
    });
    test('garbage', () {
      expect(parseFeedDate(''), isNull);
      expect(parseFeedDate('hier soir'), isNull);
      expect(parseFeedDate(null), isNull);
    });
  });

  group('parseFeed', () {
    test('RSS 2.0 with content:encoded, dc:creator and CDATA', () {
      final feed = parseFeed('''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"
     xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>Le Blog &amp; Cie</title>
    <link>https://blog.example.com/</link>
    <atom:link href="https://blog.example.com/feed" rel="self" type="application/rss+xml"/>
    <item>
      <title>Premier article&nbsp;!</title>
      <link>https://blog.example.com/1</link>
      <guid isPermaLink="false">post-1</guid>
      <pubDate>Mon, 02 Dec 2024 10:30:00 +0100</pubDate>
      <dc:creator>Alice</dc:creator>
      <description>Un &lt;b&gt;résumé&lt;/b&gt; court.</description>
      <content:encoded><![CDATA[<p>Le <em>contenu</em> complet.</p><script>alert(1)</script>]]></content:encoded>
    </item>
    <item>
      <guid>https://blog.example.com/2</guid>
      <description>Pas de titre ici, seulement une description assez longue.</description>
    </item>
  </channel>
</rss>''', feedUrl: 'https://blog.example.com/feed');

      expect(feed.title, 'Le Blog & Cie');
      expect(feed.siteUrl, 'https://blog.example.com/');
      expect(feed.items, hasLength(2));

      final first = feed.items[0];
      expect(first.guid, 'post-1');
      expect(first.title, 'Premier article !');
      expect(first.url, 'https://blog.example.com/1');
      expect(first.author, 'Alice');
      expect(first.published, DateTime.utc(2024, 12, 2, 9, 30));
      expect(first.summary, 'Un résumé court.');
      expect(first.contentHtml, contains('<em>contenu</em>'));
      expect(first.contentHtml, isNot(contains('script')));

      final second = feed.items[1];
      expect(second.url, 'https://blog.example.com/2');
      expect(second.guid, 'https://blog.example.com/2');
      expect(second.title, startsWith('Pas de titre ici'));
      expect(second.published, isNull);
    });

    test('Atom with xhtml content, relative links and feed author', () {
      final feed = parseFeed('''<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title type="html">Journal &lt;i&gt;tech&lt;/i&gt;</title>
  <link href="https://tech.example.org/" rel="alternate"/>
  <link href="https://tech.example.org/atom.xml" rel="self"/>
  <author><name>Bob</name></author>
  <entry>
    <id>tag:tech.example.org,2024:1</id>
    <title>Hello</title>
    <link href="/posts/hello" rel="alternate" type="text/html"/>
    <updated>2024-11-20T18:45:00Z</updated>
    <published>2024-11-19T08:00:00Z</published>
    <summary>Résumé simple</summary>
    <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Du <strong>XHTML</strong></p></div></content>
  </entry>
</feed>''', feedUrl: 'https://tech.example.org/atom.xml');

      expect(feed.title, 'Journal tech');
      expect(feed.siteUrl, 'https://tech.example.org/');
      final entry = feed.items.single;
      expect(entry.guid, 'tag:tech.example.org,2024:1');
      expect(entry.url, 'https://tech.example.org/posts/hello');
      expect(entry.author, 'Bob');
      expect(entry.published, DateTime.utc(2024, 11, 19, 8));
      expect(entry.contentHtml, contains('<strong>XHTML</strong>'));
      expect(entry.summary, 'Résumé simple');
    });

    test('YouTube-style Atom with media:group', () {
      final feed = parseFeed('''<feed xmlns="http://www.w3.org/2005/Atom"
  xmlns:media="http://search.yahoo.com/mrss/" xmlns:yt="http://www.youtube.com/xml/schemas/2015">
  <title>Chaîne</title>
  <entry>
    <id>yt:video:abc</id>
    <title>Une vidéo</title>
    <link rel="alternate" href="https://www.youtube.com/watch?v=abc"/>
    <published>2024-10-01T10:00:00+00:00</published>
    <media:group>
      <media:thumbnail url="https://i.ytimg.com/vi/abc/hqdefault.jpg" width="480" height="360"/>
      <media:description>Description de la vidéo</media:description>
    </media:group>
  </entry>
</feed>''');
      final entry = feed.items.single;
      expect(entry.contentHtml, contains('hqdefault.jpg'));
      expect(entry.contentHtml, contains('Description de la vidéo'));
      expect(entry.summary, 'Description de la vidéo');
    });

    test('RSS 1.0 (RDF)', () {
      final feed = parseFeed('''<?xml version="1.0"?>
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
  xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel rdf:about="https://rdf.example.net/">
    <title>RDF</title><link>https://rdf.example.net/</link>
  </channel>
  <item rdf:about="https://rdf.example.net/a">
    <title>Article A</title>
    <link>https://rdf.example.net/a</link>
    <dc:date>2024-01-05T12:00:00Z</dc:date>
  </item>
</rdf:RDF>''');
      expect(feed.title, 'RDF');
      expect(feed.items.single.url, 'https://rdf.example.net/a');
      expect(feed.items.single.published, DateTime.utc(2024, 1, 5, 12));
    });

    test('tolerates HTML entities and leading whitespace', () {
      final feed = parseFeed('''
  <?xml version="1.0"?><rss version="2.0"><channel><title>Caf&eacute; &mdash; news</title>
  <item><title>A &hellip;</title><link>https://x.example/a</link></item></channel></rss>''');
      expect(feed.title, 'Café — news');
      expect(feed.items.single.title, 'A …');
    });

    test('rejects documents that are not feeds', () {
      expect(() => parseFeed('<html><body>Hi</body></html>'),
          throwsA(isA<FeedFormatException>()));
      expect(() => parseFeed('not xml at all <'),
          throwsA(isA<FeedFormatException>()));
      expect(() => parseFeed(''), throwsA(isA<FeedFormatException>()));
    });
  });

  group('OPML', () {
    const opml = '''<?xml version="1.0" encoding="UTF-8"?>
<opml version="2.0">
  <head><title>Mes abonnements</title></head>
  <body>
    <outline text="Sans dossier" type="rss" xmlUrl="https://a.example/feed" htmlUrl="https://a.example/"/>
    <outline text="Tech" title="Tech">
      <outline text="B" type="rss" xmlUrl="https://b.example/rss"/>
      <outline text="IA">
        <outline title="C" type="rss" xmlurl="https://c.example/atom"/>
      </outline>
    </outline>
    <outline text="Doublon" type="rss" xmlUrl="https://b.example/rss"/>
  </body>
</opml>''';

    test('keeps folders as categories and skips duplicates', () {
      final feeds = parseOpml(opml);
      expect(feeds.map((f) => f.url),
          ['https://a.example/feed', 'https://b.example/rss', 'https://c.example/atom']);
      expect(feeds.map((f) => f.category), [null, 'Tech', 'Tech / IA']);
      expect(feeds.map((f) => f.title), ['Sans dossier', 'B', 'C']);
      expect(feeds.first.siteUrl, 'https://a.example/');
    });

    test('round trip', () {
      final again = parseOpml(buildOpml(parseOpml(opml)));
      expect(again.map((f) => '${f.category}|${f.url}|${f.title}').toSet(), {
        'null|https://a.example/feed|Sans dossier',
        'Tech|https://b.example/rss|B',
        'Tech / IA|https://c.example/atom|C',
      });
    });

    test('rejects other documents', () {
      expect(() => parseOpml('<rss/>'), throwsA(isA<FeedFormatException>()));
    });
  });

  group('HTML helpers', () {
    test('htmlToText separates blocks and drops invisible padding', () {
      expect(htmlToText('<p>Un</p><p>deux&nbsp;trois</p>͏‌ <br>quatre'),
          'Un deux trois quatre');
    });

    test('sanitizeHtml removes scripts, handlers, hidden blocks and pixels', () {
      final html = sanitizeHtml('''<html><head><style>p{}</style></head><body>
<div style="display: none">preheader</div>
<p onclick="evil()">Texte <a href="javascript:alert(1)">lien</a></p>
<img src="https://t.example/open.gif" width="1" height="1">
<img src="https://cdn.example/photo.jpg" width="600">
<iframe src="https://x"></iframe><script>x()</script>
</body></html>''');
      expect(html, isNot(contains('preheader')));
      expect(html, isNot(contains('onclick')));
      expect(html, isNot(contains('javascript:')));
      expect(html, isNot(contains('open.gif')));
      expect(html, contains('photo.jpg'));
      expect(html, isNot(contains('iframe')));
      expect(html, isNot(contains('script')));
      expect(html, contains('Texte'));
    });

    test('truncateText cuts on a word boundary', () {
      expect(truncateText('un deux trois quatre', 12), 'un deux…');
      expect(truncateText('court', 12), 'court');
    });
  });

  group('decodeBody', () {
    test('uses the XML prolog when the header has no charset', () {
      final bytes = latin1.encode('<?xml version="1.0" encoding="ISO-8859-1"?><a>é</a>');
      expect(decodeBody(bytes, 'application/xml'), contains('<a>é</a>'));
    });
    test('windows-1252 punctuation', () {
      expect(decodeBody([0x93, 0x41, 0x94, 0x80], 'text/xml; charset=windows-1252'),
          '“A”€');
    });
    test('defaults to UTF-8 and strips the BOM', () {
      expect(decodeBody([0xEF, 0xBB, 0xBF, ...utf8.encode('<a>é</a>')], ''), '<a>é</a>');
    });
  });

  test('discoverFeeds finds advertised feeds', () {
    final urls = discoverFeeds('''<html><head>
<link rel="alternate" type="application/rss+xml" href="/feed.xml">
<link rel="alternate" type="application/atom+xml" href="https://other.example/atom">
<link rel="stylesheet" href="/s.css">
</head></html>''', 'https://site.example/blog/');
    expect(urls, ['https://site.example/feed.xml', 'https://other.example/atom']);
  });
}
