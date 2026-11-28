import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/cached_songs_dao.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';

class HomeData {
  const HomeData({required this.recents, required this.liked});
  final List<Song> recents;
  final List<Song> liked;

  bool get isEmpty => recents.isEmpty && liked.isEmpty;
}

final homeDataProvider = FutureProvider<HomeData>((ref) async {
  final dao = ref.watch(cachedSongsDaoProvider);
  final sub = dao.changes.listen((kind) {
    if (kind == SongChangeKind.liked ||
        kind == SongChangeKind.playbackHistory ||
        kind == SongChangeKind.download ||
        kind == SongChangeKind.other) {
      ref.invalidateSelf();
    }
  });
  ref.onDispose(sub.cancel);
  final recents = await dao.getRecentlyPlayed(limit: 20);
  final liked = await dao.getLiked(limit: 30);
  return HomeData(recents: recents, liked: liked);
});
