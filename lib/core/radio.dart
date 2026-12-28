import 'dart:math';

import '../providers/music_provider.dart';
import '../providers/playlist_import.dart';
import 'models.dart';

/// Songs that go well with [seed], or none if no source can suggest any.
Future<List<Track>> similarTo(ProviderRegistry providers, Track seed) async {
  final song = (
    title: seed.title,
    artist: seed.artist,
    duration: seed.duration,
  );
  final sources = providers.enabled.toList()
    // The seed's own source needs no search first.
    ..sort((a, b) => a.id == seed.providerId ? -1 : 0);
  for (final provider in sources) {
    if (provider case final RadioProvider radio) {
      try {
        final start = provider.id == seed.providerId
            ? seed
            : (await provider
                      .search('${firstArtist(seed.artist)} ${seed.title}')
                      .timeout(const Duration(seconds: 15)))
                  .where((t) => matchScore(song, t) != null)
                  .firstOrNull;
        if (start == null) continue;
        final found =
            (await radio.similar(start).timeout(const Duration(seconds: 15)))
                .where(
                  (t) => _isSong(t) && isPlainVersion(t) && t.id != start.id,
                )
                .toList();
        if (found.isNotEmpty) return found;
      } catch (_) {
        // The next source may still have something.
      }
    }
  }
  return const [];
}

/// Leaves out jingles, hour-long mixes and full albums in one upload.
bool _isSong(Track track) {
  final minutes = track.duration?.inMinutes;
  return minutes == null || minutes >= 1 && minutes < 12;
}

bool _anything(Track _) => true;

/// The same song may come from several uploads.
String songKey(Track track) =>
    '${firstArtist(track.artist)}|${coreTitle(track.title)}'.toLowerCase();

/// "My Wave": endless batches that mix the user's own songs with similar ones.
class Wave {
  Wave(
    this._providers, {
    required this.taste,
    required this.likedIds,
    this.allows = _anything,
  });

  final ProviderRegistry _providers;
  final List<Track> taste;
  final Set<String> likedIds;

  /// Songs it refuses are left out.
  final bool Function(Track track) allows;
  final _heard = <String>{};
  List<Track> _last = const [];

  Future<List<Track>> next() async {
    var own = _ownSongs();
    // Start at once with songs that need no lookup.
    if (_last.isEmpty && own.length >= 3) return _last = own;

    final seeds = own.isNotEmpty ? own : ([..._last]..shuffle());
    final found = await Future.wait([
      for (final seed in seeds.take(2)) similarTo(_providers, seed),
    ]);
    var fresh = _pick([for (final list in found) ...list.take(8)], 6);
    if (own.isEmpty && fresh.isEmpty) {
      fresh = _pick(await popular(_providers).catchError((_) => <Track>[]), 6);
    }
    if (own.isEmpty && fresh.isEmpty) {
      // Everything was heard, and nothing new can be reached: start over.
      _heard.clear();
      own = _ownSongs();
    }
    final batch = [
      for (var i = 0; i < max(own.length, fresh.length); i++) ...[
        if (i < own.length) own[i],
        if (i < fresh.length) fresh[i],
      ],
    ];
    if (batch.isEmpty) {
      throw const ProviderException(
        'Nothing to play yet. Add music, or check your connection',
      );
    }
    return _last = batch;
  }

  /// Liked songs come up more often.
  List<Track> _ownSongs() => _pick([
    ...taste,
    for (final t in taste)
      if (likedIds.contains(t.id)) ...[t, t],
  ], 3);

  /// Lazy up to toList, so only the songs it returns count as heard.
  List<Track> _pick(List<Track> from, int count) => ([...from]..shuffle())
      .where(allows)
      .where((track) => _heard.add(songKey(track)))
      .take(count)
      .toList();
}

/// What the enabled sources list as popular. Throws only if all of them fail.
Future<List<Track>> popular(ProviderRegistry providers) =>
    _merge(providers.discover().values);

Future<List<Collection>> topAlbums(ProviderRegistry providers) => _merge([
  for (final provider in providers.enabled)
    if (provider case final ChartsProvider charts) charts.topAlbums(),
]);

Future<List<T>> _merge<T>(Iterable<Future<List<T>>> lists) async {
  Object? error;
  final results = await Future.wait([
    for (final list in lists)
      list
          .timeout(const Duration(seconds: 20))
          .then<List<T>?>(
            (l) => l,
            onError: (Object e) {
              error = e;
              return null;
            },
          ),
  ]);
  if (results.isNotEmpty && results.nonNulls.isEmpty) throw error!;
  return [for (final list in results.nonNulls) ...list];
}

/// One of the "Daily mixes": some of the user's artists, or else a mood.
class Mix {
  const Mix(this.number, this.label, {this.tracks = const [], this.genre});

  final int number;
  final String label;
  final List<Track> tracks;
  final String? genre;
}

const _moods = [
  ('Energy', 'Electronic'),
  ('Chill', 'Lo-Fi'),
  ('Hip-hop', 'Hip-Hop/Rap'),
  ('Rock', 'Rock'),
  ('Soul', 'R&B/Soul'),
];

/// Five mixes that stay the same all [day]. The user's favourite artists are
/// dealt out over them; mixes left without an artist get a mood instead.
List<Mix> dailyMixes(List<Track> taste, DateTime day) {
  final artists = _byArtist(taste)
    ..sort((a, b) => b.length.compareTo(a.length));
  return [
    for (final (i, (mood, genre)) in _moods.indexed)
      if (i >= artists.length)
        Mix(i + 1, mood, genre: genre)
      else
        Mix(
          i + 1,
          [
            for (var j = i; j < artists.length && j < i + 15; j += 5)
              firstArtist(artists[j].first.artist),
          ].join(', '),
          tracks: ([
            for (var j = i; j < artists.length; j += 5)
              ...([...artists[j]]..shuffle(_random(day, i))).take(8),
          ].take(24).toList()..shuffle(_random(day, i))),
        ),
  ];
}

List<List<Track>> _byArtist(List<Track> tracks) {
  final byArtist = <String, List<Track>>{};
  for (final track in tracks) {
    final artist = firstArtist(track.artist);
    if (artist.isEmpty || artist == 'Unknown artist') continue;
    byArtist.putIfAbsent(artist.toLowerCase(), () => []).add(track);
  }
  return byArtist.values.toList();
}

typedef TopArtist = ({String name, List<Track> songs});

/// The artists of [taste], the most played first, each with the user's songs.
/// shortcut: goes by how many of their songs were [played], count plays in the
/// database if the order should follow a song on repeat.
List<TopArtist> topArtists(List<Track> taste, Set<String> played) {
  int heard(List<Track> songs) =>
      songs.where((song) => played.contains(song.id)).length;
  return [
    for (final songs
        in _byArtist(taste).toList()..sort(
          (a, b) => switch (heard(b).compareTo(heard(a))) {
            0 => b.length.compareTo(a.length),
            final order => order,
          },
        ))
      (name: firstArtist(songs.first.artist), songs: songs),
  ];
}

/// A mix for each of the first [artists], the same all [day].
List<Mix> artistMixes(List<TopArtist> artists, DateTime day) => [
  for (final (i, artist) in artists.take(10).indexed)
    Mix(
      i + 1,
      '${artist.name} Mix',
      tracks: ([...artist.songs]..shuffle(_random(day, i))).take(30).toList(),
    ),
];

Random _random(DateTime day, int i) =>
    Random((day.year * 372 + day.month * 31 + day.day) * 5 + i);

const mixLength = 30;

/// How many of the user's own songs a mix has, if there are similar ones too.
const ownInMix = 20;

/// Thirty songs: those of [mix] and similar ones from the online sources.
Future<List<Track>> loadMix(
  ProviderRegistry providers,
  Mix mix, {
  bool Function(Track track) allows = _anything,
}) async {
  if (mix.genre case final genre?) {
    final songs = await _merge([
      for (final provider in providers.enabled)
        if (provider case final ChartsProvider charts) charts.topInGenre(genre),
    ]);
    return songs.where(allows).toList();
  }
  final similar = await Future.wait([
    for (final seed in mix.tracks.take(2)) similarTo(providers, seed),
  ]);
  final seen = <String>{};
  return [
    for (final track in [
      ...mix.tracks.take(ownInMix),
      for (final list in similar) ...list,
      ...mix.tracks.skip(ownInMix),
    ])
      if (allows(track) && seen.add(songKey(track))) track,
  ].take(mixLength).toList();
}
