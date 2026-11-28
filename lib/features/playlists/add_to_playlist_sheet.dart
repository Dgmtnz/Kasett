import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';
import 'playlist_providers.dart';

Future<void> showAddToPlaylistSheet(
  BuildContext context, {
  required Song song,
}) {
  return showModalBottomSheet(
    context: context,
    backgroundColor: AppColors.surfaceElevated,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _AddToPlaylistSheet(song: song),
  );
}

class _AddToPlaylistSheet extends ConsumerWidget {
  const _AddToPlaylistSheet({required this.song});
  final Song song;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playlistsAsync = ref.watch(playlistsProvider);
    final existingAsync = ref.watch(playlistsForSongProvider(song.id));
    final existing = existingAsync.whenOrNull(data: (v) => v.toSet()) ?? <int>{};
    final dao = ref.read(playlistsDaoProvider);

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Añadir a playlist',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _createAndAdd(context, ref),
                    icon: Icon(Icons.add_rounded,
                        color: context.accent),
                    label: Text('Nueva',
                        style: TextStyle(color: context.accent)),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: playlistsAsync.when(
                loading: () =>
                    const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text(e.toString())),
                data: (playlists) {
                  if (playlists.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.playlist_add_rounded,
                              size: 48,
                              color: AppColors.onSurfaceMuted),
                          const SizedBox(height: 12),
                          Text(
                            'Aún no tienes playlists',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Crea una nueva para añadir esta canción.',
                            style: Theme.of(context).textTheme.bodySmall,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    );
                  }
                  return ListView.builder(
                    shrinkWrap: true,
                    itemCount: playlists.length,
                    itemBuilder: (_, i) {
                      final p = playlists[i];
                      final inIt = existing.contains(p.id);
                      return CheckboxListTile(
                        value: inIt,
                        activeColor: context.accent,
                        checkColor: AppTheme.onColorFor(context.accent),
                        title: Text(p.name),
                        subtitle: Text('${p.songCount} canciones'),
                        onChanged: (v) async {
                          final controller =
                              ref.read(audioPlayerControllerProvider);
                          if (v == true) {
                            await dao.addSong(
                                playlistId: p.id, song: song);
                            controller.updateSongFlags(
                              song.id,
                              isInPlaylist: true,
                            );
                          } else {
                            await dao.removeSong(
                                playlistId: p.id, songId: song.id);
                            final remaining =
                                await dao.playlistsContaining(song.id);
                            controller.updateSongFlags(
                              song.id,
                              isInPlaylist: remaining.isNotEmpty,
                            );
                          }
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createAndAdd(BuildContext context, WidgetRef ref) async {
    final dao = ref.read(playlistsDaoProvider);
    final audioController = ref.read(audioPlayerControllerProvider);
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Nueva playlist'),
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
            child: const Text('Crear'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final created = await dao.create(name);
    await dao.addSong(playlistId: created.id, song: song);
    audioController.updateSongFlags(song.id, isInPlaylist: true);
  }
}
