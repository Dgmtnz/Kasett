import 'package:flutter/material.dart';

import '../../services/settings_service.dart';

/// Holds the user's accent-colour preference and notifies listeners when it
/// changes so the [MaterialApp] can rebuild its theme on the fly.
///
/// Two modes:
///   - dynamic (Material You): the accent follows the system palette derived
///     from the wallpaper (Android 12+). This is the default.
///   - custom: a fixed accent the user picked from the settings colour picker.
class ThemeController extends ChangeNotifier {
  ThemeController(this._settings)
      : _useDynamic = _settings.useDynamicColor,
        _accent = _settings.accentColor;

  final SettingsService _settings;

  bool _useDynamic;
  Color _accent;

  bool get useDynamicColor => _useDynamic;

  /// The custom accent the user picked (used when [useDynamicColor] is false,
  /// and as the fallback when the system can't provide a dynamic colour).
  Color get customAccent => _accent;

  /// Resolves the accent to apply, given the dynamic colour the platform
  /// reported (may be null on Android < 12 or unsupported launchers).
  Color resolveAccent(Color? dynamicAccent) {
    if (_useDynamic && dynamicAccent != null) return dynamicAccent;
    return _accent;
  }

  Future<void> setUseDynamicColor(bool value) async {
    if (_useDynamic == value) return;
    _useDynamic = value;
    await _settings.setUseDynamicColor(value);
    notifyListeners();
  }

  Future<void> setCustomAccent(Color color) async {
    _accent = color;
    _useDynamic = false;
    await _settings.setAccentColor(color);
    notifyListeners();
  }
}
