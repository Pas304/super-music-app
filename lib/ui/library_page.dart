import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../providers/local_provider.dart';
import 'track_list.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  bool _busy = false;

  Future<void> _addMusic() async {
    final app = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final String folder;
      if (Platform.isIOS) {
        // iOS apps can only keep reading files inside their own folder. Songs
        // dropped there through the Files app are found by the same scan.
        final picked = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: audioExtensions,
        );
        await app.local.import(picked.map((f) => f.path).nonNulls);
        folder = app.local.root;
      } else {
        final picked = await FilePicker.pickDirectory(
          dialogTitle: 'Add a music folder',
        );
        if (picked == null) return;
        folder = picked.toFilePath();
      }
      final count = await app.scan(folder);
      messenger.showSnackBar(SnackBar(content: Text('Found $count tracks')));
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not add music: $error')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final addButton = FilledButton.icon(
      onPressed: _busy ? null : _addMusic,
      icon: const Icon(Icons.add),
      label: Text(_busy ? 'Adding…' : 'Add music'),
    );
    return Column(
      children: [
        PageHeader(
          'Library',
          actions: [
            ShuffleButton(app.library),
            if (!kIsWeb && app.library.isNotEmpty) addButton,
          ],
        ),
        Expanded(
          child: app.library.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        kIsWeb
                            ? 'Your own files play in the app for Windows or iPhone.'
                            : 'Add your FLAC, MP3 and other audio files to begin.',
                      ),
                      const SizedBox(height: 16),
                      if (!kIsWeb) addButton,
                    ],
                  ),
                )
              : TrackList(
                  tracks: app.library,
                  removeLabel: 'Remove from library',
                  onRemove: app.removeTrack,
                ),
        ),
      ],
    );
  }
}
