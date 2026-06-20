import 'dart:async';

import 'package:audio_service/audio_service.dart';

import '../core/utils/logger.dart';
import '../data/database/cached_songs_dao.dart';
import '../data/database/playlists_dao.dart';
import '../data/models/song.dart';
import 'audio_player_controller.dart';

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
/// └─ cat_playlists   (Listas)            — user playlists
///    └─ playlist_<id> (<playlist name>)  — songs in that playlist
/// ```
///
/// Playable leaves are identified by a `song_<videoId>` media id. When Auto
/// invokes [playFromMediaId] the handler recreates the surrounding list as
/// the playback queue (e.g. liked songs, or the full playlist) so the
/// "next" button on the car stereo keeps working.
class CrAudioHandler extends BaseAudioHandler with SeekHandler {
  CrAudioHandler({
    required AudioPlayerController controller,
    required CachedSongsDao cachedSongsDao,
    required PlaylistsDao playlistsDao,
  })  : _controller = controller,
        _dao = cachedSongsDao,
        _playlists = playlistsDao {
    _controller.addListener(_syncFromController);
    _syncFromController();
  }

  final AudioPlayerController _controller;
  final CachedSongsDao _dao;
  final PlaylistsDao _playlists;

  // Browseable media ids.
  static const String rootId = 'root';
  static const String _catRecent = 'cat_recent';
  static const String _catLiked = 'cat_liked';
  static const String _catDownloaded = 'cat_downloaded';
  static const String _catPlaylists = 'cat_playlists';
  static const String _songPrefix = 'song_';
  static const String _playlistPrefix = 'playlist_';

  /// Strips the `song_` prefix used in media ids to recover the YT video id.
  static String? songIdFromMediaId(String mediaId) {
    if (!mediaId.startsWith(_songPrefix)) return null;
    return mediaId.substring(_songPrefix.length);
  }

  void _syncFromController() {
    final snap = _controller.snapshot;

    // Publish playback state.
    final isPlaying = snap.state == CrPlaybackState.playing;
    playbackState.add(playbackState.value.copyWith(
      controls: <MediaControl>[
        MediaControl.skipToPrevious,
        if (isPlaying) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.skipToQueueItem,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: _mapProcessing(snap.state),
      playing: isPlaying,
      updatePosition: snap.position,
      bufferedPosition: snap.duration ?? snap.position,
      speed: _controller.speed,
      queueIndex: snap.queueIndex < 0 ? null : snap.queueIndex,
      errorMessage: snap.state == CrPlaybackState.error ? snap.errorMessage : null,
    ));

    // Publish current mediaItem (with duration so progress bars work).
    if (snap.current != null) {
      mediaItem.add(_songToMediaItem(
        snap.current!,
        duration: snap.duration,
      ));
    } else {
      mediaItem.add(null);
    }

    // Publish queue.
    queue.add(snap.queue.map(_songToMediaItem).toList(growable: false));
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

  MediaItem _songToMediaItem(Song s, {Duration? duration}) {
    Uri? art;
    final url = s.thumbnailUrl;
    if (url != null && url.isNotEmpty) {
      art = Uri.tryParse(url);
    }
    return MediaItem(
      id: '$_songPrefix${s.id}',
      title: s.title,
      artist: s.artist,
      album: 'Kasett',
      duration: duration ??
          (s.durationMs != null ? Duration(milliseconds: s.durationMs!) : null),
      artUri: art,
      playable: true,
      extras: {'videoId': s.id},
    );
  }

  // ──────────────────────────────── Transport ───────────────────────────────

  @override
  Future<void> play() => _controller.resume();

  @override
  Future<void> pause() => _controller.pause();

  @override
  Future<void> seek(Duration position) => _controller.seek(position);

  @override
  Future<void> skipToNext() => _controller.next();

  @override
  Future<void> skipToPrevious() => _controller.previous();

  @override
  Future<void> skipToQueueItem(int index) =>
      _controller.playFromQueueIndex(index);

  @override
  Future<void> stop() async {
    await _controller.stop();
    await super.stop();
  }

  @override
  Future<void> setSpeed(double speed) => _controller.setSpeed(speed);

  // ──────────────────────────────── Browsing ───────────────────────────────

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    try {
      // The "recent" root is what Android Auto requests when the user picks
      // ChinchaRabincha from the most-recently-used apps shelf. AA expects
      // *playable* items here (not folders) so it can resume immediately.
      if (parentMediaId == AudioService.recentRootId) {
        final songs = await _dao.getRecentlyPlayed(limit: 50);
        if (songs.isEmpty) {
          // Fallback so AA still sees something playable on a brand-new
          // install (otherwise the app may be hidden as "empty").
          final downloaded = await _dao.getDownloaded(limit: 20);
          return downloaded.map(_songToMediaItem).toList(growable: false);
        }
        return songs.map(_songToMediaItem).toList(growable: false);
      }
      if (parentMediaId == AudioService.browsableRootId ||
          parentMediaId == rootId) {
        return _rootChildren();
      }
      if (parentMediaId == _catRecent) {
        final songs = await _dao.getRecentlyPlayed(limit: 50);
        return songs.map(_songToMediaItem).toList(growable: false);
      }
      if (parentMediaId == _catLiked) {
        final songs = await _dao.getLiked();
        return songs.map(_songToMediaItem).toList(growable: false);
      }
      if (parentMediaId == _catDownloaded) {
        final songs = await _dao.getDownloaded();
        return songs.map(_songToMediaItem).toList(growable: false);
      }
      if (parentMediaId == _catPlaylists) {
        final playlists = await _playlists.getAll();
        return playlists
            .map((p) => MediaItem(
                  id: '$_playlistPrefix${p.id}',
                  title: p.name,
                  album: '${p.songCount} canciones',
                  playable: false,
                ))
            .toList(growable: false);
      }
      if (parentMediaId.startsWith(_playlistPrefix)) {
        final raw = parentMediaId.substring(_playlistPrefix.length);
        final id = int.tryParse(raw);
        if (id == null) return <MediaItem>[];
        final songs = await _playlists.getSongs(id);
        return songs.map(_songToMediaItem).toList(growable: false);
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

  List<MediaItem> _rootChildren() => <MediaItem>[
        MediaItem(id: _catRecent, title: 'Recientes', playable: false),
        MediaItem(id: _catLiked, title: 'Favoritos', playable: false),
        MediaItem(id: _catDownloaded, title: 'Descargadas', playable: false),
        MediaItem(id: _catPlaylists, title: 'Listas', playable: false),
      ];

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    if (!mediaId.startsWith(_songPrefix)) return null;
    final songId = mediaId.substring(_songPrefix.length);
    final s = await _dao.getById(songId);
    return s == null ? null : _songToMediaItem(s);
  }

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    if (!mediaId.startsWith(_songPrefix)) return;
    final songId = mediaId.substring(_songPrefix.length);

    // If the caller provided a parent context (which category or playlist the
    // item was tapped from), we rebuild that list as the queue so the car's
    // "next/previous" buttons keep working within the same context.
    List<Song>? context;
    final parent = extras == null ? null : extras['parentMediaId'] as String?;
    if (parent != null) {
      try {
        if (parent == _catRecent) {
          context = await _dao.getRecentlyPlayed(limit: 50);
        } else if (parent == _catLiked) {
          context = await _dao.getLiked();
        } else if (parent == _catDownloaded) {
          context = await _dao.getDownloaded();
        } else if (parent.startsWith(_playlistPrefix)) {
          final pid = int.tryParse(parent.substring(_playlistPrefix.length));
          if (pid != null) {
            context = await _playlists.getSongs(pid);
          }
        }
      } catch (e, st) {
        appLogger.w('playFromMediaId context lookup failed',
            error: e, stackTrace: st);
      }
    }

    List<Song> queueList;
    int startIndex;
    if (context != null && context.isNotEmpty) {
      final idx = context.indexWhere((s) => s.id == songId);
      if (idx >= 0) {
        queueList = context;
        startIndex = idx;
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
    await _controller.playQueue(queueList, startIndex: startIndex);
  }

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    if (query.trim().isEmpty) return;
    // Android Auto voice search: match against the local cache only (online
    // YouTube search would be too slow/rate-limited here).
    final all = await _dao.getAll();
    final lower = query.toLowerCase();
    final matches = all.where((s) =>
        s.title.toLowerCase().contains(lower) ||
        s.artist.toLowerCase().contains(lower)).toList();
    if (matches.isEmpty) return;
    await _controller.playQueue(matches, startIndex: 0);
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
