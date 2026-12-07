import 'dart:async';

import 'package:logging/logging.dart';

import 'feeds/feed_parser.dart';
import 'feeds/fetcher.dart';
import 'feeds/opml.dart';
import 'outlook/outlook_service.dart';
import 'store.dart';

final _log = Logger('feeds');

class FeedException implements Exception {
  FeedException(this.message, {this.conflict = false});
  final String message;
  final bool conflict;
  @override
  String toString() => message;
}

class RefreshReport {
  RefreshReport({
    required this.feeds,
    required this.failedFeeds,
    required this.newItems,
    this.outlookError,
  });
  final int feeds;
  final int failedFeeds;
  final int newItems;
  final String? outlookError;

  Map<String, Object?> toJson() => {
        'feeds': feeds,
        'failedFeeds': failedFeeds,
        'newItems': newItems,
        'outlookError': outlookError,
      };
}

/// Adds feeds and refreshes them (and the Outlook folder) periodically.
class FeedService {
  FeedService({
    required this.store,
    required this.fetcher,
    required this.outlook,
    this.concurrency = 6,
  });

  final Store store;
  final FeedFetcher fetcher;
  final OutlookService outlook;
  final int concurrency;

  Future<RefreshReport>? _running;
  Timer? _timer;
  DateTime? lastRefreshAt;

  bool get isRefreshing => _running != null;

  void start(Duration interval) {
    _timer?.cancel();
    Timer(const Duration(seconds: 3), _refreshInBackground);
    _timer = Timer.periodic(interval, (_) => _refreshInBackground());
  }

  void stop() => _timer?.cancel();

  void _refreshInBackground() {
    refreshAll().catchError((Object e) {
      _log.warning('Rafraîchissement impossible : $e');
      return RefreshReport(feeds: 0, failedFeeds: 0, newItems: 0);
    });
  }

  /// Refreshes every RSS feed, then the Outlook folder. Concurrent calls
  /// share the same run.
  Future<RefreshReport> refreshAll() =>
      _running ??= _refreshAll().whenComplete(() => _running = null);

  Future<RefreshReport> _refreshAll() async {
    final feeds = store.listFeeds(kind: kindRss);
    var (added, failed) = await _refreshFeeds(feeds);

    String? outlookError;
    try {
      added += await outlook.sync();
    } catch (e) {
      outlookError = e.toString();
      _log.warning('Outlook : $e');
    }
    lastRefreshAt = DateTime.now().toUtc();
    _log.info('${feeds.length} flux rafraîchis ($failed en erreur), '
        '$added nouveaux éléments.');
    return RefreshReport(
      feeds: feeds.length,
      failedFeeds: failed,
      newItems: added,
      outlookError: outlookError,
    );
  }

  /// Refreshes [feeds], a few at a time. Returns (new items, failures).
  Future<(int, int)> _refreshFeeds(List<FeedRow> feeds) async {
    var added = 0;
    var failed = 0;
    final queue = [...feeds];
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final feed = queue.removeLast();
        try {
          added += await refreshFeed(feed);
        } catch (e) {
          failed++;
        }
      }
    }

    await Future.wait(List.generate(concurrency, (_) => worker()));
    return (added, failed);
  }

  /// Fetches one feed and stores its new items. Errors are recorded on the
  /// feed and rethrown.
  Future<int> refreshFeed(FeedRow feed) async {
    try {
      final result = await fetcher.fetch(feed.url,
          etag: feed.etag, lastModified: feed.lastModified);
      switch (result) {
        case NotModified():
          store.recordFetch(feed.id,
              etag: feed.etag, lastModified: feed.lastModified);
          return 0;
        case Fetched():
          final parsed = parseFeed(result.body, feedUrl: feed.url);
          final added = store.insertItems(
            feed.id,
            parsed.items,
            readBefore: feed.lastFetchedAt == null
                ? DateTime.now().toUtc().subtract(initialUnreadWindow)
                : null,
          );
          store.recordFetch(
            feed.id,
            etag: result.etag,
            lastModified: result.lastModified,
            title: parsed.title,
            siteUrl: parsed.siteUrl,
          );
          return added;
      }
    } on FetchException catch (e) {
      store.recordFetch(feed.id, error: e.message);
      rethrow;
    } on FeedFormatException catch (e) {
      store.recordFetch(feed.id, error: e.message);
      rethrow;
    }
  }

  /// Subscribes to a feed (or to the feed advertised by a web page).
  Future<FeedRow> addFeed(String input, {String? category}) async {
    var url = input.trim();
    if (url.isEmpty) throw FeedException('Adresse vide.');
    if (!url.contains('://')) url = 'https://$url';
    if (store.findFeedByUrl(url) != null) {
      throw FeedException('Ce flux est déjà suivi.', conflict: true);
    }

    final ({String url, ParsedFeed feed, Fetched response}) result;
    try {
      result = await fetcher.fetchFeed(url);
    } on FetchException catch (e) {
      throw FeedException(e.message);
    } on FeedFormatException catch (e) {
      throw FeedException(e.message);
    }
    if (store.findFeedByUrl(result.url) != null) {
      throw FeedException('Ce flux est déjà suivi.', conflict: true);
    }

    final id = store.insertFeed(
      kind: kindRss,
      title: result.feed.title ?? result.url,
      url: result.url,
      siteUrl: result.feed.siteUrl,
      category: (category == null || category.trim().isEmpty)
          ? null
          : category.trim(),
    );
    store.insertItems(id, result.feed.items,
        readBefore: DateTime.now().toUtc().subtract(initialUnreadWindow));
    store.recordFetch(id,
        etag: result.response.etag,
        lastModified: result.response.lastModified,
        title: result.feed.title,
        siteUrl: result.feed.siteUrl);
    return store.getFeed(id)!;
  }

  /// Adds the feeds of an OPML file (they are fetched in the background).
  ({int added, int skipped}) importOpml(String text) {
    final feeds = parseOpml(text);
    final ids = <int>[];
    store.transaction(() {
      for (final feed in feeds) {
        if (store.findFeedByUrl(feed.url) != null) continue;
        ids.add(store.insertFeed(
          kind: kindRss,
          title: feed.title ?? feed.url,
          url: feed.url,
          siteUrl: feed.siteUrl,
          category: feed.category,
        ));
      }
    });
    if (ids.isNotEmpty) {
      unawaited(_refreshFeeds(ids.map((id) => store.getFeed(id)!).toList())
          .catchError((Object e) {
        _log.warning('Import OPML : $e');
        return (0, 0);
      }));
    }
    return (added: ids.length, skipped: feeds.length - ids.length);
  }

  String exportOpml() => buildOpml(store
      .listFeeds(kind: kindRss)
      .map((f) => OpmlFeed(
          url: f.url, title: f.title, siteUrl: f.siteUrl, category: f.category))
      .toList());
}
