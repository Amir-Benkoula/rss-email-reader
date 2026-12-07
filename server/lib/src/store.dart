import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import 'feeds/feed_parser.dart';

const kindRss = 'rss';
const kindNewsletter = 'newsletter';

class FeedRow {
  FeedRow({
    required this.id,
    required this.kind,
    required this.title,
    required this.url,
    this.siteUrl,
    this.category,
    this.etag,
    this.lastModified,
    this.lastFetchedAt,
    this.lastError,
    this.unreadCount = 0,
  });

  factory FeedRow.fromRow(Row row) => FeedRow(
        id: row['id'] as int,
        kind: row['kind'] as String,
        title: row['title'] as String,
        url: row['url'] as String,
        siteUrl: row['site_url'] as String?,
        category: row['category'] as String?,
        etag: row['etag'] as String?,
        lastModified: row['last_modified'] as String?,
        lastFetchedAt: _date(row['last_fetched_at']),
        lastError: row['last_error'] as String?,
        unreadCount: (row['unread_count'] as int?) ?? 0,
      );

  final int id;
  final String kind;
  final String title;
  final String url;
  final String? siteUrl;
  final String? category;
  final String? etag;
  final String? lastModified;
  final DateTime? lastFetchedAt;
  final String? lastError;
  final int unreadCount;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind,
        'title': title,
        'url': url,
        'siteUrl': siteUrl,
        'category': category,
        'unreadCount': unreadCount,
        'lastFetchedAt': lastFetchedAt?.toIso8601String(),
        'lastError': lastError,
      };
}

class ItemRow {
  ItemRow({
    required this.id,
    required this.feedId,
    required this.feedTitle,
    required this.kind,
    required this.title,
    this.url,
    this.author,
    this.summary,
    this.content,
    required this.publishedAt,
    required this.isRead,
    required this.isStarred,
  });

  factory ItemRow.fromRow(Row row) => ItemRow(
        id: row['id'] as int,
        feedId: row['feed_id'] as int,
        feedTitle: row['feed_title'] as String,
        kind: row['kind'] as String,
        title: row['title'] as String,
        url: row['url'] as String?,
        author: row['author'] as String?,
        summary: row['summary'] as String?,
        content: row.containsKey('content') ? row['content'] as String? : null,
        publishedAt: _date(row['published_at'])!,
        isRead: row['is_read'] == 1,
        isStarred: row['is_starred'] == 1,
      );

  final int id;
  final int feedId;
  final String feedTitle;
  final String kind;
  final String title;
  final String? url;
  final String? author;
  final String? summary;
  final String? content;
  final DateTime publishedAt;
  final bool isRead;
  final bool isStarred;

  Map<String, Object?> toJson({bool withContent = false}) => {
        'id': id,
        'feedId': feedId,
        'feedTitle': feedTitle,
        'kind': kind,
        'title': title,
        'url': url,
        'author': author,
        'summary': summary,
        if (withContent) 'content': content,
        'publishedAt': publishedAt.toIso8601String(),
        'isRead': isRead,
        'isStarred': isStarred,
      };
}

/// Which items a list or a "mark all as read" applies to.
class ItemFilter {
  const ItemFilter({
    this.kind,
    this.feedId,
    this.category,
    this.unreadOnly = false,
    this.starredOnly = false,
  });

  final String? kind;
  final int? feedId;

  /// Category name; sub-categories ("Tech / IA" for "Tech") are included.
  final String? category;
  final bool unreadOnly;
  final bool starredOnly;

  (String, List<Object?>) where() {
    final clauses = <String>['1 = 1'];
    final params = <Object?>[];
    if (kind != null) {
      clauses.add('f.kind = ?');
      params.add(kind);
    }
    if (feedId != null) {
      clauses.add('i.feed_id = ?');
      params.add(feedId);
    }
    if (category != null) {
      clauses.add("(f.category = ? OR f.category LIKE ? ESCAPE '\\')");
      params
        ..add(category)
        ..add('${category!.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')} / %');
    }
    if (unreadOnly) clauses.add('i.is_read = 0');
    if (starredOnly) clauses.add('i.is_starred = 1');
    return (clauses.join(' AND '), params);
  }
}

class ItemPage {
  ItemPage(this.items, this.nextCursor, this.maxId);
  final List<ItemRow> items;
  final String? nextCursor;

  /// Highest item id when the page was read: "mark all as read" uses it to
  /// leave alone the items that arrived in the meantime.
  final int maxId;
}

/// SQLite storage of feeds, items, sessions and settings.
class Store {
  Store._(this._db);

  factory Store.open(String path) {
    if (path != ':memory:') {
      final dir = File(path).parent;
      if (!dir.existsSync()) dir.createSync(recursive: true);
    }
    final db = path == ':memory:' ? sqlite3.openInMemory() : sqlite3.open(path);
    db.execute('PRAGMA foreign_keys = ON');
    if (path != ':memory:') db.execute('PRAGMA journal_mode = WAL');
    final store = Store._(db).._migrate();
    return store;
  }

  final Database _db;

  static const _schemaVersion = 1;

  void _migrate() {
    if (_db.userVersion >= _schemaVersion) return;
    _db.execute('''
      CREATE TABLE IF NOT EXISTS feeds (
        id INTEGER PRIMARY KEY,
        kind TEXT NOT NULL,
        title TEXT NOT NULL,
        url TEXT NOT NULL UNIQUE,
        site_url TEXT,
        category TEXT,
        etag TEXT,
        last_modified TEXT,
        last_fetched_at INTEGER,
        last_error TEXT,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS items (
        -- AUTOINCREMENT: ids never go back, "mark all read up to" relies on it.
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        feed_id INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
        guid TEXT NOT NULL,
        title TEXT NOT NULL,
        url TEXT,
        author TEXT,
        summary TEXT,
        content TEXT,
        published_at INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        is_read INTEGER NOT NULL DEFAULT 0,
        is_starred INTEGER NOT NULL DEFAULT 0,
        UNIQUE (feed_id, guid)
      );
      CREATE INDEX IF NOT EXISTS items_by_date ON items (published_at DESC, id DESC);
      CREATE INDEX IF NOT EXISTS items_by_feed ON items (feed_id, is_read);
      CREATE TABLE IF NOT EXISTS sessions (
        token_hash TEXT PRIMARY KEY,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS oauth_states (
        state TEXT PRIMARY KEY,
        verifier TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');
    _db.userVersion = _schemaVersion;
  }

  void close() => _db.close();

  T transaction<T>(T Function() action) {
    _db.execute('BEGIN');
    try {
      final result = action();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // ------------------------------------------------------------ feeds

  static const _feedColumns = '''
    f.*, (SELECT COUNT(*) FROM items i WHERE i.feed_id = f.id AND i.is_read = 0)
      AS unread_count''';

  List<FeedRow> listFeeds({String? kind}) => _db
      .select(
        'SELECT $_feedColumns FROM feeds f '
        '${kind == null ? '' : 'WHERE f.kind = ?'} '
        'ORDER BY f.kind, f.category IS NOT NULL, f.category COLLATE NOCASE, '
        'f.title COLLATE NOCASE',
        [?kind],
      )
      .map(FeedRow.fromRow)
      .toList();

  FeedRow? getFeed(int id) {
    final rows = _db.select('SELECT $_feedColumns FROM feeds f WHERE f.id = ?', [id]);
    return rows.isEmpty ? null : FeedRow.fromRow(rows.first);
  }

  FeedRow? findFeedByUrl(String url) {
    final rows =
        _db.select('SELECT $_feedColumns FROM feeds f WHERE f.url = ?', [url]);
    return rows.isEmpty ? null : FeedRow.fromRow(rows.first);
  }

  int insertFeed({
    required String kind,
    required String title,
    required String url,
    String? siteUrl,
    String? category,
  }) {
    _db.execute(
      'INSERT INTO feeds (kind, title, url, site_url, category, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [kind, title, url, siteUrl, category, _now()],
    );
    return _db.lastInsertRowId;
  }

  void updateFeed(int id, {String? title, String? category, bool clearCategory = false}) {
    if (title != null) {
      _db.execute('UPDATE feeds SET title = ? WHERE id = ?', [title, id]);
    }
    if (category != null || clearCategory) {
      _db.execute('UPDATE feeds SET category = ? WHERE id = ?', [category, id]);
    }
  }

  /// Records the outcome of a fetch. On success the cache validators are
  /// stored and the title / site URL filled in when they were unknown.
  void recordFetch(
    int id, {
    String? error,
    String? etag,
    String? lastModified,
    String? title,
    String? siteUrl,
  }) {
    if (error != null) {
      _db.execute('UPDATE feeds SET last_error = ? WHERE id = ?', [error, id]);
      return;
    }
    _db.execute(
      'UPDATE feeds SET last_error = NULL, last_fetched_at = ?, etag = ?, '
      'last_modified = ?, site_url = COALESCE(site_url, ?), '
      'title = CASE WHEN title = url AND ? IS NOT NULL THEN ? ELSE title END '
      'WHERE id = ?',
      [_now(), etag, lastModified, siteUrl, title, title, id],
    );
  }

  bool deleteFeed(int id) {
    _db.execute('DELETE FROM feeds WHERE id = ?', [id]);
    return _db.updatedRows > 0;
  }

  /// The feed holding the newsletters of one sender, created when needed.
  int newsletterFeed(String address, String? name) {
    final url = 'mailto:${address.toLowerCase()}';
    final existing = findFeedByUrl(url);
    if (existing != null) {
      if (name != null && name.isNotEmpty && existing.title == address) {
        updateFeed(existing.id, title: name);
      }
      return existing.id;
    }
    return insertFeed(
      kind: kindNewsletter,
      title: (name == null || name.isEmpty) ? address : name,
      url: url,
    );
  }

  // ------------------------------------------------------------ items

  /// Inserts the items not stored yet and returns how many were added.
  /// Items published before [readBefore] are stored as already read.
  int insertItems(int feedId, List<ParsedItem> items, {DateTime? readBefore}) {
    if (items.isEmpty) return 0;
    final now = DateTime.now().toUtc();
    var added = 0;
    transaction(() {
      final statement = _db.prepare(
        'INSERT OR IGNORE INTO items (feed_id, guid, title, url, author, '
        'summary, content, published_at, created_at, is_read) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      );
      try {
        for (final item in items) {
          var published = item.published ?? now;
          // Some feeds announce dates in the future; keep them in line.
          if (published.isAfter(now)) published = now;
          final read = readBefore != null && published.isBefore(readBefore);
          statement.execute([
            feedId,
            item.guid,
            item.title,
            item.url,
            item.author,
            item.summary,
            item.contentHtml,
            published.millisecondsSinceEpoch,
            now.millisecondsSinceEpoch,
            read ? 1 : 0,
          ]);
          added += _db.updatedRows;
        }
      } finally {
        statement.close();
      }
    });
    return added;
  }

  ItemPage listItems(ItemFilter filter, {String? cursor, int limit = 50}) {
    final (where, params) = filter.where();
    var sql = where;
    final allParams = [...params];
    final position = _decodeCursor(cursor);
    if (position != null) {
      sql += ' AND (i.published_at < ? OR (i.published_at = ? AND i.id < ?))';
      allParams.addAll([position.$1, position.$1, position.$2]);
    }
    final maxId =
        (_db.select('SELECT COALESCE(MAX(id), 0) AS m FROM items').first['m'] as int);
    final rows = _db.select(
      'SELECT i.id, i.feed_id, f.title AS feed_title, f.kind, i.title, i.url, '
      'i.author, i.summary, i.published_at, i.is_read, i.is_starred '
      'FROM items i JOIN feeds f ON f.id = i.feed_id '
      'WHERE $sql ORDER BY i.published_at DESC, i.id DESC LIMIT ?',
      [...allParams, limit + 1],
    );
    final items = rows.take(limit).map(ItemRow.fromRow).toList();
    final next = rows.length > limit
        ? '${items.last.publishedAt.millisecondsSinceEpoch}:${items.last.id}'
        : null;
    return ItemPage(items, next, maxId);
  }

  ItemRow? getItem(int id) {
    final rows = _db.select(
      'SELECT i.*, f.title AS feed_title, f.kind '
      'FROM items i JOIN feeds f ON f.id = i.feed_id WHERE i.id = ?',
      [id],
    );
    return rows.isEmpty ? null : ItemRow.fromRow(rows.first);
  }

  bool updateItem(int id, {bool? read, bool? starred}) {
    if (read == null && starred == null) return getItem(id) != null;
    final sets = [
      if (read != null) 'is_read = ${read ? 1 : 0}',
      if (starred != null) 'is_starred = ${starred ? 1 : 0}',
    ];
    _db.execute('UPDATE items SET ${sets.join(', ')} WHERE id = ?', [id]);
    return _db.updatedRows > 0;
  }

  /// Marks the items matching [filter] (and not newer than [maxId]) as read.
  int markAllRead(ItemFilter filter, {int? maxId}) {
    final (where, params) = filter.where();
    _db.execute(
      'UPDATE items SET is_read = 1 WHERE is_read = 0 AND id IN ('
      'SELECT i.id FROM items i JOIN feeds f ON f.id = i.feed_id WHERE $where'
      '${maxId == null ? '' : ' AND i.id <= ?'})',
      [...params, ?maxId],
    );
    return _db.updatedRows;
  }

  int countItems({int? feedId}) => _db.select(
        'SELECT COUNT(*) AS c FROM items${feedId == null ? '' : ' WHERE feed_id = ?'}',
        [?feedId],
      ).first['c'] as int;

  // ---------------------------------------------------------- sessions

  static const sessionLifetime = Duration(days: 180);

  String createSession() {
    final token = randomToken();
    final now = _now();
    _db.execute(
      'INSERT INTO sessions (token_hash, created_at, expires_at) VALUES (?, ?, ?)',
      [_hash(token), now, now + sessionLifetime.inMilliseconds],
    );
    _db.execute('DELETE FROM sessions WHERE expires_at < ?', [now]);
    return token;
  }

  bool isValidSession(String token) => _db.select(
        'SELECT 1 FROM sessions WHERE token_hash = ? AND expires_at > ?',
        [_hash(token), _now()],
      ).isNotEmpty;

  void deleteSession(String token) =>
      _db.execute('DELETE FROM sessions WHERE token_hash = ?', [_hash(token)]);

  // ------------------------------------------------------- oauth states

  void saveOAuthState(String state, String verifier) {
    final now = _now();
    _db.execute('DELETE FROM oauth_states WHERE created_at < ?',
        [now - const Duration(minutes: 15).inMilliseconds]);
    _db.execute(
      'INSERT INTO oauth_states (state, verifier, created_at) VALUES (?, ?, ?)',
      [state, verifier, now],
    );
  }

  /// Returns the PKCE verifier of a pending authorization, at most once.
  String? takeOAuthState(String state) {
    final rows = _db.select(
      'SELECT verifier FROM oauth_states WHERE state = ? AND created_at > ?',
      [state, _now() - const Duration(minutes: 15).inMilliseconds],
    );
    _db.execute('DELETE FROM oauth_states WHERE state = ?', [state]);
    return rows.isEmpty ? null : rows.first['verifier'] as String;
  }

  // ----------------------------------------------------------- settings

  String? getSetting(String key) {
    final rows = _db.select('SELECT value FROM settings WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void setSetting(String key, String? value) {
    if (value == null) {
      _db.execute('DELETE FROM settings WHERE key = ?', [key]);
    } else {
      _db.execute(
        'INSERT INTO settings (key, value) VALUES (?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        [key, value],
      );
    }
  }

  Map<String, Object?>? getJsonSetting(String key) {
    final value = getSetting(key);
    return value == null ? null : jsonDecode(value) as Map<String, Object?>;
  }

  void setJsonSetting(String key, Map<String, Object?>? value) =>
      setSetting(key, value == null ? null : jsonEncode(value));
}

(int, int)? _decodeCursor(String? cursor) {
  if (cursor == null) return null;
  final parts = cursor.split(':');
  if (parts.length != 2) return null;
  final published = int.tryParse(parts[0]);
  final id = int.tryParse(parts[1]);
  return (published == null || id == null) ? null : (published, id);
}

int _now() => DateTime.now().millisecondsSinceEpoch;

DateTime? _date(Object? millis) => millis == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch(millis as int, isUtc: true);

String _hash(String token) => sha256.convert(utf8.encode(token)).toString();

final _random = Random.secure();

/// URL-safe random string with [bytes] bytes of entropy.
String randomToken([int bytes = 32]) => base64Url
    .encode(List<int>.generate(bytes, (_) => _random.nextInt(256)))
    .replaceAll('=', '');
