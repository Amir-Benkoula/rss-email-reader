import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../state/reader_controller.dart';
import 'item_list.dart';
import 'reader_view.dart';
import 'settings_screen.dart';
import 'sidebar.dart';

enum _Layout { narrow, medium, wide }

/// Main screen: sources, item list and reader, laid out according to the
/// available width (one, two or three panes).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.api, required this.onLogout});

  final ApiClient api;
  final Future<void> Function({bool revoke}) onLogout;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final ReaderController _controller = ReaderController(
    widget.api,
    onUnauthorized: () => widget.onLogout(revoke: false),
  );
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  _Layout _layout = _Layout.wide;

  @override
  void initState() {
    super.initState();
    _controller.init();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _closeDrawer() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) scaffold.closeDrawer();
  }

  Future<void> _openSettings() async {
    _closeDrawer();
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => SettingsScreen(
        api: widget.api,
        controller: _controller,
        onLogout: () => widget.onLogout(),
      ),
    ));
    await _controller.init();
  }

  Future<void> _openItem(Item item) async {
    final opening = _controller.open(item);
    if (_layout != _Layout.narrow) return opening;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ReaderPage(controller: _controller),
    ));
    _controller.closeItem();
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    Item? opened() => _controller.openedItem;
    return {
      const SingleActivator(LogicalKeyboardKey.keyJ): () => _controller.openAdjacent(1),
      const SingleActivator(LogicalKeyboardKey.keyK): () => _controller.openAdjacent(-1),
      const SingleActivator(LogicalKeyboardKey.keyS): () {
        final item = opened();
        if (item != null) _controller.setStarred(item, !item.isStarred);
      },
      const SingleActivator(LogicalKeyboardKey.keyM): () {
        final item = opened();
        if (item != null) _controller.setRead(item, !item.isRead);
      },
      const SingleActivator(LogicalKeyboardKey.keyR): () => _controller.refresh(),
    };
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      _layout = width >= 1100
          ? _Layout.wide
          : width >= 720
              ? _Layout.medium
              : _Layout.narrow;

      final sidebar = Sidebar(
        controller: _controller,
        onSelected: _closeDrawer,
        onOpenSettings: _openSettings,
      );
      final list = ItemListPane(
        controller: _controller,
        onMenu: _layout == _Layout.wide
            ? null
            : () => _scaffoldKey.currentState?.openDrawer(),
        onOpen: _openItem,
        onOpenSettings: _openSettings,
        highlightOpened: _layout != _Layout.narrow,
      );

      final Widget body = switch (_layout) {
        _Layout.wide => Row(children: [
            SizedBox(width: 290, child: sidebar),
            const VerticalDivider(width: 1),
            SizedBox(width: 430, child: list),
            const VerticalDivider(width: 1),
            Expanded(child: ReaderPane(controller: _controller)),
          ]),
        _Layout.medium => Row(children: [
            SizedBox(width: (width * 0.42).clamp(320, 400), child: list),
            const VerticalDivider(width: 1),
            Expanded(child: ReaderPane(controller: _controller)),
          ]),
        _Layout.narrow => list,
      };

      return CallbackShortcuts(
        bindings: _shortcuts,
        child: Focus(
          autofocus: true,
          child: Scaffold(
            key: _scaffoldKey,
            drawer: _layout == _Layout.wide ? null : Drawer(child: sidebar),
            body: body,
          ),
        ),
      );
    });
  }
}
