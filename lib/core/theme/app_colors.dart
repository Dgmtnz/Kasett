import 'package:flutter/material.dart';

/// Spotify-inspired dark palette (colors redefined, no protected assets used).
class AppColors {
  AppColors._();

  static const Color background = Color(0xFF121212);
  static const Color surface = Color(0xFF1E1E1E);
  static const Color surfaceElevated = Color(0xFF282828);
  static const Color surfaceHigh = Color(0xFF3E3E3E);

  static const Color primary = Color(0xFF1DB954);
  static const Color primaryDark = Color(0xFF17A449);

  static const Color onSurface = Color(0xFFFFFFFF);
  static const Color onSurfaceMuted = Color(0xFFB3B3B3);
  static const Color onSurfaceFaint = Color(0xFF757575);

  static const Color error = Color(0xFFE22134);

  static const List<Color> heroGradient = [
    Color(0xFF1F1F1F),
    Color(0xFF121212),
  ];
}

/// Convenience accessor for the live accent colour (Material You or the user's
/// custom pick). Always reads from the current theme so it reacts to changes.
extension AccentColorX on BuildContext {
  Color get accent => Theme.of(this).colorScheme.primary;
}
