import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../state/reader_controller.dart';
import '../util/server_address.dart';
import '../util/time_format.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.api,
    required this.controller,
    required this.onLogout,
  });

  final ApiClient api;
  final ReaderController controller;
  final VoidCallback onLogout;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  OutlookStatus? _outlook;
  String? _outlookLoadError;
  final _folder = TextEditingController();
  bool _busy = false;
  Timer? _poll;

  ApiClient get _api => widget.api;

  @override
  void initState() {
    super.initState();
    _loadOutlook();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _folder.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _loadOutlook() async {
    try {
      final status = await _api.outlookStatus();
      if (!mounted) return;
      setState(() {
        _outlook = status;
        _outlookLoadError = null;
        if (_folder.text.isEmpty) _folder.text = status.folder;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _outlookLoadError = e.message);
    }
  }

  /// Runs an action with the buttons disabled, reporting errors.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on ApiException catch (e) {
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectOutlook() => _run(() async {
        final url = await _api.outlookConnectUrl();
        final opened = await launchUrl(Uri.parse(url),
            mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank');
        if (!opened) {
          _toast("Impossible d'ouvrir le navigateur.");
          return;
        }
        // Watch for the end of the sign-in, done in the browser.
        _poll?.cancel();
        final started = DateTime.now();
        _poll = Timer.periodic(const Duration(seconds: 3), (timer) async {
          if (DateTime.now().difference(started) > const Duration(minutes: 5)) {
            timer.cancel();
            return;
          }
          await _loadOutlook();
          if (_outlook?.connected ?? false) {
            timer.cancel();
            _toast('Outlook est connecté.');
            widget.controller.loadFeeds();
          }
        });
      });

  Future<void> _syncOutlook() => _run(_doSync);

  Future<void> _doSync() async {
    try {
      final (added, status) = await _api.outlookSync();
      if (mounted) setState(() => _outlook = status);
      _toast(added == 0
          ? 'Aucune nouvelle newsletter.'
          : '$added nouvelle${added > 1 ? 's' : ''} newsletter${added > 1 ? 's' : ''}.');
    } on ApiException {
      await _loadOutlook(); // shows the error recorded by the server
      rethrow;
    }
    await widget.controller.loadFeeds();
  }

  Future<void> _saveFolder() => _run(() async {
        final status = await _api.outlookSetFolder(_folder.text.trim());
        setState(() => _outlook = status);
        if (status.connected) {
          await _doSync();
        } else {
          _toast('Dossier enregistré.');
        }
      });

  Future<void> _disconnectOutlook() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Déconnecter Outlook ?'),
        content: const Text(
            'Les newsletters déjà importées restent dans Veille, mais les '
            'nouvelles ne seront plus récupérées.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Déconnecter')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      final status = await _api.outlookDisconnect();
      setState(() => _outlook = status);
    });
  }

  Future<void> _importOpml() => _run(() async {
        final file = await FilePicker.pickFile(
          dialogTitle: 'Choisir un fichier OPML',
          type: FileType.any,
        );
        if (file == null) return;
        final bytes = await file.readAsBytes();
        final result = await _api.importOpml(utf8.decode(bytes, allowMalformed: true));
        _toast(result.added == 0
            ? 'Aucun nouveau flux (${result.skipped} déjà suivi${result.skipped > 1 ? 's' : ''}).'
            : '${result.added} flux ajouté${result.added > 1 ? 's' : ''}'
                '${result.skipped > 0 ? ', ${result.skipped} déjà suivi${result.skipped > 1 ? 's' : ''}' : ''}. '
                'Les articles arrivent dans quelques instants.');
        await widget.controller.loadFeeds();
        // Feeds are fetched in the background: reload once they had time.
        Future<void>.delayed(const Duration(seconds: 8), () async {
          await widget.controller.loadFeeds();
          await widget.controller.loadItems();
        });
      });

  Future<void> _addFeed() async {
    final feed = await showDialog<Feed>(
      context: context,
      builder: (_) => AddFeedDialog(api: _api, categories: widget.controller.categories),
    );
    if (feed == null) return;
    _toast('« ${feed.title} » ajouté.');
    await widget.controller.loadFeeds();
    await widget.controller.loadItems();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rssCount = widget.controller.rssFeeds.length;
    final failing = widget.controller.rssFeeds.where((f) => f.lastError != null).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Réglages')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const _Header('Newsletters · Outlook'),
                _Section(children: [_outlookSection(theme)]),
                const _Header('Flux RSS'),
                _Section(children: [
                  ListTile(
                    leading: const Icon(Icons.upload_file),
                    title: const Text('Importer un fichier OPML'),
                    subtitle: const Text('Les dossiers du fichier deviennent des catégories.'),
                    onTap: _busy ? null : _importOpml,
                  ),
                  ListTile(
                    leading: const Icon(Icons.add_link),
                    title: const Text('Ajouter un flux'),
                    subtitle: const Text("Adresse du flux ou simplement du site."),
                    onTap: _busy ? null : _addFeed,
                  ),
                  ListTile(
                    leading: const Icon(Icons.rss_feed),
                    title: Text('$rssCount flux suivi${rssCount > 1 ? 's' : ''}'),
                    subtitle: failing == 0
                        ? null
                        : Text('$failing en erreur (icône rouge dans la liste des sources).',
                            style: TextStyle(color: theme.colorScheme.error)),
                  ),
                ]),
                const _Header('Compte'),
                _Section(children: [
                  ListTile(
                    leading: const Icon(Icons.dns_outlined),
                    title: const Text('Serveur'),
                    subtitle: Text(_api.baseUrl),
                  ),
                  ListTile(
                    leading: const Icon(Icons.logout),
                    title: const Text('Se déconnecter'),
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onLogout();
                    },
                  ),
                ]),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _outlookSection(ThemeData theme) {
    final status = _outlook;
    final colors = theme.colorScheme;
    if (status == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: _outlookLoadError == null
            ? const Center(child: CircularProgressIndicator())
            : Text(_outlookLoadError!, style: TextStyle(color: colors.error)),
      );
    }

    if (!status.configured) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text("Outlook n'est pas encore configuré sur le serveur.",
              style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          const Text(
              'Enregistrez une application dans le portail Microsoft Entra, puis '
              'renseignez MS_CLIENT_ID et MS_CLIENT_SECRET dans le fichier .env du '
              'serveur (voir docs/outlook.md). Adresse de redirection à déclarer :'),
          const SizedBox(height: 8),
          if (status.redirectUri != null) _CopyableText(status.redirectUri!),
        ]),
      );
    }

    final lastSync = status.lastSyncAt;
    // Microsoft only sends the sign-in back to the redirect address: when it
    // is http://localhost, the sign-in must start on the server's computer.
    final redirect = Uri.tryParse(status.redirectUri ?? '');
    final here = Uri.tryParse(_api.baseUrl);
    final signInOnServer = !status.connected &&
        redirect != null &&
        here != null &&
        isLoopbackHost(redirect.host) &&
        !isLoopbackHost(here.host);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(status.connected ? Icons.check_circle : Icons.link_off,
              color: status.connected ? Colors.green.shade600 : colors.outline),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              status.connected ? 'Connecté : ${status.account ?? ''}' : 'Aucun compte connecté',
              style: theme.textTheme.titleSmall,
            ),
          ),
        ]),
        const SizedBox(height: 12),
        const Text(
            'Veille importe les mails du dossier ci-dessous, une source par '
            "expéditeur. Créez une règle Outlook qui range vos newsletters dans ce "
            'dossier.'),
        const SizedBox(height: 16),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: TextField(
              controller: _folder,
              decoration: const InputDecoration(
                labelText: 'Dossier Outlook',
                helperText: 'À la racine ou dans la boîte de réception',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (_) => _saveFolder(),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.tonal(
            onPressed: _busy ? null : _saveFolder,
            child: const Text('Enregistrer'),
          ),
        ]),
        if (status.lastError != null) ...[
          const SizedBox(height: 12),
          Text(status.lastError!, style: TextStyle(color: colors.error)),
        ] else if (lastSync != null) ...[
          const SizedBox(height: 12),
          Text('Dernière synchronisation : ${formatRelative(lastSync)}',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
        ],
        if (signInOnServer) ...[
          const SizedBox(height: 16),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.computer, size: 20, color: colors.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Connectez le compte depuis le navigateur de l’ordinateur qui fait '
                'tourner le serveur (${redirect.origin}) : Microsoft renvoie vers '
                '${status.redirectUri}, une adresse qui ne fonctionne que sur cet '
                'ordinateur. Les newsletters apparaîtront ensuite ici aussi.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ]),
        ],
        const SizedBox(height: 16),
        Wrap(spacing: 12, runSpacing: 8, children: [
          if (!status.connected)
            FilledButton.icon(
              onPressed: _busy ? null : _connectOutlook,
              icon: const Icon(Icons.login),
              label: const Text('Connecter mon compte Outlook'),
            )
          else ...[
            FilledButton.icon(
              onPressed: _busy ? null : _syncOutlook,
              icon: const Icon(Icons.sync),
              label: const Text('Synchroniser maintenant'),
            ),
            OutlinedButton(
              onPressed: _busy ? null : _disconnectOutlook,
              child: const Text('Déconnecter'),
            ),
          ],
        ]),
        if (!status.connected && _poll != null && _poll!.isActive) ...[
          const SizedBox(height: 12),
          Text('Terminez la connexion dans le navigateur, cette page se mettra à jour.',
              style: theme.textTheme.bodySmall),
        ],
      ]),
    );
  }
}

class AddFeedDialog extends StatefulWidget {
  const AddFeedDialog({super.key, required this.api, required this.categories});
  final ApiClient api;
  final List<String> categories;

  @override
  State<AddFeedDialog> createState() => _AddFeedDialogState();
}

class _AddFeedDialogState extends State<AddFeedDialog> {
  final _url = TextEditingController();

  /// Text field created by [Autocomplete] for the category.
  TextEditingController? _category;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _url.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final feed = await widget.api.addFeed(_url.text, category: _category?.text);
      if (mounted) Navigator.of(context).pop(feed);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ajouter un flux'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: _url,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Adresse',
              hintText: 'https://exemple.fr/feed',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 12),
          Autocomplete<String>(
            optionsBuilder: (value) => widget.categories.where(
                (c) => c.toLowerCase().contains(value.text.toLowerCase())),
            fieldViewBuilder: (context, controller, focusNode, onSubmit) {
              _category = controller;
              return TextField(
                controller: controller,
                focusNode: focusNode,
                decoration: const InputDecoration(
                  labelText: 'Catégorie (facultatif)',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _submit(),
              );
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Annuler')),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Ajouter'),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 16, 8),
      child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

class _CopyableText extends StatelessWidget {
  const _CopyableText(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Expanded(child: SelectableText(text, style: const TextStyle(fontFamily: 'monospace'))),
      IconButton(
        tooltip: 'Copier',
        icon: const Icon(Icons.copy, size: 18),
        onPressed: () => Clipboard.setData(ClipboardData(text: text)),
      ),
    ]);
  }
}
