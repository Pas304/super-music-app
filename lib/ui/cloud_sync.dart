import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show TextInput;
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/cloud_sync.dart';
import '../providers/music_provider.dart';
import 'search_page.dart' show describeError;

Future<void> openSignIn(BuildContext context) => Navigator.push(
  context,
  MaterialPageRoute<void>(builder: (_) => const SignInPage()),
);

/// Signs in to cloud sync, or makes an account for it.
class SignInPage extends StatefulWidget {
  const SignInPage({super.key});

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _create = false;
  bool _hidden = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    if (_busy) return;
    if (email.isEmpty || _password.text.isEmpty) {
      return setState(() => _error = 'Enter your email and password');
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final cloud = AppScope.of(context).cloud;
    final messenger = ScaffoldMessenger.of(context);
    // Leaves from the catch: Dart's web compiler gets a nullable "error" that is
    // read after an awaiting try wrong, and showed a good sign-in as a failure.
    void fail(String error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error;
      });
    }

    try {
      await cloud.signIn(email, _password.text, create: _create);
    } on ProviderException catch (e) {
      return fail(e.message);
    } catch (e) {
      return fail('Could not sign in: ${describeError(e)}');
    }
    TextInput.finishAutofillContext();
    messenger.showSnackBar(
      SnackBar(
        content: Text(switch (cloud.error) {
          null => 'Signed in and synced',
          final problem => 'Signed in, but not synced: $problem',
        }),
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final action = _create ? 'Create account' : 'Sign in';
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: AutofillGroup(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _create ? 'Create your account' : 'Welcome back',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Use the same account on each device to keep playlists, '
                    'likes and history in sync.',
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _email,
                    enabled: !_busy,
                    autocorrect: false,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autofillHints: const [AutofillHints.email],
                    decoration: const InputDecoration(
                      labelText: 'Email',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _password,
                    enabled: !_busy,
                    obscureText: _hidden,
                    autocorrect: false,
                    enableSuggestions: false,
                    autofillHints: [
                      _create
                          ? AutofillHints.newPassword
                          : AutofillHints.password,
                    ],
                    decoration: InputDecoration(
                      labelText: 'Password',
                      errorText: _error,
                      errorMaxLines: 3,
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: _hidden ? 'Show password' : 'Hide password',
                        onPressed: () => setState(() => _hidden = !_hidden),
                        icon: Icon(
                          _hidden ? Icons.visibility : Icons.visibility_off,
                        ),
                      ),
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: Text(_busy ? 'One moment…' : action),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _create = !_create;
                            _error = null;
                          }),
                    child: Text(
                      _create
                          ? 'I have an account already'
                          : 'I need an account',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Offers sync on Home until it is set up or turned down.
class SyncBanner extends StatelessWidget {
  const SyncBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return ListenableBuilder(
      listenable: app.cloud,
      builder: (context, _) => !app.offerSync || app.cloud.connected
          ? const SizedBox.shrink()
          : Card(
              margin: const EdgeInsets.fromLTRB(8, 0, 8, 16),
              child: ListTile(
                leading: const Icon(Icons.cloud_sync),
                title: const Text('Keep your devices in sync'),
                subtitle: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Playlists, likes and history, on every device.',
                    ),
                    TextButton(
                      onPressed: () => openSignIn(context),
                      child: const Text('Sign in'),
                    ),
                    TextButton(
                      onPressed: app.declineSync,
                      child: const Text('Not now'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// The account, and backups by hand.
class SyncCard extends StatelessWidget {
  const SyncCard({super.key});

  Future<void> _export(BuildContext context) async {
    final cloud = AppScope.of(context).cloud;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final day = DateTime.now().toIso8601String().substring(0, 10);
      final file = await FilePicker.saveFile(
        fileName: 'super-music-backup-$day.json',
        bytes: utf8.encode(await cloud.backup()),
        mimeType: 'application/json',
      );
      if (file == null) return;
      messenger.showSnackBar(const SnackBar(content: Text('Backup saved')));
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save the backup: $error')),
      );
    }
  }

  Future<void> _import(BuildContext context) async {
    final cloud = AppScope.of(context).cloud;
    final messenger = ScaffoldMessenger.of(context);
    var message = 'Backup added to your music';
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file == null) return;
      await cloud.restore(utf8.decode(await file.readAsBytes()));
    } on FormatException catch (error) {
      message = 'Could not import: ${error.message}';
    } catch (error) {
      message = 'Could not import: $error';
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  String _status(BuildContext context, CloudSync cloud) {
    if (!cloud.connected && cloud.error == null) {
      return 'Keeps playlists, likes, history and "Don\'t recommend" the same '
          'on all your devices.';
    }
    if (cloud.busy) return 'Syncing…';
    if (cloud.error case final error?) return error;
    return switch (cloud.syncedAt) {
      null => 'Signed in',
      final at => 'Synced at ${TimeOfDay.fromDateTime(at).format(context)}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final cloud = AppScope.of(context).cloud;
    return ListenableBuilder(
      listenable: cloud,
      builder: (context, _) => Card(
        margin: const EdgeInsets.all(8),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                leading: Icon(
                  cloud.error == null ? Icons.cloud_sync : Icons.cloud_off,
                ),
                title: Text(
                  cloud.account == null
                      ? 'Cloud Sync Account'
                      : 'Cloud Sync Account: ${cloud.account}',
                ),
                subtitle: Text(_status(context, cloud)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (cloud.connected) ...[
                      FilledButton(
                        onPressed: cloud.busy ? null : cloud.sync,
                        child: const Text('Sync now'),
                      ),
                      TextButton(
                        onPressed: cloud.busy ? null : cloud.signOut,
                        child: const Text('Sign out'),
                      ),
                    ] else
                      FilledButton(
                        onPressed: () => openSignIn(context),
                        child: const Text('Sign in or create account'),
                      ),
                    OutlinedButton(
                      onPressed: () => _export(context),
                      child: const Text('Export Backup (.json)'),
                    ),
                    OutlinedButton(
                      onPressed: () => _import(context),
                      child: const Text('Import Backup (.json)'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
