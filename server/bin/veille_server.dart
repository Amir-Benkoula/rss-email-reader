import 'dart:async';
import 'dart:io';

import 'package:http/io_client.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:veille_server/veille_server.dart';

Future<void> main(List<String> args) async {
  Logger.root.level =
      Platform.environment['LOG_LEVEL'] == 'debug' ? Level.FINE : Level.INFO;
  Logger.root.onRecord.listen((record) {
    stdout.writeln('${record.time.toIso8601String()} '
        '${record.level.name.padRight(7)} [${record.loggerName}] ${record.message}'
        '${record.error == null ? '' : ' ${record.error}'}');
  });

  final base = _baseDirectory();
  Config? loaded;
  while (loaded == null) {
    try {
      loaded = Config.load(baseDir: base);
    } on ConfigException catch (e) {
      if (e.missingPassword && stdin.hasTerminal && _askPassword(base)) {
        continue;
      }
      await _fail('Configuration invalide : $e\n'
          'Renseignez-la dans ${File('$base/.env').absolute.path} '
          '(modèle : .env.example).');
    }
  }
  final config = loaded;

  // Honours HTTPS_PROXY / NO_PROXY when they are set.
  final client = IOClient(HttpClient()
    ..findProxy = HttpClient.findProxyFromEnvironment
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 15));
  final store = Store.open(config.dbPath);
  final outlook = OutlookService(store: store, config: config, client: client);
  final feeds = FeedService(
    store: store,
    fetcher: FeedFetcher(client),
    outlook: outlook,
  );
  final api = Api(config: config, store: store, feeds: feeds, outlook: outlook);

  final HttpServer server;
  try {
    server = await shelf_io.serve(api.handler, config.host, config.port);
  } on SocketException catch (e) {
    await _fail('Impossible d’écouter sur le port ${config.port} '
        '(${e.osError?.message ?? e.message}). Veille tourne peut-être déjà, '
        'ou choisissez un autre port avec PORT dans le fichier .env.');
  }
  server.autoCompress = true;
  feeds.start(config.refreshInterval);

  final log = Logger('server');
  log.info('Base de données : ${config.dbPath}');
  log.info(outlook.isConfigured
      ? 'Outlook configuré, adresse de retour : ${config.outlookRedirectUri}'
      : 'Outlook non configuré (MS_CLIENT_ID / MS_CLIENT_SECRET absents).');
  if (config.webDir != null) log.info('Application web servie depuis ${config.webDir}');
  await _printBanner(config);

  Future<void> shutdown(ProcessSignal signal) async {
    log.info('Arrêt…');
    feeds.stop();
    await server.close();
    store.close();
    client.close();
    exit(0);
  }

  ProcessSignal.sigint.watch().listen(shutdown);
  if (!Platform.isWindows) ProcessSignal.sigterm.watch().listen(shutdown);
}

/// Folder holding `.env`, `data/` and `web/`: the working directory when
/// run with `dart run`, else the folder of the packaged server (the parent of
/// its `bin/` folder), so that a double-click works from anywhere.
String _baseDirectory() {
  final executable = File(Platform.resolvedExecutable);
  final name = executable.uri.pathSegments.last.toLowerCase();
  if (name == 'dart' || name == 'dart.exe') return Directory.current.path;
  var dir = executable.parent;
  if (dir.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull == 'bin') {
    dir = dir.parent;
  }
  return dir.path;
}

/// Asks for the password on first launch and saves it in `.env`. Returns
/// false when the input ends before a password was chosen.
bool _askPassword(String base) {
  stdout.writeln('\nPremier lancement de Veille.');
  stdout.writeln("Choisissez le mot de passe qui protégera l'application "
      '(8 caractères minimum, sans accents).');
  while (true) {
    stdout.write('Mot de passe : ');
    final first = _readHidden();
    if (first == null) return false;
    if (first.length < 8) {
      stdout.writeln('Trop court, recommencez.');
      continue;
    }
    // Accented letters may be read with another encoding than the phone
    // uses (Windows console): plain ASCII avoids an unusable password.
    if (first.runes.any((r) => r < 0x20 || r > 0x7e)) {
      stdout.writeln('Utilisez seulement des lettres sans accents, des chiffres '
          'et des symboles.');
      continue;
    }
    stdout.write('Confirmez : ');
    final second = _readHidden();
    if (second == null) return false;
    if (second != first) {
      stdout.writeln('Les deux saisies sont différentes, recommencez.');
      continue;
    }
    final env = File('$base/.env');
    var content = env.existsSync() ? env.readAsStringSync() : '';
    if (content.isNotEmpty && !content.endsWith('\n')) content += '\n';
    env.writeAsStringSync('${content}APP_PASSWORD="$first"\n');
    stdout.writeln('Mot de passe enregistré dans ${env.absolute.path}.\n');
    return true;
  }
}

/// Reads a line without echoing it when the console allows it; null at the
/// end of the input.
String? _readHidden() {
  bool? echo;
  try {
    echo = stdin.echoMode;
    stdin.echoMode = false;
  } on StdinException {
    echo = null; // Not a real console: the input stays visible.
  }
  try {
    return stdin.readLineSync()?.trim();
  } finally {
    if (echo != null) stdin.echoMode = echo;
    stdout.writeln();
  }
}

Future<void> _printBanner(Config config) async {
  final lan = <String>[];
  if (config.host == '0.0.0.0') {
    try {
      for (final interface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final address in interface.addresses) {
          if (!address.isLoopback && !address.isLinkLocal) {
            lan.add('http://${address.address}:${config.port}');
          }
        }
      }
    } on SocketException {
      // No network information: only the local address is shown.
    }
  }
  final line = '─' * 64;
  stdout.writeln('\n$line');
  stdout.writeln('  Veille est lancé.');
  stdout.writeln('  Sur cet ordinateur ........ http://localhost:${config.port}');
  for (final url in lan) {
    stdout.writeln('  Depuis le téléphone ....... $url   (même Wi-Fi)');
  }
  stdout.writeln('  Laissez cette fenêtre ouverte ; Ctrl+C pour arrêter.');
  stdout.writeln('$line\n');
}

/// Reports a fatal error; when started by a double-click, waits for Enter
/// so that the window does not vanish before the message can be read.
Future<Never> _fail(String message) async {
  stderr.writeln('\n$message');
  if (stdin.hasTerminal) {
    stderr.writeln('\nAppuyez sur Entrée pour fermer.');
    stdin.readLineSync();
  }
  exit(1);
}
