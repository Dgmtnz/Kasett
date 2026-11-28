import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/navigation/open_player.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/loading_tips_view.dart';
import '../../core/widgets/song_tile.dart';
import '../../data/models/playlist.dart';
import '../../providers/app_providers.dart';
import 'playlist_providers.dart';

class PlaylistDetailScreen extends ConsumerWidget {
  const PlaylistDetailScreen({super.key, required this.playlistId});
  final int playlistId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playlistsAsync = ref.watch(playlistsProvider);
    final songsAsync = ref.watch(playlistSongsProvider(playlistId));
    final current = ref.watch(audioPlayerControllerProvider).snapshot.current;

    final playlist = playlistsAsync.whenOrNull(
      data: (list) => list.firstWhere(
        (p) => p.id == playlistId,
        orElse: () => Playlist(
          id: playlistId,
          name: 'Playlist',
          createdAt: DateTime.now(),
        ),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(playlist?.name ?? 'Playlist'),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit_rounded),
            tooltip: 'Renombrar',
            onPressed: playlist == null
                ? null
                : () => _renamePlaylist(context, ref, playlist),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: 'Eliminar',
            onPressed: playlist == null
                ? null
                : () => _deletePlaylist(context, ref, playlist),
          ),
        ],
      ),
      body: songsAsync.when(
        loading: () => const LoadingTipsView(label: 'Cargando playlist…'),
        error: (e, _) => Center(child: Text(e.toString())),
        data: (songs) {
          if (songs.isEmpty) {
            return EmptyStateView(
              icon: Icons.playlist_add_rounded,
              title: 'Playlist vacía',
              message:
                  'Añade canciones desde Buscar o desde cualquier lista con el menú de la canción.',
              actionLabel: 'Buscar canciones',
              onAction: () => context.go('/search'),
            );
          }
          return ListView.builder(
            itemCount: songs.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    children: [
                      if (songs.length > 1) ...[
                        Expanded(
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                            ),
                            icon: const Icon(Icons.shuffle_rounded, size: 20),
                            label: const Text('Aleatorio'),
                            onPressed: () async {
                              await ref
                                  .read(audioPlayerControllerProvider)
                                  .playShuffled(songs);
                              if (!context.mounted) return;
                              openPlayer(context);
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.surfaceElevated,
                            foregroundColor: AppColors.onSurface,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                          ),
                          icon: const Icon(Icons.play_arrow_rounded, size: 20),
                          label: const Text('Reproducir'),
                          onPressed: () async {
                            await ref
                                .read(audioPlayerControllerProvider)
                                .playQueue(songs, startIndex: 0, shuffle: false);
                            if (!context.mounted) return;
                            openPlayer(context);
                          },
                        ),
                      ),
                    ],
                  ),
                );
              }
              final songIndex = index - 1;
              final song = songs[songIndex];
              return SongTile(
                song: song,
                isCurrent: current?.id == song.id,
                showDownloadBadge: true,
                onTap: () async {
                  await ref
                      .read(audioPlayerControllerProvider)
                      .playQueue(songs, startIndex: songIndex);
                  if (!context.mounted) return;
                  openPlayer(context);
                },
                trailing: IconButton(
                  icon: const Icon(Icons.remove_circle_outline_rounded),
                  color: AppColors.onSurfaceMuted,
                  onPressed: () async {
                    final playlistsDao = ref.read(playlistsDaoProvider);
                    final audioController =
                        ref.read(audioPlayerControllerProvider);
                    await playlistsDao.removeSong(
                      playlistId: playlistId,
                      songId: song.id,
                    );
                    final remaining =
                        await playlistsDao.playlistsContaining(song.id);
                    audioController.updateSongFlags(
                      song.id,
                      isInPlaylist: remaining.isNotEmpty,
                    );
                  },
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _renamePlaylist(
    BuildContext context,
    WidgetRef ref,
    Playlist playlist,
  ) async {
    final playlistsDao = ref.read(playlistsDaoProvider);
    final controller = TextEditingController(text: playlist.name);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Renombrar playlist'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Nombre'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty) return;
    await playlistsDao.rename(playlist.id, result);
  }

  Future<void> _deletePlaylist(
    BuildContext context,
    WidgetRef ref,
    Playlist playlist,
  ) async {
    final playlistsDao = ref.read(playlistsDaoProvider);
    final audioController = ref.read(audioPlayerControllerProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Eliminar playlist'),
        content: Text(
            '¿Quieres eliminar "${playlist.name}"? Las canciones ya no quedarán protegidas por esta playlist.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await playlistsDao.delete(playlist.id);
    final cur = audioController.currentSong;
    if (cur != null) {
      final remaining = await playlistsDao.playlistsContaining(cur.id);
      audioController.updateSongFlags(cur.id, isInPlaylist: remaining.isNotEmpty);
    }
    if (!context.mounted) return;
    context.pop();
  }
}
