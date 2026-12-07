import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../api/models.dart';

/// State of the reader: sources, the item list of the current selection and
/// the item being read.
class ReaderController extends ChangeNotifier {
  ReaderController(this.api, {required this.onUnauthorized});

  final ApiClient api;

  /// Called when the server rejects the session.
  final VoidCallback onUnauthorized;

  List<Feed> feeds = const [];
  Selection selection = Selection.all;
  bool unreadOnly = true;

  List<Item> items = const [];
  String? _cursor;
  int? _maxId;
  bool loadingItems = false;
  bool loadingMore = false;
  bool refreshing = false;
  String? itemsError;

  /// Item open in the reader, with its content once loaded.
  Item? openedItem;
  bool loadingOpenedItem = false;
  String? openedItemError;

  int _listGeneration = 0;
  int _openGeneration = 0;
  bool _disposed = false;

  bool get hasMore => _cursor != null;

  List<Feed> get newsletterFeeds =>
      feeds.where((f) => f.isNewsletter).toList();
  List<Feed> get rssFeeds => feeds.where((f) => !f.isNewsletter).toList();

  int get totalUnread => feeds.fold(0, (sum, f) => sum + f.unreadCount);
  int unreadOfKind(String kind) => feeds
      .where((f) => f.kind == kind)
      .fold(0, (sum, f) => sum + f.unreadCount);
  int unreadOfCategory(String category) => feeds
      .where((f) =>
          f.category == category ||
          (f.category?.startsWith('$category / ') ?? false))
      .fold(0, (sum, f) => sum + f.unreadCount);

  Feed? feedById(int id) {
    for (final feed in feeds) {
      if (feed.id == id) return feed;
    }
    return null;
  }

  /// Categories of the RSS feeds, sorted.
  List<String> get categories {
    final set = <String>{
      for (final feed in rssFeeds)
        if (feed.category != null) feed.category!,
    };
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  Future<void> init() => Future.wait([loadFeeds(), loadItems()]);

  Future<void> loadFeeds() async {
    try {
      feeds = await api.feeds();
      _notify();
    } on ApiException catch (e) {
      // The item list reports connection problems; stay quiet here.
      _handle(e, rethrowOthers: false);
    }
  }

  Future<void> loadItems() async {
    final generation = ++_listGeneration;
    loadingItems = true;
    itemsError = null;
    _notify();
    try {
      final page = await api.items(selection, unreadOnly: unreadOnly);
      if (generation != _listGeneration) return;
      items = page.items;
      _cursor = page.nextCursor;
      _maxId = page.maxId;
    } on ApiException catch (e) {
      if (generation != _listGeneration) return;
      itemsError = e.message;
      _handle(e, rethrowOthers: false);
    } finally {
      if (generation == _listGeneration) {
        loadingItems = false;
        _notify();
      }
    }
  }

  Future<void> loadMore() async {
    if (_cursor == null || loadingMore || loadingItems) return;
    final generation = _listGeneration;
    loadingMore = true;
    _notify();
    try {
      final page =
          await api.items(selection, unreadOnly: unreadOnly, cursor: _cursor);
      if (generation != _listGeneration) return;
      final known = items.map((i) => i.id).toSet();
      items = [...items, ...page.items.where((i) => !known.contains(i.id))];
      _cursor = page.nextCursor;
    } on ApiException catch (e) {
      _handle(e, rethrowOthers: false);
    } finally {
      if (generation == _listGeneration) {
        loadingMore = false;
        _notify();
      }
    }
  }

  void select(Selection value) {
    selection = value;
    closeItem();
    loadItems();
  }

  void setUnreadOnly(bool value) {
    if (unreadOnly == value) return;
    unreadOnly = value;
    loadItems();
  }

  /// Opens an item in the reader and marks it as read.
  Future<void> open(Item item) async {
    final generation = ++_openGeneration;
    openedItem = item;
    loadingOpenedItem = true;
    openedItemError = null;
    _notify();
    try {
      final full = await api.item(item.id);
      if (generation != _openGeneration) return;
      openedItem = full;
      if (!full.isRead) {
        setRead(full, true).catchError((Object _) {
          // Not fatal: the item simply stays unread.
        });
      }
    } on ApiException catch (e) {
      if (generation != _openGeneration) return;
      openedItemError = e.message;
      _handle(e, rethrowOthers: false);
    } finally {
      if (generation == _openGeneration) {
        loadingOpenedItem = false;
        _notify();
      }
    }
  }

  void closeItem() {
    _openGeneration++;
    openedItem = null;
    loadingOpenedItem = false;
    openedItemError = null;
    _notify();
  }

  /// Opens the item after (or before) the open one in the list.
  Future<void> openAdjacent(int offset) async {
    if (items.isEmpty) return;
    final current = openedItem;
    final index =
        current == null ? -1 : items.indexWhere((i) => i.id == current.id);
    final target = index + offset;
    if (target < 0 || target >= items.length) return;
    await open(items[target]);
    if (target >= items.length - 5) await loadMore();
  }

  Future<void> setRead(Item item, bool read) async {
    if (_current(item).isRead == read) return;
    _apply(item.id, (i) => i.copyWith(isRead: read));
    _adjustUnread(item.feedId, read ? -1 : 1);
    try {
      await api.updateItem(item.id, read: read);
    } on ApiException catch (e) {
      _apply(item.id, (i) => i.copyWith(isRead: !read));
      _adjustUnread(item.feedId, read ? 1 : -1);
      _handle(e);
    }
  }

  Future<void> setStarred(Item item, bool starred) async {
    _apply(item.id, (i) => i.copyWith(isStarred: starred));
    try {
      await api.updateItem(item.id, starred: starred);
    } on ApiException catch (e) {
      _apply(item.id, (i) => i.copyWith(isStarred: !starred));
      _handle(e);
    }
  }

  /// Marks every item of the selection as read (not the ones that arrived
  /// since the list was loaded).
  Future<int> markAllRead() async {
    try {
      final count = await api.markAllRead(selection, maxId: _maxId);
      items = [for (final item in items) item.copyWith(isRead: true)];
      final opened = openedItem;
      if (opened != null) openedItem = opened.copyWith(isRead: true);
      _notify();
      await loadFeeds();
      return count;
    } on ApiException catch (e) {
      _handle(e);
      return 0;
    }
  }

  /// Fetches the feeds and Outlook now. Returns the number of new items
  /// (null when the server keeps going in the background).
  Future<int?> refresh() async {
    if (refreshing) return null;
    refreshing = true;
    _notify();
    try {
      final added = await api.refresh();
      await Future.wait([loadFeeds(), loadItems()]);
      return added;
    } on ApiException catch (e) {
      _handle(e);
      return null;
    } finally {
      refreshing = false;
      _notify();
    }
  }

  Future<void> deleteFeed(Feed feed) async {
    try {
      await api.deleteFeed(feed.id);
    } on ApiException catch (e) {
      _handle(e);
    }
    if (selection.feedId == feed.id) {
      select(Selection.all);
    } else {
      await loadItems();
    }
    await loadFeeds();
  }

  Item _current(Item item) {
    final opened = openedItem;
    if (opened != null && opened.id == item.id) return opened;
    return items.firstWhere((i) => i.id == item.id, orElse: () => item);
  }

  void _apply(int id, Item Function(Item) change) {
    items = [for (final item in items) item.id == id ? change(item) : item];
    final opened = openedItem;
    if (opened != null && opened.id == id) openedItem = change(opened);
    _notify();
  }

  void _adjustUnread(int feedId, int delta) {
    feeds = [
      for (final feed in feeds)
        feed.id == feedId ? feed.withUnread(feed.unreadCount + delta) : feed,
    ];
    _notify();
  }

  /// Logs out on 401; otherwise rethrows so the UI can show the message.
  void _handle(ApiException e, {bool rethrowOthers = true}) {
    if (e.isUnauthorized) {
      onUnauthorized();
      return;
    }
    if (rethrowOthers) throw e;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
