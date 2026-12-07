import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../config.dart';

/// Scopes requested from the user: read mails, keep access while offline.
const outlookScopes = 'offline_access User.Read Mail.Read';

class MicrosoftException implements Exception {
  MicrosoftException(this.message, {this.code, this.statusCode});
  final String message;

  /// OAuth error code (`invalid_grant`...) or Graph error code.
  final String? code;
  final int? statusCode;

  /// The user must sign in again (revoked consent, expired refresh token).
  bool get needsReconnect =>
      code == 'invalid_grant' || code == 'interaction_required';

  @override
  String toString() => message;
}

class TokenSet {
  TokenSet({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  factory TokenSet.fromJson(Map<String, Object?> json) => TokenSet(
        accessToken: json['accessToken'] as String,
        refreshToken: json['refreshToken'] as String,
        expiresAt: DateTime.parse(json['expiresAt'] as String),
      );

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;

  bool get isExpiring =>
      DateTime.now().toUtc().isAfter(expiresAt.subtract(const Duration(minutes: 3)));

  Map<String, Object?> toJson() => {
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'expiresAt': expiresAt.toIso8601String(),
      };
}

/// OAuth 2.0 authorization code flow (with PKCE) against the Microsoft
/// identity platform, for a confidential (server-side) client.
class MicrosoftOAuth {
  MicrosoftOAuth(this.config, this.redirectUri, this._client);

  final MicrosoftConfig config;
  final String redirectUri;
  final http.Client _client;

  String get _base =>
      'https://login.microsoftonline.com/${config.tenant}/oauth2/v2.0';

  static String codeChallenge(String verifier) => base64Url
      .encode(sha256.convert(ascii.encode(verifier)).bytes)
      .replaceAll('=', '');

  Uri authorizeUrl({required String state, required String codeVerifier}) =>
      Uri.parse('$_base/authorize').replace(queryParameters: {
        'client_id': config.clientId,
        'response_type': 'code',
        'redirect_uri': redirectUri,
        'response_mode': 'query',
        'scope': outlookScopes,
        'state': state,
        'code_challenge': codeChallenge(codeVerifier),
        'code_challenge_method': 'S256',
        'prompt': 'select_account',
      });

  Future<TokenSet> exchangeCode(String code, String codeVerifier) =>
      _token({
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirectUri,
        'code_verifier': codeVerifier,
      }, previousRefreshToken: null);

  Future<TokenSet> refresh(String refreshToken) => _token({
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
      }, previousRefreshToken: refreshToken);

  Future<TokenSet> _token(Map<String, String> fields,
      {required String? previousRefreshToken}) async {
    final response = await _client.post(
      Uri.parse('$_base/token'),
      body: {
        ...fields,
        'client_id': config.clientId,
        'client_secret': config.clientSecret,
        'scope': outlookScopes,
      },
    );
    final json = _decode(response);
    if (response.statusCode != 200) {
      final code = json['error'] as String?;
      final description = (json['error_description'] as String?)?.split('\r\n').first;
      throw MicrosoftException(
        'Microsoft a refusé la demande de jeton : ${description ?? code ?? response.statusCode}',
        code: code,
        statusCode: response.statusCode,
      );
    }
    final refreshToken =
        json['refresh_token'] as String? ?? previousRefreshToken;
    if (refreshToken == null) {
      throw MicrosoftException(
          "Microsoft n'a pas fourni de jeton de rafraîchissement "
          '(permission offline_access manquante ?).');
    }
    return TokenSet(
      accessToken: json['access_token'] as String,
      refreshToken: refreshToken,
      expiresAt: DateTime.now()
          .toUtc()
          .add(Duration(seconds: (json['expires_in'] as num?)?.toInt() ?? 3600)),
    );
  }
}

class GraphMessage {
  GraphMessage({
    required this.id,
    required this.internetMessageId,
    required this.subject,
    required this.fromAddress,
    required this.fromName,
    required this.receivedAt,
    required this.preview,
    required this.bodyHtml,
    required this.bodyIsHtml,
    required this.webLink,
  });

  factory GraphMessage.fromJson(Map<String, Object?> json) {
    final from = ((json['from'] ?? json['sender']) as Map?)?['emailAddress'] as Map?;
    final body = json['body'] as Map?;
    return GraphMessage(
      id: json['id'] as String,
      internetMessageId: json['internetMessageId'] as String?,
      subject: json['subject'] as String?,
      fromAddress: (from?['address'] as String?)?.toLowerCase(),
      fromName: from?['name'] as String?,
      receivedAt: DateTime.parse(json['receivedDateTime'] as String).toUtc(),
      preview: json['bodyPreview'] as String?,
      bodyHtml: body?['content'] as String?,
      bodyIsHtml: (body?['contentType'] as String?)?.toLowerCase() != 'text',
      webLink: json['webLink'] as String?,
    );
  }

  final String id;
  final String? internetMessageId;
  final String? subject;
  final String? fromAddress;
  final String? fromName;
  final DateTime receivedAt;
  final String? preview;
  final String? bodyHtml;
  final bool bodyIsHtml;
  final String? webLink;
}

/// The few Microsoft Graph calls the app needs.
class GraphClient {
  GraphClient(this._client, {this.baseUrl = 'https://graph.microsoft.com/v1.0'});

  final http.Client _client;
  final String baseUrl;

  static const _wellKnownFolders = {
    'inbox', 'archive', 'junkemail', 'deleteditems', 'sentitems', 'drafts',
  };

  Future<({String email, String? name})> me(String accessToken) async {
    final json = await _get(accessToken,
        Uri.parse('$baseUrl/me?\$select=displayName,mail,userPrincipalName'));
    return (
      email: (json['mail'] ?? json['userPrincipalName'] ?? '') as String,
      name: json['displayName'] as String?,
    );
  }

  /// Finds a mail folder by name, at the top level or under the inbox.
  Future<String?> findFolderId(String accessToken, String name) async {
    if (_wellKnownFolders.contains(name.toLowerCase())) return name.toLowerCase();
    final filter = "displayName eq '${name.replaceAll("'", "''")}'";
    for (final path in ['me/mailFolders', 'me/mailFolders/inbox/childFolders']) {
      final uri = _url('$baseUrl/$path', {
        r'$filter': filter,
        r'$select': 'id,displayName',
      });
      final json = await _get(accessToken, uri);
      final folders = (json['value'] as List?) ?? const [];
      if (folders.isNotEmpty) return (folders.first as Map)['id'] as String;
    }
    return null;
  }

  /// Messages of a folder received since [since], newest first.
  Future<List<GraphMessage>> messagesSince(
    String accessToken,
    String folderId,
    DateTime since, {
    int max = 500,
  }) async {
    var uri = _url('$baseUrl/me/mailFolders/${Uri.encodeComponent(folderId)}/messages', {
      r'$filter': 'receivedDateTime ge ${_graphDate(since)}',
      r'$orderby': 'receivedDateTime desc',
      r'$select': 'id,internetMessageId,subject,from,sender,receivedDateTime,'
          'bodyPreview,body,webLink',
      r'$top': '50',
    });
    final messages = <GraphMessage>[];
    while (messages.length < max) {
      final json = await _get(accessToken, uri,
          headers: {'Prefer': 'outlook.body-content-type="html"'});
      for (final value in (json['value'] as List? ?? const [])) {
        messages.add(GraphMessage.fromJson((value as Map).cast<String, Object?>()));
      }
      final next = json['@odata.nextLink'] as String?;
      if (next == null) break;
      uri = Uri.parse(next);
    }
    return messages.take(max).toList();
  }

  Future<Map<String, Object?>> _get(String accessToken, Uri uri,
      {Map<String, String> headers = const {}}) async {
    final response = await _client.get(uri, headers: {
      'Authorization': 'Bearer $accessToken',
      'Accept': 'application/json',
      ...headers,
    });
    final json = _decode(response);
    if (response.statusCode != 200) {
      final error = json['error'] as Map?;
      throw MicrosoftException(
        'Erreur Microsoft Graph : ${error?['message'] ?? response.statusCode}',
        code: error?['code'] as String?,
        statusCode: response.statusCode,
      );
    }
    return json;
  }
}

/// Builds a URL whose query encodes spaces as %20, as OData expects.
Uri _url(String base, Map<String, String> query) => Uri.parse('$base?'
    '${query.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&')}');

String _graphDate(DateTime date) =>
    '${date.toUtc().toIso8601String().split('.').first}Z';

Map<String, Object?> _decode(http.Response response) {
  try {
    final value = jsonDecode(utf8.decode(response.bodyBytes));
    return value is Map<String, Object?> ? value : const {};
  } on FormatException {
    return const {};
  }
}
