import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';

import '../core/utils/logger.dart';
import '../data/database/cached_songs_dao.dart';
import '../data/database/playlists_dao.dart';
import '../data/models/playlist.dart';
import '../data/models/song.dart';
import 'audio_player_controller.dart';

/// Optional online search callback used by [CrAudioHandler.playFromSearch]
/// when no local playlist or cached song matches the voice query.
typedef SearchFetcher = Future<List<Song>> Function(String query);

/// AudioHandler that mirrors [AudioPlayerController] state to
/// `audio_service` streams and exposes a browseable media tree for
/// Android Auto / Bluetooth / notification media controls.
///
/// Browseable tree:
/// ```
/// root
/// ├─ cat_recent      (Recientes)         — last 50 played
/// ├─ cat_liked       (Favoritos)         — is_liked = 1
/// ├─ cat_downloaded  (Descargadas)       — file_path NOT NULL
/// └─ cat_playlists   (Listas)            — user playlists (+ add current song)
///    ├─ cat_add_to_playlist              — toggle current song in playlists
///    └─ playlist_<id> (<playlist name>)  — songs in that playlist
/// ```
///
/// Playable leaves returned from [getChildren] encode their parent node as
/// `ctx::<parentId>::song_<videoId>` so [playFromMediaId] rebuilds the
/// surrounding list as the playback queue even when Android Auto does not
/// forward `parentMediaId` in `extras`.
class CrAudioHandler extends BaseAudioHandler with SeekHandler {
  CrAudioHandler({
    required AudioPlayerController controller,
    required CachedSongsDao cachedSongsDao,
    required PlaylistsDao playlistsDao,
    SearchFetcher? searchFetcher,
    DateTime Function()? now,
  })  : _controller = controller,
        _dao = cachedSongsDao,
        _playlists = playlistsDao,
        _searchFetcher = searchFetcher,
        _now = now ?? DateTime.now {
    ratingStyle.add(RatingStyle.heart);
    _controller.addListener(_onControllerChanged);
    _songChangesSub = _dao.changes.listen(_onSongDaoChange);
    _playlistChangesSub = _playlists.changes.listen(_onPlaylistDaoChange);
    _onControllerChanged();
    unawaited(_refreshCachedState());
  }

  final AudioPlayerController _controller;
  final CachedSongsDao _dao;
  final PlaylistsDao _playlists;
  final SearchFetcher? _searchFetcher;
  final DateTime Function() _now;

  // Browseable media ids.
  static const String rootId = 'root';
  static const String catRecent = 'cat_recent';
  static const String catLiked = 'cat_liked';
  static const String catDownloaded = 'cat_downloaded';
  static const String catPlaylists = 'cat_playlists';
  static const String catAddToPlaylist = 'cat_add_to_playlist';
  static const String _songPrefix = 'song_';
  static const String _playlistPrefix = 'playlist_';
  static const String _addToPlaylistPrefix = 'add_to_playlist_';
  static const String _addToPlaylistNewId = 'add_to_playlist_new';
  static const String _ctxPrefix = 'ctx::';
  static const String _ctxSeparator = '::';
  static const String _shufflePrefix = 'shuffle::';

  // Custom actions surfaced on Android Auto / media notifications.
  static const String customActionToggleLike = 'kasett.toggle_like';
  static const String customActionToggleShuffle = 'kasett.toggle_shuffle';
  static const String customActionTogglePlaylistPrefix =
      'kasett.toggle_playlist_';
  static const String customActionCreateDefaultPlaylist =
      'kasett.create_default_playlist';

  static const String _iconFavoriteBorder = 'drawable/ic_aa_favorite_border';
  static const String _iconFavorite = 'drawable/ic_aa_favorite';
  static const String _iconShuffle = 'drawable/ic_aa_shuffle';
  static const String _iconShuffleOn = 'drawable/ic_aa_shuffle_on';
  static const String _iconPlaylistAdd = 'drawable/ic_aa_playlist_add';
  static const String _iconPlaylistAddCheck =
      'drawable/ic_aa_playlist_add_check';

  static const int _maxPlaylistActions = 10;
  static const String _defaultPlaylistName = 'Android Auto';

  static const Set<MediaAction> _systemActions = {
    MediaAction.seek,
    MediaAction.seekForward,
    MediaAction.seekBackward,
    MediaAction.skipToQueueItem,
    MediaAction.setRating,
    MediaAction.setShuffleMode,
  };

  // Active browse context so mediaItem.id matches the tapped item in Android
  // Auto's browse list while playing tracks from that context.
  String? _activeContextParentId;
  Set<String> _activeContextSongIds = const {};
  int? _activeContextQueueGen;
  int _lastSeenQueueGen = -1;
  bool _preservingContextForNextQueue = false;

  // Cached DB state for building Android Auto custom actions synchronously.
  List<Playlist> _cachedPlaylists = const [];
  String? _cachedSongId;
  bool _currentSongLiked = false;
  Set<int> _currentSongPlaylistIds = const {};
  int? _lastUsedPlaylistId;

  StreamSubscription<SongChangeKind>? _songChangesSub;
  StreamSubscription<PlaylistChangeEvent>? _playlistChangesSub;
  final Map<String, List<Sink<Map<String, dynamic>>>> _childrenSinks = {};
  bool _disposed = false;

  // Deduplication state to avoid flooding Android Auto on every ~200ms
  // position tick or download progress update (which causes artwork flicker).
  MediaItem? _lastMediaItem;
  List<String> _lastQueueSignature = const [];

  bool _hasPublishedPlaybackState = false;
  AudioProcessingState? _lastProcessingState;
  bool? _lastPlaying;
  double? _lastSpeed;
  int? _lastQueueIndex;
  AudioServiceShuffleMode? _lastShuffleMode;
  String? _lastErrorMessage;
  String? _lastStateMediaId;
  int _lastSeekSeq = -1;
  List<String> _lastControlsSignature = const [];
  Duration _lastStatePosition = Duration.zero;
  DateTime _lastStateUpdateTime = DateTime.fromMillisecondsSinceEpoch(0);

  /// Encodes the parent browse node into a playable song's mediaId.
  static String contextualMediaId(String parentId, String songId) =>
      '$_ctxPrefix$parentId$_ctxSeparator$_songPrefix$songId';

  /// Encodes a playable "shuffle all" leaf for a browseable container.
  static String shuffleMediaId(String parentId) => '$_shufflePrefix$parentId';

  /// Parses either `'ctx::<parentId>::song_<songId>'` or plain `'song_<songId>'`.
  /// Returns `null` if [mediaId] does not identify a song.
  static ({String? parentId, String songId})? parseSongMediaId(String mediaId) {
    if (mediaId.startsWith(_ctxPrefix)) {
      final sepIdx = mediaId.indexOf(
        '$_ctxSeparator$_songPrefix',
        _ctxPrefix.length,
      );
      if (sepIdx <= _ctxPrefix.length) return null;
      final parentId = mediaId.substring(_ctxPrefix.length, sepIdx);
      final songId = mediaId.substring(
        sepIdx + _ctxSeparator.length + _songPrefix.length,
      );
      if (songId.isEmpty) return null;
      return (parentId: parentId, songId: songId);
    }
    if (mediaId.startsWith(_songPrefix)) {
      final songId = mediaId.substring(_songPrefix.length);
      if (songId.isEmpty) return null;
      return (parentId: null, songId: songId);
    }
    return null;
  }

  /// Strips either the contextual prefix or `song_` prefix to recover the
  /// YouTube video id.
  static String? songIdFromMediaId(String mediaId) =>
      parseSongMediaId(mediaId)?.songId;

  /// Releases subscriptions and children notification sinks.
  void dispose() {
    _disposed = true;
    _controller.removeListener(_onControllerChanged);
    _songChangesSub?.cancel();
    _playlistChangesSub?.cancel();
    for (final sinks in _childrenSinks.values) {
      for (final sink in sinks) {
        try {
          sink.close();
        } catch (_) {}
      }
    }
    _childrenSinks.clear();
  }

  void _clearActiveContext() {
    _activeContextParentId = null;
    _activeContextSongIds = const {};
    _activeContextQueueGen = null;
  }

  Future<void> _playQueueWithContext(
    List<Song> queueList, {
    required int startIndex,
    String? contextParentId,
  }) async {
    if (contextParentId != null) {
      _activeContextParentId = contextParentId;
      _activeContextSongIds = queueList.map((s) => s.id).toSet();
      _preservingContextForNextQueue = true;
    } else {
      _clearActiveContext();
    }
    try {
      await _controller.playQueue(
        queueList,
        startIndex: startIndex,
        autoSeedMix: true,
      );
    } finally {
      _preservingContextForNextQueue = false;
    }
  }

  Future<void> _playShuffledWithContext(
    List<Song> songs, {
    String? parentId,
  }) async {
    if (parentId != null) {
      _activeContextParentId = parentId;
      _activeContextSongIds = songs.map((s) => s.id).toSet();
      _preservingContextForNextQueue = true;
    } else {
      _clearActiveContext();
    }
    try {
      await _controller.playShuffled(songs, autoSeedMix: true);
    } finally {
      _preservingContextForNextQueue = false;
    }
  }

  void _onControllerChanged() {
    if (_disposed) return;
    final currentGen = _controller.queueGeneration;
    if (currentGen != _lastSeenQueueGen) {
      _lastSeenQueueGen = currentGen;
      if (_preservingContextForNextQueue) {
        _preservingContextForNextQueue = false;
        _activeContextQueueGen = currentGen;
      } else if (_activeContextQueueGen != currentGen) {
        _clearActiveContext();
      }
    }

    final nextSong = _controller.snapshot.current;
    final prevSongId = _cachedSongId;
    if (nextSong?.id != prevSongId) {
      _cachedSongId = nextSong?.id;
      _currentSongLiked = nextSong?.isLiked ?? false;
      _currentSongPlaylistIds = const {};
      if (nextSong != null) {
        unawaited(_refreshCurrentSongState(nextSong.id));
      }
      _notifyChildrenChanged(catPlaylists);
      _notifyChildrenChanged(catAddToPlaylist);
    } else if (nextSong != null && nextSong.isLiked != _currentSongLiked) {
      _currentSongLiked = nextSong.isLiked;
    }
    _syncFromController();
  }

  void _onSongDaoChange(SongChangeKind kind) {
    if (_disposed) return;
    switch (kind) {
      case SongChangeKind.liked:
        _notifyChildrenChanged(catLiked);
        if (_cachedSongId != null) {
          unawaited(_refreshCurrentSongState(_cachedSongId!));
        }
      case SongChangeKind.playbackHistory:
        _notifyChildrenChanged(catRecent);
        _notifyChildrenChanged(AudioService.recentRootId);
      case SongChangeKind.download:
        _notifyChildrenChanged(catDownloaded);
        _notifyChildrenChanged(AudioService.recentRootId);
      case SongChangeKind.playlistMembership:
        if (_cachedSongId != null) {
          unawaited(_refreshCurrentSongState(_cachedSongId!));
        }
      case SongChangeKind.other:
        _notifyChildrenChanged(catRecent);
        _notifyChildrenChanged(AudioService.recentRootId);
        _notifyChildrenChanged(catLiked);
        _notifyChildrenChanged(catDownloaded);
        if (_cachedSongId != null) {
          unawaited(_refreshCurrentSongState(_cachedSongId!));
        }
    }
  }

  void _onPlaylistDaoChange(PlaylistChangeEvent event) {
    if (_disposed) return;
    _notifyChildrenChanged(catPlaylists);
    _notifyChildrenChanged(catAddToPlaylist);
    if (event.playlistId != null) {
      _notifyChildrenChanged('$_playlistPrefix${event.playlistId}');
    }
    unawaited(_refreshCachedState());
  }

  Future<void> _refreshCachedState() async {
    try {
      final playlists = await _playlists.getAll();
      if (_disposed) return;
      _cachedPlaylists = playlists;
      final songId = _cachedSongId;
      if (songId != null) {
        final dbSong = await _dao.getById(songId);
        final plIds = await _playlists.playlistsContaining(songId);
        if (_disposed || _cachedSongId != songId) return;
        _currentSongLiked =
            dbSong?.isLiked ?? _controller.currentSong?.isLiked ?? false;
        _currentSongPlaylistIds = plIds.toSet();
      }
      _syncFromController();
    } catch (e, st) {
      appLogger.w(
        'CrAudioHandler._refreshCachedState failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> _refreshCurrentSongState(String songId) async {
    try {
      final dbSong = await _dao.getById(songId);
      final plIds = await _playlists.playlistsContaining(songId);
      if (_disposed || _cachedSongId != songId) return;
      final liked =
          dbSong?.isLiked ?? _controller.currentSong?.isLiked ?? false;
      final nextPlIds = plIds.toSet();
      final changed = liked != _currentSongLiked ||
          !setEquals(nextPlIds, _currentSongPlaylistIds);
      _currentSongLiked = liked;
      _currentSongPlaylistIds = nextPlIds;
      if (changed) {
        _syncFromController();
      }
    } catch (e, st) {
      appLogger.w(
        'CrAudioHandler._refreshCurrentSongState failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  void _syncFromController({bool forcePlaybackState = false}) {
    if (_disposed) return;
    final snap = _controller.snapshot;

    // 1. Publish current mediaItem only when semantic fields actually changed.
    final nextMediaItem = snap.current == null
        ? null
        : _songToMediaItem(
            snap.current!,
            duration: snap.duration,
            parentId: _contextParentFor(snap.current!),
            rating: Rating.newHeartRating(_currentSongLiked),
          );
    if (!_sameMediaItem(_lastMediaItem, nextMediaItem)) {
      _lastMediaItem = nextMediaItem;
      mediaItem.add(nextMediaItem);
    }

    // 2. Publish queue only when items (id, title, artUri) actually changed.
    final nextQueue = snap.queue
        .map((s) => _songToMediaItem(s, parentId: _contextParentFor(s)))
        .toList(growable: false);
    final nextQueueSig = _queueSignature(nextQueue);
    if (!listEquals(_lastQueueSignature, nextQueueSig)) {
      _lastQueueSignature = nextQueueSig;
      queue.add(nextQueue);
    }

    // 3. Publish playbackState only on meaningful state/control transitions or
    //    real position discontinuities (seek / restart).
    final processingState = _mapProcessing(snap.state);
    final isPlaying = snap.state == CrPlaybackState.playing;
    final speed = _controller.speed;
    final queueIndex = snap.queueIndex < 0 ? null : snap.queueIndex;
    final shuffleMode = snap.shuffleEnabled
        ? AudioServiceShuffleMode.all
        : AudioServiceShuffleMode.none;
    final errorMessage =
        snap.state == CrPlaybackState.error ? snap.errorMessage : null;
    final activeMediaId = nextMediaItem?.id;
    final seekSeq = _controller.seekSeq;
    final controls = _buildControls(snap, isPlaying);
    final controlsSig = _controlsSignature(controls);

    final now = _now();
    var positionDiscontinuity = false;
    if (_hasPublishedPlaybackState) {
      final elapsedMs = now.difference(_lastStateUpdateTime).inMilliseconds;
      final extrapolatedMs = _lastStatePosition.inMilliseconds +
          ((_lastPlaying == true &&
                  _lastProcessingState == AudioProcessingState.ready &&
                  elapsedMs > 0)
              ? (elapsedMs * (_lastSpeed ?? 1.0)).round()
              : 0);
      final driftMs = (snap.position.inMilliseconds - extrapolatedMs).abs();
      final resetToZero = snap.position == Duration.zero &&
          (_lastStatePosition > const Duration(seconds: 1) ||
              extrapolatedMs > 1000);
      positionDiscontinuity = driftMs > 1500 || resetToZero;
    }

    final shouldPublishState = forcePlaybackState ||
        !_hasPublishedPlaybackState ||
        processingState != _lastProcessingState ||
        isPlaying != _lastPlaying ||
        speed != _lastSpeed ||
        queueIndex != _lastQueueIndex ||
        shuffleMode != _lastShuffleMode ||
        errorMessage != _lastErrorMessage ||
        activeMediaId != _lastStateMediaId ||
        seekSeq != _lastSeekSeq ||
        !listEquals(controlsSig, _lastControlsSignature) ||
        positionDiscontinuity;

    if (!shouldPublishState) return;

    final bufferedPosition = snap.duration ??
        (snap.current?.durationMs != null
            ? Duration(milliseconds: snap.current!.durationMs!)
            : Duration.zero);

    _hasPublishedPlaybackState = true;
    _lastProcessingState = processingState;
    _lastPlaying = isPlaying;
    _lastSpeed = speed;
    _lastQueueIndex = queueIndex;
    _lastShuffleMode = shuffleMode;
    _lastErrorMessage = errorMessage;
    _lastStateMediaId = activeMediaId;
    _lastSeekSeq = seekSeq;
    _lastControlsSignature = controlsSig;
    _lastStatePosition = snap.position;
    _lastStateUpdateTime = now;

    playbackState.add(
      PlaybackState(
        controls: controls,
        systemActions: _systemActions,
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processingState,
        playing: isPlaying,
        updatePosition: snap.position,
        bufferedPosition: bufferedPosition,
        speed: speed,
        updateTime: now,
        queueIndex: queueIndex,
        shuffleMode: shuffleMode,
        errorMessage: errorMessage,
      ),
    );
  }

  List<MediaControl> _buildControls(PlaybackSnapshot snap, bool isPlaying) {
    final controls = <MediaControl>[
      MediaControl.skipToPrevious,
      if (isPlaying) MediaControl.pause else MediaControl.play,
      MediaControl.skipToNext,
    ];
    if (snap.current == null) return controls;

    controls.add(
      MediaControl.custom(
        androidIcon: _currentSongLiked ? _iconFavorite : _iconFavoriteBorder,
        label: _currentSongLiked ? 'Quitar de favoritos' : 'Me gusta',
        name: customActionToggleLike,
      ),
    );

    controls.add(
      MediaControl.custom(
        androidIcon: snap.shuffleEnabled ? _iconShuffleOn : _iconShuffle,
        label: snap.shuffleEnabled ? 'Aleatorio: activado' : 'Modo aleatorio',
        name: customActionToggleShuffle,
      ),
    );

    if (_cachedPlaylists.isEmpty) {
      controls.add(
        MediaControl.custom(
          androidIcon: _iconPlaylistAdd,
          label: 'Crear lista "$_defaultPlaylistName"',
          name: customActionCreateDefaultPlaylist,
        ),
      );
    } else {
      for (final p in _orderedPlaylistsForActions()) {
        final inPlaylist = _currentSongPlaylistIds.contains(p.id);
        controls.add(
          MediaControl.custom(
            androidIcon:
                inPlaylist ? _iconPlaylistAddCheck : _iconPlaylistAdd,
            label: inPlaylist ? 'Quitar de ${p.name}' : 'Añadir a ${p.name}',
            name: '$customActionTogglePlaylistPrefix${p.id}',
            extras: <String, dynamic>{'playlistId': p.id},
          ),
        );
      }
    }

    return controls;
  }

  List<Playlist> _orderedPlaylistsForActions() {
    if (_cachedPlaylists.isEmpty) return const [];
    final list = List<Playlist>.from(_cachedPlaylists);
    final lastId = _lastUsedPlaylistId;
    if (lastId != null) {
      final idx = list.indexWhere((p) => p.id == lastId);
      if (idx > 0) {
        final last = list.removeAt(idx);
        list.insert(0, last);
      }
    }
    if (list.length > _maxPlaylistActions) {
      return list.sublist(0, _maxPlaylistActions);
    }
    return list;
  }

  bool _sameMediaItem(MediaItem? a, MediaItem? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.id != b.id ||
        a.title != b.title ||
        a.artist != b.artist ||
        a.album != b.album ||
        a.artUri != b.artUri ||
        a.rating != b.rating) {
      return false;
    }
    return _sameDuration(a.duration, b.duration);
  }

  bool _sameDuration(Duration? a, Duration? b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return (a - b).abs() <= const Duration(seconds: 1);
  }

  List<String> _queueSignature(List<MediaItem> items) => items
      .map((item) => '${item.id}\u0000${item.title}\u0000${item.artUri ?? ''}')
      .toList(growable: false);

  List<String> _controlsSignature(List<MediaControl> controls) => controls
      .map(
        (c) => '${c.action.index}\u0000${c.androidIcon}\u0000${c.label}\u0000'
            '${c.customAction?.name ?? ''}\u0000${c.customAction?.extras ?? ''}',
      )
      .toList(growable: false);

  String? _contextParentFor(Song s) {
    if (_activeContextParentId != null &&
        _activeContextSongIds.contains(s.id)) {
      return _activeContextParentId;
    }
    return null;
  }

  AudioProcessingState _mapProcessing(CrPlaybackState s) {
    switch (s) {
      case CrPlaybackState.idle:
        return AudioProcessingState.idle;
      case CrPlaybackState.loading:
      case CrPlaybackState.preparing:
      case CrPlaybackState.downloading:
        return AudioProcessingState.loading;
      case CrPlaybackState.playing:
      case CrPlaybackState.paused:
        return AudioProcessingState.ready;
      case CrPlaybackState.error:
        return AudioProcessingState.error;
    }
  }

  MediaItem _songToMediaItem(
    Song s, {
    Duration? duration,
    String? parentId,
    Rating? rating,
  }) {
    Uri? art;
    final url = s.thumbnailUrl;
    if (url != null && url.isNotEmpty) {
      art = Uri.tryParse(url);
    }
    final mediaId = parentId != null
        ? contextualMediaId(parentId, s.id)
        : '$_songPrefix${s.id}';
    return MediaItem(
      id: mediaId,
      title: s.title,
      artist: s.artist,
      album: 'Kasett',
      duration: duration ??
          (s.durationMs != null ? Duration(milliseconds: s.durationMs!) : null),
      artUri: art,
      playable: true,
      rating: rating,
      extras: {'videoId': s.id},
    );
  }

  // ──────────────────────────────── Transport ───────────────────────────────

  @override
  Future<void> play() => _controller.resume();

  @override
  Future<void> pause() => _controller.pause();

  @override
  Future<void> seek(Duration position) async {
    await _controller.seek(position);
    _syncFromController();
  }

  @override
  Future<void> skipToNext() => _controller.next();

  @override
  Future<void> skipToPrevious() => _controller.previous();

  @override
  Future<void> skipToQueueItem(int index) =>
      _controller.playFromQueueIndex(index);

  @override
  Future<void> stop() async {
    _clearActiveContext();
    await _controller.stop();
    await super.stop();
  }

  @override
  Future<void> setSpeed(double speed) => _controller.setSpeed(speed);

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    _controller.setShuffleEnabled(
      shuffleMode != AudioServiceShuffleMode.none,
    );
  }

  // ───────────────────────────── Custom actions ─────────────────────────────

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    if (name == customActionToggleLike) {
      await _setCurrentSongLiked(!_currentSongLiked);
      return null;
    }
    if (name == customActionToggleShuffle) {
      _controller.toggleShuffle();
      return null;
    }
    if (name == customActionCreateDefaultPlaylist) {
      await _createDefaultPlaylistAndAddCurrent();
      return null;
    }
    if (name.startsWith(customActionTogglePlaylistPrefix)) {
      final rawId = name.substring(customActionTogglePlaylistPrefix.length);
      final pid = int.tryParse(rawId) ?? (extras?['playlistId'] as int?);
      if (pid != null) {
        await _toggleCurrentSongInPlaylist(pid);
      }
      return null;
    }
    return super.customAction(name, extras);
  }

  @override
  Future<void> setRating(
    Rating rating, [
    Map<String, dynamic>? extras,
  ]) async {
    final liked = rating.getRatingStyle() == RatingStyle.thumbUpDown
        ? rating.isThumbUp()
        : rating.hasHeart();
    await _setCurrentSongLiked(liked);
  }

  Future<void> _setCurrentSongLiked(bool liked) async {
    final song = _controller.currentSong;
    if (song == null) return;
    try {
      final existing = await _dao.getById(song.id);
      if (existing == null) {
        await _dao.upsert(song.copyWith(isLiked: liked));
      } else {
        await _dao.setLiked(song.id, liked);
      }
      if (_disposed) return;
      _currentSongLiked = liked;
      _controller.updateSongFlags(song.id, isLiked: liked);
      _syncFromController();
      _notifyChildrenChanged(catLiked);
    } catch (e, st) {
      appLogger.w(
        'CrAudioHandler._setCurrentSongLiked failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> _toggleCurrentSongInPlaylist(int playlistId) async {
    final song = _controller.currentSong;
    if (song == null) return;
    try {
      final alreadyIn = await _playlists.containsSong(playlistId, song.id);
      if (alreadyIn) {
        await _playlists.removeSong(playlistId: playlistId, songId: song.id);
      } else {
        await _playlists.addSong(playlistId: playlistId, song: song);
      }
      _lastUsedPlaylistId = playlistId;
      final playlists = await _playlists.getAll();
      final containing = await _playlists.playlistsContaining(song.id);
      if (_disposed) return;
      _cachedPlaylists = playlists;
      if (_cachedSongId == song.id) {
        _currentSongPlaylistIds = containing.toSet();
      }
      _controller.updateSongFlags(
        song.id,
        isInPlaylist: containing.isNotEmpty,
      );
      _syncFromController();
      _notifyChildrenChanged(catPlaylists);
      _notifyChildrenChanged(catAddToPlaylist);
      _notifyChildrenChanged('$_playlistPrefix$playlistId');
    } catch (e, st) {
      appLogger.w(
        'CrAudioHandler._toggleCurrentSongInPlaylist($playlistId) failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> _createDefaultPlaylistAndAddCurrent() async {
    final song = _controller.currentSong;
    if (song == null) return;
    try {
      final created = await _playlists.create(_defaultPlaylistName);
      await _playlists.addSong(playlistId: created.id, song: song);
      _lastUsedPlaylistId = created.id;
      final playlists = await _playlists.getAll();
      final containing = await _playlists.playlistsContaining(song.id);
      if (_disposed) return;
      _cachedPlaylists = playlists;
      if (_cachedSongId == song.id) {
        _currentSongPlaylistIds = containing.toSet();
      }
      _controller.updateSongFlags(song.id, isInPlaylist: true);
      _syncFromController();
      _notifyChildrenChanged(catPlaylists);
      _notifyChildrenChanged(catAddToPlaylist);
      _notifyChildrenChanged('$_playlistPrefix${created.id}');
    } catch (e, st) {
      appLogger.w(
        'CrAudioHandler._createDefaultPlaylistAndAddCurrent failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  // ──────────────────────────────── Browsing ───────────────────────────────

  @override
  subscribeToChildren(String parentMediaId) {
    final subject = super.subscribeToChildren(parentMediaId);
    if (subject case final Sink<Map<String, dynamic>> sink) {
      _childrenSinks
          .putIfAbsent(parentMediaId, () => <Sink<Map<String, dynamic>>>[])
          .add(sink);
    }
    return subject;
  }

  void _notifyChildrenChanged(String parentMediaId) {
    final sinks = _childrenSinks[parentMediaId];
    if (sinks == null) return;
    for (final sink in sinks) {
      try {
        sink.add(const <String, dynamic>{});
      } catch (_) {}
    }
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    try {
      // The "recent" root is what Android Auto requests when the user picks
      // Kasett from the most-recently-used apps shelf. AA expects *playable*
      // items here (not folders) so it can resume immediately.
      if (parentMediaId == AudioService.recentRootId) {
        final songs = await _dao.getRecentlyPlayed(limit: 50);
        if (songs.isEmpty) {
          // Fallback so AA still sees something playable on a brand-new
          // install (otherwise the app may be hidden as "empty").
          final downloaded = await _dao.getDownloaded(limit: 20);
          return downloaded
              .map(
                (s) => _songToMediaItem(s, parentId: AudioService.recentRootId),
              )
              .toList(growable: false);
        }
        return songs
            .map(
              (s) => _songToMediaItem(s, parentId: AudioService.recentRootId),
            )
            .toList(growable: false);
      }
      if (parentMediaId == AudioService.browsableRootId ||
          parentMediaId == rootId) {
        return _rootChildren();
      }
      if (parentMediaId == catRecent) {
        final songs = await _dao.getRecentlyPlayed(limit: 50);
        return songs
            .map((s) => _songToMediaItem(s, parentId: catRecent))
            .toList(growable: false);
      }
      if (parentMediaId == catLiked) {
        final songs = await _dao.getLiked();
        return _buildSongsChildren(
          songs,
          parentId: catLiked,
          includeShuffle: true,
        );
      }
      if (parentMediaId == catDownloaded) {
        final songs = await _dao.getDownloaded();
        return _buildSongsChildren(
          songs,
          parentId: catDownloaded,
          includeShuffle: true,
        );
      }
      if (parentMediaId == catPlaylists) {
        final playlists = await _playlists.getAll();
        final current = _controller.currentSong;
        return <MediaItem>[
          if (current != null)
            MediaItem(
              id: catAddToPlaylist,
              title: 'Añadir canción actual a lista',
              album: current.title,
              playable: false,
            ),
          ...playlists.map(
            (p) => MediaItem(
              id: '$_playlistPrefix${p.id}',
              title: p.name,
              album: '${p.songCount} canciones',
              playable: false,
            ),
          ),
        ];
      }
      if (parentMediaId == catAddToPlaylist) {
        final current = _controller.currentSong;
        if (current == null) return const <MediaItem>[];
        final playlists = await _playlists.getAll();
        if (playlists.isEmpty) {
          return const <MediaItem>[
            MediaItem(
              id: _addToPlaylistNewId,
              title: '+ Crear lista "$_defaultPlaylistName"',
              album: 'Añadir canción actual',
              playable: true,
            ),
          ];
        }
        final containing =
            (await _playlists.playlistsContaining(current.id)).toSet();
        return playlists.map((p) {
          final inPlaylist = containing.contains(p.id);
          return MediaItem(
            id: '$_addToPlaylistPrefix${p.id}',
            title: '${inPlaylist ? '✓' : '+'} ${p.name}',
            album: inPlaylist
                ? 'En la lista · ${p.songCount} canciones'
                : 'Añadir · ${p.songCount} canciones',
            playable: true,
          );
        }).toList(growable: false);
      }
      if (parentMediaId.startsWith(_playlistPrefix)) {
        final raw = parentMediaId.substring(_playlistPrefix.length);
        final id = int.tryParse(raw);
        if (id == null) return <MediaItem>[];
        final songs = await _playlists.getSongs(id);
        return _buildSongsChildren(
          songs,
          parentId: parentMediaId,
          includeShuffle: true,
        );
      }
    } catch (e, st) {
      appLogger.w(
        'CrAudioHandler.getChildren failed for $parentMediaId',
        error: e,
        stackTrace: st,
      );
    }
    return <MediaItem>[];
  }

  List<MediaItem> _buildSongsChildren(
    List<Song> songs, {
    required String parentId,
    bool includeShuffle = false,
  }) {
    return <MediaItem>[
      if (includeShuffle && songs.length > 1)
        MediaItem(
          id: shuffleMediaId(parentId),
          title: 'Reproducir en aleatorio',
          album: '${songs.length} canciones mezcladas',
          playable: true,
        ),
      ...songs.map((s) => _songToMediaItem(s, parentId: parentId)),
    ];
  }

  List<MediaItem> _rootChildren() => const <MediaItem>[
        MediaItem(id: catRecent, title: 'Recientes', playable: false),
        MediaItem(id: catLiked, title: 'Favoritos', playable: false),
        MediaItem(id: catDownloaded, title: 'Descargadas', playable: false),
        MediaItem(id: catPlaylists, title: 'Listas', playable: false),
      ];

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    final parsed = parseSongMediaId(mediaId);
    if (parsed == null) return null;
    final s = await _dao.getById(parsed.songId);
    return s == null ? null : _songToMediaItem(s, parentId: parsed.parentId);
  }

  Future<List<Song>?> _loadContextSongs(String parent) async {
    if (parent == AudioService.recentRootId) {
      final recents = await _dao.getRecentlyPlayed(limit: 50);
      if (recents.isNotEmpty) return recents;
      return _dao.getDownloaded(limit: 20);
    }
    if (parent == catRecent) {
      return _dao.getRecentlyPlayed(limit: 50);
    }
    if (parent == catLiked) {
      return _dao.getLiked();
    }
    if (parent == catDownloaded) {
      return _dao.getDownloaded();
    }
    if (parent.startsWith(_playlistPrefix)) {
      final pid = int.tryParse(parent.substring(_playlistPrefix.length));
      if (pid == null) return null;
      return _playlists.getSongs(pid);
    }
    return null;
  }

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    // Browse-tree quick actions to toggle current song in a playlist without
    // interrupting playback.
    if (mediaId == _addToPlaylistNewId) {
      await _createDefaultPlaylistAndAddCurrent();
      return;
    }
    if (mediaId.startsWith(_addToPlaylistPrefix)) {
      final pid = int.tryParse(mediaId.substring(_addToPlaylistPrefix.length));
      if (pid != null) {
        await _toggleCurrentSongInPlaylist(pid);
      }
      return;
    }
    if (mediaId.startsWith(_shufflePrefix)) {
      final parent = mediaId.substring(_shufflePrefix.length);
      if (parent.isEmpty) return;
      List<Song>? songs;
      try {
        songs = await _loadContextSongs(parent);
      } catch (e, st) {
        appLogger.w(
          'playFromMediaId shuffle lookup failed for $parent',
          error: e,
          stackTrace: st,
        );
      }
      if (songs != null && songs.isNotEmpty) {
        await _playShuffledWithContext(songs, parentId: parent);
      }
      return;
    }

    final parsed = parseSongMediaId(mediaId);
    if (parsed == null) return;
    final songId = parsed.songId;

    // Resolve context either from the encoded mediaId prefix (Android Auto)
    // or from extras['parentMediaId'] when provided by other controllers.
    List<Song>? context;
    final parent = parsed.parentId ?? (extras?['parentMediaId'] as String?);
    if (parent != null) {
      try {
        context = await _loadContextSongs(parent);
      } catch (e, st) {
        appLogger.w(
          'playFromMediaId context lookup failed for $parent',
          error: e,
          stackTrace: st,
        );
      }
    }

    List<Song> queueList;
    int startIndex;
    String? contextParentId;
    if (context != null && context.isNotEmpty) {
      final idx = context.indexWhere((s) => s.id == songId);
      if (idx >= 0) {
        queueList = context;
        startIndex = idx;
        contextParentId = parent;
      } else {
        final single = await _dao.getById(songId);
        if (single == null) return;
        queueList = [single];
        startIndex = 0;
      }
    } else {
      final single = await _dao.getById(songId);
      if (single == null) return;
      queueList = [single];
      startIndex = 0;
    }
    await _playQueueWithContext(
      queueList,
      startIndex: startIndex,
      contextParentId: contextParentId,
    );
  }

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      if (_controller.currentSong != null) {
        await _controller.resume();
        return;
      }
      final recents = await _dao.getRecentlyPlayed(limit: 50);
      if (recents.isNotEmpty) {
        await _playQueueWithContext(
          recents,
          startIndex: 0,
          contextParentId: catRecent,
        );
        return;
      }
      final liked = await _dao.getLiked();
      if (liked.isNotEmpty) {
        await _playQueueWithContext(
          liked,
          startIndex: 0,
          contextParentId: catLiked,
        );
        return;
      }
      final downloaded = await _dao.getDownloaded();
      if (downloaded.isNotEmpty) {
        await _playQueueWithContext(
          downloaded,
          startIndex: 0,
          contextParentId: catDownloaded,
        );
      }
      return;
    }

    final lower = trimmed.toLowerCase();

    // 1. Match a user playlist by name (exact first, then substring).
    final playlists = await _playlists.getAll();
    final exactMatches = playlists.where(
      (p) => p.name.trim().toLowerCase() == lower,
    );
    final partialMatches = playlists.where(
      (p) =>
          p.name.trim().toLowerCase() != lower &&
          p.name.toLowerCase().contains(lower),
    );
    for (final p in [...exactMatches, ...partialMatches]) {
      final songs = await _playlists.getSongs(p.id);
      if (songs.isNotEmpty) {
        final parentId = '$_playlistPrefix${p.id}';
        if (_controller.shuffleEnabled) {
          await _playShuffledWithContext(songs, parentId: parentId);
        } else {
          await _playQueueWithContext(
            songs,
            startIndex: 0,
            contextParentId: parentId,
          );
        }
        return;
      }
    }

    // 2. Match cached songs locally by title or artist.
    final all = await _dao.getAll();
    final matches = all
        .where(
          (s) =>
              s.title.toLowerCase().contains(lower) ||
              s.artist.toLowerCase().contains(lower),
        )
        .toList();
    if (matches.isNotEmpty) {
      await _playQueueWithContext(matches, startIndex: 0);
      return;
    }

    // 3. Fallback to online YouTube search and auto-seed a Mix.
    final fetcher = _searchFetcher;
    if (fetcher != null) {
      try {
        final results = await fetcher(trimmed);
        if (results.isNotEmpty) {
          await _playQueueWithContext([results.first], startIndex: 0);
        }
      } catch (e, st) {
        appLogger.w(
          'CrAudioHandler.playFromSearch online search failed for "$trimmed"',
          error: e,
          stackTrace: st,
        );
      }
    }
  }

  @override
  Future<void> onTaskRemoved() async {
    // Don't keep the foreground service alive if the user dismisses the app
    // from recents while nothing is playing.
    if (!_controller.isPlaying) {
      await stop();
    }
  }
}
