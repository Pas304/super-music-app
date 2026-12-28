import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import 'invidious_piped_provider.dart' show musicContext;
import 'music_provider.dart';
import 'playlist_import.dart' show sameArtist;
import 'playlist_links.dart' show allUnder;

/// [audience] as YouTube Music words it, such as "77.7M monthly audience".
typedef ArtistAbout = ({String? audience, String? bio});

/// Who made a song: names per role, such as "Written by".
typedef Credits = Map<String, List<String>>;

/// What YouTube Music's pages say about artists and songs.
class MusicInfo {
  MusicInfo({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  final _known = <String, Future<Object?>>{};

  Future<Object?> _ask(
    String what,
    Map<String, Object?> body,
    Map<String, String> relayed,
  ) => kIsWeb
      ? getJson(_client, relay(relayed))
      : getJson(
          _client,
          Uri.https('music.youtube.com', '/youtubei/v1/$what', {
            'prettyPrint': 'false',
          }),
          body: {'context': musicContext, ...body},
        );

  /// Asks once per run of the app, unless it failed.
  Future<T> _once<T extends Object?>(String key, Future<T> Function() ask) {
    final answer = _known[key] ??= ask();
    answer.then<void>(
      (_) {},
      onError: (_) {
        _known.remove(key);
      },
    );
    return answer as Future<T>;
  }

  Future<ArtistAbout?> about(String artist) => _once(artist, () async {
    final found = parseArtist(
      await _ask(
        'search',
        {'query': artist, 'params': 'EgWKAQIgAWoKEAkQChAFEAMQBA=='},
        {'artists': artist},
      ),
      artist,
    );
    if (found == null) return null;
    final page = await _page(found.id);
    final bio = allUnder((page as Map)['header'], 'description').firstOrNull;
    return (audience: found.audience, bio: bio == null ? null : _text(bio));
  });

  /// Empty if nobody has listed them. [videoId] is the song on YouTube Music.
  Future<Credits> credits(String videoId) => _once(
    'credits $videoId',
    () async => parseCredits(await _page('MPTC$videoId')),
  );

  Future<Object?> _page(String id) =>
      _ask('browse', {'browseId': id}, {'about': id});
}

String _text(Object? node) => allUnder(
  node,
  'runs',
).expand((runs) => runs as List).map((run) => '${(run as Map)['text']}').join();

/// The best result for [name] in a search for artists.
({String id, String? audience})? parseArtist(Object? json, String name) {
  for (final row in allUnder(json, 'musicResponsiveListItemRenderer')) {
    if (row
        case {
          'flexColumns': [final title, final about, ...],
          'navigationEndpoint': {
            'browseEndpoint': {'browseId': final String id},
          },
        }
        when sameArtist(_text(title), name)) {
      final audience = _text(about).split(' • ').last;
      // "Artist" alone says nothing about it.
      return (
        id: id,
        audience: audience.contains(RegExp(r'\d')) ? audience : null,
      );
    }
  }
  return null;
}

Credits parseCredits(Object? json) => {
  for (final section in allUnder(
    json,
    'dismissableDialogContentSectionRenderer',
  ))
    if (section case {'title': final title, 'subtitle': final names})
      _text(title): [
        for (final name in _text(names).split('\n'))
          if (name.trim().isNotEmpty) name.trim(),
      ],
};
