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

  final Config config;
  try {
    config = Config.load();
  } on ConfigException catch (e) {
    stderr.writeln('Configuration invalide : $e');
    stderr.writeln('Voir server/.env.example.');
    exit(64);
  }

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

  final server = await shelf_io.serve(api.handler, config.host, config.port);
  server.autoCompress = true;
  feeds.start(config.refreshInterval);

  final log = Logger('server');
  log.info('Veille écoute sur http://${config.host}:${config.port} '
      '(base : ${config.dbPath})');
  log.info(outlook.isConfigured
      ? 'Outlook configuré, adresse de retour : ${config.outlookRedirectUri}'
      : 'Outlook non configuré (MS_CLIENT_ID / MS_CLIENT_SECRET absents).');
  if (config.webDir != null) log.info('Application web servie depuis ${config.webDir}');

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
