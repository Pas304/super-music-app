import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/database.dart';
import '../core/models.dart';
import 'music_provider.dart';

const audioExtensions = ['mp3', 'flac', 'm4a', 'ogg', 'opus', 'wav'];

class LocalProvider implements MusicProvider {
  LocalProvider(this._db, {required this.root, required this.artDir});

  final MusicDatabase _db;

  /// Paths inside [root] are stored relative to it, because iOS moves the app's
  /// container on reinstall. Paths elsewhere stay absolute.
  final String root;
  final String artDir;

  @override
  String get id => 'local';

  @override
  String get name => 'On this device';

  @override
  Future<List<Track>> search(String query) => _db.searchTracks(id, query);

  @override
  Future<Uri> resolve(Track track) async {
    final file = File(p.join(root, track.uri));
    if (!await file.exists()) {
      throw FileSystemException('File is missing', file.path);
    }
    return file.uri;
  }

  /// Adds every audio file under [directory] to the library; returns the count.
  Future<int> scan(String directory) async {
    final (root, artDir) = (this.root, this.artDir);
    final tracks = await Isolate.run(() => _scan(directory, root, artDir));
    await _db.upsertTracks(tracks);
    return tracks.length;
  }

  /// Copies picked files into [root] without overwriting different songs.
  Future<void> import(Iterable<String> paths) async {
    for (final path in paths) {
      final source = File(path);
      var target = File(p.join(root, p.basename(path)));
      for (var n = 2; await target.exists(); n++) {
        if (await target.length() == await source.length()) break;
        target = File(
          p.join(
            root,
            '${p.basenameWithoutExtension(path)} ($n)${p.extension(path)}',
          ),
        );
      }
      if (!await target.exists()) await source.copy(target.path);
    }
  }
}

Future<List<Track>> _scan(String directory, String root, String artDir) async {
  final tracks = <Track>[];
  // Unreadable subfolders are skipped rather than ending the scan.
  final entities = Directory(directory)
      .list(recursive: true, followLinks: false)
      .handleError((_) {});
  await for (final file in entities) {
    if (file is! File) continue;
    final extension = p.extension(file.path).toLowerCase();
    if (!audioExtensions.contains(extension.replaceFirst('.', ''))) continue;
    final path = p.isWithin(root, file.path)
        ? p.relative(file.path, from: root)
        : file.path;
    AudioMetadata? tags;
    try {
      tags = readMetadata(file, getImage: true);
    } catch (_) {
      // Damaged or missing tags: the file may still play, so list it by name.
    }
    tracks.add(
      Track(
        id: 'local:$path',
        providerId: 'local',
        title: _text(tags?.title) ?? p.basenameWithoutExtension(path),
        artist: _text(tags?.artist) ?? 'Unknown artist',
        album: _text(tags?.album) ?? 'Unknown album',
        duration: tags?.duration,
        uri: path,
        art: _saveArt(tags, artDir),
      ),
    );
  }
  return tracks;
}

String? _text(String? tag) {
  final text = tag?.trim();
  return text == null || text.isEmpty ? null : text;
}

String? _saveArt(AudioMetadata? tags, String artDir) {
  final picture = tags?.pictures.firstOrNull;
  if (picture == null || picture.bytes.isEmpty) return null;
  // Named by content, so an album's tracks share one file.
  final name = sha1.convert(picture.bytes).toString();
  final file = File(p.join(artDir, name));
  if (!file.existsSync()) file.writeAsBytesSync(picture.bytes);
  return name;
}
