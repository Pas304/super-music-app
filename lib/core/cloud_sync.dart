import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../providers/music_provider.dart' show ProviderException, userAgent;
import 'database.dart';
import 'sync_data.dart';

typedef _Gist = ({String id, String version, SyncData data});

/// Keeps the user's devices alike through a secret gist in their own GitHub
/// account. Notifies when [busy], [error] or [account] change.
class CloudSync extends ChangeNotifier {
  CloudSync(this._db, {required this.onApplied, http.Client? client})
    : _client = client ?? http.Client();

  final MusicDatabase _db;
  final http.Client _client;

  /// Called after a sync changed what is saved here.
  final Future<void> Function() onApplied;

  static const fileName = 'super-music-app-sync.json';

  // shortcut: the token is stored unencrypted in the app's own database, move
  // it to the system keychain if the app ever ships to other people.
  String? _token;
  String? account;
  String? error;
  DateTime? syncedAt;
  bool get connected => _token != null;
  bool get busy => _running != null;

  Future<void>? _running;
  Timer? _timer;
  bool _applying = false;

  Future<void> load() async {
    account = await _db.setting('sync_account');
    final token = await _db.setting('sync_token') ?? '';
    _token = token.isEmpty ? null : token;
  }

  /// Checks [token], syncs, and remembers it only if that worked. Throws a
  /// [ProviderException] otherwise.
  Future<void> connect(String token) async {
    await _running;
    _token = token;
    try {
      final user = await _send('GET', '/user') as Map;
      await _db.saveSetting('sync_gist', '');
      await _db.saveSetting('sync_base', '');
      await _start();
      if (error case final message?) throw ProviderException(message);
      account = user['login'] as String;
      await _db.saveSetting('sync_account', account!);
      await _db.saveSetting('sync_token', token);
    } catch (_) {
      _token = null;
      error = null;
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  /// Leaves the gist and what is saved here as they are.
  Future<void> disconnect() async {
    _timer?.cancel();
    await _running;
    _token = account = error = syncedAt = null;
    for (final key in ['token', 'account', 'gist', 'base']) {
      await _db.saveSetting('sync_$key', '');
    }
    notifyListeners();
  }

  /// To be called when something that is shared changed. Waits a little, as
  /// changes tend to come together.
  void changed() {
    if (!connected || _applying) return;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 8), () => unawaited(sync()));
  }

  /// Does now what [changed] left for later.
  void flush() {
    if (_timer?.isActive ?? false) unawaited(sync());
  }

  /// Never throws; see [error].
  Future<void> sync() async {
    if (!connected) return;
    await _running;
    if (connected) await _start();
  }

  Future<void> _start() => _running ??= () async {
    _timer?.cancel();
    // Lets `_running` be set, so that listeners see it.
    await null;
    notifyListeners();
    try {
      await _sync();
      error = null;
      syncedAt = DateTime.now();
    } on ProviderException catch (e) {
      error = e.message;
    } on FormatException catch (e) {
      error = 'Could not read the synced copy: ${e.message}';
    } on http.ClientException {
      error = 'No connection to GitHub';
    } on TimeoutException {
      error = 'GitHub took too long to answer';
    } catch (e) {
      error = 'Could not sync: $e';
    } finally {
      _running = null;
      notifyListeners();
    }
  }();

  Future<void> _sync() async {
    final known = await _db.setting('sync_gist') ?? '';
    var gist = known.isEmpty ? null : await _read(known);
    // Without the copy it belongs to, the base would make songs look removed.
    final saved = gist == null ? '' : await _db.setting('sync_base') ?? '';
    final base = saved.isEmpty ? null : SyncData.parse(saved);
    gist ??= await _find();

    for (var attempt = 0; attempt < 4; attempt++) {
      final remote = gist?.data ?? SyncData();
      final result = await _apply((local) => merge(base, local, remote));
      final text = result.merged.encode();
      _Gist? overwritten;
      var id = gist?.id;
      if (gist == null) {
        final made = await _send('POST', '/gists', {
          'description': 'Super Music: playlists, likes and history',
          'public': false,
          'files': {
            fileName: {'content': text},
          },
        }) as Map;
        id = made['id'] as String;
      } else if (text != remote.encode()) {
        final made = await _send('PATCH', '/gists/$id', {
          'files': {
            fileName: {'content': text},
          },
        }) as Map;
        final versions = [
          for (final v in made['history'] as List) (v as Map)['version'],
        ];
        // Another device saved in between: take in what was just overwritten.
        if (versions.length > 1 && versions[1] != gist.version) {
          final lost = await _read('$id/${versions[1]}');
          if (lost != null) {
            overwritten = (
              id: id!,
              version: versions[0] as String,
              data: lost.data,
            );
          }
        }
      }
      if (overwritten == null) {
        // Only what this device really has: the rest was never removed here.
        await _db.saveSetting(
          'sync_base',
          result.merged.within(result.held).encode(),
        );
        await _db.saveSetting('sync_gist', id!);
        return;
      }
      gist = overwritten;
    }
    throw const ProviderException('Another device keeps saving; trying later');
  }

  Future<SyncResult> _apply(SyncData Function(SyncData local) combine) async {
    final result = await _db.sync(combine);
    if (result.changed) {
      _applying = true;
      try {
        await onApplied();
      } finally {
        _applying = false;
      }
    }
    return result;
  }

  Future<String> backup() async => (await _db.syncData()).encode();

  /// Adds what [text] has to what is saved here; removes nothing. Throws a
  /// [FormatException] if it is not a backup.
  Future<void> restore(String text) async {
    final backup = SyncData.parse(text);
    await _running;
    await _apply((local) => merge(null, local, backup));
    changed();
  }

  /// The oldest one, so that every device picks the same.
  Future<_Gist?> _find() async {
    String? id;
    for (var page = 1; ; page++) {
      final gists =
          await _send('GET', '/gists?per_page=100&page=$page') as List;
      for (final gist in gists.cast<Map>()) {
        // Newest first.
        if ((gist['files'] as Map).containsKey(fileName)) {
          id = gist['id'] as String;
        }
      }
      if (gists.length < 100) break;
    }
    return id == null ? null : _read(id);
  }

  /// Null if it was deleted.
  Future<_Gist?> _read(String id) async {
    final Map gist;
    try {
      gist = await _send('GET', '/gists/$id') as Map;
    } on ProviderException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
    final file = (gist['files'] as Map)[fileName] as Map?;
    if (file == null) return null;
    var text = file['content'] as String;
    if (file['truncated'] == true) {
      // Over 1 MB. The address itself is the key, so the token stays here.
      final response = await _client
          .get(Uri.parse(file['raw_url'] as String))
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        throw const ProviderException('GitHub did not send the synced copy');
      }
      text = utf8.decode(response.bodyBytes);
    }
    return (
      id: gist['id'] as String,
      version: ((gist['history'] as List).first as Map)['version'] as String,
      data: SyncData.parse(text),
    );
  }

  Future<Object?> _send(String method, String path, [Object? body]) async {
    final request =
        http.Request(method, Uri.parse('https://api.github.com$path'))
          ..headers.addAll({
            'Authorization': 'Bearer $_token',
            'Accept': 'application/vnd.github+json',
            'User-Agent': userAgent,
          });
    if (body != null) request.body = jsonEncode(body);
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(const Duration(seconds: 20)),
    ).timeout(const Duration(seconds: 30));
    final status = response.statusCode;
    if (status >= 200 && status < 300) {
      return jsonDecode(utf8.decode(response.bodyBytes));
    }
    throw ProviderException(switch (status) {
      401 => 'GitHub does not accept this token. It may be mistyped or expired',
      403 || 429 when response.headers['x-ratelimit-remaining'] == '0' =>
        'GitHub is busy; trying later',
      403 || 404 when method != 'GET' =>
        'This token may not write gists. It needs the "gist" permission',
      _ => 'GitHub returned $status',
    }, statusCode: status);
  }
}
