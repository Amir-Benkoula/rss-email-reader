import 'dart:io';

/// Settings for the Microsoft (Outlook) integration.
class MicrosoftConfig {
  MicrosoftConfig({
    required this.clientId,
    required this.clientSecret,
    required this.tenant,
  });

  final String clientId;
  final String clientSecret;

  /// `common` (work + personal accounts), `consumers` (personal accounts
  /// only) or a tenant id.
  final String tenant;
}

class ConfigException implements Exception {
  ConfigException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Server configuration, read from environment variables (and from an
/// optional `.env` file in the working directory, see [Config.load]).
class Config {
  Config({
    required this.appPassword,
    this.host = '0.0.0.0',
    this.port = 8080,
    this.dbPath = 'data/veille.db',
    this.publicUrl = 'http://localhost:8080',
    this.corsOrigins = const [],
    this.webDir,
    this.refreshInterval = const Duration(minutes: 20),
    this.microsoft,
    this.outlookFolder = 'Newsletters',
    this.outlookInitialDays = 30,
  });

  final String appPassword;
  final String host;
  final int port;
  final String dbPath;

  /// Public base URL of this server, used to build the OAuth redirect URI.
  final String publicUrl;

  /// Extra origins allowed by CORS (the Flutter dev server for instance).
  /// `http://localhost:*` and `http://127.0.0.1:*` are always allowed.
  final List<String> corsOrigins;

  /// Folder containing the Flutter web build to serve, if any.
  final String? webDir;

  final Duration refreshInterval;
  final MicrosoftConfig? microsoft;

  /// Default Outlook folder whose mails are shown as newsletters.
  final String outlookFolder;

  /// How far back the first Outlook synchronisation goes.
  final int outlookInitialDays;

  String get outlookRedirectUri =>
      '${publicUrl.replaceAll(RegExp(r'/+$'), '')}/api/outlook/callback';

  static Config load({Map<String, String>? environment, String envFile = '.env'}) {
    final env = <String, String>{
      ..._readEnvFile(envFile),
      ...(environment ?? Platform.environment),
    };

    String? get(String key) {
      final value = env[key]?.trim();
      return (value == null || value.isEmpty) ? null : value;
    }

    int intValue(String key, int fallback) {
      final raw = get(key);
      if (raw == null) return fallback;
      final value = int.tryParse(raw);
      if (value == null) throw ConfigException('$key doit être un nombre entier.');
      return value;
    }

    final password = get('APP_PASSWORD');
    if (password == null || password.length < 8) {
      throw ConfigException(
          'APP_PASSWORD manquant ou trop court (8 caractères minimum).');
    }

    MicrosoftConfig? microsoft;
    final clientId = get('MS_CLIENT_ID');
    final clientSecret = get('MS_CLIENT_SECRET');
    if (clientId != null && clientSecret != null) {
      microsoft = MicrosoftConfig(
        clientId: clientId,
        clientSecret: clientSecret,
        tenant: get('MS_TENANT') ?? 'common',
      );
    }

    final port = intValue('PORT', 8080);
    return Config(
      appPassword: password,
      host: get('HOST') ?? '0.0.0.0',
      port: port,
      dbPath: get('DB_PATH') ?? 'data/veille.db',
      publicUrl: get('PUBLIC_URL') ?? 'http://localhost:$port',
      corsOrigins: (get('CORS_ORIGINS') ?? '')
          .split(',')
          .map((o) => o.trim())
          .where((o) => o.isNotEmpty)
          .toList(),
      webDir: get('WEB_DIR'),
      refreshInterval: Duration(minutes: intValue('REFRESH_MINUTES', 20)),
      microsoft: microsoft,
      outlookFolder: get('OUTLOOK_FOLDER') ?? 'Newsletters',
      outlookInitialDays: intValue('OUTLOOK_INITIAL_DAYS', 30),
    );
  }

  /// Minimal `.env` reader: `KEY=VALUE` lines, `#` comments, optional quotes.
  static Map<String, String> _readEnvFile(String path) {
    final file = File(path);
    if (!file.existsSync()) return {};
    final result = <String, String>{};
    for (final rawLine in file.readAsLinesSync()) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim();
      var value = line.substring(eq + 1).trim();
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      result[key] = value;
    }
    return result;
  }
}
