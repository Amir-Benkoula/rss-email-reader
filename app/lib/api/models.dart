/// Data exchanged with the Veille server.
library;

DateTime? _date(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toLocal() : null;

class Feed {
  const Feed({
    required this.id,
    required this.kind,
    required this.title,
    required this.url,
    this.siteUrl,
    this.category,
    this.unreadCount = 0,
    this.lastFetchedAt,
    this.lastError,
  });

  factory Feed.fromJson(Map<String, dynamic> json) => Feed(
        id: json['id'] as int,
        kind: json['kind'] as String,
        title: json['title'] as String,
        url: json['url'] as String,
        siteUrl: json['siteUrl'] as String?,
        category: json['category'] as String?,
        unreadCount: (json['unreadCount'] as int?) ?? 0,
        lastFetchedAt: _date(json['lastFetchedAt']),
        lastError: json['lastError'] as String?,
      );

  final int id;
  final String kind;
  final String title;
  final String url;
  final String? siteUrl;
  final String? category;
  final int unreadCount;
  final DateTime? lastFetchedAt;
  final String? lastError;

  bool get isNewsletter => kind == 'newsletter';

  /// Sender address of a newsletter source.
  String? get senderAddress =>
      url.startsWith('mailto:') ? url.substring('mailto:'.length) : null;

  Feed withUnread(int count) => Feed(
        id: id,
        kind: kind,
        title: title,
        url: url,
        siteUrl: siteUrl,
        category: category,
        unreadCount: count < 0 ? 0 : count,
        lastFetchedAt: lastFetchedAt,
        lastError: lastError,
      );
}

class Item {
  const Item({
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

  factory Item.fromJson(Map<String, dynamic> json) => Item(
        id: json['id'] as int,
        feedId: json['feedId'] as int,
        feedTitle: json['feedTitle'] as String,
        kind: json['kind'] as String,
        title: json['title'] as String,
        url: json['url'] as String?,
        author: json['author'] as String?,
        summary: json['summary'] as String?,
        content: json['content'] as String?,
        publishedAt: _date(json['publishedAt']) ?? DateTime.now(),
        isRead: json['isRead'] as bool? ?? false,
        isStarred: json['isStarred'] as bool? ?? false,
      );

  final int id;
  final int feedId;
  final String feedTitle;
  final String kind;
  final String title;
  final String? url;
  final String? author;
  final String? summary;

  /// HTML content; only present when the item was fetched on its own.
  final String? content;
  final DateTime publishedAt;
  final bool isRead;
  final bool isStarred;

  bool get isNewsletter => kind == 'newsletter';

  Item copyWith({bool? isRead, bool? isStarred}) => Item(
        id: id,
        feedId: feedId,
        feedTitle: feedTitle,
        kind: kind,
        title: title,
        url: url,
        author: author,
        summary: summary,
        content: content,
        publishedAt: publishedAt,
        isRead: isRead ?? this.isRead,
        isStarred: isStarred ?? this.isStarred,
      );
}

class ItemPage {
  const ItemPage(this.items, this.nextCursor, this.maxId);
  final List<Item> items;
  final String? nextCursor;
  final int maxId;
}

class OutlookStatus {
  const OutlookStatus({
    required this.configured,
    required this.connected,
    this.account,
    this.folder = 'Newsletters',
    this.lastSyncAt,
    this.lastError,
    this.syncing = false,
    this.redirectUri,
  });

  factory OutlookStatus.fromJson(Map<String, dynamic> json) => OutlookStatus(
        configured: json['configured'] as bool? ?? false,
        connected: json['connected'] as bool? ?? false,
        account: json['account'] as String?,
        folder: json['folder'] as String? ?? 'Newsletters',
        lastSyncAt: _date(json['lastSyncAt']),
        lastError: json['lastError'] as String?,
        syncing: json['syncing'] as bool? ?? false,
        redirectUri: json['redirectUri'] as String?,
      );

  final bool configured;
  final bool connected;
  final String? account;
  final String folder;
  final DateTime? lastSyncAt;
  final String? lastError;
  final bool syncing;
  final String? redirectUri;
}

/// The source currently shown in the list.
class Selection {
  const Selection._(this.key, this.label,
      {this.kind, this.feedId, this.category, this.starred = false});

  static const all = Selection._('all', 'Tous les articles');
  static const starredItems =
      Selection._('starred', 'Favoris', starred: true);
  static const newsletters =
      Selection._('kind:newsletter', 'Newsletters', kind: 'newsletter');
  static const rss = Selection._('kind:rss', 'Flux RSS', kind: 'rss');

  factory Selection.feed(Feed feed) =>
      Selection._('feed:${feed.id}', feed.title, feedId: feed.id);

  factory Selection.category(String category) =>
      Selection._('category:$category', category, category: category);

  /// Identifies the selection (used to highlight it in the sidebar).
  final String key;
  final String label;
  final String? kind;
  final int? feedId;
  final String? category;
  final bool starred;

  Map<String, String> query({required bool unreadOnly}) => {
        'kind': ?kind,
        if (feedId != null) 'feedId': '$feedId',
        'category': ?category,
        if (starred) 'starred': '1',
        if (unreadOnly && !starred) 'unread': '1',
      };

  @override
  bool operator ==(Object other) => other is Selection && other.key == key;

  @override
  int get hashCode => key.hashCode;
}
