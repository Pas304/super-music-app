import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/music_provider.dart';
import 'collection_view.dart';
import 'import_dialog.dart';
import 'recognize_page.dart';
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
    this.empty = 'Nothing playable here',
  });

  final String title;
  final Widget? cover;
  final Future<List<Track>> tracks;

  /// Shown when there are none.
  final String empty;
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
                          : empty,
                    ),
            ),
          ),
        ],
      );
    },
  );
}

/// Shows what is popular until the user types.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  /// As typed; [_query] is what the sources were asked for.
  String _typed = '';
  String _query = '';
  String? _shared;
  Timer? _pause;

  /// Stops the requests of the search before.
  Completer<void>? _abort;
  int? _sourcesVersion;
  Map<MusicProvider, Future<List<Track>>> _results = const {};
  Map<MusicProvider, Future<List<Collection>>> _collections = const {};
  Collection? _open;
  Future<List<Track>>? _openTracks;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    if (app.sharedSearch case final shared?) {
      app.sharedSearch = null;
      _open = null;
      _typed = _shared = shared;
    } else if (app.sourcesVersion == _sourcesVersion) {
      return;
    }
    _sourcesVersion = app.sourcesVersion;
    _run();
  }

  @override
  void dispose() {
    _pause?.cancel();
    _abort?.complete();
    super.dispose();
  }

  void _run() {
    _pause?.cancel();
    _abort?.complete();
    final abort = _abort = Completer();
    final providers = AppScope.of(context).providers;
    _query = _typed;
    abortable(abort.future, () {
      _results = _query.isEmpty
          ? providers.discover()
          : providers.search(_query);
      _collections = _query.isEmpty
          ? const {}
          : providers.searchCollections(_query);
    });
  }

  /// The user's own songs follow every letter, the sources a short pause.
  void _type(String text) {
    final typed = text.trim();
    if (typed == _typed) return;
    setState(() => _typed = typed);
    _pause?.cancel();
    if (typed == _query) return;
    _pause = Timer(const Duration(milliseconds: 180), () => setState(_run));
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
    final own = AppScope.of(context).searchOwn(_typed);
    return Column(
      children: [
        const PageHeader('Search'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: TextFormField(
            key: ValueKey(_shared),
            initialValue: _typed,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              suffixIcon: RecognizeButton(),
              labelText: 'Songs, artists or albums',
              border: OutlineInputBorder(),
            ),
            onChanged: _type,
            onFieldSubmitted: (text) => setState(() {
              _typed = text.trim();
              if (_typed != _query) _run();
            }),
          ),
        ),
        Expanded(
          child: CustomScrollView(
            slivers: [
              if (own.isNotEmpty) ...[
                _heading('Your music'),
                _songs(own.take(20).toList()),
              ],
              for (final MapEntry(key: provider, value: result)
                  in _results.entries)
                // Its songs are the user's own, shown above.
                if (_query.isEmpty || provider.id != 'local') ...[
                  _heading(
                    _query.isEmpty
                        ? 'Popular on ${provider.name}'
                        : provider.name,
                  ),
                  if (_collections[provider] case final collections?)
                    SliverToBoxAdapter(child: _chips(provider, collections)),
                  FutureBuilder(
                    // Until the new results are there, the old ones stay.
                    key: ValueKey((provider.id, _query.isEmpty)),
                    future: result,
                    builder: (context, snapshot) => _section(snapshot),
                  ),
                ],
              SliverPadding(
                padding: EdgeInsets.only(bottom: listPadding(context).bottom),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _heading(String text) => SliverPadding(
    padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
    sliver: SliverToBoxAdapter(
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    ),
  );

  Widget _songs(List<Track> tracks) => SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    sliver: TrackList(tracks: tracks, sliver: true),
  );

  /// One row, as high while it loads: the songs below must not move from under
  /// a finger.
  Widget _chips(MusicProvider provider, Future<List<Collection>> collections) =>
      SizedBox(
        height: 48,
        child: FutureBuilder(
          key: ValueKey(provider.id),
          future: collections,
          builder: (context, snapshot) => ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 24),
            children: [
              for (final collection in snapshot.data ?? const <Collection>[])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ActionChip(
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
                ),
            ],
          ),
        ),
      );

  Widget _section(AsyncSnapshot<List<Track>> snapshot) {
    final tracks = snapshot.data ?? const <Track>[];
    if (tracks.isNotEmpty) return _songs(tracks);
    return SliverToBoxAdapter(
      child: snapshot.connectionState != ConnectionState.done
          ? const Padding(
              padding: EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: LinearProgressIndicator(),
            )
          : ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(
                snapshot.hasError
                    ? 'Unavailable: ${describeError(snapshot.error)}'
                    : 'No matching songs',
              ),
            ),
    );
  }
}
