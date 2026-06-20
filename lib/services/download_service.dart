import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/utils/logger.dart';
import '../data/database/cached_songs_dao.dart';
import '../data/models/song.dart';
import 'ytdlp_service.dart';

class DownloadResult {
  DownloadResult({required this.filePath, required this.fileSizeBytes});
  final String filePath;
  final int fileSizeBytes;
}

/// Downloads the best audio-only stream for a video into local storage
/// using the bundled yt-dlp. Also upserts the row in the cache DB so
/// subsequent plays can use the local file.
class DownloadService {
  DownloadService({
    required YtDlpService ytDlpService,
    required CachedSongsDao cachedSongsDao,
  })  : _ytdlp = ytDlpService,
        _dao = cachedSongsDao;

  final YtDlpService _ytdlp;
  final CachedSongsDao _dao;

  static const _songsSubdir = 'songs';

  Directory? _cachedSongsDir;

  Future<Directory> _songsDir() async {
    if (_cachedSongsDir != null) return _cachedSongsDir!;
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, _songsSubdir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedSongsDir = dir;
    return dir;
  }

  /// Downloads the audio for [song]. If the file already exists in cache,
  /// simply returns its path. Progress is reported to [onProgress]; when the
  /// metadata has been resolved we emit [onResolved] once.
  ///
  /// Because yt-dlp downloads in a single call, the `received` callback value
  /// is a rough byte count extrapolated from the percent progress times the
  /// expected file size (when known), or just the final file size at the
  /// end (when the total was unknown up-front).
  Future<DownloadResult> downloadSong(
    Song song, {
    void Function(int received, int? total)? onProgress,
    void Function(int? total)? onResolved,
  }) async {
    final existing = await _dao.getById(song.id);
    if (existing != null && existing.filePath != null) {
      final file = File(existing.filePath!);
      if (await file.exists()) {
        final len = existing.fileSizeBytes ?? await file.length();
        onResolved?.call(len);
        onProgress?.call(len, len);
        return DownloadResult(filePath: file.path, fileSizeBytes: len);
      }
    }

    // Insert/refresh base metadata BEFORE downloading so the row exists
    // if something fails mid-download.
    await _dao.upsert(song);

    appLogger.i('Resolving audio for ${song.id} ("${song.title}")');
    final resolved = await _ytdlp.resolveAudio(song.id);
    final total = resolved.fileSizeBytes;
    final ext = _normaliseExt(resolved.ext);
    appLogger.i(
      'yt-dlp resolved ${song.id}: ${resolved.bitrateKbps ?? '?'}kbps '
      '$ext, ${total ?? 'unknown'} bytes',
    );
    onResolved?.call(total);

    final dir = await _songsDir();
    final outFile = File(p.join(dir.path, '${song.id}.$ext'));
    if (await outFile.exists()) {
      try {
        await outFile.delete();
      } catch (_) {}
    }

    try {
      await _ytdlp.downloadAudio(
        videoId: song.id,
        outputPath: outFile.path,
        onProgress: (prog) {
          final pct = prog.progress;
          if (pct == null) {
            onProgress?.call(0, total);
            return;
          }
          final received =
              total != null ? (pct.clamp(0.0, 1.0) * total).round() : 0;
          onProgress?.call(received, total);
        },
      );
    } catch (e, st) {
      appLogger.e('yt-dlp download failed for ${song.id}',
          error: e, stackTrace: st);
      if (await outFile.exists()) {
        try {
          await outFile.delete();
        } catch (_) {}
      }
      rethrow;
    }

    final size = await outFile.length();
    appLogger.i('Download complete for ${song.id}: $size bytes at ${outFile.path}');
    await _dao.updateFile(
      id: song.id,
      filePath: outFile.path,
      fileSizeBytes: size,
      downloadedAt: DateTime.now(),
    );

    onProgress?.call(size, size);
    return DownloadResult(filePath: outFile.path, fileSizeBytes: size);
  }

  String _normaliseExt(String raw) {
    final c = raw.toLowerCase();
    if (c == 'm4a' || c == 'mp4') return 'm4a';
    if (c == 'webm' || c == 'opus') return 'webm';
    if (c.isEmpty) return 'm4a';
    return c;
  }
}
