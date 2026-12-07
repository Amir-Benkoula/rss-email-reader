import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state/reader_controller.dart';

/// List of sources: everything, favourites, newsletters (one per sender) and
/// RSS feeds grouped by category.
class Sidebar extends StatefulWidget {
  const Sidebar({
    super.key,
    required this.controller,
    required this.onSelected,
    required this.onOpenSettings,
  });

  final ReaderController controller;
  final VoidCallback onSelected;
  final VoidCallback onOpenSettings;

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  final _expanded = <String>{};
  bool _newslettersExpanded = true;

  ReaderController get _c => widget.controller;

  void _select(Selection selection) {
    _c.select(selection);
    widget.onSelected();
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: _c, builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final theme = Theme.of(context);
    final newsletters = _c.newsletterFeeds
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    final rss = _c.rssFeeds;
    final categories = _c.categories;
    final uncategorized = rss.where((f) => f.category == null).toList();

    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SafeArea(
        right: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 8, 8),
              child: Row(children: [
                Icon(Icons.rss_feed, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Text('Veille', style: theme.textTheme.titleLarge),
                const Spacer(),
                IconButton(
                  tooltip: 'Réglages',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: widget.onOpenSettings,
                ),
              ]),
            ),
            _NavTile(
              icon: Icons.inbox_outlined,
              label: 'Tous les articles',
              count: _c.totalUnread,
              selected: _c.selection == Selection.all,
              onTap: () => _select(Selection.all),
            ),
            _NavTile(
              icon: Icons.star_outline,
              label: 'Favoris',
              selected: _c.selection == Selection.starredItems,
              onTap: () => _select(Selection.starredItems),
            ),
            const _SectionTitle('Newsletters'),
            if (newsletters.isEmpty)
              _NavTile(
                icon: Icons.add_link,
                label: 'Connecter Outlook',
                onTap: widget.onOpenSettings,
              )
            else ...[
              _NavTile(
                icon: Icons.mail_outline,
                label: 'Toutes les newsletters',
                count: _c.unreadOfKind('newsletter'),
                selected: _c.selection == Selection.newsletters,
                onTap: () => _select(Selection.newsletters),
                expanded: _newslettersExpanded,
                onToggle: () =>
                    setState(() => _newslettersExpanded = !_newslettersExpanded),
              ),
              if (_newslettersExpanded)
                for (final feed in newsletters) _feedTile(feed, indent: 1),
            ],
            const _SectionTitle('Flux RSS'),
            if (rss.isEmpty)
              _NavTile(
                icon: Icons.upload_file,
                label: 'Importer un fichier OPML',
                onTap: widget.onOpenSettings,
              )
            else ...[
              _NavTile(
                icon: Icons.rss_feed,
                label: 'Tous les flux',
                count: _c.unreadOfKind('rss'),
                selected: _c.selection == Selection.rss,
                onTap: () => _select(Selection.rss),
              ),
              for (final category in categories) ...[
                _NavTile(
                  icon: Icons.folder_outlined,
                  label: category,
                  count: _c.unreadOfCategory(category),
                  selected: _c.selection == Selection.category(category),
                  onTap: () => _select(Selection.category(category)),
                  expanded: _expanded.contains(category),
                  onToggle: () => setState(() {
                    if (!_expanded.remove(category)) _expanded.add(category);
                  }),
                ),
                if (_expanded.contains(category))
                  for (final feed in rss.where((f) => f.category == category))
                    _feedTile(feed, indent: 1),
              ],
              for (final feed in uncategorized) _feedTile(feed),
            ],
          ],
        ),
      ),
    );
  }

  Widget _feedTile(Feed feed, {int indent = 0}) {
    final theme = Theme.of(context);
    return _NavTile(
      leading: CircleAvatar(
        radius: 11,
        backgroundColor: theme.colorScheme.secondaryContainer,
        child: Text(
          feed.title.isEmpty ? '?' : feed.title.characters.first.toUpperCase(),
          style: theme.textTheme.labelSmall
              ?.copyWith(color: theme.colorScheme.onSecondaryContainer),
        ),
      ),
      label: feed.title,
      count: feed.unreadCount,
      indent: indent,
      error: feed.lastError,
      selected: _c.selection.feedId == feed.id,
      onTap: () => _select(Selection.feed(feed)),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 16, 6),
      child: Text(
        text.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          letterSpacing: 1.1,
        ),
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile({
    this.icon,
    this.leading,
    required this.label,
    this.count = 0,
    this.selected = false,
    required this.onTap,
    this.indent = 0,
    this.error,
    this.expanded,
    this.onToggle,
  });

  final IconData? icon;
  final Widget? leading;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final int indent;
  final String? error;

  /// When not null, a chevron shows / hides the children of this entry.
  final bool? expanded;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final Widget? trailing = error != null
        ? Tooltip(
            message: error!,
            child: Icon(Icons.error_outline, size: 18, color: colors.error),
          )
        : count > 0
            ? Text('$count',
                style: theme.textTheme.labelMedium?.copyWith(
                    color: selected
                        ? colors.onSecondaryContainer
                        : colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600))
            : null;

    return Padding(
      padding: EdgeInsets.fromLTRB(8.0 + 16 * indent, 1, 8, 1),
      child: ListTile(
        dense: true,
        visualDensity: const VisualDensity(vertical: -1),
        shape: const StadiumBorder(),
        selected: selected,
        selectedTileColor: colors.secondaryContainer,
        selectedColor: colors.onSecondaryContainer,
        contentPadding: const EdgeInsets.only(left: 12, right: 16),
        minLeadingWidth: 24,
        horizontalTitleGap: 12,
        leading: expanded != null
            ? InkResponse(
                radius: 18,
                onTap: onToggle,
                child: Icon(expanded! ? Icons.expand_more : Icons.chevron_right,
                    size: 22),
              )
            : (leading ?? (icon == null ? null : Icon(icon, size: 22))),
        title: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: count > 0 || selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? colors.onSecondaryContainer : null,
          ),
        ),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }
}
