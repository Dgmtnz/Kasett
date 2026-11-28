import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/friendly_errors.dart';
import '../../core/navigation/open_player.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/logger.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/error_state_view.dart';
import '../../core/widgets/loading_tips_view.dart';
import '../../core/widgets/song_tile.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';
import '../../services/audio_player_controller.dart';
import '../playlists/add_to_playlist_sheet.dart';
import 'search_history_provider.dart';
import 'search_providers.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: ref.read(searchControllerProvider).query,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(searchControllerProvider);
    final notifier = ref.read(searchControllerProvider.notifier);
    // Keep the text field in sync when the query changes externally
    // (e.g. tapping a history entry).
    if (_controller.text != state.query) {
      _controller.value = TextEditingValue(
        text: state.query,
        selection:
            TextSelection.collapsed(offset: state.query.length),
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: TextField(
                controller: _controller,
                autofocus: state.query.isEmpty,
                textInputAction: TextInputAction.search,
                style: Theme.of(context).textTheme.bodyLarge,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: 'Busca canciones, artistas…',
                  suffixIcon: state.query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _controller.clear();
                            notifier.setQuery('');
                          },
                        ),
                ),
                onChanged: notifier.setQuery,
                onSubmitted: (v) => notifier.setQuery(v),
              ),
            ),
            Expanded(child: _SearchBody()),
          ],
        ),
      ),
    );
  }
}

class _SearchHistoryList extends ConsumerWidget {
  const _SearchHistoryList({required this.history});
  final List<String> history;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Búsquedas recientes',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton(
                onPressed: () async {
                  await ref
                      .read(settingsServiceProvider)
                      .clearSearchHistory();
                  ref.invalidate(searchHistoryProvider);
                },
                child: const Text('Limpiar'),
              ),
            ],
          ),
        ),
        for (final q in history)
          ListTile(
            leading: const Icon(Icons.history_rounded,
                color: AppColors.onSurfaceMuted),
            title: Text(q),
            onTap: () {
              ref.read(searchControllerProvider.notifier).setQuery(q);
            },
          ),
      ],
    );
  }
}

class _SearchBody extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(searchControllerProvider);
    final notifier = ref.read(searchControllerProvider.notifier);
    final current = ref.watch(audioPlayerControllerProvider).snapshot.current;

    if (state.query.trim().isEmpty) {
      final history = ref.watch(searchHistoryProvider);
      if (history.isEmpty) {
        return const EmptyStateView(
          icon: Icons.search_rounded,
          title: 'Busca en YouTube',
          message:
              'Escribe el nombre de una canción o artista. Se reproduce y se descarga para oírla offline.',
        );
      }
      return _SearchHistoryList(history: history);
    }

    if (state.isLoading && state.results.isEmpty) {
      return const LoadingTipsView(label: 'Buscando…');
    }

    if (state.error != null && state.results.isEmpty) {
      return ErrorStateView(
        message: friendlyErrorMessage(state.error!),
        onRetry: notifier.retry,
      );
    }

    if (state.results.isEmpty) {
      return const EmptyStateView(
        icon: Icons.sentiment_dissatisfied_rounded,
        title: 'Sin resultados',
        message: 'Intenta con otra consulta.',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: state.results.length,
      itemBuilder: (context, index) {
        final song = state.results[index];
        return SongTile(
          song: song,
          isCurrent: current?.id == song.id,
          onTap: () async {
            FocusScope.of(context).unfocus();
            final controller = ref.read(audioPlayerControllerProvider);
            appLogger.i(
              'SearchScreen.onTap seedId=${song.id} "${song.title}" '
              '(index=$index of ${state.results.length})',
            );
            await controller.playQueue(
              [song],
              startIndex: 0,
              autoSeedMix: false,
            );
            if (!context.mounted) return;
            openPlayer(context);
            // Fallback pool used if the Mix is unavailable: the rest of the
            // search results (excluding the seed itself).
            final fallback = state.results
                .where((s) => s.id != song.id)
                .toList(growable: false);
            _scheduleMixFetch(ref, song, controller, fallback: fallback);
          },
          onLongPress: () =>
              showAddToPlaylistSheet(context, song: song),
          trailing: IconButton(
            icon: const Icon(Icons.playlist_add_rounded),
            color: context.accent,
            tooltip: 'Añadir a playlist',
            onPressed: () =>
                showAddToPlaylistSheet(context, song: song),
          ),
        );
      },
    );
  }

  void _scheduleMixFetch(
    WidgetRef ref,
    Song seed,
    AudioPlayerController controller, {
    required List<Song> fallback,
  }) {
    appLogger.i('_scheduleMixFetch scheduling seed=${seed.id} '
        'fallbackSize=${fallback.length}');
    // Fire-and-forget: we don't want to block the UI or the audio start.
    unawaited(() async {
      List<Song> upcoming = const [];
      try {
        final yt = ref.read(youtubeServiceProvider);
        upcoming = await yt.fetchRelated(seed.id);
        appLogger.i(
            '_scheduleMixFetch mix size=${upcoming.length} seed=${seed.id}');
      } catch (e, st) {
        appLogger.w('Mix fetch failed for ${seed.id}',
            error: e, stackTrace: st);
      }

      // If the mix didn't return anything usable, degrade gracefully to the
      // rest of the search results so the user always has something queued.
      if (upcoming.isEmpty && fallback.isNotEmpty) {
        appLogger.i(
            '_scheduleMixFetch falling back to search results (${fallback.length} items)');
        upcoming = fallback;
      }
      if (upcoming.isEmpty) {
        appLogger.w('_scheduleMixFetch nothing to queue for ${seed.id}');
        return;
      }

      // Only apply if the user is still on the seed song; otherwise the
      // user has already taken over the queue with another action.
      final current = controller.snapshot.current;
      if (current == null || current.id != seed.id) {
        appLogger.i('_scheduleMixFetch skipped: user moved away from seed '
            '(current=${current?.id})');
        return;
      }
      appLogger.i('_scheduleMixFetch applying queue of ${upcoming.length}');
      controller.replaceUpcoming(upcoming);
    }());
  }
}
