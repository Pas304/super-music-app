import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'playlist_import.dart' show isUnwanted;

/// A source of music. Implement this and pass it to [ProviderRegistry.register]
/// to add one; nothing else in the app needs to change. The interfaces below
/// are optional extras.
abstract interface class MusicProvider {
  /// Stable and unique: it is stored with every track.
  String get id;
  String get name;

  Future<List<Track>> search(String query);

  /// Turns a track into something playable, either a `file:` or `http(s):` URI.
  /// Called right before playback, so short-lived stream URLs are fine. An HLS
  /// stream has to be a single, unencrypted playlist.
  Future<Uri> resolve(Track track);
}

/// Can do some of the work of [MusicProvider.resolve] before a song is picked.
abstract interface class PreparingProvider {
  /// The address of [track], and how long it can be used.
  Future<(Uri, Duration)> prepare(Track track);
}

/// Has something to show on Home before the user searches.
abstract interface class DiscoveryProvider {
  Future<List<Track>> discover();
}

/// Can suggest songs that go well with one of its own tracks.
abstract interface class RadioProvider {
  Future<List<Track>> similar(Track track);
}

/// Can say what one of its tracks really is, whatever it was saved as.
abstract interface class LookupProvider {
  /// Null if it is gone or cannot be played.
  Future<Track?> lookup(Track track);
}

/// Has charts for Home.
abstract interface class ChartsProvider {
  Future<List<Collection>> topAlbums();
  Future<List<Track>> topInGenre(String genre);
}

/// Can search albums and artists as well as tracks.
abstract interface class CollectionProvider {
  Future<List<Collection>> searchCollections(String query);
  Future<List<Track>> tracksIn(Collection collection);
}

/// Offers more than one bitrate.
abstract interface class BandwidthProvider {
  /// Whether [MusicProvider.resolve] should pick a light stream.
  abstract bool dataSaver;
}

/// Has one text setting, shown on the Settings page and stored for it.
abstract interface class ConfigurableProvider {
  String get configLabel;
  String get configHelp;
  String get config;

  /// Throws a [FormatException] if [value] is unusable; empty clears it.
  set config(String value);
}

/// A failure whose message is meant for the user.
class ProviderException implements Exception {
  const ProviderException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// How many seconds a recording may be off a song's official length.
const lengthTolerance = 15;

/// Whether [length] is that of a clip, a loop or another version of a song which
/// lasts [full].
bool isWrongLength(Duration? full, Duration? length) =>
    full != null &&
    length != null &&
    length > Duration.zero &&
    (full - length).abs() > const Duration(seconds: lengthTolerance);

const userAgent = 'FlutterMusicPlayer/0.1';

/// Whether the player looks YouTube's songs up shortly before their turn, and
/// asks the other sources if no server has them.
bool get looksUpLate =>
    kIsWeb || defaultTargetPlatform == TargetPlatform.windows;

/// Not in browsers: they send their own, and Safari and Firefox would first ask
/// each server for leave to change it.
const agentHeader = kIsWeb ? <String, String>{} : {'User-Agent': userAgent};

/// Where the web version is. The apps use the functions in `api/` there too.
final webServer = kIsWeb
    ? Uri.base
    : Uri.https('super-music-app-eosin.vercel.app');

/// `api/proxy.js`, for what refuses browsers.
Uri relay(Map<String, String> query) =>
    webServer.resolve('/api/proxy').replace(queryParameters: query);

/// Runs [work] so that its requests stop once [abort] completes, or, with null,
/// so that they outlive a search around it.
R abortable<R>(Future<void>? abort, R Function() work) =>
    runZoned(work, zoneValues: {#abort: abort});

/// Posts [body] if there is one.
Future<Object?> getJson(
  http.Client client,
  Uri uri, {
  Object? body,
  Duration busyDelay = const Duration(seconds: 2),
  Duration timeout = const Duration(seconds: 6),
}) async {
  Future<http.Response> ask() async {
    final request = http.AbortableRequest(
      body == null ? 'GET' : 'POST',
      uri,
      abortTrigger: Zone.current[#abort] as Future<void>?,
    )..headers.addAll(agentHeader);
    if (body != null) {
      request
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(body);
    }
    return client.send(request).then(http.Response.fromStream).timeout(timeout);
  }

  var response = await ask();
  // Busy, not broken: wait as long as it asks, within reason.
  for (var i = 1; response.statusCode == 429 && i <= 3; i++) {
    final seconds = int.tryParse(response.headers['retry-after'] ?? '');
    await Future<void>.delayed(
      seconds != null && seconds <= 10
          ? Duration(seconds: seconds)
          : busyDelay * i,
    );
    response = await ask();
  }
  if (response.statusCode != 200) {
    throw ProviderException(
      '${uri.host} returned ${response.statusCode}',
      statusCode: response.statusCode,
    );
  }
  return jsonDecode(utf8.decode(response.bodyBytes));
}

class ProviderRegistry {
  final _providers = <String, MusicProvider>{};

  /// Ids the user switched off. Their saved tracks still play.
  final disabled = <String>{};

  void register(MusicProvider provider) {
    if (_providers.containsKey(provider.id)) {
      throw ArgumentError('Provider "${provider.id}" is already registered');
    }
    _providers[provider.id] = provider;
  }

  /// Browsers cannot reach every source, so the web version lacks some.
  bool has(String id) => _providers.containsKey(id);

  MusicProvider operator [](String id) =>
      _providers[id] ??
      (throw kIsWeb
          ? const ProviderException('it is a file on another device')
          : StateError('No provider "$id" is installed'));

  Iterable<MusicProvider> get all => _providers.values;
  Iterable<MusicProvider> get enabled =>
      all.where((provider) => !disabled.contains(provider.id));

  /// One future per enabled provider, so a slow or failing one holds nobody up.
  /// The user's own files come first, then studio versions, then uploads.
  Map<MusicProvider, Future<List<Track>>> search(String query) {
    const first = ['invidious_piped', 'local'];
    final sources = enabled.toList()
      ..sort((a, b) => first.indexOf(b.id).compareTo(first.indexOf(a.id)));
    return {
      for (final source in sources) source: _guard(_search(source, query)),
    };
  }

  /// Albums and artists. Apart from the songs, which they would hold up.
  Map<MusicProvider, Future<List<Collection>>> searchCollections(
    String query,
  ) => {
    for (final provider in enabled)
      if (provider case final CollectionProvider source)
        provider: _guard(source.searchCollections(query)),
  };

  Map<MusicProvider, Future<List<Track>>> discover() => {
    for (final provider in enabled)
      if (provider case final DiscoveryProvider source)
        provider: _guard(source.discover()),
  };

  Future<List<Track>> _search(MusicProvider provider, String query) async {
    final tracks = await provider.search(query);
    if (!const {'soundcloud', 'invidious_piped'}.contains(provider.id)) {
      return tracks;
    }
    return [
      for (final official in [true, false])
        for (final track in tracks)
          if (track.official == official && !isUnwanted(track, query)) track,
    ];
  }

  Future<List<T>> _guard<T>(Future<List<T>> result) =>
      // ignore(): an error may arrive before its section is on screen.
      result.timeout(const Duration(seconds: 20))..ignore();
}
