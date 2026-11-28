import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/app.dart';
import 'core/utils/logger.dart';
import 'data/database/app_database.dart';
import 'data/database/cached_songs_dao.dart';
import 'data/database/playlists_dao.dart';
import 'providers/app_providers.dart';
import 'services/audio_player_controller.dart';
import 'services/cache_cleanup_service.dart';
import 'services/cr_audio_handler.dart';
import 'services/download_service.dart';
import 'services/prefetch_service.dart';
import 'services/settings_service.dart';
import 'services/youtube_service.dart';
import 'services/ytdlp_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Heavy dependencies are built eagerly here so we can hand the same
  // instances to both the Riverpod graph and the audio_service handler.
  // AudioService.init must be called before runApp, and the handler needs
  // a live AudioPlayerController / DAOs to serve Android Auto browse calls.
  final database = await AppDatabase.open();
  final settings = await SettingsService.create();
  final dao = CachedSongsDao(database);
  final playlistsDao = PlaylistsDao(database);
  final ytdlp = YtDlpService();

  try {
    await CacheCleanupService(dao).runCleanup(retention: settings.retention);
  } catch (e, st) {
    appLogger.w('Startup cleanup failed', error: e, stackTrace: st);
  }

  final downloadService = DownloadService(
    ytDlpService: ytdlp,
    cachedSongsDao: dao,
  );
  final prefetchService = PrefetchService(downloadService: downloadService);
  final youtubeService = YoutubeService(ytdlp);
  final audioController = AudioPlayerController(
    downloadService: downloadService,
    dao: dao,
    prefetchService: prefetchService,
    ytDlpService: ytdlp,
    relatedFetcher: (seedId) => youtubeService.fetchRelated(seedId),
    initialShuffleEnabled: settings.shuffleEnabled,
    onShuffleChanged: settings.setShuffleEnabled,
  );

  // Register the MediaBrowserService + foreground notification. The handler
  // is what Android Auto talks to (browse tree + transport).
  await AudioService.init(
    builder: () => CrAudioHandler(
      controller: audioController,
      cachedSongsDao: dao,
      playlistsDao: playlistsDao,
      searchFetcher: (q) => youtubeService.search(q, limit: 10),
    ),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.chincharabincha.audio',
      androidNotificationChannelName: 'Kasett playback',
      androidNotificationChannelDescription:
          'Reproducción de audio de Kasett',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
      androidNotificationIcon: 'mipmap/ic_launcher',
      // Android Auto browse hints: list style for categories, grid for songs.
      androidBrowsableRootExtras: <String, dynamic>{
        'android.media.browse.CONTENT_STYLE_SUPPORTED': true,
        'android.media.browse.CONTENT_STYLE_BROWSABLE_HINT': 1, // LIST
        'android.media.browse.CONTENT_STYLE_PLAYABLE_HINT': 2, // GRID
      },
    ),
  );

  runApp(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        settingsServiceProvider.overrideWithValue(settings),
        ytDlpServiceProvider.overrideWithValue(ytdlp),
        cachedSongsDaoProvider.overrideWithValue(dao),
        playlistsDaoProvider.overrideWithValue(playlistsDao),
        downloadServiceProvider.overrideWithValue(downloadService),
        prefetchServiceProvider.overrideWithValue(prefetchService),
        audioPlayerControllerProvider.overrideWith((ref) {
          // Controller lifetime is bound to the app; don't dispose on
          // provider teardown (there is none in practice, but be safe).
          return audioController;
        }),
      ],
      child: const KasettApp(),
    ),
  );

  // Fire-and-forget: warm up yt-dlp and, once a day at most, pull the latest
  // Python source so YouTube changes are picked up without recompiling.
  unawaited(_bootstrapYtDlp(ytdlp, settings));
}

Future<void> _bootstrapYtDlp(YtDlpService ytdlp, SettingsService settings) async {
  try {
    final initial = await ytdlp.init();
    appLogger.i('yt-dlp ready (version=$initial)');
  } catch (e, st) {
    appLogger.w('yt-dlp init failed', error: e, stackTrace: st);
    return;
  }

  if (!settings.ytDlpUpdateDue) {
    appLogger.i('yt-dlp auto-update skipped '
        '(last check ${settings.ytDlpLastCheck})');
    return;
  }

  try {
    appLogger.i('yt-dlp auto-update: starting background check');
    final newVersion = await ytdlp.updateYtDlp();
    await settings.setYtDlpLastCheck(DateTime.now());
    appLogger.i('yt-dlp auto-update finished (now $newVersion)');
  } catch (e, st) {
    appLogger.w('yt-dlp auto-update failed; will retry on next launch',
        error: e, stackTrace: st);
  }
}
