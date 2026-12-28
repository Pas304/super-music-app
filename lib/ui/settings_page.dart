import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../providers/music_provider.dart';
import 'cloud_sync.dart';
import 'settings_cards.dart';
import 'track_list.dart';

const _gigabyte = 1024 * 1024 * 1024;

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  Future<void> _importTheme(BuildContext context) async {
    final app = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file == null) return;
      await app.importTheme(utf8.decode(await file.readAsBytes()));
    } on FormatException catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Not a valid theme: ${error.message}')),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not import: $error')),
      );
    }
  }

  Future<void> _configure(
    BuildContext context,
    MusicProvider source,
    String value,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = 'Saved';
    try {
      await AppScope.of(context).configureSource(source, value.trim());
    } on FormatException catch (error) {
      message = error.message;
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _migrate(BuildContext context) async {
    final app = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final moved = await app.leaveYouTube(again: true);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Songs moved: $moved. Still on YouTube: ${app.youTubeSongs}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    );
    return Column(
      children: [
        const PageHeader('Settings'),
        Expanded(
          child: ListView(
            padding: listPadding(context),
            children: [
              const SyncCard(),
              if (kIsWeb) ...[
                heading('Lock screen and Control Center'),
                const LockScreenStatus(),
              ],
              if (!kIsWeb) ...[
                heading('Streaming'),
                SwitchListTile(
                  title: const Text('Data Saver (low bandwidth audio)'),
                  subtitle: const Text(
                    'Lighter streams, about 1 MB a minute or less, and only the '
                    'next song is loaded ahead. Audius has one quality, about '
                    '2.4 MB a minute.',
                  ),
                  value: app.dataSaver,
                  onChanged: app.setDataSaver,
                ),
                ListTile(
                  title: const Text(
                    'Migrate saved tracks to SoundCloud / Audius',
                  ),
                  subtitle: Text(switch (app.migration) {
                    (:final done, :final total) =>
                      'Searching: $done of $total songs checked',
                    null when app.youTubeSongs == 0 =>
                      'No saved song uses YouTube.',
                    null =>
                      'Songs still on YouTube: ${app.youTubeSongs}. Songs that '
                          'no other source has stay there.',
                  }),
                  trailing: FilledButton.tonal(
                    onPressed: app.migration != null || app.youTubeSongs == 0
                        ? null
                        : () => _migrate(context),
                    child: const Text('Migrate'),
                  ),
                ),
                heading('Offline songs'),
                ListTile(
                  title: const Text('Storage limit'),
                  subtitle: Text(
                    '${(app.cacheUsed / _gigabyte).toStringAsFixed(2)} GB used. '
                    'When full, the least recently played songs are removed.',
                  ),
                  trailing: DropdownButton<int>(
                    value: app.cacheLimit,
                    onChanged: (bytes) => app.setCacheLimit(bytes!),
                    items: [
                      for (final size in const [1, 2, 5, 10, 20, 50])
                        DropdownMenuItem(
                          value: size * _gigabyte,
                          child: Text('$size GB'),
                        ),
                    ],
                  ),
                ),
              ],
              heading('Search in'),
              for (final source in app.providers.all) ...[
                SwitchListTile(
                  title: Text(source.name),
                  value: !app.providers.disabled.contains(source.id),
                  onChanged: (on) => app.setSourceEnabled(source, on),
                ),
                if (source case final ConfigurableProvider config)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: TextFormField(
                      initialValue: config.config,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: config.configLabel,
                        helperText: '${config.configHelp} Press Enter to save.',
                        helperMaxLines: 3,
                        border: const OutlineInputBorder(),
                      ),
                      onFieldSubmitted: (value) =>
                          _configure(context, source, value),
                    ),
                  ),
              ],
              heading('Theme'),
              for (final theme in app.themes)
                ListTile(
                  leading: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final color in [
                        theme.background,
                        theme.surface,
                        theme.primary,
                      ])
                        Container(width: 20, height: 32, color: color),
                    ],
                  ),
                  title: Text(theme.name),
                  selected: theme.name == app.theme.name,
                  trailing: theme.name == app.theme.name
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => app.selectTheme(theme),
                ),
              const AccentPicker(),
              ListTile(
                leading: const Icon(Icons.file_open),
                title: const Text('Import theme from JSON'),
                onTap: () => _importTheme(context),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
