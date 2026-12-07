/// Backend of Veille: RSS feeds and Outlook newsletters behind a small API.
library;

export 'src/api.dart' show Api, ApiError;
export 'src/config.dart';
export 'src/feed_service.dart';
export 'src/feeds/dates.dart';
export 'src/feeds/feed_parser.dart';
export 'src/feeds/fetcher.dart';
export 'src/feeds/opml.dart';
export 'src/html_utils.dart';
export 'src/outlook/microsoft.dart';
export 'src/outlook/outlook_service.dart';
export 'src/store.dart';
