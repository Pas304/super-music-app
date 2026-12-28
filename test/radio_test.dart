import 'package:flutter_test/flutter_test.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/core/radio.dart';
import 'package:super_music_app/providers/music_provider.dart';

Track track(String title, String artist, {int seconds = 200}) => Track(
  id: 'x:$title',
  providerId: 'x',
  title: title,
  artist: artist,
  duration: Duration(seconds: seconds),
  uri: title,
);

class Online implements MusicProvider, RadioProvider, DiscoveryProvider {
  bool down = false;
  int _made = 0;

  @override
  String get id => 'x';
  @override
  String get name => id;
  @override
  Future<List<Track>> discover() async =>
      down ? throw Exception('down') : [track('Hit', 'Star')];
  @override
  Future<List<Track>> similar(Track seed) async => down
      ? throw Exception('down')
      : [
          for (var i = 0; i < 4; i++) track('New ${_made++}', 'Other'),
          track('Whole album', 'Other', seconds: 3600),
        ];
  @override
  Future<List<Track>> search(String query) async => const [];
  @override
  Future<Uri> resolve(Track track) => throw UnimplementedError();
}

void main() {
  test('My Wave never ends, mixes in new songs and does not repeat', () async {
    final online = Online();
    final own = [for (var i = 0; i < 9; i++) track('Own $i', 'Me')];
    final wave = Wave(
      ProviderRegistry()..register(online),
      taste: own,
      likedIds: {'x:Own 1'},
    );
    final heard = <String>[];
    for (var i = 0; i < 20; i++) {
      final batch = await wave.next();
      expect(batch, isNotEmpty);
      heard.addAll(batch.map((t) => t.title));
    }
    expect(heard.toSet().length, heard.length);
    expect(heard.take(3), everyElement(startsWith('Own')));
    expect(heard.where((t) => t.startsWith('Own')).length, 9);
    expect(heard, isNot(contains('Whole album')));

    online.down = true;
    expect((await wave.next()).length, 3, reason: 'offline, it starts over');
  });

  test(
    'My Wave without a library plays what is popular, or says why',
    () async {
      final online = Online();
      final registry = ProviderRegistry()..register(online);
      Wave empty() => Wave(registry, taste: const [], likedIds: const {});
      expect((await empty().next()).single.title, 'Hit');
      online.down = true;
      expect(empty().next(), throwsA(isA<ProviderException>()));
    },
  );

  test('refused songs stay out of the wave and the mixes', () async {
    final registry = ProviderRegistry()..register(Online());
    bool allows(Track track) => track.artist != 'Me' && track.title != 'New 1';
    final own = [track('Mine', 'Me'), track('Good', 'You')];
    final wave = Wave(registry, taste: own, likedIds: const {}, allows: allows);
    final songs = [for (var i = 0; i < 4; i++) ...await wave.next()];
    expect(songs.map((t) => t.title), contains('Good'));
    expect(songs.where((t) => !allows(t)), isEmpty);
    final mix = Mix(1, '', tracks: own);
    final mixed = await loadMix(registry, mix, allows: allows);
    expect(mixed, isNotEmpty);
    expect(mixed.where((t) => !allows(t)), isEmpty);
  });

  test('artist mixes: the most played first, twenty of the own songs and '
      'ten similar ones', () async {
    final taste = [
      for (var i = 0; i < 25; i++) track('many-$i', 'Many'),
      for (var i = 0; i < 3; i++) track('heard-$i', 'Heard, Guest'),
      track('?', 'Unknown artist'),
    ];
    final artists = topArtists(taste, {taste[25].id, taste[26].id});
    expect(artists.map((a) => a.name), ['Heard', 'Many']);
    final mixes = artistMixes(artists, DateTime(2026, 12, 28));
    expect(mixes.map((m) => m.label), ['Heard Mix', 'Many Mix']);
    expect(mixes.first.tracks, hasLength(3));

    final all = await loadMix(
      ProviderRegistry()..register(Online()),
      mixes.last,
      allows: (_) => true,
    );
    expect(all, hasLength(30));
    final own = {for (final t in taste) t.id};
    expect(all.take(ownInMix).every((t) => own.contains(t.id)), isTrue);
    expect(all.where((t) => !own.contains(t.id)), isNotEmpty);
  });

  test('daily mixes: by artist, the same all day, moods as a fallback', () {
    final taste = [
      for (var a = 0; a < 3; a++)
        for (var i = 0; i < 20 - a; i++) track('$a-$i', 'Artist $a, Guest'),
      track('?', 'Unknown artist'),
    ];
    final today = DateTime(2026, 12, 23);
    final mixes = dailyMixes(taste, today);
    expect(mixes.map((m) => m.label), [
      'Artist 0', 'Artist 1', 'Artist 2', 'Rock', 'Soul', //
    ]);
    expect(mixes[3].genre, 'Rock');
    List<String> titles(DateTime day) =>
        dailyMixes(taste, day).first.tracks.map((t) => t.title).toList();
    expect(titles(today), titles(today));
    expect(titles(today), isNot(titles(DateTime(2026, 12, 24))));
  });
}
