import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../core/theme/theme_controller.dart';
import '../data/database/app_database.dart';
import '../data/database/cached_songs_dao.dart';
import '../data/database/playlists_dao.dart';
import '../services/audio_player_controller.dart';
import '../services/cache_cleanup_service.dart';
import '../services/download_service.dart';
import '../services/prefetch_service.dart';
import '../services/settings_service.dart';
import '../services/youtube_service.dart';
import '../services/ytdlp_service.dart';

/// Initialized in `main()` before [runApp] via `overrideWithValue`.
final appDatabaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError('AppDatabase must be overridden in main'),
);

final settingsServiceProvider = Provider<SettingsService>(
  (ref) => throw UnimplementedError(
      'SettingsService must be overridden in main'),
);

/// Reactive accent-colour preference, used by [ChinchaRabinchaApp]/[KasettApp]
/// to rebuild the theme when the user changes the colour.
final themeControllerProvider = ChangeNotifierProvider<ThemeController>((ref) {
  return ThemeController(ref.watch(settingsServiceProvider));
});

final cachedSongsDaoProvider = Provider<CachedSongsDao>((ref) {
  return CachedSongsDao(ref.watch(appDatabaseProvider));
});

final playlistsDaoProvider = Provider<PlaylistsDao>((ref) {
  return PlaylistsDao(ref.watch(appDatabaseProvider));
});

final ytDlpServiceProvider = Provider<YtDlpService>((ref) {
  return YtDlpService();
});

final youtubeServiceProvider = Provider<YoutubeService>((ref) {
  return YoutubeService(ref.watch(ytDlpServiceProvider));
});

final downloadServiceProvider = Provider<DownloadService>((ref) {
  return DownloadService(
    ytDlpService: ref.watch(ytDlpServiceProvider),
    cachedSongsDao: ref.watch(cachedSongsDaoProvider),
  );
});

final cacheCleanupServiceProvider = Provider<CacheCleanupService>((ref) {
  return CacheCleanupService(ref.watch(cachedSongsDaoProvider));
});

final prefetchServiceProvider = Provider<PrefetchService>((ref) {
  return PrefetchService(
    downloadService: ref.watch(downloadServiceProvider),
  );
});

final audioPlayerControllerProvider =
    ChangeNotifierProvider<AudioPlayerController>((ref) {
  final youtube = ref.watch(youtubeServiceProvider);
  final settings = ref.watch(settingsServiceProvider);
  final controller = AudioPlayerController(
    downloadService: ref.watch(downloadServiceProvider),
    dao: ref.watch(cachedSongsDaoProvider),
    prefetchService: ref.watch(prefetchServiceProvider),
    ytDlpService: ref.watch(ytDlpServiceProvider),
    relatedFetcher: (seedId) => youtube.fetchRelated(seedId),
    initialShuffleEnabled: settings.shuffleEnabled,
    onShuffleChanged: settings.setShuffleEnabled,
  );
  ref.onDispose(controller.dispose);
  return controller;
});
