import 'dart:async';

import 'package:chincharabincha/data/database/cached_songs_dao.dart';
import 'package:chincharabincha/data/database/playlists_dao.dart';
import 'package:chincharabincha/data/models/playlist.dart';
import 'package:chincharabincha/data/models/song.dart';
import 'package:chincharabincha/services/download_service.dart';
import 'package:chincharabincha/services/prefetch_service.dart';
import 'package:just_audio/just_audio.dart';

Song makeSong(
  String id, {
  String? title,
  String? artist,
  String? thumbnailUrl,
  int? durationMs = 180000,
  String? filePath,
  int? fileSizeBytes,
  DateTime? downloadedAt,
  DateTime? lastPlayedAt,
  bool isLiked = false,
  bool isInPlaylist = false,
}) {
  return Song(
    id: id,
    title: title ?? 'Song $id',
    artist: artist ?? 'Artist $id',
    thumbnailUrl: thumbnailUrl ?? 'https://img.example.com/$id.jpg',
    durationMs: durationMs,
    filePath: filePath ?? '/tmp/$id.m4a',
    fileSizeBytes: fileSizeBytes ?? 3 * 1024 * 1024,
    downloadedAt: downloadedAt ?? DateTime(2026, 1, 1),
    lastPlayedAt: lastPlayedAt,
    isLiked: isLiked,
    isInPlaylist: isInPlaylist,
  );
}

/// Fake [AudioPlayer] that mirrors just_audio's Android behavior: [play]
/// returns a Future that stays pending until [pause], [stop], or track
/// completion.
class FakeAudioPlayer implements AudioPlayer {
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<PlayerState> _stateController =
      StreamController<PlayerState>.broadcast();

  bool _playing = false;
  double _speed = 1.0;
  Duration _position = Duration.zero;
  Completer<void>? _playCompleter;

  int setAudioSourceCount = 0;
  int playCount = 0;
  int pauseCount = 0;
  int stopCount = 0;
  final List<Duration> seekHistory = [];

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;

  @override
  bool get playing => _playing;

  @override
  double get speed => _speed;

  @override
  Duration get position => _position;

  void _completePendingPlay() {
    final c = _playCompleter;
    _playCompleter = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource audioSource, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    setAudioSourceCount++;
    _completePendingPlay();
    _playing = false;
    _position = initialPosition ?? Duration.zero;
    return const Duration(minutes: 3);
  }

  @override
  Future<void> play() {
    playCount++;
    _playing = true;
    _completePendingPlay();
    _playCompleter = Completer<void>();
    _stateController.add(PlayerState(true, ProcessingState.ready));
    return _playCompleter!.future;
  }

  @override
  Future<void> pause() async {
    pauseCount++;
    _playing = false;
    _completePendingPlay();
    _stateController.add(PlayerState(false, ProcessingState.ready));
  }

  @override
  Future<void> stop() async {
    stopCount++;
    _playing = false;
    _position = Duration.zero;
    _completePendingPlay();
    _stateController.add(PlayerState(false, ProcessingState.idle));
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    final target = position ?? Duration.zero;
    _position = target;
    seekHistory.add(target);
    _positionController.add(target);
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
  }

  void emitPosition(Duration pos) {
    _position = pos;
    _positionController.add(pos);
  }

  void emitDuration(Duration? dur) {
    _durationController.add(dur);
  }

  void completeTrack() {
    _playing = false;
    _completePendingPlay();
    _stateController.add(PlayerState(false, ProcessingState.completed));
  }

  @override
  Future<void> dispose() async {
    _completePendingPlay();
    await _positionController.close();
    await _durationController.close();
    await _stateController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeCachedSongsDao implements CachedSongsDao {
  FakeCachedSongsDao([Iterable<Song> initial = const []]) {
    for (final s in initial) {
      _songs[s.id] = s;
    }
  }

  final Map<String, Song> _songs = {};
  final StreamController<SongChangeKind> _changes =
      StreamController<SongChangeKind>.broadcast();

  @override
  Stream<SongChangeKind> get changes => _changes.stream;

  void _emit(SongChangeKind kind) {
    if (!_changes.isClosed) _changes.add(kind);
  }

  void seed(Song song) {
    _songs[song.id] = song;
  }

  @override
  Future<void> upsert(Song song) async {
    _songs[song.id] = song;
    _emit(SongChangeKind.other);
  }

  @override
  Future<Song?> getById(String id) async => _songs[id];

  @override
  Future<List<Song>> getAll({String? orderBy, int? limit}) async {
    final list = _songs.values.toList();
    if (limit != null && list.length > limit) {
      return list.sublist(0, limit);
    }
    return list;
  }

  @override
  Future<List<Song>> getRecentlyPlayed({int limit = 20}) async {
    final list = _songs.values.where((s) => s.lastPlayedAt != null).toList()
      ..sort((a, b) => b.lastPlayedAt!.compareTo(a.lastPlayedAt!));
    if (list.length > limit) return list.sublist(0, limit);
    return list;
  }

  @override
  Future<List<Song>> getLiked({int? limit}) async {
    final list = _songs.values.where((s) => s.isLiked).toList();
    if (limit != null && list.length > limit) return list.sublist(0, limit);
    return list;
  }

  @override
  Future<List<Song>> getDownloaded({int? limit}) async {
    final list = _songs.values.where((s) => s.isDownloaded).toList();
    if (limit != null && list.length > limit) return list.sublist(0, limit);
    return list;
  }

  @override
  Future<void> setLiked(String id, bool liked) async {
    final cur = _songs[id];
    if (cur != null) {
      _songs[id] = cur.copyWith(isLiked: liked);
    }
    _emit(SongChangeKind.liked);
  }

  @override
  Future<void> setInPlaylist(String id, bool value) async {
    final cur = _songs[id];
    if (cur != null) {
      _songs[id] = cur.copyWith(isInPlaylist: value);
    }
    _emit(SongChangeKind.playlistMembership);
  }

  @override
  Future<void> setLastPlayedNow(String id) async {
    final cur = _songs[id];
    if (cur != null) {
      _songs[id] = cur.copyWith(lastPlayedAt: DateTime.now());
    }
    _emit(SongChangeKind.playbackHistory);
  }

  @override
  Future<void> updateFile({
    required String id,
    required String filePath,
    required int fileSizeBytes,
    required DateTime downloadedAt,
  }) async {
    final cur = _songs[id];
    if (cur != null) {
      _songs[id] = cur.copyWith(
        filePath: filePath,
        fileSizeBytes: fileSizeBytes,
        downloadedAt: downloadedAt,
      );
    }
    _emit(SongChangeKind.download);
  }

  @override
  Future<void> deleteById(String id) async {
    _songs.remove(id);
    _emit(SongChangeKind.other);
  }

  @override
  Future<List<Song>> getEvictable({required Duration olderThan}) async => [];

  @override
  Future<List<Song>> getAllCached() => getDownloaded();

  Future<void> close() => _changes.close();
}

class FakePlaylistsDao implements PlaylistsDao {
  FakePlaylistsDao(this._songsDao);

  final FakeCachedSongsDao _songsDao;
  final List<Playlist> _playlists = [];
  final Map<int, List<String>> _members = {};
  int _nextId = 1;

  final StreamController<PlaylistChangeEvent> _changes =
      StreamController<PlaylistChangeEvent>.broadcast();

  @override
  Stream<PlaylistChangeEvent> get changes => _changes.stream;

  void _emit({int? playlistId, String? songId}) {
    if (!_changes.isClosed) {
      _changes.add(PlaylistChangeEvent(playlistId: playlistId, songId: songId));
    }
  }

  @override
  Future<List<Playlist>> getAll() async {
    final list = _playlists
        .map((p) => p.copyWith(songCount: (_members[p.id] ?? const []).length))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  @override
  Future<Playlist> create(String name) async {
    final id = _nextId++;
    final playlist = Playlist(
      id: id,
      name: name,
      createdAt: DateTime(2026, 1, 1).add(Duration(seconds: id)),
    );
    _playlists.add(playlist);
    _members[id] = [];
    _emit(playlistId: id);
    return playlist;
  }

  @override
  Future<void> rename(int playlistId, String name) async {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx >= 0) {
      _playlists[idx] = _playlists[idx].copyWith(name: name);
    }
    _emit(playlistId: playlistId);
  }

  @override
  Future<void> delete(int playlistId) async {
    final affected = List<String>.from(_members.remove(playlistId) ?? const []);
    _playlists.removeWhere((p) => p.id == playlistId);
    for (final songId in affected) {
      final stillInAny = _members.values.any((ids) => ids.contains(songId));
      final existing = await _songsDao.getById(songId);
      if (existing != null) {
        _songsDao.seed(existing.copyWith(isInPlaylist: stillInAny));
      }
    }
    _emit(playlistId: playlistId);
  }

  @override
  Future<List<Song>> getSongs(int playlistId) async {
    final ids = _members[playlistId] ?? const [];
    final out = <Song>[];
    for (final id in ids) {
      final s = await _songsDao.getById(id);
      if (s != null) out.add(s);
    }
    return out;
  }

  @override
  Future<bool> containsSong(int playlistId, String songId) async =>
      (_members[playlistId] ?? const []).contains(songId);

  @override
  Future<void> addSong({required int playlistId, required Song song}) async {
    final existing = await _songsDao.getById(song.id);
    if (existing == null) {
      _songsDao.seed(song.copyWith(isInPlaylist: true));
    } else {
      _songsDao.seed(existing.copyWith(isInPlaylist: true));
    }
    final list = _members.putIfAbsent(playlistId, () => []);
    if (!list.contains(song.id)) {
      list.add(song.id);
    }
    _emit(playlistId: playlistId, songId: song.id);
  }

  @override
  Future<void> removeSong({
    required int playlistId,
    required String songId,
  }) async {
    _members[playlistId]?.remove(songId);
    final stillInAny = _members.values.any((ids) => ids.contains(songId));
    final existing = await _songsDao.getById(songId);
    if (existing != null) {
      _songsDao.seed(existing.copyWith(isInPlaylist: stillInAny));
    }
    _emit(playlistId: playlistId, songId: songId);
  }

  @override
  Future<List<int>> playlistsContaining(String songId) async {
    return _members.entries
        .where((e) => e.value.contains(songId))
        .map((e) => e.key)
        .toList();
  }

  Future<void> close() => _changes.close();
}

typedef DownloadBehavior = Future<DownloadResult> Function(
  Song song, {
  void Function(int received, int? total)? onProgress,
  void Function(int? total)? onResolved,
});

class FakeDownloadService implements DownloadService {
  FakeDownloadService({this.onDownload});

  DownloadBehavior? onDownload;
  final List<String> downloadedIds = [];

  @override
  Future<DownloadResult> downloadSong(
    Song song, {
    void Function(int received, int? total)? onProgress,
    void Function(int? total)? onResolved,
  }) async {
    downloadedIds.add(song.id);
    if (onDownload != null) {
      return onDownload!(song, onProgress: onProgress, onResolved: onResolved);
    }
    onResolved?.call(1000);
    onProgress?.call(1000, 1000);
    return DownloadResult(
      filePath: song.filePath ?? '/tmp/${song.id}.m4a',
      fileSizeBytes: 1000,
    );
  }
}

class FakePrefetchService implements PrefetchService {
  FakePrefetchService(this.downloadService);

  @override
  final DownloadService downloadService;

  @override
  int get windowSize => 3;

  int cancelAllCount = 0;
  final List<(List<Song>, int)> prefetchCalls = [];

  @override
  void cancelAll() {
    cancelAllCount++;
  }

  @override
  void prefetchFromQueue(List<Song> queue, int currentIndex) {
    prefetchCalls.add((List<Song>.from(queue), currentIndex));
  }
}
