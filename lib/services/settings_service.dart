import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User-editable preferences backed by `shared_preferences`.
class SettingsService {
  SettingsService(this._prefs);

  final SharedPreferences _prefs;

  static const _kRetentionDays = 'retention_days';
  static const _kSearchHistory = 'search_history';
  static const _kYtDlpAutoUpdate = 'ytdlp_auto_update';
  static const _kYtDlpLastCheck = 'ytdlp_last_check_ms';
  static const _kUseDynamicColor = 'use_dynamic_color';
  static const _kAccentColor = 'accent_color_argb';
  static const _kShuffleEnabled = 'shuffle_enabled';

  static const int defaultRetentionDays = 7;
  static const int historyLimit = 15;
  static const Duration ytDlpAutoUpdateInterval = Duration(hours: 24);

  /// Fallback accent used when dynamic colour is unavailable and the user has
  /// not picked a custom one (the app's original Spotify-style green).
  static const Color fallbackAccent = Color(0xFF1DB954);

  static Future<SettingsService> create() async {
    final prefs = await SharedPreferences.getInstance();
    return SettingsService(prefs);
  }

  int get retentionDays =>
      _prefs.getInt(_kRetentionDays) ?? defaultRetentionDays;

  Future<void> setRetentionDays(int days) async {
    await _prefs.setInt(_kRetentionDays, days.clamp(1, 365));
  }

  Duration get retention => Duration(days: retentionDays);

  List<String> get searchHistory =>
      _prefs.getStringList(_kSearchHistory) ?? const [];

  Future<void> pushSearchHistory(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final list = List<String>.from(searchHistory);
    list.removeWhere((e) => e.toLowerCase() == q.toLowerCase());
    list.insert(0, q);
    if (list.length > historyLimit) {
      list.removeRange(historyLimit, list.length);
    }
    await _prefs.setStringList(_kSearchHistory, list);
  }

  Future<void> clearSearchHistory() async {
    await _prefs.remove(_kSearchHistory);
  }

  /// Whether the app should auto-update yt-dlp on launch (throttled). Defaults
  /// to true so the user benefits from extractor fixes without any action.
  bool get ytDlpAutoUpdate => _prefs.getBool(_kYtDlpAutoUpdate) ?? true;

  Future<void> setYtDlpAutoUpdate(bool value) async {
    await _prefs.setBool(_kYtDlpAutoUpdate, value);
  }

  DateTime? get ytDlpLastCheck {
    final ms = _prefs.getInt(_kYtDlpLastCheck);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> setYtDlpLastCheck(DateTime at) async {
    await _prefs.setInt(_kYtDlpLastCheck, at.millisecondsSinceEpoch);
  }

  /// True when the auto-update window has elapsed (or no check has ever been
  /// recorded yet).
  bool get ytDlpUpdateDue {
    if (!ytDlpAutoUpdate) return false;
    final last = ytDlpLastCheck;
    if (last == null) return true;
    return DateTime.now().difference(last) >= ytDlpAutoUpdateInterval;
  }

  // ──────────────────────────── Appearance ────────────────────────────────

  /// When true the accent follows the system (Material You) colour. Defaults
  /// to true so a fresh install adopts the wallpaper-derived palette.
  bool get useDynamicColor => _prefs.getBool(_kUseDynamicColor) ?? true;

  Future<void> setUseDynamicColor(bool value) async {
    await _prefs.setBool(_kUseDynamicColor, value);
  }

  /// The user's chosen custom accent colour. Falls back to [fallbackAccent]
  /// when nothing has been picked yet.
  Color get accentColor {
    final argb = _prefs.getInt(_kAccentColor);
    return argb == null ? fallbackAccent : Color(argb);
  }

  Future<void> setAccentColor(Color color) async {
    await _prefs.setInt(_kAccentColor, color.toARGB32());
    // Picking an explicit colour implies the user wants to override the
    // system palette.
    await setUseDynamicColor(false);
  }

  // ──────────────────────────── Playback ──────────────────────────────────

  bool get shuffleEnabled => _prefs.getBool(_kShuffleEnabled) ?? false;

  Future<void> setShuffleEnabled(bool value) async {
    await _prefs.setBool(_kShuffleEnabled, value);
  }
}
