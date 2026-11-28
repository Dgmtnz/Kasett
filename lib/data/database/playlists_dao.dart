import 'dart:async';

import 'package:sqflite/sqflite.dart';

import '../models/playlist.dart';
import '../models/song.dart';
import 'app_database.dart';

class PlaylistChangeEvent {
  const PlaylistChangeEvent({this.playlistId, this.songId});

  final int? playlistId;
  final String? songId;
}

class PlaylistsDao {
  PlaylistsDao(this._database);

  final AppDatabase _database;
  Database get _db => _database.db;

  final StreamController<PlaylistChangeEvent> _changes =
      StreamController<PlaylistChangeEvent>.broadcast();

  /// Broadcasts playlist mutations so UI providers and media browser clients
  /// stay in sync across phone UI and Android Auto.
  Stream<PlaylistChangeEvent> get changes => _changes.stream;

  void _emit({int? playlistId, String? songId}) {
    if (!_changes.isClosed) {
      _changes.add(PlaylistChangeEvent(playlistId: playlistId, songId: songId));
    }
  }

  Future<List<Playlist>> getAll() async {
    final rows = await _db.rawQuery('''
      SELECT p.id, p.name, p.created_at,
             (SELECT COUNT(*) FROM playlist_songs ps
              WHERE ps.playlist_id = p.id) AS song_count
      FROM playlists p
      ORDER BY p.created_at DESC
    ''');
    return rows.map(Playlist.fromMap).toList();
  }

  Future<Playlist> create(String name) async {
    final createdAt = DateTime.now().millisecondsSinceEpoch;
    final id = await _db.insert('playlists', {
      'name': name,
      'created_at': createdAt,
    });
    _emit(playlistId: id);
    return Playlist(
      id: id,
      name: name,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt),
    );
  }

  Future<void> rename(int playlistId, String name) async {
    await _db.update(
      'playlists',
      {'name': name},
      where: 'id = ?',
      whereArgs: [playlistId],
    );
    _emit(playlistId: playlistId);
  }

  Future<void> delete(int playlistId) async {
    await _db.transaction((txn) async {
      final rows = await txn.query(
        'playlist_songs',
        columns: ['song_id'],
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );
      final songIds = rows.map((r) => r['song_id'] as String).toList();
      await txn.delete(
        'playlist_songs',
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );
      await txn.delete('playlists', where: 'id = ?', whereArgs: [playlistId]);
      // Recompute is_in_playlist flag for each affected song.
      for (final id in songIds) {
        final remaining = Sqflite.firstIntValue(await txn.rawQuery(
          'SELECT COUNT(*) FROM playlist_songs WHERE song_id = ?',
          [id],
        ));
        await txn.update(
          'cached_songs',
          {'is_in_playlist': (remaining ?? 0) > 0 ? 1 : 0},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
    _emit(playlistId: playlistId);
  }

  Future<List<Song>> getSongs(int playlistId) async {
    final rows = await _db.rawQuery('''
      SELECT cs.* FROM cached_songs cs
      INNER JOIN playlist_songs ps ON ps.song_id = cs.id
      WHERE ps.playlist_id = ?
      ORDER BY ps.position ASC
    ''', [playlistId]);
    return rows.map(Song.fromMap).toList();
  }

  Future<bool> containsSong(int playlistId, String songId) async {
    final rows = await _db.query(
      'playlist_songs',
      where: 'playlist_id = ? AND song_id = ?',
      whereArgs: [playlistId, songId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> addSong({
    required int playlistId,
    required Song song,
  }) async {
    await _db.transaction((txn) async {
      // Upsert song row so playlist FK is valid even for not-yet-downloaded
      // entries (add from search results).
      await txn.insert(
        'cached_songs',
        song.toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      final maxPos = Sqflite.firstIntValue(await txn.rawQuery(
        'SELECT COALESCE(MAX(position), -1) FROM playlist_songs '
        'WHERE playlist_id = ?',
        [playlistId],
      )) ?? -1;
      await txn.insert(
        'playlist_songs',
        {
          'playlist_id': playlistId,
          'song_id': song.id,
          'position': maxPos + 1,
          'added_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      await txn.update(
        'cached_songs',
        {'is_in_playlist': 1},
        where: 'id = ?',
        whereArgs: [song.id],
      );
    });
    _emit(playlistId: playlistId, songId: song.id);
  }

  Future<void> removeSong({
    required int playlistId,
    required String songId,
  }) async {
    await _db.transaction((txn) async {
      await txn.delete(
        'playlist_songs',
        where: 'playlist_id = ? AND song_id = ?',
        whereArgs: [playlistId, songId],
      );
      final remaining = Sqflite.firstIntValue(await txn.rawQuery(
        'SELECT COUNT(*) FROM playlist_songs WHERE song_id = ?',
        [songId],
      ));
      await txn.update(
        'cached_songs',
        {'is_in_playlist': (remaining ?? 0) > 0 ? 1 : 0},
        where: 'id = ?',
        whereArgs: [songId],
      );
    });
    _emit(playlistId: playlistId, songId: songId);
  }

  Future<List<int>> playlistsContaining(String songId) async {
    final rows = await _db.query(
      'playlist_songs',
      columns: ['playlist_id'],
      where: 'song_id = ?',
      whereArgs: [songId],
    );
    return rows.map((r) => r['playlist_id'] as int).toList();
  }
}
