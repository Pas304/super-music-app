import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/web_player_stub.dart'
    if (dart.library.js_interop) '../audio/web_player.dart';
import '../core/app_controller.dart';
import 'artist_page.dart';
import 'equalizer_page.dart';
import 'home_page.dart';
import 'import_dialog.dart';
import 'library_page.dart';
import 'player_bar.dart';
import 'playlists_page.dart';
import 'search_page.dart';
import 'settings_page.dart';
import 'video_panel.dart';

const _destinations = [
  (icon: Icons.home, label: 'Home', page: HomePage()),
  (icon: Icons.library_music, label: 'Library', page: LibraryPage()),
  (icon: Icons.search, label: 'Search', page: SearchPage()),
  (icon: Icons.queue_music, label: 'Playlists', page: PlaylistsPage()),
  // Its filters belong to the engine of the apps.
  if (!kIsWeb)
    (icon: Icons.equalizer, label: 'Equalizer', page: EqualizerPage()),
  (icon: Icons.settings, label: 'Settings', page: SettingsPage()),
];

/// Sidebar and bottom player bar when wide; mini-player and bottom navigation
/// when narrow. Decided by width, so a small desktop window adapts too.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  static const desktopWidth = 720.0;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  StreamSubscription<String>? _errors;
  // Keeps page state when the window crosses the layout breakpoint.
  final _pagesKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => onShared(_receive));
  }

  void _receive(String text) {
    if (!mounted) return;
    if (text.startsWith('http')) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ImportDialog(link: text),
      );
    } else {
      AppScope.of(context).sharedSearch = text;
      _select(_destinations.indexWhere((d) => d.page is SearchPage));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _errors ??= AppScope.of(context).player.errors.listen((message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    });
  }

  @override
  void dispose() {
    _errors?.cancel();
    super.dispose();
  }

  void _select(int index) {
    AppScope.of(context).openArtist(null);
    setState(() => _index = index);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = app.theme;
    final pages = SafeArea(
      key: _pagesKey,
      bottom: false,
      child: RefreshIndicator(
        onRefresh: app.cloud.sync,
        child: IndexedStack(
          index: app.artist == null ? _index : _destinations.length,
          children: [
            for (final (i, d) in _destinations.indexed)
              // A hidden page should not keep animating.
              TickerMode(
                enabled: i == _index && app.artist == null,
                child: d.page,
              ),
            if (app.artist case final name?)
              ArtistPage(name, key: ValueKey(name)),
          ],
        ),
      ),
    );

    if (MediaQuery.sizeOf(context).width < AppShell.desktopWidth) {
      return Scaffold(
        extendBody: true,
        body: pages,
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VideoPanel(),
            const MiniPlayer(),
            NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: _select,
              destinations: [
                for (final d in _destinations)
                  NavigationDestination(icon: Icon(d.icon), label: d.label),
              ],
            ),
          ],
        ),
      );
    }

    final sidebar = Material(
      color: theme.sidebar,
      child: SizedBox(
        width: theme.sidebarWidth,
        child: ListView(
          // Room for the floating player.
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 120),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
              child: Text(
                'Super Music',
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            for (final (i, d) in _destinations.indexed)
              ListTile(
                leading: Icon(d.icon),
                title: Text(d.label),
                selected: i == _index,
                onTap: () => _select(i),
              ),
          ],
        ),
      ),
    );
    return Scaffold(
      // Pages scroll behind the glass player and pad their end by its height.
      extendBody: true,
      body: Row(
        children: [
          if (!theme.sidebarOnRight) sidebar,
          Expanded(child: pages),
          if (theme.sidebarOnRight) sidebar,
        ],
      ),
      bottomNavigationBar: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [VideoPanel(), PlayerBar()],
      ),
    );
  }
}
