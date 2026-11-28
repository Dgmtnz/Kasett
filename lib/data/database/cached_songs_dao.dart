import 'dart:async';

import 'package:sqflite/sqflite.dart';

import '../models/song.dart';
import 'app_database.dart';

enum SongChangeKind {
  liked,
  playlistMembership,
  playbackHistory,
  download,
  other,
}

/// CRUD access to the `cached_songs` table.
class CachedSongsDao {
  CachedSongsDao(this._database);

  final AppDatabase _database;
  Database get _db => _database.db;

  final StreamController<SongChangeKind> _changes =
      StreamController<SongChangeKind>.broadcast();

  /// Broadcasts mutation categories so UI providers and media browser clients
  /// can refresh automatically when songs change from any entry point.
  Stream<SongChangeKind> get changes => _changes.stream;

  void _emit(SongChangeKind kind) {
    if (!_changes.isClosed) {
      _changes.add(kind);
    }
  }

  static const _table = 'cached_songs';

  Future<void> upsert(Song song) async {
    await _db.insert(
      _table,
      song.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _emit(SongChangeKind.other);
  }

  Future<Song?> getById(String id) async {
    final rows = await _db.query(
      _table,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Song.fromMap(rows.first);
  }

  Future<List<Song>> getAll({String? orderBy, int? limit}) async {
    final rows = await _db.query(
      _table,
      orderBy: orderBy,
      limit: limit,
    );
    return rows.map(Song.fromMap).toList();
  }

  Future<List<Song>> getRecentlyPlayed({int limit = 20}) async {
    final rows = await _db.query(
      _table,
      where: 'last_played_at IS NOT NULL',
      orderBy: 'last_played_at DESC',
      limit: limit,
    );
    return rows.map(Song.fromMap).toList();
  }

  Future<List<Song>> getLiked({int? limit}) async {
    final rows = await _db.query(
      _table,
      where: 'is_liked = 1',
      orderBy: 'downloaded_at DESC',
      limit: limit,
    );
    return rows.map(Song.fromMap).toList();
  }

  Future<List<Song>> getDownloaded({int? limit}) async {
    final rows = await _db.query(
      _table,
      where: "file_path IS NOT NULL AND file_path != ''",
      orderBy: 'downloaded_at DESC',
      limit: limit,
    );
    return rows.map(Song.fromMap).toList();
  }

  Future<void> setLiked(String id, bool liked) async {
    await _db.update(
      _table,
      {'is_liked': liked ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
    _emit(SongChangeKind.liked);
  }

  Future<void> setInPlaylist(String id, bool value) async {
    await _db.update(
      _table,
      {'is_in_playlist': value ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
    _emit(SongChangeKind.playlistMembership);
  }

  Future<void> setLastPlayedNow(String id) async {
    await _db.update(
      _table,
      {'last_played_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [id],
    );
    _emit(SongChangeKind.playbackHistory);
  }

  Future<void> updateFile({
    required String id,
    required String filePath,
    required int fileSizeBytes,
    required DateTime downloadedAt,
  }) async {
    await _db.update(
      _table,
      {
        'file_path': filePath,
        'file_size_bytes': fileSizeBytes,
        'downloaded_at': downloadedAt.millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _emit(SongChangeKind.download);
  }

  Future<void> deleteById(String id) async {
    await _db.delete(_table, where: 'id = ?', whereArgs: [id]);
    _emit(SongChangeKind.other);
  }

  /// Returns songs eligible for auto-cleanup: older than [olderThan]
  /// and NOT liked / NOT in playlist. When [olderThan] is [Duration.zero]
  /// everything non-protected is returned regardless of age.
  Future<List<Song>> getEvictable({required Duration olderThan}) async {
    final cutoff = DateTime.now()
        .subtract(olderThan)
        .millisecondsSinceEpoch;
    final rows = await _db.query(
      _table,
      where:
          "is_liked = 0 AND is_in_playlist = 0 AND "
          "file_path IS NOT NULL AND file_path != '' AND "
          "(last_played_at IS NULL OR last_played_at < ?) AND "
          "(downloaded_at IS NULL OR downloaded_at < ?)",
      whereArgs: [cutoff, cutoff],
    );
    return rows.map(Song.fromMap).toList();
  }

  /// Returns every cached song (anything with a local file) regardless of
  /// protection flags. Used by the "wipe everything" destructive action.
  Future<List<Song>> getAllCached() async {
    final rows = await _db.query(
      _table,
      where: "file_path IS NOT NULL AND file_path != ''",
    );
    return rows.map(Song.fromMap).toList();
  }
}
