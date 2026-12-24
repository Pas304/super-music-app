import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/music_provider.dart';
import 'collection_view.dart';
import 'import_dialog.dart';
import 'track_list.dart';

String describeError(Object? error) => switch (error) {
  TimeoutException() => 'it took too long to answer',
  SocketException() || ClientException() => 'no connection',
  _ => '$error',
};

/// The songs of an online album, artist or mix.
class OpenedTracks extends StatelessWidget {
  const OpenedTracks({
    super.key,
    required this.title,
    required this.tracks,
    required this.backLabel,
    required this.onBack,
    this.cover,
  });

  final String title;
  final Widget? cover;
  final Future<List<Track>> tracks;
  final String backLabel;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: tracks,
    builder: (context, snapshot) {
      final tracks = snapshot.data ?? const <Track>[];
      if (tracks.isNotEmpty) {
        return CollectionView(
          title: title,
          cover: cover,
          tracks: tracks,
          backLabel: backLabel,
          onBack: onBack,
        );
      }
      return Column(
        children: [
          PageHeader(
            title,
            actions: [
              TextButton.icon(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back),
                label: Text(backLabel),
              ),
            ],
          ),
          Expanded(
            child: Center(
              child: snapshot.connectionState != ConnectionState.done
                  ? const CircularProgressIndicator()
                  : Text(
                      snapshot.hasError
                          ? 'Unavailable: ${describeError(snapshot.error)}'
                          : 'Nothing playable here',
                    ),
            ),
          ),
        ],
      );
    },
  );
}

/// Shows what is popular until the user searches.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  String _query = '';
  int? _sourcesVersion;
  Map<MusicProvider, Future<ProviderResult>> _results = const {};
  Collection? _open;
  Future<List<Track>>? _openTracks;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final version = AppScope.of(context).sourcesVersion;
    if (version == _sourcesVersion) return;
    _sourcesVersion = version;
    _run();
  }

  void _run() {
    final providers = AppScope.of(context).providers;
    _results = _query.isEmpty ? providers.discover() : providers.search(_query);
  }

  void _show(MusicProvider provider, Collection collection) => setState(() {
    _open = collection;
    _openTracks = (provider as CollectionProvider)
        .tracksIn(collection)
        .timeout(const Duration(seconds: 20));
  });

  @override
  Widget build(BuildContext context) {
    if (_open case final open?) {
      return OpenedTracks(
        title: open.title,
        cover: PlaylistCover(open.art, size: coverSize),
        tracks: _openTracks!,
        backLabel: 'Results',
        onBack: () => setState(() => _open = null),
      );
    }
    return Column(
      children: [
        const PageHeader('Search'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: TextFormField(
            initialValue: _query,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              labelText: 'Songs, artists or albums',
              border: OutlineInputBorder(),
            ),
            onFieldSubmitted: (query) => setState(() {
              _query = query.trim();
              _run();
            }),
          ),
        ),
        Expanded(
          child: ListView(
            padding: listPadding(context, vertical: 8),
            children: [
              for (final MapEntry(key: provider, value: result)
                  in _results.entries) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                  child: Text(
                    _query.isEmpty
                        ? 'Popular on ${provider.name}'
                        : provider.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                FutureBuilder(
                  future: result,
                  builder: (context, snapshot) => _section(provider, snapshot),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _section(
    MusicProvider provider,
    AsyncSnapshot<ProviderResult> snapshot,
  ) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: LinearProgressIndicator(),
      );
    }
    final result = snapshot.data;
    if (result == null) {
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 24),
        title: Text('Unavailable: ${describeError(snapshot.error)}'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (result.collections.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final collection in result.collections)
                  ActionChip(
                    avatar: Icon(
                      collection.kind == CollectionKind.artist
                          ? Icons.person
                          : Icons.album,
                    ),
                    label: Text(collection.title),
                    onPressed: () => collection.kind == CollectionKind.artist
                        ? AppScope.of(context).openArtist(collection.title)
                        : _show(provider, collection),
                  ),
              ],
            ),
          ),
        if (result.tracks.isEmpty)
          const ListTile(
            contentPadding: EdgeInsets.symmetric(horizontal: 24),
            title: Text('No matching songs'),
          )
        else
          TrackList(tracks: result.tracks, shrinkWrap: true),
      ],
    );
  }
}
