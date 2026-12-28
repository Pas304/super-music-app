import 'package:material_ui/material_ui.dart';

import '../audio/web_player_stub.dart'
    if (dart.library.js_interop) '../audio/web_player.dart';
import '../core/app_controller.dart';

/// Picks the colour of buttons, tabs, bars and highlights, whatever the theme.
class AccentPicker extends StatelessWidget {
  const AccentPicker({super.key});

  static const _swatches = {
    'Emerald': '#1ed760',
    'Teal': '#2dd4bf',
    'Sky': '#38bdf8',
    'Blue': '#4d94ff',
    'Violet': '#a78bfa',
    'Pink': '#f472b6',
    'Red': '#ff4d6d',
    'Orange': '#ff8a3d',
    'Gold': '#facc15',
    'Silver': '#d5d9e2',
  };

  static String _hex(double hue) {
    final color = HSLColor.fromAHSL(1, hue, 0.9, 0.62).toColor();
    return '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final own = app.themes
        .firstWhere((t) => t.name == app.theme.name, orElse: () => app.theme)
        .primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Custom accent color',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 8),
          Wrap(
            children: [
              _Swatch(
                name: "The theme's own color",
                color: own,
                icon: Icons.format_color_reset,
                selected: app.accent.isEmpty,
                onTap: () => app.commitAccent(''),
              ),
              for (final MapEntry(key: name, value: hex) in _swatches.entries)
                _Swatch(
                  name: name,
                  color: Color(int.parse('ff${hex.substring(1)}', radix: 16)),
                  selected: app.accent == hex,
                  onTap: () => app.commitAccent(hex),
                ),
            ],
          ),
          Row(
            children: [
              const Text('Any color'),
              Expanded(
                child: Slider(
                  value: HSLColor.fromColor(app.theme.primary).hue,
                  max: 360,
                  label: 'Hue',
                  onChanged: (hue) => app.previewAccent(_hex(hue)),
                  onChangeEnd: (hue) => app.commitAccent(_hex(hue)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.name,
    required this.color,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String name;
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: name,
    isSelected: selected,
    onPressed: onTap,
    icon: Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(
          color: selected
              ? Theme.of(context).colorScheme.onSurface
              : Colors.transparent,
          width: 3,
        ),
      ),
      child: Icon(
        selected ? Icons.check : icon,
        size: 18,
        color: ThemeData.estimateBrightnessForColor(color) == Brightness.dark
            ? Colors.white
            : Colors.black,
      ),
    ),
  );
}

/// What the lock screen is told right now, and whether its card can lead back
/// here.
class LockScreenStatus extends StatelessWidget {
  const LockScreenStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    final installed = isInstalled();
    return StreamBuilder(
      stream: player.playbackState,
      builder: (context, _) => StreamBuilder(
        stream: player.mediaItem,
        builder: (context, _) {
          final item = player.mediaItem.value;
          final playing = player.playbackState.value.playing;
          final color = Theme.of(context).colorScheme.primary;
          return Column(
            children: [
              ListTile(
                leading: Icon(
                  item == null ? Icons.lock_outline : Icons.lock_clock,
                  color: item == null ? null : color,
                ),
                title: Text(switch (item) {
                  null => 'Nothing to show yet',
                  _ when playing => 'Showing: ${item.title}',
                  _ => 'Paused: ${item.title}',
                }),
                subtitle: Text(
                  item == null
                      ? 'Play a song and it appears there with its cover, '
                            'position and buttons.'
                      : [
                          ?item.artist,
                          if (item.artUri == null) 'no cover found yet',
                          if (item.duration == null) 'length not known yet',
                        ].join(' • '),
                ),
              ),
              ListTile(
                leading: Icon(
                  installed ? Icons.check_circle : Icons.info_outline,
                  color: installed ? color : null,
                ),
                title: Text(
                  installed
                      ? 'Running as its own app'
                      : 'Running in a browser tab',
                ),
                subtitle: Text(
                  installed
                      ? 'If the phone closes it, your song and position are '
                            'kept: open it and press Play.'
                      : 'On an iPhone, tap Share, then Add to Home Screen, and '
                            'open it from that icon. In a tab, the player card '
                            'belongs to Safari.',
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
