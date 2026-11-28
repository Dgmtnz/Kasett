import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/playlist.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';

final playlistsProvider = FutureProvider<List<Playlist>>((ref) {
  final dao = ref.watch(playlistsDaoProvider);
  final sub = dao.changes.listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return dao.getAll();
});

final playlistSongsProvider =
    FutureProvider.family<List<Song>, int>((ref, playlistId) {
  final dao = ref.watch(playlistsDaoProvider);
  final sub = dao.changes.listen((event) {
    if (event.playlistId == null || event.playlistId == playlistId) {
      ref.invalidateSelf();
    }
  });
  ref.onDispose(sub.cancel);
  return dao.getSongs(playlistId);
});

final playlistsForSongProvider =
    FutureProvider.family<List<int>, String>((ref, songId) async {
  final dao = ref.watch(playlistsDaoProvider);
  final sub = dao.changes.listen((event) {
    if (event.songId == null || event.songId == songId) {
      ref.invalidateSelf();
    }
  });
  ref.onDispose(sub.cancel);
  return dao.playlistsContaining(songId);
});
