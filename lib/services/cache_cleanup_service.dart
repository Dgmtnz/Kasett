import 'dart:io';

import '../core/utils/logger.dart';
import '../data/database/cached_songs_dao.dart';
import '../data/models/song.dart';

/// Result of a cleanup run.
class CleanupStats {
  const CleanupStats({required this.removedCount, required this.freedBytes});
  final int removedCount;
  final int freedBytes;
}

/// Removes cached audio files that are older than the retention window,
/// unless the song is marked as liked or part of a playlist.
class CacheCleanupService {
  CacheCleanupService(this._dao);

  final CachedSongsDao _dao;

  static const Duration defaultRetention = Duration(days: 7);

  /// Runs the auto-cleanup policy. With [retention] == Duration.zero this
  /// removes everything that is not protected (liked/playlist), ignoring age.
  /// [excludeIds] is skipped so e.g. the currently playing song isn't nuked.
  Future<CleanupStats> runCleanup({
    Duration retention = defaultRetention,
    Set<String> excludeIds = const {},
  }) async {
    final candidates = await _dao.getEvictable(olderThan: retention);
    return _deleteAll(
      candidates.where((s) => !excludeIds.contains(s.id)).toList(),
      context: 'runCleanup',
    );
  }

  /// Destructive: removes every cached song file and DB row regardless of
  /// like/playlist state. [excludeIds] still lets us keep the currently
  /// playing track so it doesn't cut out mid-song.
  Future<CleanupStats> wipeAll({Set<String> excludeIds = const {}}) async {
    final all = await _dao.getAllCached();
    return _deleteAll(
      all.where((s) => !excludeIds.contains(s.id)).toList(),
      context: 'wipeAll',
    );
  }

  Future<CleanupStats> _deleteAll(List<Song> songs,
      {required String context}) async {
    int removed = 0;
    int freed = 0;
    for (final song in songs) {
      try {
        if (song.filePath != null && song.filePath!.isNotEmpty) {
          final file = File(song.filePath!);
          if (await file.exists()) {
            final size = await file.length();
            await file.delete();
            freed += size;
          }
        }
        await _dao.deleteById(song.id);
        removed++;
      } catch (e, st) {
        appLogger.w(
          'Could not evict song ${song.id}: $e',
          error: e,
          stackTrace: st,
        );
      }
    }
    if (removed > 0) {
      appLogger.i('$context removed $removed song(s), freed $freed bytes.');
    }
    return CleanupStats(removedCount: removed, freedBytes: freed);
  }
}
