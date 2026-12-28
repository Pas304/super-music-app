import 'dart:convert';

import 'package:material_ui/material_ui.dart';

/// A theme file: `{"name": "...", "vars": {"--primary": "#1db954", ...}}`.
///
/// Works like CSS custom properties: any value may be `var(--other)`, and any
/// variable left out keeps its default.
class AppTheme {
  AppTheme._(this.name, this._vars);

  final String name;
  final Map<String, String> _vars;

  static const defaults = {
    '--background': '#121212',
    '--surface': '#1e1e1e',
    '--sidebar': '#0a0a0a',
    '--player-bar': 'var(--surface)',
    '--primary': '#1ed760',
    '--text': '#ffffff',
    '--text-muted': '#b3b3b3',
    '--radius': '8px',
    '--sidebar-width': '232px',
    '--sidebar-position': 'left',
    '--density': 'comfortable',
  };

  /// Throws a [FormatException] with a readable message on any bad value, so a
  /// broken theme is refused at import and never reaches the UI.
  factory AppTheme.parse(String source) {
    final json = jsonDecode(source);
    if (json is! Map || json['name'] is! String || json['vars'] is! Map) {
      throw const FormatException('A theme needs a "name" and a "vars" object');
    }
    final name = (json['name'] as String).trim();
    if (name.isEmpty) throw const FormatException('The theme name is empty');
    final vars = {...defaults};
    for (final MapEntry(:key, :value) in (json['vars'] as Map).entries) {
      if (!defaults.containsKey(key)) {
        throw FormatException('Unknown variable $key');
      }
      vars[key as String] = '$value'.trim();
    }
    final theme = AppTheme._(name, vars);
    // Read everything once: this is the validation.
    theme
      ..toThemeData()
      ..sidebar
      ..playerBar
      ..sidebarWidth
      ..sidebarOnRight;
    return theme;
  }

  /// This theme with [accent], like `#1db954`, as its main colour.
  AppTheme withAccent(String accent) =>
      AppTheme._(name, {..._vars, '--primary': accent});

  static bool isColor(String text) =>
      RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(text);

  Color get background => _color('--background');
  Color get surface => _color('--surface');
  Color get sidebar => _color('--sidebar');
  Color get playerBar => _color('--player-bar');
  Color get primary => _color('--primary');
  double get radius => _length('--radius', 0, 48);
  double get sidebarWidth => _length('--sidebar-width', 160, 400);
  bool get sidebarOnRight =>
      _keyword('--sidebar-position', const ['left', 'right']) == 'right';
  bool get compact =>
      _keyword('--density', const ['comfortable', 'compact']) == 'compact';

  ThemeData toThemeData() {
    final text = _color('--text');
    final brightness = ThemeData.estimateBrightnessForColor(background);
    final onPrimary =
        ThemeData.estimateBrightnessForColor(primary) == Brightness.dark
        ? Colors.white
        : Colors.black;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
    );
    return ThemeData(
      colorScheme:
          ColorScheme.fromSeed(
            seedColor: primary,
            brightness: brightness,
          ).copyWith(
            primary: primary,
            onPrimary: onPrimary,
            surface: background,
            surfaceContainer: surface,
            surfaceContainerHigh: surface,
            surfaceContainerLow: surface,
            onSurface: text,
            onSurfaceVariant: _color('--text-muted'),
          ),
      visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
      cardTheme: CardThemeData(color: surface, shape: shape),
      dialogTheme: DialogThemeData(shape: shape),
      listTileTheme: ListTileThemeData(shape: shape, selectedColor: primary),
    );
  }

  String _resolve(String key) {
    var value = _vars[key]!;
    for (var hops = 0; ; hops++) {
      final reference = RegExp(r'^var\((--[\w-]+)\)$').firstMatch(value)?[1];
      if (reference == null) return value;
      final next = _vars[reference];
      if (next == null) throw FormatException('$key uses unknown $reference');
      if (hops > _vars.length) throw FormatException('$key refers to itself');
      value = next;
    }
  }

  Color _color(String key) {
    final hex = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch(_resolve(key))?[1];
    if (hex == null) throw FormatException('$key must look like #1db954');
    return Color(0xFF000000 | int.parse(hex, radix: 16));
  }

  double _length(String key, double min, double max) {
    final value = double.tryParse(
      _resolve(key).replaceFirst(RegExp(r'px$'), ''),
    );
    if (value == null || !(value >= min && value <= max)) {
      throw FormatException('$key must be between ${min}px and ${max}px');
    }
    return value;
  }

  String _keyword(String key, List<String> allowed) {
    final value = _resolve(key);
    if (!allowed.contains(value)) {
      throw FormatException('$key must be one of: ${allowed.join(', ')}');
    }
    return value;
  }
}
