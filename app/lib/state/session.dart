import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';

/// Server address and session token, kept between launches.
class Session extends ChangeNotifier {
  Session({SharedPreferencesAsync? preferences})
      : _prefs = preferences ?? SharedPreferencesAsync();

  static const _serverKey = 'serverUrl';
  static const _tokenKey = 'token';

  final SharedPreferencesAsync _prefs;
  bool loaded = false;
  String? serverUrl;
  ApiClient? api;

  bool get isLoggedIn => api != null;

  /// Address suggested on the login screen: `--dart-define=API_URL=...`,
  /// else the origin of the page on the web (the server serves the app),
  /// else the host machine as seen from the Android emulator.
  static String defaultServerUrl() {
    const fromEnvironment = String.fromEnvironment('API_URL');
    if (fromEnvironment.isNotEmpty) return fromEnvironment;
    if (kIsWeb) return Uri.base.origin;
    return 'http://10.0.2.2:8080';
  }

  Future<void> load() async {
    try {
      serverUrl = await _prefs.getString(_serverKey);
      final token = await _prefs.getString(_tokenKey);
      if (serverUrl != null && token != null) {
        api = ApiClient(serverUrl!, token: token);
      }
    } catch (_) {
      // Unreadable storage: start logged out.
    }
    loaded = true;
    notifyListeners();
  }

  Future<void> login(String url, String password) async {
    final client = ApiClient(url);
    final token = await client.login(password);
    client.token = token;
    serverUrl = client.baseUrl;
    await _prefs.setString(_serverKey, client.baseUrl);
    await _prefs.setString(_tokenKey, token);
    api = client;
    notifyListeners();
  }

  /// Forgets the session; [revoke] also invalidates it on the server.
  Future<void> logout({bool revoke = true}) async {
    final current = api;
    api = null;
    await _prefs.remove(_tokenKey);
    notifyListeners();
    if (revoke && current != null) {
      try {
        await current.logout();
      } catch (_) {
        // Already gone on the server, or unreachable: nothing to do.
      }
    }
  }
}
