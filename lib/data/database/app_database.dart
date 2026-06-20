import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// Opens (and migrates) the app's SQLite database.
class AppDatabase {
  AppDatabase._(this._db);

  final Database _db;
  Database get db => _db;

  static const _dbFile = 'chincharabincha.db';
  static const _schemaVersion = 2;

  static Future<AppDatabase> open() async {
    final dir = await getApplicationSupportDirectory();
    final path = p.join(dir.path, _dbFile);
    final db = await openDatabase(
      path,
      version: _schemaVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    return AppDatabase._(db);
  }

  Future<void> close() => _db.close();

  static Future<void> _onCreate(Database db, int version) async {
    await _createSchemaV1(db);
    await _createSchemaV2(db);
  }

  static Future<void> _onUpgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2) {
      await _createSchemaV2(db);
    }
  }

  static Future<void> _createSchemaV2(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS playlists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS playlist_songs (
        playlist_id INTEGER NOT NULL,
        song_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        added_at INTEGER NOT NULL,
        PRIMARY KEY (playlist_id, song_id),
        FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
        FOREIGN KEY (song_id) REFERENCES cached_songs(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_playlist_songs_playlist '
      'ON playlist_songs(playlist_id, position)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_playlist_songs_song '
      'ON playlist_songs(song_id)',
    );
  }

  static Future<void> _createSchemaV1(Database db) async {
    await db.execute('''
      CREATE TABLE cached_songs (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        thumbnail_url TEXT,
        duration_ms INTEGER,
        file_path TEXT,
        file_size_bytes INTEGER,
        downloaded_at INTEGER,
        last_played_at INTEGER,
        is_liked INTEGER NOT NULL DEFAULT 0,
        is_in_playlist INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_cached_songs_liked ON cached_songs(is_liked)',
    );
    await db.execute(
      'CREATE INDEX idx_cached_songs_playlist ON cached_songs(is_in_playlist)',
    );
    await db.execute(
      'CREATE INDEX idx_cached_songs_downloaded_at '
      'ON cached_songs(downloaded_at)',
    );
    await db.execute(
      'CREATE INDEX idx_cached_songs_last_played '
      'ON cached_songs(last_played_at)',
    );
  }
}
