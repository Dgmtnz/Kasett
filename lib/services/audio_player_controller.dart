import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';

import '../core/utils/logger.dart';
import '../data/database/cached_songs_dao.dart';
import '../data/models/song.dart';
import 'download_service.dart';
import 'prefetch_service.dart';
import 'ytdlp_service.dart';

enum CrPlaybackState {
  idle,
  loading,
  preparing, // fetching manifest / deciphering signatures
  downloading, // actual byte transfer in progress
  playing,
  paused,
  error,
}

@immutable
class PlaybackSnapshot {
  const PlaybackSnapshot({
    required this.state,
    this.current,
    this.position = Duration.zero,
    this.duration,
    this.downloadProgress,
    this.downloadReceivedBytes,
    this.downloadTotalBytes,
    this.errorMessage,
    this.queue = const [],
    this.queueIndex = -1,
  });

  final CrPlaybackState state;
  final Song? current;
  final Duration position;
  final Duration? duration;

  /// 0..1 progress if total is known, otherwise null (indeterminate).
  final double? downloadProgress;
  final int? downloadReceivedBytes;
  final int? downloadTotalBytes;
  final String? errorMessage;
  final List<Song> queue;
  final int queueIndex;

  bool get hasNext => queueIndex >= 0 && queueIndex < queue.length - 1;
  bool get hasPrevious => queueIndex > 0;

  PlaybackSnapshot copyWith({
    CrPlaybackState? state,
    Song? current,
    Duration? position,
    Duration? duration,
    double? downloadProgress,
    int? downloadReceivedBytes,
    int? downloadTotalBytes,
    String? errorMessage,
    List<Song>? queue,
    int? queueIndex,
    bool clearCurrent = false,
    bool clearError = false,
    bool clearDownload = false,
  }) {
    return PlaybackSnapshot(
      state: state ?? this.state,
      current: clearCurrent ? null : (current ?? this.current),
      position: position ?? this.position,
      duration: duration ?? this.duration,
      downloadProgress:
          clearDownload ? null : (downloadProgress ?? this.downloadProgress),
      downloadReceivedBytes: clearDownload
          ? null
          : (downloadReceivedBytes ?? this.downloadReceivedBytes),
      downloadTotalBytes: clearDownload
          ? null
          : (downloadTotalBytes ?? this.downloadTotalBytes),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      queue: queue ?? this.queue,
      queueIndex: queueIndex ?? this.queueIndex,
    );
  }
}

/// Signature for the function that fetches a YouTube "Mix" (autoplay
/// recommendations) seeded by a video id. Injected so the controller stays
/// decoupled from [YoutubeService].
typedef RelatedFetcher = Future<List<Song>> Function(String seedId);

class AudioPlayerController extends ChangeNotifier {
  AudioPlayerController({
    required DownloadService downloadService,
    required CachedSongsDao dao,
    required PrefetchService prefetchService,
    AudioPlayer? player,
    YtDlpService? ytDlpService,
    RelatedFetcher? relatedFetcher,
  })  : _download = downloadService,
        _dao = dao,
        _prefetch = prefetchService,
        _ytdlp = ytDlpService,
        _relatedFetcher = relatedFetcher,
        _player = player ?? AudioPlayer() {
    _subscribePlayer();
  }

  final AudioPlayer _player;
  final DownloadService _download;
  final CachedSongsDao _dao;
  final PrefetchService _prefetch;
  final YtDlpService? _ytdlp;
  final RelatedFetcher? _relatedFetcher;

  /// When a song reaches this many positions from the end of the queue we
  /// start fetching more recommendations in the background so playback never
  /// stops at the end of a playlist or mix.
  static const int _autoExtendThreshold = 2;

  bool _extending = false;
  bool _ytDlpRecovering = false;
  DateTime? _lastRecoveryAt;
  String? _autoRetriedSongId;

  PlaybackSnapshot _snapshot = const PlaybackSnapshot(state: CrPlaybackState.idle);
  PlaybackSnapshot get snapshot => _snapshot;

  Song? get currentSong => _snapshot.current;
  bool get isPlaying => _snapshot.state == CrPlaybackState.playing;

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<PlayerState>? _stateSub;

  int _playSeq = 0;

  double _speed = 1.0;
  double get speed => _speed;

  Timer? _sleepTimer;
  DateTime? _sleepEndsAt;
  DateTime? get sleepEndsAt => _sleepEndsAt;

  Duration? get sleepRemaining {
    if (_sleepEndsAt == null) return null;
    final diff = _sleepEndsAt!.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  void _subscribePlayer() {
    _positionSub = _player.positionStream.listen((pos) {
      _update(_snapshot.copyWith(position: pos));
    });
    _durationSub = _player.durationStream.listen((dur) {
      if (dur != null) {
        _update(_snapshot.copyWith(duration: dur));
      }
    });
    _stateSub = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        unawaited(_onTrackCompleted());
        return;
      }
      if (state.processingState == ProcessingState.loading ||
          state.processingState == ProcessingState.buffering) {
        _update(_snapshot.copyWith(state: CrPlaybackState.loading));
      } else if (state.playing) {
        _update(_snapshot.copyWith(state: CrPlaybackState.playing));
      } else if (state.processingState == ProcessingState.ready) {
        _update(_snapshot.copyWith(state: CrPlaybackState.paused));
      }
    });
  }

  Future<void> _onTrackCompleted() async {
    if (_snapshot.hasNext) {
      await next();
      return;
    }
    // We're at the end of the queue. Try to extend it with fresh
    // recommendations (a new "Mix" chunk) so playback continues seamlessly —
    // works the same for auto-generated mixes and user playlists. The fetched
    // songs only live in the in-memory queue, so user playlists are never
    // modified on disk.
    final added = await _extendQueue();
    if (added && _snapshot.hasNext) {
      await next();
    } else {
      _update(_snapshot.copyWith(state: CrPlaybackState.paused));
    }
  }

  /// True while a yt-dlp restart/recovery is running in the background.
  bool get isRecoveringYtDlp => _ytDlpRecovering;

  /// Appends a fresh chunk of recommendations to the end of the current queue.
  /// Returns true if anything new was added. Safe to call repeatedly; a single
  /// fetch runs at a time and already-queued ids are filtered out.
  Future<bool> _extendQueue() async {
    final fetch = _relatedFetcher;
    if (fetch == null || _extending) return false;
    final queue = _snapshot.queue;
    if (queue.isEmpty) return false;
    _extending = true;
    try {
      // Seed from the last queued track so the recommendations continue the
      // current vibe rather than looping back to the original seed.
      final seed = queue.last;
      final recs = await fetch(seed.id);
      final existing = queue.map((s) => s.id).toSet();
      final fresh =
          recs.where((s) => !existing.contains(s.id)).toList(growable: false);
      if (fresh.isEmpty) {
        appLogger.i('queue auto-extend: no fresh recommendations for ${seed.id}');
        return false;
      }
      final newQueue = List<Song>.unmodifiable([...queue, ...fresh]);
      appLogger.i('queue auto-extend: +${fresh.length} '
          '(${queue.length} → ${newQueue.length})');
      _update(_snapshot.copyWith(queue: newQueue));
      _prefetch.prefetchFromQueue(newQueue, _snapshot.queueIndex);
      return true;
    } catch (e, st) {
      appLogger.w('queue auto-extend failed', error: e, stackTrace: st);
      return false;
    } finally {
      _extending = false;
    }
  }

  /// Fires a background queue extension when the current track is within
  /// [_autoExtendThreshold] of the end, so the next chunk is ready before the
  /// user reaches it.
  void _maybeAutoExtend() {
    if (_relatedFetcher == null) return;
    // Single-song queues are handled by the search-screen mix flow (and by the
    // end-of-track extension); skip here to avoid double-fetching.
    if (_snapshot.queue.length < 2 || _snapshot.queueIndex < 0) return;
    if (_snapshot.queueIndex >=
        _snapshot.queue.length - 1 - _autoExtendThreshold) {
      unawaited(_extendQueue());
    }
  }

  void _update(PlaybackSnapshot s) {
    _snapshot = s;
    notifyListeners();
  }

  /// Plays a single song without touching the queue (e.g. from Home/Library
  /// quick taps). The queue will be set to just that song.
  Future<void> play(Song song) => playQueue([song], startIndex: 0);

  /// Replays the current queue entry, useful for an explicit "retry" button
  /// after a failed playback attempt.
  Future<void> retryCurrent() async {
    final song = _snapshot.current;
    if (song == null) return;
    if (_snapshot.queue.isNotEmpty && _snapshot.queueIndex >= 0) {
      await playFromQueueIndex(_snapshot.queueIndex);
    } else {
      await play(song);
    }
  }

  /// Plays a full queue starting at [startIndex]. Prefetch of the next
  /// [PrefetchService.windowSize] songs is triggered automatically.
  Future<void> playQueue(
    List<Song> queue, {
    required int startIndex,
  }) async {
    if (queue.isEmpty) return;
    final safeIndex = startIndex.clamp(0, queue.length - 1);
    final song = queue[safeIndex];
    _prefetch.cancelAll();
    _update(PlaybackSnapshot(
      state: CrPlaybackState.loading,
      current: song,
      queue: List.unmodifiable(queue),
      queueIndex: safeIndex,
    ));
    await _playInternal(song);
    _prefetch.prefetchFromQueue(_snapshot.queue, safeIndex);
    _maybeAutoExtend();
  }

  /// Replaces everything that would play AFTER the current song with the
  /// given [upcoming] list, keeping the currently-playing track untouched.
  /// This is used to splice in a YouTube Mix as the autoplay queue once the
  /// recommendations have been fetched in the background.
  void replaceUpcoming(List<Song> upcoming) {
    if (upcoming.isEmpty) return;
    final current = _snapshot.current;
    if (current == null || _snapshot.queueIndex < 0) {
      // Nothing playing: just make the upcoming list the full queue.
      _update(_snapshot.copyWith(
        queue: List.unmodifiable(upcoming),
        queueIndex: 0,
      ));
      _prefetch.cancelAll();
      _prefetch.prefetchFromQueue(_snapshot.queue, 0);
      return;
    }
    // Filter any recommendation that is the song we're currently on to avoid
    // the player looping on the same track right after it ends.
    final filtered =
        upcoming.where((s) => s.id != current.id).toList(growable: false);
    final newQueue = <Song>[current, ...filtered];
    _update(_snapshot.copyWith(
      queue: List.unmodifiable(newQueue),
      queueIndex: 0,
    ));
    _prefetch.cancelAll();
    _prefetch.prefetchFromQueue(_snapshot.queue, 0);
  }

  Future<void> next() async {
    if (!_snapshot.hasNext) return;
    final newIndex = _snapshot.queueIndex + 1;
    final song = _snapshot.queue[newIndex];
    _update(_snapshot.copyWith(
      state: CrPlaybackState.loading,
      current: song,
      queueIndex: newIndex,
      position: Duration.zero,
      clearError: true,
    ));
    await _playInternal(song);
    _prefetch.prefetchFromQueue(_snapshot.queue, newIndex);
    _maybeAutoExtend();
  }

  Future<void> previous() async {
    // If >3s elapsed, restart current track instead of going back.
    if (_snapshot.position.inSeconds > 3 && _snapshot.current != null) {
      await seek(Duration.zero);
      return;
    }
    if (!_snapshot.hasPrevious) {
      await seek(Duration.zero);
      return;
    }
    final newIndex = _snapshot.queueIndex - 1;
    final song = _snapshot.queue[newIndex];
    _update(_snapshot.copyWith(
      state: CrPlaybackState.loading,
      current: song,
      queueIndex: newIndex,
      position: Duration.zero,
      clearError: true,
    ));
    await _playInternal(song);
    _prefetch.prefetchFromQueue(_snapshot.queue, newIndex);
    _maybeAutoExtend();
  }

  Future<void> playFromQueueIndex(int index) async {
    if (index < 0 || index >= _snapshot.queue.length) return;
    final song = _snapshot.queue[index];
    _update(_snapshot.copyWith(
      state: CrPlaybackState.loading,
      current: song,
      queueIndex: index,
      position: Duration.zero,
      clearError: true,
    ));
    await _playInternal(song);
    _prefetch.prefetchFromQueue(_snapshot.queue, index);
    _maybeAutoExtend();
  }

  Future<void> _playInternal(Song song) async {
    final seq = ++_playSeq;
    try {
      final cached = await _dao.getById(song.id);
      Song resolved = cached ?? song;
      String? filePath = cached?.filePath;
      if (filePath == null || filePath.isEmpty) {
        _update(_snapshot.copyWith(
          state: CrPlaybackState.preparing,
          current: song,
          clearDownload: true,
        ));
        final result = await _download.downloadSong(
          song,
          onResolved: (total) {
            if (seq != _playSeq) return;
            _update(_snapshot.copyWith(
              state: CrPlaybackState.downloading,
              downloadReceivedBytes: 0,
              downloadTotalBytes: total,
              downloadProgress: total != null ? 0 : null,
            ));
          },
          onProgress: (received, total) {
            if (seq != _playSeq) return;
            final progress =
                (total != null && total > 0) ? (received / total) : null;
            _update(_snapshot.copyWith(
              state: CrPlaybackState.downloading,
              downloadReceivedBytes: received,
              downloadTotalBytes: total,
              downloadProgress: progress,
            ));
          },
        );
        if (seq != _playSeq) return;
        filePath = result.filePath;
        resolved = (await _dao.getById(song.id)) ??
            song.copyWith(
              filePath: result.filePath,
              fileSizeBytes: result.fileSizeBytes,
              downloadedAt: DateTime.now(),
            );
      }

      if (seq != _playSeq) return;

      final mediaItem = MediaItem(
        id: resolved.id,
        title: resolved.title,
        artist: resolved.artist,
        duration: resolved.durationMs != null
            ? Duration(milliseconds: resolved.durationMs!)
            : null,
        artUri: resolved.thumbnailUrl != null
            ? Uri.parse(resolved.thumbnailUrl!)
            : null,
      );

      await _player.setAudioSource(
        AudioSource.file(filePath, tag: mediaItem),
      );
      if (seq != _playSeq) return;
      await _dao.setLastPlayedNow(resolved.id);
      // Playback succeeded: clear the per-song auto-retry guard so a future
      // failure of this same track can trigger recovery again.
      if (_autoRetriedSongId == song.id) _autoRetriedSongId = null;
      _update(_snapshot.copyWith(
        state: CrPlaybackState.playing,
        current: resolved,
        clearDownload: true,
      ));
      await _player.play();
    } catch (e, st) {
      appLogger.e('play() failed', error: e, stackTrace: st);
      if (seq != _playSeq) return;
      _update(_snapshot.copyWith(
        state: CrPlaybackState.error,
        errorMessage: _friendlyPlaybackError(e),
      ));
      // A stale yt-dlp is the usual culprit, and an update normally fixes it
      // without relaunching the app. Kick off a background restart and, once,
      // auto-retry this same song when it finishes.
      unawaited(_autoRecoverAndRetry(song, seq));
    }
  }

  /// Restarts yt-dlp in the background after a failure and retries the failing
  /// song exactly once. Debounced so a burst of errors doesn't spam restarts.
  Future<void> _autoRecoverAndRetry(Song song, int seq) async {
    final ytdlp = _ytdlp;
    if (ytdlp == null || _ytDlpRecovering) return;
    final now = DateTime.now();
    if (_lastRecoveryAt != null &&
        now.difference(_lastRecoveryAt!) < const Duration(seconds: 45)) {
      return;
    }
    _ytDlpRecovering = true;
    _lastRecoveryAt = now;
    notifyListeners();
    try {
      appLogger.i('auto-recovery: restarting yt-dlp after playback error');
      await ytdlp.restart();
    } catch (e, st) {
      appLogger.w('auto-recovery: yt-dlp restart failed',
          error: e, stackTrace: st);
      return;
    } finally {
      _ytDlpRecovering = false;
      notifyListeners();
    }
    // Only auto-retry if the user is still parked on the same failed song and
    // we haven't already auto-retried it once.
    if (seq == _playSeq &&
        _snapshot.current?.id == song.id &&
        _snapshot.state == CrPlaybackState.error &&
        _autoRetriedSongId != song.id) {
      _autoRetriedSongId = song.id;
      appLogger.i('auto-recovery: retrying "${song.title}" after yt-dlp restart');
      await retryCurrent();
    }
  }

  /// Manually restarts yt-dlp (from the error banner button) and retries the
  /// current song. Surfaced to the UI as a "Reiniciar yt-dlp" action.
  Future<void> restartYtDlp() async {
    final ytdlp = _ytdlp;
    if (ytdlp == null || _ytDlpRecovering) return;
    _ytDlpRecovering = true;
    _lastRecoveryAt = DateTime.now();
    notifyListeners();
    try {
      await ytdlp.restart();
    } catch (e, st) {
      appLogger.w('manual yt-dlp restart failed', error: e, stackTrace: st);
    } finally {
      _ytDlpRecovering = false;
      notifyListeners();
    }
    await retryCurrent();
  }

  String _friendlyPlaybackError(Object e) {
    final raw = e.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('sign in to confirm') ||
        lower.contains('not a bot') ||
        lower.contains('confirm you')) {
      return 'YouTube te ha pedido verificación antibot.\n'
          'Espera 1-2 minutos antes de reintentar, o cambia de red '
          '(activa/desactiva datos/WiFi). La app rotará automáticamente '
          'de cliente en los próximos intentos.';
    }
    if (lower.contains('http error 429') ||
        lower.contains('too many requests')) {
      return 'YouTube está limitando las peticiones desde tu IP (429). '
          'Espera un par de minutos y vuelve a intentarlo.';
    }
    if (lower.contains('http error 403')) {
      return 'YouTube rechazó la petición (403). '
          'Suele arreglarse actualizando yt-dlp desde Ajustes.';
    }
    if (lower.contains('drm')) {
      return 'Esta pista devolvió un stream con DRM. '
          'Prueba otra canción o actualiza yt-dlp desde Ajustes.';
    }
    return raw;
  }

  Future<void> pause() => _player.pause();
  Future<void> resume() => _player.play();

  Future<void> togglePlayPause() async {
    if (_snapshot.current == null) return;
    if (_player.playing) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> seek(Duration position) => _player.seek(position);

  Future<void> stop() async {
    _prefetch.cancelAll();
    await _player.stop();
    _update(const PlaybackSnapshot(state: CrPlaybackState.idle));
  }

  Future<void> setSpeed(double speed) async {
    _speed = speed.clamp(0.25, 3.0);
    await _player.setSpeed(_speed);
    notifyListeners();
  }

  void startSleepTimer(Duration duration) {
    _sleepTimer?.cancel();
    _sleepEndsAt = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () async {
      _sleepEndsAt = null;
      _sleepTimer = null;
      await pause();
      notifyListeners();
    });
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndsAt = null;
    notifyListeners();
  }

  void removeFromQueueAt(int index) {
    if (index < 0 || index >= _snapshot.queue.length) return;
    if (index == _snapshot.queueIndex) return; // don't remove current
    final newQueue = List<Song>.from(_snapshot.queue)..removeAt(index);
    final newIndex = index < _snapshot.queueIndex
        ? _snapshot.queueIndex - 1
        : _snapshot.queueIndex;
    _update(_snapshot.copyWith(
      queue: List.unmodifiable(newQueue),
      queueIndex: newIndex,
    ));
    _prefetch.prefetchFromQueue(newQueue, newIndex);
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    _prefetch.cancelAll();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _stateSub?.cancel();
    _player.dispose();
    super.dispose();
  }
}
