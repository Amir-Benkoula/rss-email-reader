import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../state/reader_controller.dart';
import '../util/time_format.dart';

/// The items of the current selection, with its toolbar.
class ItemListPane extends StatefulWidget {
  const ItemListPane({
    super.key,
    required this.controller,
    required this.onOpen,
    required this.onOpenSettings,
    this.onMenu,
    this.highlightOpened = true,
  });

  final ReaderController controller;
  final void Function(Item item) onOpen;
  final VoidCallback onOpenSettings;

  /// Opens the sources drawer (narrow and medium layouts).
  final VoidCallback? onMenu;
  final bool highlightOpened;

  @override
  State<ItemListPane> createState() => _ItemListPaneState();
}

class _ItemListPaneState extends State<ItemListPane> {
  final _scroll = ScrollController();
  String? _shownSelection;

  ReaderController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 800) _c.loadMore();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _refresh() async {
    try {
      final added = await _c.refresh();
      if (!mounted) return;
      _toast(added == null
          ? 'Rafraîchissement en cours sur le serveur…'
          : added == 0
              ? 'Rien de nouveau.'
              : '$added nouvel${added > 1 ? 's' : ''} élément${added > 1 ? 's' : ''}.');
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _markAllRead() async {
    try {
      final count = await _c.markAllRead();
      if (mounted) _toast(count == 0 ? 'Tout était déjà lu.' : '$count marqué${count > 1 ? 's' : ''} comme lu${count > 1 ? 's' : ''}.');
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _deleteFeed(Feed feed) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ne plus suivre ?'),
        content: Text('« ${feed.title} » et ses articles seront supprimés'
            '${feed.isNewsletter ? ' (les mails restent dans Outlook).' : '.'}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Supprimer')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _c.deleteFeed(feed);
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) {
        // Back to the top when another source is chosen.
        if (_shownSelection != _c.selection.key) {
          _shownSelection = _c.selection.key;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scroll.hasClients) _scroll.jumpTo(0);
          });
        }
        final feedId = _c.selection.feedId;
        final feed = feedId == null ? null : _c.feedById(feedId);
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            leading: widget.onMenu == null
                ? null
                : IconButton(
                    tooltip: 'Sources',
                    icon: const Icon(Icons.menu),
                    onPressed: widget.onMenu,
                  ),
            titleSpacing: widget.onMenu == null ? 20 : 0,
            title: Text(feed?.title ?? _c.selection.label,
                overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                tooltip: 'Rafraîchir (r)',
                onPressed: _c.refreshing ? null : _refresh,
                icon: _c.refreshing
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: 'Tout marquer comme lu',
                onPressed: _c.items.any((i) => !i.isRead) ? _markAllRead : null,
                icon: const Icon(Icons.done_all),
              ),
              PopupMenuButton<String>(
                tooltip: "Plus d'actions",
                onSelected: (value) {
                  switch (value) {
                    case 'site':
                      final site = feed?.siteUrl;
                      if (site != null) {
                        launchUrl(Uri.parse(site), mode: LaunchMode.externalApplication);
                      }
                    case 'delete':
                      if (feed != null) _deleteFeed(feed);
                    case 'settings':
                      widget.onOpenSettings();
                  }
                },
                itemBuilder: (context) => [
                  if (feed?.siteUrl != null)
                    const PopupMenuItem(value: 'site', child: Text('Ouvrir le site')),
                  if (feed != null)
                    const PopupMenuItem(value: 'delete', child: Text('Ne plus suivre')),
                  const PopupMenuItem(value: 'settings', child: Text('Réglages')),
                ],
              ),
            ],
          ),
          body: Column(children: [
            _FilterBar(controller: _c),
            if (feed?.lastError != null)
              _ErrorBanner(message: 'Dernière mise à jour impossible : ${feed!.lastError}'),
            const Divider(height: 1),
            Expanded(child: _buildList(context)),
          ]),
        );
      },
    );
  }

  Widget _buildList(BuildContext context) {
    if (_c.items.isEmpty) {
      if (_c.loadingItems) {
        return const Center(child: CircularProgressIndicator());
      }
      if (_c.itemsError != null) {
        return _EmptyState(
          icon: Icons.cloud_off,
          message: _c.itemsError!,
          action: FilledButton.tonal(onPressed: _c.loadItems, child: const Text('Réessayer')),
        );
      }
      if (_c.feeds.isEmpty) {
        return _EmptyState(
          icon: Icons.auto_awesome_outlined,
          message: 'Bienvenue ! Importez votre fichier OPML ou connectez Outlook '
              'pour commencer.',
          action: FilledButton(onPressed: widget.onOpenSettings, child: const Text('Ouvrir les réglages')),
        );
      }
      return _EmptyState(
        icon: _c.selection.starred ? Icons.star_outline : Icons.check_circle_outline,
        message: _c.selection.starred
            ? 'Aucun favori pour le moment.'
            : _c.unreadOnly
                ? 'Tout est lu.'
                : 'Aucun article ici.',
        action: _c.unreadOnly && !_c.selection.starred
            ? TextButton(onPressed: () => _c.setUnreadOnly(false), child: const Text('Afficher les articles lus'))
            : null,
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _c.items.length + (_c.hasMore ? 1 : 0),
        separatorBuilder: (_, _) => const Divider(height: 1, indent: 16, endIndent: 16),
        itemBuilder: (context, index) {
          if (index >= _c.items.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          final item = _c.items[index];
          return ItemTile(
            item: item,
            selected: widget.highlightOpened && _c.openedItem?.id == item.id,
            onTap: () => widget.onOpen(item),
            onToggleStar: () => _c.setStarred(item, !item.isStarred),
          );
        },
      ),
    );
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.controller});
  final ReaderController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (controller.selection.starred) return const SizedBox(height: 4);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(children: [
        Expanded(
          child: Wrap(spacing: 8, runSpacing: 4, children: [
            ChoiceChip(
              label: const Text('Non lus'),
              selected: controller.unreadOnly,
              onSelected: (_) => controller.setUnreadOnly(true),
              visualDensity: VisualDensity.compact,
            ),
            ChoiceChip(
              label: const Text('Tous'),
              selected: !controller.unreadOnly,
              onSelected: (_) => controller.setUnreadOnly(false),
              visualDensity: VisualDensity.compact,
            ),
          ]),
        ),
        const SizedBox(width: 8),
        if (controller.loadingItems && controller.items.isNotEmpty)
          const SizedBox.square(
              dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        if (!controller.loadingItems)
          Text(
            '${controller.items.length}${controller.hasMore ? '+' : ''} '
            'article${controller.items.length > 1 ? 's' : ''}',
            style: theme.textTheme.labelMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
      ]),
    );
  }
}

class ItemTile extends StatelessWidget {
  const ItemTile({
    super.key,
    required this.item,
    required this.selected,
    required this.onTap,
    required this.onToggleStar,
  });

  final Item item;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onToggleStar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted = colors.onSurfaceVariant;
    return Material(
      color: selected ? colors.secondaryContainer.withValues(alpha: 0.6) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: item.isRead ? Colors.transparent : colors.primary,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(item.isNewsletter ? Icons.mail_outline : Icons.rss_feed,
                      size: 14, color: colors.primary),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(item.feedTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(color: colors.primary)),
                  ),
                  const SizedBox(width: 8),
                  Text(formatRelative(item.publishedAt),
                      style: theme.textTheme.labelSmall?.copyWith(color: muted)),
                ]),
                const SizedBox(height: 4),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: item.isRead ? FontWeight.w400 : FontWeight.w600,
                    color: item.isRead ? muted : colors.onSurface,
                    height: 1.3,
                  ),
                ),
                if (item.summary != null) ...[
                  const SizedBox(height: 4),
                  Text(item.summary!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: muted, height: 1.35)),
                ],
              ]),
            ),
            IconButton(
              tooltip: item.isStarred ? 'Retirer des favoris' : 'Ajouter aux favoris',
              visualDensity: VisualDensity.compact,
              onPressed: onToggleStar,
              icon: Icon(item.isStarred ? Icons.star : Icons.star_border,
                  size: 20, color: item.isStarred ? Colors.amber.shade700 : muted.withValues(alpha: 0.5)),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: colors.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(message, style: TextStyle(color: colors.onErrorContainer, fontSize: 13)),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.icon, required this.message, this.action});
  final IconData icon;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 48, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ]),
      ),
    );
  }
}
