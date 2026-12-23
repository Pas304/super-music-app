import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/cloud_sync.dart';
import '../providers/music_provider.dart';
import 'search_page.dart' show describeError;

const _tokenPage =
    'https://github.com/settings/tokens/new?scopes=gist&description=Super%20Music';

Future<void> openSyncSetup(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _SyncSetup());

/// Asks for a token until one works.
class _SyncSetup extends StatefulWidget {
  const _SyncSetup();

  @override
  State<_SyncSetup> createState() => _SyncSetupState();
}

class _SyncSetupState extends State<_SyncSetup> {
  final _token = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final token = _token.text.trim();
    if (token.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      await AppScope.of(context).cloud.connect(token);
    } on ProviderException catch (e) {
      error = e.message;
    } catch (e) {
      error = 'Could not connect: ${describeError(e)}';
    }
    if (!mounted) return;
    if (error == null) return Navigator.pop(context);
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Cloud sync'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Your music is kept in a secret gist in your own GitHub account. '
              'Open this page, choose Generate token, and paste the token '
              'here. Do the same on each device.',
            ),
            const SizedBox(height: 8),
            const SelectableText(_tokenPage),
            TextButton.icon(
              onPressed: () =>
                  Clipboard.setData(const ClipboardData(text: _tokenPage)),
              icon: const Icon(Icons.copy),
              label: const Text('Copy link'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _token,
              enabled: !_busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'GitHub token (gist permission only)',
                errorText: _error,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _connect(),
            ),
            const SizedBox(height: 12),
            const Text(
              'A secret gist is not listed anywhere, but whoever has its '
              'address can read it.',
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _busy ? null : _connect,
        child: const Text('Connect'),
      ),
    ],
  );
}

/// Offers sync on Home until it is set up or turned down.
class SyncBanner extends StatelessWidget {
  const SyncBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return ListenableBuilder(
      listenable: app.cloud,
      builder: (context, _) => !app.offerSync || app.cloud.connected
          ? const SizedBox.shrink()
          : Card(
              margin: const EdgeInsets.fromLTRB(8, 0, 8, 16),
              child: ListTile(
                leading: const Icon(Icons.cloud_sync),
                title: const Text('Keep your devices in sync'),
                subtitle: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('Playlists, likes and history, through GitHub.'),
                    TextButton(
                      onPressed: () => openSyncSetup(context),
                      child: const Text('Set up'),
                    ),
                    TextButton(
                      onPressed: app.declineSync,
                      child: const Text('Not now'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// The account, and backups by hand.
class SyncCard extends StatelessWidget {
  const SyncCard({super.key});

  Future<void> _export(BuildContext context) async {
    final cloud = AppScope.of(context).cloud;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final day = DateTime.now().toIso8601String().substring(0, 10);
      final file = await FilePicker.saveFile(
        fileName: 'super-music-backup-$day.json',
        bytes: utf8.encode(await cloud.backup()),
        mimeType: 'application/json',
      );
      if (file == null) return;
      messenger.showSnackBar(const SnackBar(content: Text('Backup saved')));
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save the backup: $error')),
      );
    }
  }

  Future<void> _import(BuildContext context) async {
    final cloud = AppScope.of(context).cloud;
    final messenger = ScaffoldMessenger.of(context);
    var message = 'Backup added to your music';
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file == null) return;
      await cloud.restore(utf8.decode(await file.readAsBytes()));
    } on FormatException catch (error) {
      message = 'Could not import: ${error.message}';
    } catch (error) {
      message = 'Could not import: $error';
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  String _status(BuildContext context, CloudSync cloud) {
    if (!cloud.connected) {
      return 'Keeps playlists, likes, history and "Don\'t recommend" the same '
          'on all your devices.';
    }
    if (cloud.busy) return 'Syncing…';
    if (cloud.error case final error?) return error;
    return switch (cloud.syncedAt) {
      null => 'Connected',
      final at => 'Synced at ${TimeOfDay.fromDateTime(at).format(context)}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final cloud = AppScope.of(context).cloud;
    return ListenableBuilder(
      listenable: cloud,
      builder: (context, _) => Card(
        margin: const EdgeInsets.all(8),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                leading: Icon(
                  cloud.error == null ? Icons.cloud_sync : Icons.cloud_off,
                ),
                title: Text(
                  cloud.account == null
                      ? 'Cloud Sync Account'
                      : 'Cloud Sync Account: ${cloud.account}',
                ),
                subtitle: Text(_status(context, cloud)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (cloud.connected) ...[
                      FilledButton(
                        onPressed: cloud.busy ? null : cloud.sync,
                        child: const Text('Sync now'),
                      ),
                      TextButton(
                        onPressed: cloud.busy ? null : cloud.disconnect,
                        child: const Text('Disconnect'),
                      ),
                    ] else
                      FilledButton(
                        onPressed: () => openSyncSetup(context),
                        child: const Text('Connect GitHub'),
                      ),
                    OutlinedButton(
                      onPressed: () => _export(context),
                      child: const Text('Export Backup (.json)'),
                    ),
                    OutlinedButton(
                      onPressed: () => _import(context),
                      child: const Text('Import Backup (.json)'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
