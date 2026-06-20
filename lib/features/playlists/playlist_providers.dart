import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/playlist.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';

final playlistsProvider = FutureProvider<List<Playlist>>((ref) {
  return ref.watch(playlistsDaoProvider).getAll();
});

final playlistSongsProvider =
    FutureProvider.family<List<Song>, int>((ref, playlistId) {
  return ref.watch(playlistsDaoProvider).getSongs(playlistId);
});

final playlistsForSongProvider =
    FutureProvider.family<List<int>, String>((ref, songId) async {
  return ref.watch(playlistsDaoProvider).playlistsContaining(songId);
});
