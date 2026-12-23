import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/music_provider.dart';
import '../providers/playlist_import.dart';
import 'search_page.dart';
import 'track_list.dart';

/// The songs of an imported playlist that no source had, to find by hand.
class MissingSongs extends StatefulWidget {
  const MissingSongs(this.playlistId, {super.key});

  final int playlistId;

  @override
  State<MissingSongs> createState() => _MissingSongsState();
}

class _MissingSongsState extends State<MissingSongs> {
  Map<int, ImportedSong>? _songs;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_songs == null) _load();
  }

  Future<void> _load() async {
    final songs = await AppScope.of(context).db.missingSongs(widget.playlistId);
    if (mounted) setState(() => _songs = songs);
  }

  Future<void> _find(int position, ImportedSong song) async {
    final track = await showDialog<Track>(
      context: context,
      builder: (_) => _TrackPicker(song),
    );
    if (track != null) await _resolve(position, asImported(song, track));
  }

  Future<void> _resolve(int position, Track? track) async {
    if (!mounted) return;
    final app = AppScope.of(context);
    await app.db.resolveMissing(widget.playlistId, position, track);
    await app.refreshPlaylists();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final songs = _songs;
    if (songs == null) return const LinearProgressIndicator();
    if (songs.isEmpty) return const Text('Every song has a match.');
    final entries = songs.entries.toList();
    return SizedBox(
      height: 280,
      child: Material(
        type: MaterialType.transparency,
        child: ListView.builder(
          itemCount: entries.length,
          itemBuilder: (context, i) {
            final MapEntry(key: position, value: song) = entries[i];
            return ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                song.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                song.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () => _find(position, song),
                    child: const Text('Find'),
                  ),
                  IconButton(
                    tooltip: 'Leave out ${song.title}',
                    icon: const Icon(Icons.close),
                    onPressed: () => _resolve(position, null),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Searches every enabled source; tapping a result chooses it.
class _TrackPicker extends StatefulWidget {
  const _TrackPicker(this.song);

  final ImportedSong song;

  @override
  State<_TrackPicker> createState() => _TrackPickerState();
}

class _TrackPickerState extends State<_TrackPicker> {
  late String _query = '${widget.song.artist} ${widget.song.title}'.trim();
  Map<MusicProvider, Future<ProviderResult>>? _results;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _results ??= AppScope.of(context).providers.search(_query);
  }

  @override
  Widget build(BuildContext context) {
    final length = widget.song.duration;
    return AlertDialog(
      title: const Text('Find song'),
      content: SizedBox(
        width: 520,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              initialValue: _query,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                labelText: 'Search all sources',
                border: OutlineInputBorder(),
              ),
              onFieldSubmitted: (query) => setState(() {
                _query = query.trim();
                if (_query.isEmpty) return;
                _results = AppScope.of(context).providers.search(_query);
              }),
            ),
            if (length != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Original length: ${formatDuration(length)}'),
              ),
            Expanded(
              child: Material(
                type: MaterialType.transparency,
                child: ListView(
                  children: [
                    for (final MapEntry(key: provider, value: result)
                        in _results!.entries)
                      FutureBuilder(
                        future: result,
                        builder: (context, snapshot) =>
                            _section(provider, snapshot),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }

  Widget _section(
    MusicProvider provider,
    AsyncSnapshot<ProviderResult> snapshot,
  ) {
    final tracks = snapshot.data?.tracks.take(8) ?? const <Track>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 4),
          child: Text(
            provider.name,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        if (snapshot.connectionState != ConnectionState.done)
          const LinearProgressIndicator()
        else if (snapshot.hasError)
          Text('Unavailable: ${describeError(snapshot.error)}')
        else if (tracks.isEmpty)
          const Text('No matching songs')
        else
          for (final track in tracks)
            TrackTile(
              track: track,
              trailing: track.duration == null
                  ? null
                  : Text(formatDuration(track.duration!)),
              onTap: () => Navigator.pop(context, track),
            ),
      ],
    );
  }
}
