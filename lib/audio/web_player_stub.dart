import 'dart:io';

import 'package:path/path.dart' as p;

/// A file of the `web` folder, which the Windows app has as assets.
Uri webFile(String name) => Uri.file(
  p.join(
    p.dirname(Platform.resolvedExecutable),
    'data',
    'flutter_assets',
    'web',
    name,
  ),
);

void fixWebPlayer() {}

bool playsHls() => false;

bool isInstalled() => true;

bool isSilenced() => false;

void onShared(void Function(String text) listener) {}
