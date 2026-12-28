import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/cover_art.dart';
import '../providers/playlist_import.dart';
import '../providers/playlist_links.dart';
import 'missing_songs.dart';

class ImportDialog extends StatefulWidget {
  const ImportDialog({super.key, this.link = ''});

  final String link;

  @override
  State<ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<ImportDialog> {
  late final _link = TextEditingController(text: widget.link);
  bool _loading = false;
  String? _error;

  /// Read, and waiting for the user to start.
  List<ImportedPlaylist> _choices = const [];
  ImportedPlaylist? _playlist;

  /// Songs read so far, while adding copied links.
  (int, int)? _reading;

  /// Set while matching.
  int? _done;
  ImportedSong? _current;

  /// Set when finished. [_saved] is null if no song was found.
  int? _found;
  int? _saved;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _read(Future<List<ImportedPlaylist>?> Function() source) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final playlists = await source();
      if (!mounted) return;
      setState(() {
        _choices = playlists ?? const [];
        _playlist = _choices.firstOrNull;
        if (_playlist?.songs.isEmpty ?? false) {
          _playlist = null;
          _error = 'This playlist is empty';
        }
      });
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not read it: $error');
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _reading = null;
        });
      }
    }
  }

  Future<void> _paste(ImportedPlaylist playlist) => _read(() async {
    final copied = await Clipboard.getData(Clipboard.kTextPlain);
    return [
      await addSpotifySongs(
        playlist,
        copied?.text ?? '',
        cancelled: () => !mounted,
        onProgress: (done, total) {
          if (mounted) setState(() => _reading = (done, total));
        },
      ),
    ];
  });

  Future<List<ImportedPlaylist>?> _pick() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['csv', 'json', 'm3u', 'm3u8'],
    );
    if (file == null) return null;
    return parsePlaylistFile(file.name, await file.readAsBytes());
  }

  Future<void> _import(ImportedPlaylist playlist) async {
    final app = AppScope.of(context);
    setState(() {
      _done = 0;
      _error = null;
    });
    try {
      final result = await app.importPlaylist(
        playlist,
        cancelled: () => !mounted,
        onProgress: (done, song) {
          if (!mounted) return;
          setState(() {
            _done = done;
            _current = song;
          });
        },
      );
      if (!mounted) return; // Cancelled: nothing is saved.
      setState(() {
        _saved = result.id;
        _found = result.found;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _done = null;
        _error = 'Could not save it: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final playlist = _playlist;
    final found = _found;
    void close() => Navigator.pop(context);
    final (body, actions) = switch (playlist) {
      null => (
        _source(),
        [TextButton(onPressed: close, child: const Text('Cancel'))],
      ),
      final playlist when found != null => (
        _summary(playlist, found),
        [FilledButton(onPressed: close, child: const Text('Done'))],
      ),
      final playlist when _done != null => (
        _progress(playlist),
        [TextButton(onPressed: close, child: const Text('Cancel'))],
      ),
      final playlist => (
        _preview(playlist),
        [
          TextButton(
            onPressed: _loading ? null : () => setState(() => _playlist = null),
            child: const Text('Back'),
          ),
          FilledButton(
            onPressed: _loading ? null : () => _import(playlist),
            child: Text(
              playlist.isPartial
                  ? 'Import only ${playlist.songs.length}'
                  : 'Import',
            ),
          ),
        ],
      ),
    };
    return AlertDialog(
      title: const Text('Import playlist'),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            body,
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: actions,
    );
  }

  Widget _source() => DefaultTabController(
    length: 2,
    child: Column(
      children: [
        const TabBar(
          tabs: [
            Tab(text: 'Playlist link'),
            Tab(text: 'CSV / JSON file'),
          ],
        ),
        SizedBox(
          height: 170,
          child: TabBarView(
            children: [
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextField(
                    controller: _link,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'Public playlist or album link',
                      hintText: 'Spotify, YouTube Music or Apple Music',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _loading ? null : _fetch(),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _loading ? null : _fetch,
                    child: Text(_loading ? 'Reading…' : 'Find playlist'),
                  ),
                ],
              ),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text(
                    'Exportify CSV, Spotify data export (JSON) or M3U',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _loading ? null : () => _read(_pick),
                    icon: const Icon(Icons.file_open),
                    label: const Text('Choose file'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
  );

  void _fetch() => _read(() async => [await fetchPlaylist(_link.text)]);

  Widget _preview(ImportedPlaylist playlist) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          PlaylistCover(playlist.art, size: 72),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_choices.length > 1)
                  DropdownButton<ImportedPlaylist>(
                    isExpanded: true,
                    value: playlist,
                    onChanged: (choice) => setState(() => _playlist = choice),
                    items: [
                      for (final choice in _choices)
                        DropdownMenuItem(
                          value: choice,
                          child: Text(
                            choice.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  )
                else
                  Text(
                    playlist.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                Text(
                  playlist.isPartial
                      ? 'Songs: ${playlist.songs.length} of ${playlist.total}'
                      : 'Songs: ${playlist.songs.length}',
                ),
              ],
            ),
          ),
        ],
      ),
      if (playlist.isPartial && playlist.spotifyIds.isEmpty) ...[
        const SizedBox(height: 16),
        const Text('Apple Music\'s public page does not list the rest.'),
      ] else if (playlist.isPartial) ...[
        const SizedBox(height: 16),
        const Text(
          'Spotify\'s public page stops at 100 songs. To get the rest:\n'
          '1. Open the playlist in the Spotify desktop app.\n'
          '2. Click any song, then press Ctrl+A and Ctrl+C.\n'
          '3. Come back here and press the button.',
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _loading ? null : () => _paste(playlist),
          icon: const Icon(Icons.content_paste),
          label: const Text('Add copied songs'),
        ),
        const SizedBox(height: 12),
        if (_reading case (final done, final total)) ...[
          LinearProgressIndicator(
            value: done / total,
            semanticsLabel: 'Reading songs',
          ),
          const SizedBox(height: 4),
          Text('Reading songs: $done of $total'),
        ] else
          const Text('Or export it with Exportify and import the CSV file.'),
      ],
    ],
  );

  Widget _progress(ImportedPlaylist playlist) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Finding songs: $_done of ${playlist.songs.length}'),
      const SizedBox(height: 12),
      LinearProgressIndicator(
        value: _done! / playlist.songs.length,
        semanticsLabel: 'Import progress',
      ),
      const SizedBox(height: 12),
      Text(
        _current == null ? '' : '${_current!.artist} – ${_current!.title}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ],
  );

  Widget _summary(ImportedPlaylist playlist, int found) {
    final saved = _saved;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          saved == null
              ? 'None of the songs were found, so no playlist was saved. '
                    'Check your connection and the sources in Settings.'
              : 'Saved "${playlist.name}" with $found of '
                    '${playlist.songs.length} songs.',
        ),
        if (saved != null && found < playlist.songs.length) ...[
          const SizedBox(height: 16),
          const Text(
            'Choose a match for the rest now, or later from the playlist:',
          ),
          MissingSongs(saved),
        ],
      ],
    );
  }
}

class PlaylistCover extends StatelessWidget {
  const PlaylistCover(this.url, {super.key, required this.size});

  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final placeholder = SizedBox.square(
      dimension: size,
      child: Icon(Icons.queue_music, size: size / 2),
    );
    if (url == null) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size / 10),
      child: Image.network(
        sizedCover(
          url!,
          (size * MediaQuery.devicePixelRatioOf(context)).round(),
        ),
        width: size,
        height: size,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}
