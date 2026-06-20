import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/navigation/open_player.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/error_state_view.dart';
import '../../core/widgets/loading_tips_view.dart';
import '../../core/widgets/song_tile.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';
import 'home_providers.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(homeDataProvider);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: context.accent,
          onRefresh: () async {
            ref.invalidate(homeDataProvider);
            await ref.read(homeDataProvider.future);
          },
          child: async.when(
            loading: () => const LoadingTipsView(label: 'Cargando tu música…'),
            error: (e, _) => ListView(
              children: [
                SizedBox(
                  height: MediaQuery.sizeOf(context).height * 0.75,
                  child: ErrorStateView(
                    message: e.toString(),
                    onRetry: () => ref.invalidate(homeDataProvider),
                  ),
                ),
              ],
            ),
            data: (data) => _HomeBody(data: data),
          ),
        ),
      ),
    );
  }
}

class _HomeBody extends ConsumerWidget {
  const _HomeBody({required this.data});
  final HomeData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (data.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 48),
          _HeaderTitle(title: 'Hola'),
          const SizedBox(height: 32),
          SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.55,
            child: EmptyStateView(
              icon: Icons.library_music_rounded,
              title: 'Aún no has escuchado nada',
              message:
                  'Busca una canción en la pestaña Buscar para empezar. La primera reproducción se descarga y después suena sin internet.',
              actionLabel: 'Ir a Buscar',
              onAction: () => context.go('/search'),
            ),
          ),
        ],
      );
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const SizedBox(height: 24),
        const _HeaderTitle(title: 'Hola'),
        const SizedBox(height: 16),
        if (data.recents.isNotEmpty) ...[
          const _SectionHeader(title: 'Escuchadas recientemente'),
          for (var i = 0; i < data.recents.length; i++)
            _PlayableTile(
              song: data.recents[i],
              queue: data.recents,
              index: i,
            ),
          const SizedBox(height: 16),
        ],
        if (data.liked.isNotEmpty) ...[
          const _SectionHeader(title: 'Tus likes'),
          for (var i = 0; i < data.liked.length; i++)
            _PlayableTile(
              song: data.liked[i],
              queue: data.liked,
              index: i,
            ),
        ],
      ],
    );
  }
}

class _HeaderTitle extends StatelessWidget {
  const _HeaderTitle({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Text(
        title,
        style: Theme.of(context).textTheme.headlineLarge,
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleLarge,
      ),
    );
  }
}

class _PlayableTile extends ConsumerWidget {
  const _PlayableTile({
    required this.song,
    required this.queue,
    required this.index,
  });

  final Song song;
  final List<Song> queue;
  final int index;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(audioPlayerControllerProvider).snapshot.current;
    return SongTile(
      song: song,
      isCurrent: current?.id == song.id,
      showDownloadBadge: true,
      onTap: () async {
        await ref
            .read(audioPlayerControllerProvider)
            .playQueue(queue, startIndex: index);
        if (!context.mounted) return;
        openPlayer(context);
      },
    );
  }
}
