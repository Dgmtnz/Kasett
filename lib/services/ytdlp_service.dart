import 'dart:async';

import 'package:flutter/services.dart';

import '../core/utils/logger.dart';
import '../data/models/song.dart';

/// Snapshot of metadata returned by yt-dlp for a resolved audio stream.
class ResolvedAudio {
  const ResolvedAudio({
    required this.videoId,
    required this.url,
    required this.ext,
    this.title,
    this.artist,
    this.thumbnail,
    this.durationMs,
    this.fileSizeBytes,
    this.bitrateKbps,
  });

  final String videoId;
  final String url;
  final String ext;
  final String? title;
  final String? artist;
  final String? thumbnail;
  final int? durationMs;
  final int? fileSizeBytes;
  final int? bitrateKbps;
}

/// Progress update from a running yt-dlp download.
class YtDlpProgress {
  const YtDlpProgress({
    required this.id,
    this.progress,
    this.etaSeconds,
  });

  final String id;

  /// 0..1 if known, otherwise null (indeterminate).
  final double? progress;
  final int? etaSeconds;
}

/// Flutter wrapper around the Android native yt-dlp bridge.
/// All methods are no-op/throw on non-Android platforms for now.
class YtDlpService {
  YtDlpService();

  static const _methodChannel =
      MethodChannel('chinchararabincha/ytdlp');
  static const _progressChannel =
      EventChannel('chinchararabincha/ytdlp_progress');

  Stream<Map<String, Object?>>? _progressBroadcast;

  Stream<YtDlpProgress> _progressStream() {
    final broadcast = _progressBroadcast ??= _progressChannel
        .receiveBroadcastStream()
        .map((event) => (event as Map).cast<String, Object?>())
        .asBroadcastStream();
    return broadcast.map((map) {
      return YtDlpProgress(
        id: map['id'] as String,
        progress: (map['progress'] as num?)?.toDouble(),
        etaSeconds: (map['etaSeconds'] as num?)?.toInt(),
      );
    });
  }

  /// Kicks off yt-dlp binary extraction if not done yet. Safe to call many
  /// times; returns the current yt-dlp version string.
  Future<String> init() async {
    final res = await _methodChannel.invokeMethod<Map<Object?, Object?>>('init');
    final version = (res?['version'] as String?) ?? 'unknown';
    appLogger.i('yt-dlp initialised (version=$version)');
    return version;
  }

  Future<String> version() async {
    final res =
        await _methodChannel.invokeMethod<Map<Object?, Object?>>('version');
    return (res?['version'] as String?) ?? 'unknown';
  }

  /// Forces yt-dlp to download its latest Python source. Returns the new
  /// version string once done.
  Future<String> updateYtDlp() async {
    appLogger.i('yt-dlp update requested');
    final res =
        await _methodChannel.invokeMethod<Map<Object?, Object?>>('update');
    final version = (res?['version'] as String?) ?? 'unknown';
    appLogger.i('yt-dlp updated to $version');
    return version;
  }

  /// Hard restart of the yt-dlp runtime: re-initialises the native engine and
  /// pulls the latest yt-dlp source. Used as the recovery action when playback
  /// or download fails, because a stale yt-dlp is the most common cause and an
  /// update typically fixes it without relaunching the app. Returns the
  /// resulting version string.
  Future<String> restart() async {
    appLogger.i('yt-dlp restart requested');
    final res =
        await _methodChannel.invokeMethod<Map<Object?, Object?>>('restart');
    final version = (res?['version'] as String?) ?? 'unknown';
    appLogger.i('yt-dlp restarted (version=$version)');
    return version;
  }

  /// Searches YouTube via `ytsearchN:query`.
  Future<List<Song>> search(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return const [];
    final raw = await _methodChannel.invokeMethod<List<Object?>>(
      'search',
      {'query': query, 'limit': limit},
    );
    return _mapSongList(raw);
  }

  /// Fetches the YouTube Mix (autoplay / radio queue) seeded by [videoId].
  /// Same format as [search]: a list of [Song] stubs with only id/title/
  /// artist/thumbnail/duration populated.
  Future<List<Song>> fetchMix(String videoId, {int limit = 25}) async {
    if (videoId.isEmpty) return const [];
    appLogger.i('YtDlpService.fetchMix($videoId, limit=$limit) → channel');
    final sw = Stopwatch()..start();
    final raw = await _methodChannel.invokeMethod<List<Object?>>(
      'fetchMix',
      {'videoId': videoId, 'limit': limit},
    );
    sw.stop();
    final mapped = _mapSongList(raw);
    appLogger.i(
      'YtDlpService.fetchMix($videoId) done in ${sw.elapsedMilliseconds}ms '
      '(raw=${raw?.length ?? 0} mapped=${mapped.length})',
    );
    return mapped;
  }

  List<Song> _mapSongList(List<Object?>? raw) {
    if (raw == null) return const [];
    return raw.map((item) {
      final map = (item as Map).cast<String, Object?>();
      return Song(
        id: map['id'] as String,
        title: (map['title'] as String?) ?? '',
        artist: (map['artist'] as String?) ?? '',
        thumbnailUrl: map['thumbnail'] as String?,
        durationMs: (map['durationMs'] as num?)?.toInt(),
      );
    }).toList();
  }

  /// Returns metadata + direct stream URL of the best audio-only format.
  Future<ResolvedAudio> resolveAudio(String videoId) async {
    final map = await _methodChannel
        .invokeMethod<Map<Object?, Object?>>('resolveAudio', {
      'videoId': videoId,
    });
    if (map == null) {
      throw StateError('yt-dlp returned no data for $videoId');
    }
    final typed = map.cast<String, Object?>();
    return ResolvedAudio(
      videoId: (typed['id'] as String?) ?? videoId,
      url: (typed['url'] as String?) ?? '',
      ext: (typed['ext'] as String?) ?? 'm4a',
      title: typed['title'] as String?,
      artist: typed['artist'] as String?,
      thumbnail: typed['thumbnail'] as String?,
      durationMs: (typed['durationMs'] as num?)?.toInt(),
      fileSizeBytes: (typed['filesize'] as num?)?.toInt(),
      bitrateKbps: (typed['bitrateKbps'] as num?)?.toInt(),
    );
  }

  /// Downloads the best-audio format to [outputPath]. [onProgress] is called
  /// with 0..1 values when known (or with null for indeterminate).
  /// Returns the final file path and size.
  Future<YtDlpDownloadResult> downloadAudio({
    required String videoId,
    required String outputPath,
    String? id,
    void Function(YtDlpProgress progress)? onProgress,
  }) async {
    final downloadId = id ?? '$videoId-${DateTime.now().millisecondsSinceEpoch}';
    StreamSubscription<YtDlpProgress>? sub;
    if (onProgress != null) {
      sub = _progressStream().listen((p) {
        if (p.id != downloadId) return;
        onProgress(p);
      });
    }
    try {
      final map = await _methodChannel
          .invokeMethod<Map<Object?, Object?>>('downloadAudio', {
        'id': downloadId,
        'videoId': videoId,
        'outputPath': outputPath,
      });
      if (map == null) {
        throw StateError('yt-dlp downloadAudio returned null for $videoId');
      }
      final typed = map.cast<String, Object?>();
      return YtDlpDownloadResult(
        id: (typed['id'] as String?) ?? videoId,
        filePath: (typed['filePath'] as String?) ?? outputPath,
        fileSizeBytes: (typed['fileSizeBytes'] as num?)?.toInt() ?? 0,
      );
    } finally {
      await sub?.cancel();
    }
  }

  Future<void> cancelDownload(String id) async {
    await _methodChannel.invokeMethod('cancelDownload', {'id': id});
  }
}

class YtDlpDownloadResult {
  const YtDlpDownloadResult({
    required this.id,
    required this.filePath,
    required this.fileSizeBytes,
  });

  final String id;
  final String filePath;
  final int fileSizeBytes;
}
