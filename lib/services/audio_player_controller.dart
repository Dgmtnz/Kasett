import 'dart:async';
import 'dart:math';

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
    this.shuffleEnabled = false,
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
  final bool shuffleEnabled;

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
    bool? shuffleEnabled,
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
      shuffleEnabled: shuffleEnabled ?? this.shuffleEnabled,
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
    bool initialShuffleEnabled = false,
    Future<void> Function(bool enabled)? onShuffleChanged,
    Random? random,
  })  : _download = downloadService,
        _dao = dao,
        _prefetch = prefetchService,
        _ytdlp = ytDlpService,
        _relatedFetcher = relatedFetcher,
        _onShuffleChanged = onShuffleChanged,
        _random = random ?? Random(),
        _player = player ?? AudioPlayer(),
        _snapshot = PlaybackSnapshot(
          state: CrPlaybackState.idle,
          shuffleEnabled: initialShuffleEnabled,
        ) {
    _subscribePlayer();
  }

  final AudioPlayer _player;
  final DownloadService _download;
  final CachedSongsDao _dao;
  final PrefetchService _prefetch;
  final YtDlpService? _ytdlp;
  final RelatedFetcher? _relatedFetcher;
  final Future<void> Function(bool enabled)? _onShuffleChanged;
  final Random _random;

  /// When a song reaches this many positions from the end of the queue we
  /// start fetching more recommendations in the background so playback never
  /// stops at the end of a playlist or mix.
  static const int _autoExtendThreshold = 2;

  int _queueGen = 0;
  int get queueGeneration => _queueGen;

  int _seekSeq = 0;
  int get seekSeq => _seekSeq;

  int? _extendingGen;
  int? _completedSeq;
  bool _disposed = false;
  bool _ytDlpRecovering = false;
  DateTime? _lastRecoveryAt;
  String? _autoRetriedSongId;

  List<Song> _originalQueue = const [];
  final Set<String> _playedInSession = <String>{};

  PlaybackSnapshot _snapshot;
  PlaybackSnapshot get snapshot => _snapshot;

  Song? get currentSong => _snapshot.current;
  bool get isPlaying => _snapshot.state == CrPlaybackState.playing;
  bool get shuffleEnabled => _snapshot.shuffleEnabled;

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
    if (_disposed) return;
    final seq = _playSeq;
    final gen = _queueGen;
    if (_completedSeq == seq) return;
    _completedSeq = seq;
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
    if (_disposed || gen != _queueGen || seq != _playSeq) return;
    if (added && _snapshot.hasNext) {
      await next();
    } else {
      _update(_snapshot.copyWith(state: CrPlaybackState.paused));
    }
  }

  /// True while a yt-dlp restart/recovery is running in the background.
  bool get isRecoveringYtDlp => _ytDlpRecovering;

  /// Appends a fresh chunk of recommendations to the end of the current queue.
  /// Returns true if anything new was added. Safe to call repeatedly; at most
  /// one fetch per queue generation runs at a time, stale results from an older
  /// queue are discarded, and already-queued ids are filtered out.
  Future<bool> _extendQueue() async {
    final fetch = _relatedFetcher;
    final gen = _queueGen;
    if (fetch == null || _extendingGen == gen) return false;
    final initialQueue = _snapshot.queue;
    if (initialQueue.isEmpty) return false;
    _extendingGen = gen;
    try {
      // Seed from the last queued track so the recommendations continue the
      // current vibe rather than looping back to the original seed.
      final seed = initialQueue.last;
      final recs = await fetch(seed.id);
      if (gen != _queueGen) {
        appLogger.i(
          'queue auto-extend discarded: queue changed while fetching for ${seed.id}',
        );
        return false;
      }
      final currentQueue = _snapshot.queue;
      if (currentQueue.isEmpty) return false;
      final existing = <String>{
        ...currentQueue.map((s) => s.id),
        ..._originalQueue.map((s) => s.id),
        ..._playedInSession,
      };
      final fresh = <Song>[];
      for (final s in recs) {
        if (existing.add(s.id)) {
          fresh.add(s);
        }
      }
      if (fresh.isEmpty) {
        appLogger.i('queue auto-extend: no fresh recommendations for ${seed.id}');
        return false;
      }
      _originalQueue = List<Song>.unmodifiable([..._originalQueue, ...fresh]);
      final newQueue = List<Song>.unmodifiable([...currentQueue, ...fresh]);
      appLogger.i('queue auto-extend: +${fresh.length} '
          '(${currentQueue.length} → ${newQueue.length})');
      _update(_snapshot.copyWith(queue: newQueue));
      _prefetch.prefetchFromQueue(newQueue, _snapshot.queueIndex);
      return true;
    } catch (e, st) {
      appLogger.w('queue auto-extend failed', error: e, stackTrace: st);
      return false;
    } finally {
      if (_extendingGen == gen) {
        _extendingGen = null;
      }
    }
  }

  /// Fires a background queue extension when the current track is within
  /// [_autoExtendThreshold] of the end, so the next chunk is ready before the
  /// user reaches it.
  void _maybeAutoExtend({bool allowSingleSong = true}) {
    if (_relatedFetcher == null) return;
    if (_snapshot.queue.isEmpty || _snapshot.queueIndex < 0) return;
    if (_snapshot.queue.length == 1 && !allowSingleSong) return;
    if (_snapshot.queueIndex >=
        _snapshot.queue.length - 1 - _autoExtendThreshold) {
      unawaited(_extendQueue());
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _update(PlaybackSnapshot s) {
    if (_disposed) return;
    _snapshot = s;
    notifyListeners();
  }

  /// Updates the in-memory [Song.isLiked] and/or [Song.isInPlaylist] flags for
  /// [songId] in the current track and queue without interrupting playback.
  void updateSongFlags(
    String songId, {
    bool? isLiked,
    bool? isInPlaylist,
  }) {
    if (isLiked == null && isInPlaylist == null) return;
    var changed = false;

    Song? updatedCurrent = _snapshot.current;
    if (updatedCurrent != null && updatedCurrent.id == songId) {
      final nextLiked = isLiked ?? updatedCurrent.isLiked;
      final nextInPlaylist = isInPlaylist ?? updatedCurrent.isInPlaylist;
      if (nextLiked != updatedCurrent.isLiked ||
          nextInPlaylist != updatedCurrent.isInPlaylist) {
        updatedCurrent = updatedCurrent.copyWith(
          isLiked: nextLiked,
          isInPlaylist: nextInPlaylist,
        );
        changed = true;
      }
    }

    List<Song> updatedQueue = _snapshot.queue;
    var queueChanged = false;
    for (var i = 0; i < _snapshot.queue.length; i++) {
      final item = _snapshot.queue[i];
      if (item.id == songId) {
        final nextLiked = isLiked ?? item.isLiked;
        final nextInPlaylist = isInPlaylist ?? item.isInPlaylist;
        if (nextLiked != item.isLiked || nextInPlaylist != item.isInPlaylist) {
          if (!queueChanged) {
            updatedQueue = List<Song>.from(_snapshot.queue);
            queueChanged = true;
          }
          updatedQueue[i] = item.copyWith(
            isLiked: nextLiked,
            isInPlaylist: nextInPlaylist,
          );
          changed = true;
        }
      }
    }

    if (_originalQueue.isNotEmpty) {
      List<Song>? updatedOriginal;
      for (var i = 0; i < _originalQueue.length; i++) {
        final item = _originalQueue[i];
        if (item.id == songId) {
          final nextLiked = isLiked ?? item.isLiked;
          final nextInPlaylist = isInPlaylist ?? item.isInPlaylist;
          if (nextLiked != item.isLiked ||
              nextInPlaylist != item.isInPlaylist) {
            updatedOriginal ??= List<Song>.from(_originalQueue);
            updatedOriginal[i] = item.copyWith(
              isLiked: nextLiked,
              isInPlaylist: nextInPlaylist,
            );
          }
        }
      }
      if (updatedOriginal != null) {
        _originalQueue = List<Song>.unmodifiable(updatedOriginal);
      }
    }

    if (!changed) return;
    _update(_snapshot.copyWith(
      current: updatedCurrent,
      queue: queueChanged ? List<Song>.unmodifiable(updatedQueue) : null,
    ));
  }

  List<Song> _dedupeById(List<Song> songs) {
    final seen = <String>{};
    final out = <Song>[];
    for (final s in songs) {
      if (seen.add(s.id)) out.add(s);
    }
    return out;
  }

  List<Song> _fisherYatesShuffle(List<Song> items) {
    final list = List<Song>.from(items);
    for (var i = list.length - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
    return list;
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
  /// When [autoSeedMix] is true (default), single-song queues also trigger
  /// background Mix seeding via [_relatedFetcher].
  Future<void> playQueue(
    List<Song> queue, {
    required int startIndex,
    bool autoSeedMix = true,
    bool? shuffle,
  }) async {
    if (queue.isEmpty) return;
    final clampedStart = startIndex.clamp(0, queue.length - 1);
    final selectedId = queue[clampedStart].id;
    final deduped = _dedupeById(queue);
    final foundIdx = deduped.indexWhere((s) => s.id == selectedId);
    final tappedIndex = foundIdx >= 0 ? foundIdx : 0;

    final effectiveShuffle = shuffle ?? _snapshot.shuffleEnabled;
    if (shuffle != null && shuffle != _snapshot.shuffleEnabled) {
      unawaited(_onShuffleChanged?.call(effectiveShuffle));
    }

    _originalQueue = List<Song>.unmodifiable(deduped);
    _playedInSession.clear();

    final List<Song> activeQueue;
    final int activeIndex;
    if (effectiveShuffle && deduped.length > 1) {
      final tapped = deduped[tappedIndex];
      final rest = <Song>[
        for (var i = 0; i < deduped.length; i++)
          if (i != tappedIndex) deduped[i],
      ];
      activeQueue = List<Song>.unmodifiable(
        <Song>[tapped, ..._fisherYatesShuffle(rest)],
      );
      activeIndex = 0;
    } else {
      activeQueue = _originalQueue;
      activeIndex = tappedIndex;
    }

    final song = activeQueue[activeIndex];
    _playedInSession.add(song.id);
    final gen = ++_queueGen;
    _prefetch.cancelAll();
    _update(PlaybackSnapshot(
      state: CrPlaybackState.loading,
      current: song,
      queue: activeQueue,
      queueIndex: activeIndex,
      shuffleEnabled: effectiveShuffle,
    ));
    final started = await _playInternal(song);
    if (!started ||
        _disposed ||
        gen != _queueGen ||
        _snapshot.current?.id != song.id) {
      return;
    }
    _prefetch.prefetchFromQueue(_snapshot.queue, _snapshot.queueIndex);
    _maybeAutoExtend(allowSingleSong: autoSeedMix);
  }

  /// Shuffles all unique songs in [queue] with Fisher-Yates (zero repeats),
  /// enables shuffle mode, and starts playback from the first shuffled track.
  Future<void> playShuffled(
    List<Song> queue, {
    bool autoSeedMix = true,
  }) async {
    final deduped = _dedupeById(queue);
    if (deduped.isEmpty) return;

    if (!_snapshot.shuffleEnabled) {
      unawaited(_onShuffleChanged?.call(true));
    }

    _originalQueue = List<Song>.unmodifiable(deduped);
    _playedInSession.clear();

    final shuffled = List<Song>.unmodifiable(_fisherYatesShuffle(deduped));
    final song = shuffled.first;
    _playedInSession.add(song.id);
    final gen = ++_queueGen;
    _prefetch.cancelAll();
    _update(PlaybackSnapshot(
      state: CrPlaybackState.loading,
      current: song,
      queue: shuffled,
      queueIndex: 0,
      shuffleEnabled: true,
    ));
    final started = await _playInternal(song);
    if (!started ||
        _disposed ||
        gen != _queueGen ||
        _snapshot.current?.id != song.id) {
      return;
    }
    _prefetch.prefetchFromQueue(_snapshot.queue, _snapshot.queueIndex);
    _maybeAutoExtend(allowSingleSong: autoSeedMix);
  }

  void toggleShuffle() => setShuffleEnabled(!_snapshot.shuffleEnabled);

  /// Enables or disables shuffle mode without interrupting the active track.
  /// Turning shuffle ON preserves already-played history before the current
  /// track and shuffles only the unplayed tracks. Turning shuffle OFF restores
  /// the canonical [_originalQueue] order keeping the current track active.
  void setShuffleEnabled(bool enabled) {
    if (enabled == _snapshot.shuffleEnabled) return;
    unawaited(_onShuffleChanged?.call(enabled));

    final current = _snapshot.current;
    final currentQueue = _snapshot.queue;
    if (current == null || currentQueue.isEmpty || _snapshot.queueIndex < 0) {
      _update(_snapshot.copyWith(shuffleEnabled: enabled));
      return;
    }

    if (enabled) {
      final safeIdx = _snapshot.queueIndex.clamp(0, currentQueue.length - 1);
      final source = _originalQueue.isNotEmpty ? _originalQueue : currentQueue;
      final seenHistory = <String>{};
      final playedHistory = <Song>[];
      for (var i = 0; i < safeIdx; i++) {
        final s = currentQueue[i];
        if (s.id != current.id &&
            _playedInSession.contains(s.id) &&
            seenHistory.add(s.id)) {
          playedHistory.add(s);
        }
      }
      // Keep any remaining tracks already heard in this session before
      // [current] so ON -> OFF -> navigate -> ON never repeats played tracks.
      for (final s in source) {
        if (s.id != current.id &&
            _playedInSession.contains(s.id) &&
            seenHistory.add(s.id)) {
          playedHistory.add(s);
        }
      }
      final excluded = <String>{...seenHistory, current.id};
      final remaining = <Song>[];
      final seenRemaining = <String>{};
      for (final s in source) {
        if (!excluded.contains(s.id) && seenRemaining.add(s.id)) {
          remaining.add(s);
        }
      }
      final shuffledRemaining = _fisherYatesShuffle(remaining);
      final newQueue = List<Song>.unmodifiable(<Song>[
        ...playedHistory,
        current,
        ...shuffledRemaining,
      ]);
      final newIndex = playedHistory.length;
      _update(_snapshot.copyWith(
        queue: newQueue,
        queueIndex: newIndex,
        shuffleEnabled: true,
      ));
      _prefetch.cancelAll();
      _prefetch.prefetchFromQueue(newQueue, newIndex);
      _maybeAutoExtend(allowSingleSong: false);
    } else {
      final restored =
          _originalQueue.isNotEmpty ? _originalQueue : currentQueue;
      final foundIdx = restored.indexWhere((s) => s.id == current.id);
      final newIndex = foundIdx >= 0 ? foundIdx : 0;
      _update(_snapshot.copyWith(
        queue: restored,
        queueIndex: newIndex,
        shuffleEnabled: false,
      ));
      _prefetch.cancelAll();
      _prefetch.prefetchFromQueue(restored, newIndex);
      _maybeAutoExtend(allowSingleSong: false);
    }
  }

  /// Replaces everything that would play AFTER the current song with the
  /// given [upcoming] list, keeping the currently-playing track untouched.
  /// This is used to splice in a YouTube Mix as the autoplay queue once the
  /// recommendations have been fetched in the background.
  void replaceUpcoming(List<Song> upcoming) {
    final dedupedUpcoming = _dedupeById(upcoming);
    if (dedupedUpcoming.isEmpty) return;
    _queueGen++;
    final current = _snapshot.current;
    if (current == null || _snapshot.queueIndex < 0) {
      // Nothing playing: just make the upcoming list the full queue.
      _originalQueue = List<Song>.unmodifiable(dedupedUpcoming);
      _playedInSession.clear();
      final activeQueue = _snapshot.shuffleEnabled && dedupedUpcoming.length > 1
          ? List<Song>.unmodifiable(_fisherYatesShuffle(dedupedUpcoming))
          : _originalQueue;
      _update(_snapshot.copyWith(
        queue: activeQueue,
        queueIndex: 0,
      ));
      _prefetch.cancelAll();
      _prefetch.prefetchFromQueue(_snapshot.queue, 0);
      return;
    }
    // Filter any recommendation that is the song we're currently on to avoid
    // the player looping on the same track right after it ends.
    final filtered = dedupedUpcoming
        .where((s) => s.id != current.id)
        .toList(growable: false);
    final canonical = List<Song>.unmodifiable(<Song>[current, ...filtered]);
    _originalQueue = canonical;
    _playedInSession
      ..clear()
      ..add(current.id);
    final activeQueue = _snapshot.shuffleEnabled && filtered.length > 1
        ? List<Song>.unmodifiable(
            <Song>[current, ..._fisherYatesShuffle(filtered)],
          )
        : canonical;
    _update(_snapshot.copyWith(
      queue: activeQueue,
      queueIndex: 0,
    ));
    _prefetch.cancelAll();
    _prefetch.prefetchFromQueue(_snapshot.queue, 0);
  }

  Future<void> next() async {
    if (!_snapshot.hasNext) return;
    final gen = _queueGen;
    final newIndex = _snapshot.queueIndex + 1;
    final song = _snapshot.queue[newIndex];
    _playedInSession.add(song.id);
    _update(_snapshot.copyWith(
      state: CrPlaybackState.loading,
      current: song,
      queueIndex: newIndex,
      position: Duration.zero,
      clearError: true,
    ));
    final started = await _playInternal(song);
    if (!started ||
        _disposed ||
        gen != _queueGen ||
        _snapshot.current?.id != song.id) {
      return;
    }
    _prefetch.prefetchFromQueue(_snapshot.queue, _snapshot.queueIndex);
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
    final gen = _queueGen;
    final newIndex = _snapshot.queueIndex - 1;
    final song = _snapshot.queue[newIndex];
    _playedInSession.add(song.id);
    _update(_snapshot.copyWith(
      state: CrPlaybackState.loading,
      current: song,
      queueIndex: newIndex,
      position: Duration.zero,
      clearError: true,
    ));
    final started = await _playInternal(song);
    if (!started ||
        _disposed ||
        gen != _queueGen ||
        _snapshot.current?.id != song.id) {
      return;
    }
    _prefetch.prefetchFromQueue(_snapshot.queue, _snapshot.queueIndex);
    _maybeAutoExtend();
  }

  Future<void> playFromQueueIndex(int index) async {
    if (index < 0 || index >= _snapshot.queue.length) return;
    final gen = _queueGen;
    final song = _snapshot.queue[index];
    _playedInSession.add(song.id);
    _update(_snapshot.copyWith(
      state: CrPlaybackState.loading,
      current: song,
      queueIndex: index,
      position: Duration.zero,
      clearError: true,
    ));
    final started = await _playInternal(song);
    if (!started ||
        _disposed ||
        gen != _queueGen ||
        _snapshot.current?.id != song.id) {
      return;
    }
    _prefetch.prefetchFromQueue(_snapshot.queue, _snapshot.queueIndex);
    _maybeAutoExtend();
  }

  Future<bool> _playInternal(Song song) async {
    final seq = ++_playSeq;
    try {
      final cached = await _dao.getById(song.id);
      if (seq != _playSeq || _disposed) return false;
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
            if (seq != _playSeq || _disposed) return;
            _update(_snapshot.copyWith(
              state: CrPlaybackState.downloading,
              downloadReceivedBytes: 0,
              downloadTotalBytes: total,
              downloadProgress: total != null ? 0 : null,
            ));
          },
          onProgress: (received, total) {
            if (seq != _playSeq || _disposed) return;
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
        if (seq != _playSeq || _disposed) return false;
        filePath = result.filePath;
        resolved = (await _dao.getById(song.id)) ??
            song.copyWith(
              filePath: result.filePath,
              fileSizeBytes: result.fileSizeBytes,
              downloadedAt: DateTime.now(),
            );
      }

      if (seq != _playSeq || _disposed) return false;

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
      if (seq != _playSeq || _disposed) return false;
      await _dao.setLastPlayedNow(resolved.id);
      if (seq != _playSeq || _disposed) return false;
      // Playback succeeded: clear the per-song auto-retry guard so a future
      // failure of this same track can trigger recovery again.
      if (_autoRetriedSongId == song.id) _autoRetriedSongId = null;
      _update(_snapshot.copyWith(
        state: CrPlaybackState.playing,
        current: resolved,
        clearDownload: true,
      ));
      // just_audio's play() future does not complete until playback pauses,
      // stops, or finishes; fire-and-forget so prefetch and Mix seeding run
      // immediately while the track is playing.
      unawaited(
        _player.play().catchError((Object e, StackTrace st) {
          appLogger.w('AudioPlayer.play() error', error: e, stackTrace: st);
        }),
      );
      return true;
    } catch (e, st) {
      appLogger.e('play() failed', error: e, stackTrace: st);
      if (seq != _playSeq || _disposed) return false;
      _update(_snapshot.copyWith(
        state: CrPlaybackState.error,
        errorMessage: _friendlyPlaybackError(e),
      ));
      // A stale yt-dlp is the usual culprit, and an update normally fixes it
      // without relaunching the app. Kick off a background restart and, once,
      // auto-retry this same song when it finishes.
      unawaited(_autoRecoverAndRetry(song, seq));
      return false;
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
    _notify();
    try {
      appLogger.i('auto-recovery: restarting yt-dlp after playback error');
      await ytdlp.restart();
    } catch (e, st) {
      appLogger.w('auto-recovery: yt-dlp restart failed',
          error: e, stackTrace: st);
      return;
    } finally {
      _ytDlpRecovering = false;
      _notify();
    }
    // Only auto-retry if the user is still parked on the same failed song and
    // we haven't already auto-retried it once.
    if (!_disposed &&
        seq == _playSeq &&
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
    if (ytdlp == null || _ytDlpRecovering || _disposed) return;
    _ytDlpRecovering = true;
    _lastRecoveryAt = DateTime.now();
    _notify();
    try {
      await ytdlp.restart();
    } catch (e, st) {
      appLogger.w('manual yt-dlp restart failed', error: e, stackTrace: st);
    } finally {
      _ytDlpRecovering = false;
      _notify();
    }
    if (!_disposed) {
      await retryCurrent();
    }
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

  Future<void> resume() async {
    unawaited(
      _player.play().catchError((Object e, StackTrace st) {
        appLogger.w('AudioPlayer.play() error', error: e, stackTrace: st);
      }),
    );
  }

  Future<void> togglePlayPause() async {
    if (_snapshot.current == null) return;
    if (_player.playing) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> seek(Duration position) async {
    _seekSeq++;
    _update(_snapshot.copyWith(position: position));
    await _player.seek(position);
  }

  Future<void> stop() async {
    _playSeq++;
    _queueGen++;
    _originalQueue = const [];
    _playedInSession.clear();
    _prefetch.cancelAll();
    await _player.stop();
    _update(PlaybackSnapshot(
      state: CrPlaybackState.idle,
      shuffleEnabled: _snapshot.shuffleEnabled,
    ));
  }

  Future<void> setSpeed(double speed) async {
    _speed = speed.clamp(0.25, 3.0);
    await _player.setSpeed(_speed);
    _notify();
  }

  void startSleepTimer(Duration duration) {
    _sleepTimer?.cancel();
    _sleepEndsAt = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () async {
      _sleepEndsAt = null;
      _sleepTimer = null;
      await pause();
      _notify();
    });
    _notify();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndsAt = null;
    _notify();
  }

  void removeFromQueueAt(int index) {
    if (index < 0 || index >= _snapshot.queue.length) return;
    if (index == _snapshot.queueIndex) return; // don't remove current
    final removedId = _snapshot.queue[index].id;
    final newQueue = List<Song>.from(_snapshot.queue)..removeAt(index);
    if (_originalQueue.isNotEmpty) {
      _originalQueue = List<Song>.unmodifiable(
        _originalQueue.where((s) => s.id != removedId),
      );
    }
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
    _disposed = true;
    _sleepTimer?.cancel();
    _prefetch.cancelAll();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _stateSub?.cancel();
    _player.dispose();
    super.dispose();
  }
}
