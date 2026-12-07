import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/models.dart';
import '../state/reader_controller.dart';
import '../util/time_format.dart';

Future<bool> _openExternal(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https') || uri.isScheme('mailto'))) {
    return false;
  }
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Reader with its toolbar, shown next to the list on wide screens.
class ReaderPane extends StatelessWidget {
  const ReaderPane({super.key, required this.controller});
  final ReaderController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final item = controller.openedItem;
        if (item == null) {
          final theme = Theme.of(context);
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.chrome_reader_mode_outlined, size: 56, color: theme.colorScheme.outlineVariant),
              const SizedBox(height: 12),
              Text('Choisissez un article à lire.',
                  style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 6),
              Text('Raccourcis : j / k pour naviguer, s favori, m lu / non lu, r rafraîchir',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
            ]),
          );
        }
        return Column(children: [
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: SizedBox(
              height: 56,
              child: Row(children: [
                const SizedBox(width: 8),
                ...readerActions(context, controller, item, withNavigation: true),
                const SizedBox(width: 8),
              ]),
            ),
          ),
          const Divider(height: 1),
          Expanded(child: ReaderView(controller: controller)),
        ]);
      },
    );
  }
}

/// Full-screen reader for phones.
class ReaderPage extends StatelessWidget {
  const ReaderPage({super.key, required this.controller});
  final ReaderController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final item = controller.openedItem;
        return Scaffold(
          appBar: AppBar(
            actions: item == null ? null : readerActions(context, controller, item),
          ),
          body: ReaderView(controller: controller),
          bottomNavigationBar: item == null
              ? null
              : BottomAppBar(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(children: [
                    TextButton.icon(
                      onPressed: () => controller.openAdjacent(-1),
                      icon: const Icon(Icons.chevron_left),
                      label: const Text('Précédent'),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => controller.openAdjacent(1),
                      icon: const Icon(Icons.chevron_right),
                      label: const Text('Suivant'),
                      iconAlignment: IconAlignment.end,
                    ),
                  ]),
                ),
        );
      },
    );
  }
}

List<Widget> readerActions(BuildContext context, ReaderController controller, Item item,
    {bool withNavigation = false}) {
  final index = controller.items.indexWhere((i) => i.id == item.id);
  return [
    if (withNavigation) ...[
      IconButton(
        tooltip: 'Précédent (k)',
        onPressed: index > 0 ? () => controller.openAdjacent(-1) : null,
        icon: const Icon(Icons.keyboard_arrow_up),
      ),
      IconButton(
        tooltip: 'Suivant (j)',
        onPressed: index >= 0 && index < controller.items.length - 1
            ? () => controller.openAdjacent(1)
            : null,
        icon: const Icon(Icons.keyboard_arrow_down),
      ),
      const Spacer(),
    ],
    IconButton(
      tooltip: item.isStarred ? 'Retirer des favoris (s)' : 'Ajouter aux favoris (s)',
      onPressed: () => controller.setStarred(item, !item.isStarred),
      icon: Icon(item.isStarred ? Icons.star : Icons.star_border,
          color: item.isStarred ? Colors.amber.shade700 : null),
    ),
    IconButton(
      tooltip: item.isRead ? 'Marquer comme non lu (m)' : 'Marquer comme lu (m)',
      onPressed: () => controller.setRead(item, !item.isRead),
      icon: Icon(item.isRead ? Icons.mark_email_unread_outlined : Icons.drafts_outlined),
    ),
    if (item.url != null)
      IconButton(
        tooltip: item.isNewsletter ? 'Ouvrir dans Outlook' : "Ouvrir l'article original",
        onPressed: () => _openExternal(item.url!),
        icon: const Icon(Icons.open_in_new),
      ),
  ];
}

/// The article itself: header and HTML content.
class ReaderView extends StatelessWidget {
  const ReaderView({super.key, required this.controller});
  final ReaderController controller;

  @override
  Widget build(BuildContext context) {
    final item = controller.openedItem;
    if (item == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final content = item.content;
    final meta = [
      if (item.author != null && item.author!.isNotEmpty) item.author!,
      formatFull(item.publishedAt),
    ].join(' · ');

    Widget body;
    if (controller.openedItemError != null) {
      body = Text(controller.openedItemError!, style: TextStyle(color: colors.error));
    } else if (content != null && content.trim().isNotEmpty) {
      body = HtmlWidget(
        content,
        key: ValueKey('html-${item.id}'),
        baseUrl: item.url == null ? null : Uri.tryParse(item.url!),
        factoryBuilder: _ReaderWidgetFactory.new,
        onTapUrl: _openExternal,
        textStyle: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
        customStylesBuilder: (element) {
          if (element.localName == 'img') return {'max-width': '100%', 'height': 'auto'};
          return null;
        },
        onErrorBuilder: (context, element, error) => const SizedBox.shrink(),
      );
    } else if (controller.loadingOpenedItem) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    } else {
      body = Text(item.summary ?? 'Pas de contenu.', style: theme.textTheme.bodyLarge);
    }

    return SelectionArea(
      child: SingleChildScrollView(
        key: PageStorageKey('reader-${item.id}'),
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 48),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(item.isNewsletter ? Icons.mail_outline : Icons.rss_feed,
                    size: 16, color: colors.primary),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(item.feedTitle,
                      style: theme.textTheme.labelLarge?.copyWith(color: colors.primary)),
                ),
              ]),
              const SizedBox(height: 10),
              Text(item.title, style: theme.textTheme.headlineSmall?.copyWith(height: 1.25)),
              const SizedBox(height: 8),
              Text(meta, style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
              const Divider(height: 32),
              body,
              if (item.url != null) ...[
                const SizedBox(height: 32),
                OutlinedButton.icon(
                  onPressed: () => _openExternal(item.url!),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(item.isNewsletter ? 'Ouvrir dans Outlook' : "Lire l'article sur le site"),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// On the web, images from servers without CORS headers cannot be fetched
/// by Flutter; fall back to a plain <img> element for those.
class _ReaderWidgetFactory extends WidgetFactory {
  @override
  ImageProvider? imageProviderFromNetwork(String url) => url.isEmpty
      ? null
      : NetworkImage(url, webHtmlElementStrategy: WebHtmlElementStrategy.fallback);
}
