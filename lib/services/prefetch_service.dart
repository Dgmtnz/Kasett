import 'dart:async';

import '../core/utils/logger.dart';
import '../data/models/song.dart';
import 'download_service.dart';

/// Background downloader that keeps the next N songs of the queue ready.
/// All operations are cancellable by calling [cancelAll].
class PrefetchService {
  PrefetchService({required this.downloadService, this.windowSize = 3});

  final DownloadService downloadService;
  final int windowSize;

  final Set<String> _inProgress = {};
  int _runId = 0;
  Future<void> _chain = Future.value();

  /// Starts prefetching the next [windowSize] songs after [currentIndex].
  /// Downloads are chained (sequential) to avoid hammering YouTube with
  /// parallel requests — that's what triggers the antibot wall.
  /// Any previous prefetches are implicitly superseded (by checking runId
  /// inside the loop).
  void prefetchFromQueue(List<Song> queue, int currentIndex) {
    final myRun = ++_runId;
    final upcoming = <Song>[];
    for (var i = 1; i <= windowSize; i++) {
      final idx = currentIndex + i;
      if (idx >= 0 && idx < queue.length) {
        upcoming.add(queue[idx]);
      }
    }

    for (final song in upcoming) {
      if (song.isDownloaded) continue;
      if (_inProgress.contains(song.id)) continue;
      _inProgress.add(song.id);
      _chain = _chain.then((_) => _runOne(song, myRun));
    }
  }

  Future<void> _runOne(Song song, int runId) async {
    if (runId != _runId) {
      _inProgress.remove(song.id);
      return;
    }
    try {
      await downloadService.downloadSong(song);
      appLogger.d('Prefetched ${song.id}');
    } catch (e) {
      appLogger.w('Prefetch failed for ${song.id}: $e');
    } finally {
      _inProgress.remove(song.id);
    }
  }

  void cancelAll() {
    _runId++;
    _inProgress.clear();
  }
}
