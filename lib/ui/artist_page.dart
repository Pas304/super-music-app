import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/artist_catalog.dart';
import '../providers/cover_art.dart';
import 'collection_view.dart';
import 'home_page.dart';
import 'import_dialog.dart';
import 'search_page.dart';
import 'track_list.dart';

/// An artist's photo, top tracks and albums.
class ArtistPage extends StatefulWidget {
  const ArtistPage(this.name, {super.key});

  final String name;

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  Future<CatalogArtist?>? _artist;
  late Future<List<Track>> _songs;
  ({CatalogAlbum album, Future<List<Track>> tracks})? _open;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_artist == null) _load();
  }

  void _load() {
    final app = AppScope.of(context);
    final artist = _artist = findArtist(app.covers, widget.name);
    _songs = artist.then(
      (found) => found == null
          ? app.uploadsBy(widget.name)
          : app.playable(found.songs),
    )..ignore(); // Shown once the artist is.
  }

  Future<List<Track>> _albumTracks(CatalogAlbum album) async {
    final app = AppScope.of(context);
    return app.playable(await albumSongs(app.covers, album));
  }

  Future<void> _play(Future<void> Function() start) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await start();
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not play it: ${describeError(error)}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    if (_open case (:final album, :final tracks)) {
      return OpenedTracks(
        title: album.title,
        cover: PlaylistCover(album.art, size: coverSize),
        tracks: tracks,
        backLabel: widget.name,
        onBack: () => setState(() => _open = null),
      );
    }
    return FutureBuilder(
      future: _artist,
      builder: (context, snapshot) {
        final artist = snapshot.data;
        final loading = snapshot.connectionState != ConnectionState.done;
        return ListView(
          padding: listPadding(context, vertical: 8),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => app.openArtist(null),
                icon: const Icon(Icons.arrow_back),
                label: const Text('Back'),
              ),
            ),
            _header(app, artist?.name ?? widget.name, artist?.photo),
            if (loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: LinearProgressIndicator(),
              )
            else if (snapshot.hasError)
              ListTile(
                title: Text('Unavailable: ${describeError(snapshot.error)}'),
                trailing: TextButton(
                  onPressed: () => setState(_load),
                  child: const Text('Try again'),
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                child: Text(
                  'Top tracks',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              _topTracks(),
              if (artist != null && artist.albums.isNotEmpty)
                CardRow('Albums', [
                  for (final album in artist.albums)
                    CoverCard(
                      art: PlaylistCover(album.art, size: coverSize),
                      title: album.title,
                      subtitle: album.year,
                      byArtists: false,
                      onOpen: () => setState(
                        () =>
                            _open = (album: album, tracks: _albumTracks(album)),
                      ),
                      onPlay: () => _play(
                        () async => app.player.playTracks(
                          await _albumTracks(album),
                          from: album.title,
                        ),
                      ),
                      onAdd: () =>
                          addToPlaylist(context, () => _albumTracks(album)),
                    ),
                ]),
            ],
          ],
        );
      },
    );
  }

  Widget _header(AppController app, String name, String? photo) => Padding(
    padding: const EdgeInsets.all(16),
    child: Row(
      children: [
        CircleAvatar(
          radius: MediaQuery.sizeOf(context).width < 480 ? 56 : 80,
          foregroundImage: photo == null
              ? null
              : NetworkImage(sizedCover(photo, 600)),
          child: const Icon(Icons.person, size: 56),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineLarge
                    ?.copyWith(fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FutureBuilder(
                    future: _songs,
                    builder: (context, snapshot) {
                      final songs = snapshot.data ?? const [];
                      return FilledButton.icon(
                        onPressed: songs.isEmpty
                            ? null
                            : () => _play(() => app.playMix(songs)),
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Play Artist Mix'),
                      );
                    },
                  ),
                  FollowButton(name, photo),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _topTracks() => FutureBuilder(
    future: _songs,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Padding(
          padding: EdgeInsets.all(24),
          child: LinearProgressIndicator(),
        );
      }
      final songs = snapshot.data ?? const [];
      if (songs.isNotEmpty) {
        return TrackList(tracks: songs, from: widget.name, shrinkWrap: true);
      }
      return ListTile(
        title: Text(
          snapshot.hasError
              ? 'Unavailable: ${describeError(snapshot.error)}'
              : 'Nothing playable here',
        ),
      );
    },
  );
}

/// Puts the artist called [name] on Home, or takes it off.
class FollowButton extends StatelessWidget {
  const FollowButton(this.name, this.photo, {super.key});

  final String name;
  final String? photo;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return OutlinedButton(
      onPressed: () => app.toggleFollow(name, photo),
      child: Text(
        app.followedArtists.containsKey(name) ? 'Following' : 'Follow',
      ),
    );
  }
}
