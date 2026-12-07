import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veille_app/api/api_client.dart';
import 'package:veille_app/state/session.dart';
import 'package:veille_app/ui/home_screen.dart';
import 'package:veille_app/ui/login_screen.dart';
import 'package:veille_app/util/time_format.dart';

/// In-memory stand-in for the server API.
class FakeServer {
  final patches = <String>[];
  var starred = false;
  var read = false;

  Map<String, Object?> _item({bool withContent = false}) => {
        'id': 1,
        'feedId': 10,
        'feedTitle': 'Le Blog',
        'kind': 'rss',
        'title': 'Un premier article',
        'url': 'https://blog.example/1',
        'author': 'Alice',
        'summary': 'Résumé du premier article',
        if (withContent) 'content': '<p>Le <b>contenu</b> complet.</p>',
        'publishedAt': DateTime.now().toUtc().subtract(const Duration(hours: 2)).toIso8601String(),
        'isRead': read,
        'isStarred': starred,
      };

  late final client = MockClient((request) async {
    final path = request.url.path;
    if (request.headers['Authorization'] != 'Bearer token') {
      return _json({'error': 'Session expirée'}, 401);
    }
    if (path == '/api/feeds') {
      return _json({
        'feeds': [
          {'id': 10, 'kind': 'rss', 'title': 'Le Blog', 'url': 'https://blog.example/feed', 'category': 'Tech', 'unreadCount': read ? 0 : 1},
          {'id': 11, 'kind': 'newsletter', 'title': 'La Lettre', 'url': 'mailto:news@lettre.example', 'unreadCount': 0},
        ],
      });
    }
    if (path == '/api/items') {
      return _json({'items': [_item()], 'nextCursor': null, 'maxId': 1});
    }
    if (path == '/api/items/1' && request.method == 'GET') {
      return _json(_item(withContent: true));
    }
    if (path == '/api/items/1' && request.method == 'PATCH') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      patches.add(request.body);
      if (body['isRead'] != null) read = body['isRead'] as bool;
      if (body['isStarred'] != null) starred = body['isStarred'] as bool;
      return _json(_item());
    }
    return _json({'error': 'not found'}, 404);
  });

  static http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body), status,
      headers: {'content-type': 'application/json; charset=utf-8'});
}

void main() {
  testWidgets('three panes: sources, list and reader', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final server = FakeServer();
    final api = ApiClient('http://server.test', token: 'token', client: server.client);
    var loggedOut = false;
    await tester.pumpWidget(MaterialApp(
      home: HomeScreen(api: api, onLogout: ({bool revoke = true}) async => loggedOut = true),
    ));
    await tester.pumpAndSettle();

    // Sidebar.
    expect(find.text('Tous les articles'), findsWidgets);
    expect(find.text('Tech'), findsOneWidget);
    expect(find.text('La Lettre'), findsOneWidget);
    // List.
    expect(find.text('Un premier article'), findsOneWidget);
    expect(find.text('Résumé du premier article'), findsOneWidget);
    expect(find.text('Choisissez un article à lire.'), findsOneWidget);

    // Opening an item shows its content and marks it as read.
    await tester.tap(find.text('Un premier article'));
    await tester.pumpAndSettle();
    expect(find.textContaining('complet', findRichText: true), findsOneWidget);
    expect(find.textContaining('Alice'), findsOneWidget);
    expect(server.patches, ['{"isRead":true}']);

    // Star it from the reader toolbar.
    await tester.tap(find.byTooltip('Ajouter aux favoris (s)'));
    await tester.pumpAndSettle();
    expect(server.starred, isTrue);
    expect(find.byTooltip('Retirer des favoris (s)'), findsOneWidget);
    expect(loggedOut, isFalse);
  });

  testWidgets('phone layout opens the reader full screen', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final server = FakeServer();
    final api = ApiClient('http://server.test', token: 'token', client: server.client);
    await tester.pumpWidget(MaterialApp(
      home: HomeScreen(api: api, onLogout: ({bool revoke = true}) async {}),
    ));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Sources'), findsOneWidget);

    await tester.tap(find.text('Un premier article'));
    await tester.pumpAndSettle();
    expect(find.text('Suivant'), findsOneWidget);
    expect(find.textContaining('complet', findRichText: true), findsOneWidget);
  });

  testWidgets('the login screen checks the server address', (tester) async {
    final session = Session(preferences: _UnusedPreferences());
    await tester.pumpWidget(MaterialApp(home: LoginScreen(session: session)));
    expect(find.text("L'adresse « Depuis le téléphone » affichée par le serveur"),
        findsOneWidget);

    await tester.tap(find.text('Se connecter'));
    await tester.pump();
    expect(find.text("Saisissez l'adresse du serveur."), findsOneWidget);

    final address = find.byType(TextField).first;
    await tester.enterText(address, 'http://veille.example.org');
    await tester.pump();
    expect(find.textContaining('Connexion non chiffrée'), findsOneWidget);

    await tester.enterText(address, '192.168.1.20:8080');
    await tester.pump();
    expect(find.textContaining('Connexion non chiffrée'), findsNothing);
  });

  testWidgets('an expired session logs out', (tester) async {
    final server = FakeServer();
    final api = ApiClient('http://server.test', token: 'wrong', client: server.client);
    var revoked = true;
    var loggedOut = false;
    await tester.pumpWidget(MaterialApp(
      home: HomeScreen(
        api: api,
        onLogout: ({bool revoke = true}) async {
          loggedOut = true;
          revoked = revoke;
        },
      ),
    ));
    await tester.pumpAndSettle();
    expect(loggedOut, isTrue);
    expect(revoked, isFalse);
  });

  test('relative dates in French', () {
    final now = DateTime(2024, 12, 10, 15, 0);
    expect(formatRelative(now.subtract(const Duration(seconds: 20)), now: now), "à l'instant");
    expect(formatRelative(now.subtract(const Duration(minutes: 5)), now: now), 'il y a 5 min');
    expect(formatRelative(now.subtract(const Duration(hours: 3)), now: now), 'il y a 3 h');
    expect(formatRelative(DateTime(2024, 12, 9, 23), now: now), 'hier');
    expect(formatRelative(DateTime(2024, 12, 6, 9), now: now), 'vendredi');
    expect(formatRelative(DateTime(2024, 11, 2), now: now), '2 nov.');
    expect(formatRelative(DateTime(2023, 3, 2), now: now), '2 mars 2023');
    expect(formatFull(DateTime(2024, 12, 2, 9, 5)), 'lundi 2 décembre 2024 à 09:05');
  });
}

/// Preferences the login screen must not touch before signing in.
class _UnusedPreferences extends Fake implements SharedPreferencesAsync {}
