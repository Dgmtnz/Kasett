import '../core/utils/logger.dart';
import '../data/models/song.dart';
import 'ytdlp_service.dart';

/// Thin wrapper on top of [YtDlpService] that exposes the higher-level
/// helpers the app cares about (search + best-audio resolve). The actual
/// YouTube extraction is delegated to the bundled yt-dlp runtime.
class YoutubeService {
  YoutubeService(this._ytdlp);

  final YtDlpService _ytdlp;

  Future<List<Song>> search(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return const [];
    try {
      return await _ytdlp.search(query, limit: limit);
    } catch (e, st) {
      appLogger.e('YoutubeService.search failed', error: e, stackTrace: st);
      rethrow;
    }
  }

  Future<ResolvedAudio> getBestAudioStream(String videoId) async {
    try {
      return await _ytdlp.resolveAudio(videoId);
    } catch (e, st) {
      appLogger.e(
        'YoutubeService.getBestAudioStream($videoId) failed',
        error: e,
        stackTrace: st,
      );
      rethrow;
    }
  }

  /// Returns the "autoplay" queue for [videoId] — the YouTube Mix that the
  /// main YouTube/YouTube Music apps use as their recommendation feed.
  Future<List<Song>> fetchRelated(String videoId, {int limit = 25}) async {
    try {
      final result = await _ytdlp.fetchMix(videoId, limit: limit);
      appLogger.i(
        'YoutubeService.fetchRelated($videoId) returned ${result.length} items',
      );
      return result;
    } catch (e, st) {
      // Mix extraction can fail for many reasons (private video, age-gated
      // seed, transient rate limit). The caller degrades gracefully to a
      // one-song queue, but we log loudly so we can diagnose if it persists.
      appLogger.w(
        'YoutubeService.fetchRelated($videoId) failed',
        error: e,
        stackTrace: st,
      );
      return const [];
    }
  }
}
