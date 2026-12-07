import 'package:http/http.dart' as http;

import '../config.dart';
import '../feeds/feed_parser.dart';
import '../html_utils.dart';
import '../store.dart';
import 'microsoft.dart';

/// Items older than this are stored as read on a first synchronisation, so
/// that a new source does not bury the reader under old unread items.
const initialUnreadWindow = Duration(days: 7);

const _tokensKey = 'outlook.tokens';
const _accountKey = 'outlook.account';
const _folderKey = 'outlook.folder';
const _lastSyncKey = 'outlook.lastSync';
const _newestKey = 'outlook.newest';

/// Connects one Outlook account and imports the mails of one of its folders
/// as newsletters (one source per sender).
class OutlookService {
  OutlookService({
    required this.store,
    required this.config,
    required http.Client client,
    GraphClient? graph,
  })  : _graph = graph ?? GraphClient(client),
        _oauth = config.microsoft == null
            ? null
            : MicrosoftOAuth(config.microsoft!, config.outlookRedirectUri, client);

  final Store store;
  final Config config;
  final GraphClient _graph;
  final MicrosoftOAuth? _oauth;
  Future<int>? _running;

  bool get isConfigured => _oauth != null;

  TokenSet? get _tokens {
    final json = store.getJsonSetting(_tokensKey);
    return json == null ? null : TokenSet.fromJson(json);
  }

  bool get isConnected => _tokens != null;

  String get folder => store.getSetting(_folderKey) ?? config.outlookFolder;

  Map<String, Object?> status() {
    final account = store.getJsonSetting(_accountKey);
    final lastSync = store.getJsonSetting(_lastSyncKey);
    return {
      'configured': isConfigured,
      'connected': isConnected,
      'account': account?['email'],
      'accountName': account?['name'],
      'folder': folder,
      'lastSyncAt': lastSync?['at'],
      'lastError': lastSync?['error'],
      'syncing': _running != null,
      'redirectUri': config.outlookRedirectUri,
    };
  }

  /// Starts the sign-in: returns the Microsoft URL to open in a browser.
  Uri startAuthorization() {
    final oauth = _requireOAuth();
    final state = randomToken(18);
    final verifier = randomToken(48);
    store.saveOAuthState(state, verifier);
    return oauth.authorizeUrl(state: state, codeVerifier: verifier);
  }

  /// Ends the sign-in with the code Microsoft sent to the redirect URI.
  Future<String> completeAuthorization(
      {required String code, required String state}) async {
    final oauth = _requireOAuth();
    final verifier = store.takeOAuthState(state);
    if (verifier == null) {
      throw MicrosoftException(
          'Ce lien de connexion a expiré ou a déjà servi. Recommencez depuis '
          "l'application.");
    }
    final tokens = await oauth.exchangeCode(code, verifier);
    final me = await _graph.me(tokens.accessToken);

    final previous = store.getJsonSetting(_accountKey)?['email'];
    if (previous != me.email) store.setSetting(_newestKey, null);
    store.setJsonSetting(_tokensKey, tokens.toJson());
    store.setJsonSetting(_accountKey, {'email': me.email, 'name': me.name});
    store.setJsonSetting(_lastSyncKey, null);
    return me.email;
  }

  void disconnect() {
    store.setJsonSetting(_tokensKey, null);
    store.setJsonSetting(_accountKey, null);
    store.setJsonSetting(_lastSyncKey, null);
    store.setSetting(_newestKey, null);
  }

  void setFolder(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError('Nom de dossier vide.');
    if (trimmed == folder) return;
    store.setSetting(_folderKey, trimmed);
    // Start over from the initial window in the new folder.
    store.setSetting(_newestKey, null);
  }

  /// Imports the new mails of the folder. Returns how many were added.
  /// Concurrent calls share the same run.
  Future<int> sync() {
    if (!isConfigured || !isConnected) return Future.value(0);
    return _running ??= _sync().whenComplete(() => _running = null);
  }

  Future<int> _sync() async {
    final now = DateTime.now().toUtc();
    try {
      final accessToken = await _accessToken();
      final folderName = folder;
      final folderId = await _graph.findFolderId(accessToken, folderName);
      if (folderId == null) {
        throw MicrosoftException(
            'Le dossier Outlook « $folderName » est introuvable. Créez-le '
            '(à la racine ou dans la boîte de réception) ou choisissez-en un '
            'autre dans les réglages.');
      }

      final newest = store.getSetting(_newestKey);
      final firstSync = newest == null;
      final since = firstSync
          ? now.subtract(Duration(days: config.outlookInitialDays))
          : DateTime.parse(newest).subtract(const Duration(days: 2));
      final messages = await _graph.messagesSince(accessToken, folderId, since);

      var added = 0;
      final bySender = <String, List<GraphMessage>>{};
      for (final message in messages) {
        final sender = message.fromAddress ?? message.fromName ?? 'inconnu';
        bySender.putIfAbsent(sender, () => []).add(message);
      }
      for (final MapEntry(key: sender, value: senderMessages) in bySender.entries) {
        final feedId = store.newsletterFeed(sender, senderMessages.first.fromName);
        added += store.insertItems(
          feedId,
          senderMessages.map(_toItem).toList(),
          readBefore: firstSync ? now.subtract(initialUnreadWindow) : null,
        );
      }

      if (messages.isNotEmpty) {
        final latest = messages
            .map((m) => m.receivedAt)
            .reduce((a, b) => a.isAfter(b) ? a : b);
        final previous = newest == null ? null : DateTime.parse(newest);
        if (previous == null || latest.isAfter(previous)) {
          store.setSetting(_newestKey, latest.toIso8601String());
        }
      } else if (firstSync) {
        store.setSetting(_newestKey, since.toIso8601String());
      }
      store.setJsonSetting(_lastSyncKey, {
        'at': now.toIso8601String(),
        'error': null,
        'added': added,
      });
      return added;
    } on MicrosoftException catch (e) {
      var message = e.message;
      if (e.needsReconnect) {
        store.setJsonSetting(_tokensKey, null);
        message = "L'accès à Outlook a expiré ou a été révoqué : "
            'reconnectez le compte. ($message)';
      }
      store.setJsonSetting(
          _lastSyncKey, {'at': now.toIso8601String(), 'error': message});
      throw MicrosoftException(message, code: e.code, statusCode: e.statusCode);
    } catch (e) {
      store.setJsonSetting(_lastSyncKey,
          {'at': now.toIso8601String(), 'error': 'Synchronisation impossible : $e'});
      rethrow;
    }
  }

  Future<String> _accessToken() async {
    var tokens = _tokens!;
    if (tokens.isExpiring) {
      tokens = await _requireOAuth().refresh(tokens.refreshToken);
      store.setJsonSetting(_tokensKey, tokens.toJson());
    }
    return tokens.accessToken;
  }

  MicrosoftOAuth _requireOAuth() {
    final oauth = _oauth;
    if (oauth == null) {
      throw MicrosoftException(
          "Outlook n'est pas configuré sur le serveur (MS_CLIENT_ID et "
          'MS_CLIENT_SECRET).');
    }
    return oauth;
  }
}

ParsedItem _toItem(GraphMessage message) {
  final body = message.bodyHtml ?? '';
  final html = message.bodyIsHtml ? sanitizeHtml(body) : plainTextToHtml(body);
  final preview = normalizeText(message.preview ?? '');
  return ParsedItem(
    guid: message.internetMessageId ?? message.id,
    title: normalizeText(message.subject ?? '').isEmpty
        ? '(sans objet)'
        : normalizeText(message.subject!),
    url: message.webLink,
    author: message.fromName,
    contentHtml: html,
    summary: preview.isEmpty ? null : truncateText(preview),
    published: message.receivedAt,
  );
}
