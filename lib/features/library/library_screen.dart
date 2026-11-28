import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:go_router/go_router.dart';

import '../../core/navigation/open_player.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/loading_tips_view.dart';
import '../../core/widgets/song_tile.dart';
import '../../data/database/cached_songs_dao.dart';
import '../../data/models/playlist.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';
import '../playlists/playlist_providers.dart';

enum _LibraryTab { likes, downloaded, playlists }

final _libraryTabProvider =
    StateProvider<_LibraryTab>((ref) => _LibraryTab.likes);

final libraryLikedQueryProvider = FutureProvider<List<Song>>((ref) {
  final dao = ref.watch(cachedSongsDaoProvider);
  final sub = dao.changes.listen((kind) {
    if (kind == SongChangeKind.liked ||
        kind == SongChangeKind.download ||
        kind == SongChangeKind.other) {
      ref.invalidateSelf();
    }
  });
  ref.onDispose(sub.cancel);
  return dao.getLiked();
});

final libraryDownloadedQueryProvider = FutureProvider<List<Song>>((ref) {
  final dao = ref.watch(cachedSongsDaoProvider);
  final sub = dao.changes.listen((kind) {
    if (kind == SongChangeKind.download || kind == SongChangeKind.other) {
      ref.invalidateSelf();
    }
  });
  ref.onDispose(sub.cancel);
  return dao.getDownloaded();
});

class LibraryScreen extends ConsumerWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(_libraryTabProvider);
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Tu biblioteca',
                      style: Theme.of(context).textTheme.headlineLarge,
                    ),
                  ),
                  if (tab == _LibraryTab.playlists)
                    IconButton(
                      icon: const Icon(Icons.add_rounded),
                      tooltip: 'Nueva playlist',
                      onPressed: () => _createPlaylist(context, ref),
                    ),
                  IconButton(
                    icon: const Icon(Icons.settings_rounded),
                    tooltip: 'Ajustes',
                    onPressed: () => context.push('/settings'),
                  ),
                ],
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  _TabChip(
                    label: 'Likes',
                    selected: tab == _LibraryTab.likes,
                    onTap: () => ref
                        .read(_libraryTabProvider.notifier)
                        .state = _LibraryTab.likes,
                  ),
                  const SizedBox(width: 8),
                  _TabChip(
                    label: 'Descargadas',
                    selected: tab == _LibraryTab.downloaded,
                    onTap: () => ref
                        .read(_libraryTabProvider.notifier)
                        .state = _LibraryTab.downloaded,
                  ),
                  const SizedBox(width: 8),
                  _TabChip(
                    label: 'Playlists',
                    selected: tab == _LibraryTab.playlists,
                    onTap: () => ref
                        .read(_libraryTabProvider.notifier)
                        .state = _LibraryTab.playlists,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: switch (tab) {
                _LibraryTab.likes => _SongListSection(
                    provider: libraryLikedQueryProvider,
                    emptyTitle: 'Sin canciones con like',
                    emptyMessage:
                        'Da like a tus canciones favoritas para protegerlas del borrado automático.',
                  ),
                _LibraryTab.downloaded => _SongListSection(
                    provider: libraryDownloadedQueryProvider,
                    emptyTitle: 'Sin descargas',
                    emptyMessage:
                        'Cuando reproduces una canción se descarga aquí automáticamente.',
                  ),
                _LibraryTab.playlists => const _PlaylistsSection(),
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createPlaylist(BuildContext context, WidgetRef ref) async {
    final playlistsDao = ref.read(playlistsDaoProvider);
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
    await playlistsDao.create(name);
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? context.accent : AppColors.surfaceElevated,
      borderRadius: BorderRadius.circular(32),
      child: InkWell(
        borderRadius: BorderRadius.circular(32),
        onTap: onTap,
        child: Padding(
          padding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: selected
                      ? AppTheme.onColorFor(context.accent)
                      : AppColors.onSurface,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ),
      ),
    );
  }
}

class _SongListSection extends ConsumerWidget {
  const _SongListSection({
    required this.provider,
    required this.emptyTitle,
    required this.emptyMessage,
  });

  final FutureProvider<List<Song>> provider;
  final String emptyTitle;
  final String emptyMessage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(provider);
    final current = ref.watch(audioPlayerControllerProvider).snapshot.current;
    return async.when(
      loading: () => const LoadingTipsView(label: 'Cargando…'),
      error: (e, _) => Center(
        child: Text(e.toString()),
      ),
      data: (songs) {
        if (songs.isEmpty) {
          return EmptyStateView(
            icon: Icons.library_music_rounded,
            title: emptyTitle,
            message: emptyMessage,
            actionLabel: 'Buscar',
            onAction: () => context.go('/search'),
          );
        }
        final showShuffleHeader = songs.length > 1;
        return RefreshIndicator(
          color: context.accent,
          onRefresh: () async {
            ref.invalidate(provider);
            await ref.read(provider.future);
          },
          child: ListView.builder(
            itemCount: songs.length + (showShuffleHeader ? 1 : 0),
            itemBuilder: (context, index) {
              if (showShuffleHeader && index == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 10,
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
                );
              }
              final songIndex = showShuffleHeader ? index - 1 : index;
              final s = songs[songIndex];
              return SongTile(
                song: s,
                isCurrent: current?.id == s.id,
                showDownloadBadge: true,
                onTap: () async {
                  await ref
                      .read(audioPlayerControllerProvider)
                      .playQueue(songs, startIndex: songIndex);
                  if (!context.mounted) return;
                  openPlayer(context);
                },
                trailing: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(
                    formatBytes(s.fileSizeBytes),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _PlaylistsSection extends ConsumerWidget {
  const _PlaylistsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(playlistsProvider);
    return async.when(
      loading: () => const LoadingTipsView(label: 'Cargando playlists…'),
      error: (e, _) => Center(child: Text(e.toString())),
      data: (playlists) {
        if (playlists.isEmpty) {
          return const EmptyStateView(
            icon: Icons.playlist_play_rounded,
            title: 'Aún no tienes playlists',
            message:
                'Pulsa el + para crear una y empezar a organizar tu música.',
          );
        }
        return RefreshIndicator(
          color: context.accent,
          onRefresh: () async {
            ref.invalidate(playlistsProvider);
            await ref.read(playlistsProvider.future);
          },
          child: ListView.builder(
            itemCount: playlists.length,
            itemBuilder: (_, i) => _PlaylistTile(playlist: playlists[i]),
          ),
        );
      },
    );
  }
}

class _PlaylistTile extends StatelessWidget {
  const _PlaylistTile({required this.playlist});
  final Playlist playlist;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          color: AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(Icons.playlist_play_rounded,
            color: context.accent, size: 32),
      ),
      title: Text(
        playlist.name,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      subtitle: Text(
        '${playlist.songCount} canciones',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      onTap: () => context.push('/playlist/${playlist.id}'),
    );
  }
}
