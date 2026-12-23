import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../providers/music_provider.dart' show ProviderException, userAgent;
import 'database.dart';
import 'sync_data.dart';

typedef _Row = ({String version, SyncData data});

/// Keeps the user's devices alike through their row in a Supabase table.
/// Notifies when [busy], [error] or [account] change.
class CloudSync extends ChangeNotifier {
  CloudSync(this._db, {required this.onApplied, http.Client? client})
    : _client = client ?? http.Client();

  static const _host = 'xecfolwutlqxfpbfbzft.supabase.co';

  /// Made to be public: the table's row-level security guards the data.
  static const _key = 'sb_publishable_UCDuzXARDu6-IxZLReQ1Fg_hTN9Z7_C';

  final MusicDatabase _db;
  final http.Client _client;

  /// Called after a sync changed what is saved here.
  final Future<void> Function() onApplied;

  // shortcut: the session is stored unencrypted in the app's own database, move
  // it to the system keychain if the app ever ships to other people.
  /// Gets a new [_access] token, once: each answer brings the next one.
  String? _refresh;
  String? _access;
  DateTime _accessEnds = DateTime(0);
  String _user = '';

  /// The email address signed in with. Stays after a session ends by itself.
  String? account;
  String? error;
  DateTime? syncedAt;
  bool get connected => _refresh != null;
  bool get busy => _running != null;

  Future<void>? _running;
  Timer? _timer;
  bool _applying = false;

  Future<void> load() async {
    // Left by the version that synced through GitHub: a token nobody needs.
    if (await _db.setting('sync_gist') case final String gist
        when gist.isNotEmpty) {
      for (final key in ['token', 'account', 'gist', 'base']) {
        await _db.saveSetting('sync_$key', '');
      }
    }
    Future<String?> saved(String key) async =>
        switch (await _db.setting('sync_$key')) {
          null || '' => null,
          final value => value,
        };
    account = await saved('account');
    _user = await saved('user') ?? '';
    _refresh = await saved('session');
  }

  /// Signs in, or makes the account first if [create]. Then syncs, which may
  /// leave an [error]. Throws a [ProviderException] if not signed in.
  Future<void> signIn(
    String email,
    String password, {
    bool create = false,
  }) async {
    await _running;
    final session = await _auth(
      create ? 'signup' : 'token?grant_type=password',
      {'email': email, 'password': password},
    );
    if (session['access_token'] == null) {
      throw const ProviderException(
        'Open the link in the email you were sent, then sign in',
      );
    }
    // What this device last shared, it may have shared with someone else.
    await _db.saveSetting('sync_base', '');
    account = email;
    await _db.saveSetting('sync_account', email);
    await _keep(session);
    notifyListeners();
    await sync();
  }

  /// Leaves the synced copy and what is saved here as they are.
  Future<void> signOut() async {
    _timer?.cancel();
    await _running;
    try {
      await _send('POST', '/auth/v1/logout?scope=local', token: await _token());
    } catch (_) {
      // Offline or ended already: forgetting it here is what counts.
    }
    account = error = syncedAt = null;
    await _forget();
    for (final key in ['account', 'user', 'base']) {
      await _db.saveSetting('sync_$key', '');
    }
    notifyListeners();
  }

  Future<void> _keep(Map session) async {
    _refresh = session['refresh_token'] as String;
    await _db.saveSetting('sync_session', _refresh!);
    _user = (session['user'] as Map)['id'] as String;
    await _db.saveSetting('sync_user', _user);
    _access = session['access_token'] as String;
    _accessEnds = DateTime.now().add(
      Duration(seconds: session['expires_in'] as int) -
          const Duration(minutes: 1),
    );
  }

  Future<void> _forget() async {
    _refresh = _access = null;
    await _db.saveSetting('sync_session', '');
  }

  Future<String> _token() async {
    if (_access case final token? when DateTime.now().isBefore(_accessEnds)) {
      return token;
    }
    try {
      await _keep(
        await _auth('token?grant_type=refresh_token', {
          'refresh_token': _refresh,
        }),
      );
    } on ProviderException catch (e) {
      if (![400, 401, 403].contains(e.statusCode)) rethrow;
      await _forget();
      throw const ProviderException('You were signed out. Sign in again');
    }
    return _access!;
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
      error = 'No connection to the sync service';
    } on TimeoutException {
      error = 'The sync service took too long to answer';
    } catch (e) {
      error = 'Could not sync: $e';
    } finally {
      _running = null;
      notifyListeners();
    }
  }();

  Future<void> _sync() async {
    var row = await _read();
    // Without the copy it belongs to, the base would make songs look removed.
    final saved = row == null ? '' : await _db.setting('sync_base') ?? '';
    final base = saved.isEmpty ? null : SyncData.parse(saved);

    for (var attempt = 0; attempt < 4; attempt++) {
      final remote = row?.data;
      final result = await _apply(
        (local) => merge(base, local, remote ?? SyncData()),
      );
      final text = result.merged.encode();
      if (text == remote?.encode() || await _write(text, row?.version)) {
        // Only what this device really has: the rest was never removed here.
        await _db.saveSetting(
          'sync_base',
          result.merged.within(result.held).encode(),
        );
        return;
      }
      // Another device saved in between: take that in first.
      row = await _read();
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

  static const _table = '/rest/v1/user_libraries';

  /// Null if nothing was saved yet.
  Future<_Row?> _read() async {
    final rows = await _send(
      'GET',
      '$_table?select=data,updated_at&user_id=eq.$_user',
      token: await _token(),
    ) as List;
    if (rows.isEmpty) return null;
    final row = rows.first as Map;
    return (
      version: row['updated_at'] as String,
      data: SyncData.parse(jsonEncode(row['data'])),
    );
  }

  /// Saves [text] unless the copy is no longer [version]. Whether it did.
  Future<bool> _write(String text, String? version) async {
    final token = await _token();
    final body = {
      'user_id': _user,
      'data': jsonDecode(text),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    if (version == null) {
      try {
        await _send('POST', _table, token: token, body: body);
        return true;
      } on ProviderException catch (e) {
        if (e.statusCode == 409) return false;
        rethrow;
      }
    }
    final at = Uri.encodeQueryComponent(version);
    final saved = await _send(
      'PATCH',
      '$_table?user_id=eq.$_user&updated_at=eq.$at&select=updated_at',
      token: token,
      body: body,
    );
    return (saved as List).isNotEmpty;
  }

  Future<Map> _auth(String path, Object body) async =>
      await _send('POST', '/auth/v1/$path', body: body) as Map;

  Future<Object?> _send(
    String method,
    String path, {
    String? token,
    Object? body,
  }) async {
    final request = http.Request(method, Uri.parse('https://$_host$path'))
      ..headers.addAll({
        'apikey': _key,
        if (token != null) 'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        'Prefer': 'return=representation',
        'User-Agent': userAgent,
      });
    if (body != null) request.body = jsonEncode(body);
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(const Duration(seconds: 20)),
    ).timeout(const Duration(seconds: 30));
    final status = response.statusCode;
    Object? answer;
    try {
      answer = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      // Empty, or a web page from something in between.
    }
    if (status >= 200 && status < 300) return answer;
    if (status == 401) _access = null;
    final details = answer is Map ? answer : const {};
    throw ProviderException(switch (details['error_code'] ?? details['code']) {
      'invalid_credentials' => 'Wrong email or password',
      'user_already_exists' => 'This email has an account already. Sign in',
      '42501' => 'The user_libraries table does not allow this. See the README',
      _ when status == 429 => 'Too many attempts. Wait a little',
      _ when details['msg'] is String => details['msg'] as String,
      _ => 'The sync service returned $status',
    }, statusCode: status);
  }
}
