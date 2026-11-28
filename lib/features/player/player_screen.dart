import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors/friendly_errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/song_artwork.dart';
import '../../core/widgets/song_tile.dart';
import '../../data/models/song.dart';
import '../../providers/app_providers.dart';
import '../../services/audio_player_controller.dart';
import '../home/home_providers.dart';
import '../playlists/add_to_playlist_sheet.dart';
import 'player_options_sheet.dart';

class PlayerScreen extends ConsumerWidget {
  const PlayerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(audioPlayerControllerProvider);
    final snap = controller.snapshot;
    final song = snap.current;

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: AppColors.heroGradient,
          ),
        ),
        child: SafeArea(
          child: song == null
              ? _EmptyPlayer(onBack: () => context.pop())
              : _PlayerContent(
                  controller: controller,
                  song: song,
                  snap: snap,
                ),
        ),
      ),
    );
  }
}

class _EmptyPlayer extends StatelessWidget {
  const _EmptyPlayer({this.onBack});
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (onBack != null) _PlayerTopBar(onBack: onBack!),
        const Spacer(),
        const Icon(Icons.music_off_rounded,
            size: 64, color: AppColors.onSurfaceMuted),
        const SizedBox(height: 16),
        Text(
          'No hay nada sonando',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const Spacer(),
      ],
    );
  }
}

/// Side-panel version of the player used in landscape layout. It is always
/// rendered (empty state when no song). The layout is compact on purpose so
/// it fits next to the navigation column on phones in landscape.
class PlayerPane extends ConsumerWidget {
  const PlayerPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(audioPlayerControllerProvider);
    final snap = controller.snapshot;
    final song = snap.current;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: AppColors.heroGradient,
        ),
      ),
      child: SafeArea(
        child: song == null
            ? const _EmptyPlayer()
            : _PlayerPaneContent(
                controller: controller,
                song: song,
                snap: snap,
              ),
      ),
    );
  }
}

class _PlayerPaneContent extends StatelessWidget {
  const _PlayerPaneContent({
    required this.controller,
    required this.song,
    required this.snap,
  });

  final AudioPlayerController controller;
  final Song song;
  final PlaybackSnapshot snap;

  @override
  Widget build(BuildContext context) {
    final duration = snap.duration ??
        (song.durationMs != null
            ? Duration(milliseconds: song.durationMs!)
            : Duration.zero);
    final isPreparing = snap.state == CrPlaybackState.preparing;
    final isDownloading = snap.state == CrPlaybackState.downloading;
    final isBusy = isPreparing || isDownloading;
    final isLoading = snap.state == CrPlaybackState.loading || isBusy;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'REPRODUCIENDO',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        letterSpacing: 1.5,
                      ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.more_vert_rounded),
                onPressed: () =>
                    showPlayerOptions(context, controller: controller),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // Artwork scales down automatically in narrow/short panes.
          Flexible(
            flex: 5,
            child: Center(
              child: AspectRatio(
                aspectRatio: 1,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: SongArtwork(
                    url: song.thumbnailUrl,
                    size: double.infinity,
                    radius: 12,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      song.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              _PlaylistButton(
                  key: ValueKey('pane-pl-${song.id}'), song: song),
              _LikeButton(key: ValueKey('pane-like-${song.id}'), song: song),
            ],
          ),
          const SizedBox(height: 4),
          if (snap.state == CrPlaybackState.error && snap.errorMessage != null)
            _ErrorBanner(
              message: snap.errorMessage!,
              onRetry: controller.retryCurrent,
              onRestart: controller.restartYtDlp,
              restarting: controller.isRecoveringYtDlp,
            ),
          isBusy
              ? _DownloadIndicator(
                  progress: snap.downloadProgress,
                  receivedBytes: snap.downloadReceivedBytes,
                  totalBytes: snap.downloadTotalBytes,
                  preparing: isPreparing,
                )
              : _Scrubber(
                  position: snap.position,
                  duration: duration,
                  onSeek: controller.seek,
                ),
          const SizedBox(height: 4),
          _ControlsRow(
              controller: controller, isLoading: isLoading, snap: snap),
          if (snap.queue.length > 1)
            TextButton.icon(
              onPressed: () => _showQueueSheet(context),
              icon: const Icon(Icons.queue_music_rounded,
                  color: AppColors.onSurfaceMuted),
              label: Text(
                'Cola · ${snap.queueIndex + 1}/${snap.queue.length}',
                style: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(color: AppColors.onSurfaceMuted),
              ),
            ),
        ],
      ),
    );
  }

  void _showQueueSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surfaceElevated,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _QueueSheet(controller: controller),
    );
  }
}

class _PlayerTopBar extends StatelessWidget {
  const _PlayerTopBar({required this.onBack, this.subtitle, this.trailing});
  final VoidCallback onBack;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
          ),
          Expanded(
            child: Column(
              children: [
                Text(
                  'REPRODUCIENDO',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        letterSpacing: 1.5,
                      ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
              ],
            ),
          ),
          trailing ?? const SizedBox(width: 48),
        ],
      ),
    );
  }
}

class _PlayerContent extends ConsumerWidget {
  const _PlayerContent({
    required this.controller,
    required this.song,
    required this.snap,
  });

  final AudioPlayerController controller;
  final Song song;
  final PlaybackSnapshot snap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duration = snap.duration ??
        (song.durationMs != null
            ? Duration(milliseconds: song.durationMs!)
            : Duration.zero);
    final position = snap.position;
    final isPreparing = snap.state == CrPlaybackState.preparing;
    final isDownloading = snap.state == CrPlaybackState.downloading;
    final isBusy = isPreparing || isDownloading;
    final isLoading = snap.state == CrPlaybackState.loading || isBusy;

    return Column(
      children: [
        _PlayerTopBar(
          onBack: () => Navigator.of(context).maybePop(),
          subtitle: song.artist,
          trailing: IconButton(
            icon: const Icon(Icons.more_vert_rounded),
            onPressed: () =>
                showPlayerOptions(context, controller: controller),
          ),
        ),
        const Spacer(flex: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: AspectRatio(
            aspectRatio: 1,
            child: Hero(
              tag: 'artwork-${song.id}',
              child: SongArtwork(
                url: song.thumbnailUrl,
                size: double.infinity,
                radius: 12,
              ),
            ),
          ),
        ),
        const Spacer(flex: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
              _PlaylistButton(key: ValueKey('pl-${song.id}'), song: song),
              _LikeButton(key: ValueKey('like-${song.id}'), song: song),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (snap.state == CrPlaybackState.error && snap.errorMessage != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: _ErrorBanner(
              message: snap.errorMessage!,
              onRetry: controller.retryCurrent,
              onRestart: controller.restartYtDlp,
              restarting: controller.isRecoveringYtDlp,
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: isBusy
              ? _DownloadIndicator(
                  progress: snap.downloadProgress,
                  receivedBytes: snap.downloadReceivedBytes,
                  totalBytes: snap.downloadTotalBytes,
                  preparing: isPreparing,
                )
              : _Scrubber(
                  position: position,
                  duration: duration,
                  onSeek: controller.seek,
                ),
        ),
        const SizedBox(height: 8),
        _ControlsRow(controller: controller, isLoading: isLoading, snap: snap),
        const Spacer(flex: 1),
        if (snap.queue.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextButton.icon(
              onPressed: () => _showQueueSheet(context, controller),
              icon: const Icon(Icons.queue_music_rounded,
                  color: AppColors.onSurfaceMuted),
              label: Text(
                'Cola · ${snap.queueIndex + 1}/${snap.queue.length}',
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: AppColors.onSurfaceMuted),
              ),
            ),
          ),
      ],
    );
  }

  void _showQueueSheet(
    BuildContext context,
    AudioPlayerController controller,
  ) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surfaceElevated,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _QueueSheet(controller: controller),
    );
  }
}

class _QueueSheet extends StatefulWidget {
  const _QueueSheet({required this.controller});
  final AudioPlayerController controller;

  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChange);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.controller.snapshot;
    final queue = snap.queue;
    final current = snap.queueIndex;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: Row(
                children: [
                  Text(
                    'Cola',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const Spacer(),
                  Text('${current + 1}/${queue.length}',
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: queue.length,
                itemBuilder: (_, i) {
                  final s = queue[i];
                  final isCurrent = i == current;
                  return Dismissible(
                    key: ValueKey('queue_${s.id}_$i'),
                    direction: isCurrent
                        ? DismissDirection.none
                        : DismissDirection.endToStart,
                    background: Container(
                      color: AppColors.error.withValues(alpha: 0.2),
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 16),
                      child: const Icon(Icons.delete_rounded,
                          color: AppColors.error),
                    ),
                    onDismissed: (_) =>
                        widget.controller.removeFromQueueAt(i),
                    child: SongTile(
                      song: s,
                      isCurrent: isCurrent,
                      showDownloadBadge: true,
                      onTap: () {
                        widget.controller.playFromQueueIndex(i);
                      },
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DownloadIndicator extends StatelessWidget {
  const _DownloadIndicator({
    required this.progress,
    required this.receivedBytes,
    required this.totalBytes,
    required this.preparing,
  });
  final double? progress;
  final int? receivedBytes;
  final int? totalBytes;
  final bool preparing;

  String _label() {
    if (preparing) return 'Preparando pista…';
    if (progress != null) {
      final pct = (progress!.clamp(0.0, 1.0) * 100).round();
      return 'Descargando… $pct%';
    }
    if (receivedBytes != null) {
      return 'Descargando… ${formatBytes(receivedBytes!)}';
    }
    return 'Descargando…';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: progress?.clamp(0.0, 1.0),
            minHeight: 4,
            backgroundColor: AppColors.surfaceHigh,
            valueColor: AlwaysStoppedAnimation<Color>(context.accent),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          _label(),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _Scrubber extends StatefulWidget {
  const _Scrubber({
    required this.position,
    required this.duration,
    required this.onSeek,
  });

  final Duration position;
  final Duration duration;
  final Future<void> Function(Duration) onSeek;

  @override
  State<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<_Scrubber> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final totalMs = widget.duration.inMilliseconds.clamp(1, 1 << 31).toDouble();
    final posMs = widget.position.inMilliseconds
        .clamp(0, widget.duration.inMilliseconds > 0
            ? widget.duration.inMilliseconds
            : 1)
        .toDouble();
    final value = _dragValue ?? posMs;
    return Column(
      children: [
        Slider(
          value: value.clamp(0, totalMs),
          min: 0,
          max: totalMs,
          onChanged: (v) => setState(() => _dragValue = v),
          onChangeEnd: (v) async {
            await widget.onSeek(Duration(milliseconds: v.toInt()));
            setState(() => _dragValue = null);
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(formatDuration(Duration(milliseconds: value.toInt())),
                  style: Theme.of(context).textTheme.bodySmall),
              Text(formatDuration(widget.duration),
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}

class _ControlsRow extends StatelessWidget {
  const _ControlsRow({
    required this.controller,
    required this.isLoading,
    required this.snap,
  });

  final AudioPlayerController controller;
  final bool isLoading;
  final PlaybackSnapshot snap;

  @override
  Widget build(BuildContext context) {
    final hasPrev = snap.hasPrevious || snap.position.inSeconds > 3;
    final hasNext = snap.hasNext;
    final shuffleOn = snap.shuffleEnabled;
    final accent = context.accent;
    final controls = <Widget>[
      SizedBox(
        width: 44,
        height: 48,
        child: Stack(
          alignment: Alignment.center,
          children: [
            IconButton(
              iconSize: 24,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              tooltip: shuffleOn ? 'Desactivar aleatorio' : 'Modo aleatorio',
              onPressed: controller.toggleShuffle,
              icon: Icon(
                Icons.shuffle_rounded,
                color: shuffleOn ? accent : AppColors.onSurfaceMuted,
              ),
            ),
            if (shuffleOn)
              Positioned(
                bottom: 4,
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ],
        ),
      ),
      IconButton(
        iconSize: 32,
        onPressed: hasPrev ? controller.previous : null,
        icon: const Icon(Icons.skip_previous_rounded),
        color: hasPrev ? AppColors.onSurface : AppColors.onSurfaceFaint,
      ),
      Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          color: accent,
          shape: BoxShape.circle,
        ),
        child: IconButton(
          iconSize: 40,
          onPressed: isLoading ? null : controller.togglePlayPause,
          icon: isLoading
              ? SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: AppTheme.onColorFor(accent),
                  ),
                )
              : Icon(
                  snap.state == CrPlaybackState.playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  color: AppTheme.onColorFor(accent),
                ),
        ),
      ),
      IconButton(
        iconSize: 32,
        onPressed: hasNext ? controller.next : null,
        icon: const Icon(Icons.skip_next_rounded),
        color: hasNext ? AppColors.onSurface : AppColors.onSurfaceFaint,
      ),
      const SizedBox(width: 44),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 256) {
          return FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: controls,
            ),
          );
        }
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: controls,
        );
      },
    );
  }
}

class _LikeButton extends ConsumerStatefulWidget {
  const _LikeButton({super.key, required this.song});
  final Song song;

  @override
  ConsumerState<_LikeButton> createState() => _LikeButtonState();
}

class _LikeButtonState extends ConsumerState<_LikeButton> {
  bool? _localLiked;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    // The in-memory snapshot might carry a stale isLiked (e.g. queue stub).
    // Refresh from the DB asynchronously so the heart icon reflects reality.
    _refreshFromDb();
  }

  @override
  void didUpdateWidget(covariant _LikeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.id != widget.song.id) {
      _localLiked = null;
      _refreshFromDb();
    } else if (oldWidget.song.isLiked != widget.song.isLiked) {
      _localLiked = widget.song.isLiked;
    }
  }

  Future<void> _refreshFromDb() async {
    try {
      final dao = ref.read(cachedSongsDaoProvider);
      final row = await dao.getById(widget.song.id);
      if (!mounted || row == null) return;
      if (row.isLiked != (_localLiked ?? widget.song.isLiked)) {
        setState(() => _localLiked = row.isLiked);
      }
    } catch (_) {/* ignore */}
  }

  @override
  Widget build(BuildContext context) {
    final liked = _localLiked ?? widget.song.isLiked;
    return IconButton(
      iconSize: 32,
      onPressed: _syncing ? null : _toggle,
      icon: Icon(
        liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        color: liked ? context.accent : AppColors.onSurface,
      ),
    );
  }

  Future<void> _toggle() async {
    final dao = ref.read(cachedSongsDaoProvider);
    final controller = ref.read(audioPlayerControllerProvider);
    final current = _localLiked ?? widget.song.isLiked;
    final next = !current;
    setState(() {
      _localLiked = next;
      _syncing = true;
    });
    try {
      final existing = await dao.getById(widget.song.id);
      if (existing == null) {
        await dao.upsert(widget.song.copyWith(isLiked: next));
      } else {
        await dao.setLiked(widget.song.id, next);
      }
      controller.updateSongFlags(widget.song.id, isLiked: next);
      if (mounted) {
        ref.invalidate(homeDataProvider);
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }
}

/// Small stateful wrapper for "add to playlist": also reflects whether the
/// song is already part of any playlist so the icon isn't stale when the
/// active track changes.
class _PlaylistButton extends ConsumerStatefulWidget {
  const _PlaylistButton({super.key, required this.song});
  final Song song;

  @override
  ConsumerState<_PlaylistButton> createState() => _PlaylistButtonState();
}

class _PlaylistButtonState extends ConsumerState<_PlaylistButton> {
  bool? _localInPlaylist;

  @override
  void initState() {
    super.initState();
    _refreshFromDb();
  }

  @override
  void didUpdateWidget(covariant _PlaylistButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.id != widget.song.id) {
      _localInPlaylist = null;
      _refreshFromDb();
    } else if (oldWidget.song.isInPlaylist != widget.song.isInPlaylist) {
      _localInPlaylist = widget.song.isInPlaylist;
    }
  }

  Future<void> _refreshFromDb() async {
    try {
      final dao = ref.read(cachedSongsDaoProvider);
      final row = await dao.getById(widget.song.id);
      if (!mounted) return;
      setState(() => _localInPlaylist = row?.isInPlaylist ?? false);
    } catch (_) {/* ignore */}
  }

  @override
  Widget build(BuildContext context) {
    final inPlaylist = _localInPlaylist ?? widget.song.isInPlaylist;
    return IconButton(
      iconSize: 26,
      onPressed: () async {
        await showAddToPlaylistSheet(context, song: widget.song);
        // The sheet may have added/removed the song from a playlist; refresh.
        if (mounted) _refreshFromDb();
      },
      icon: Icon(
        inPlaylist
            ? Icons.playlist_add_check_rounded
            : Icons.playlist_add_rounded,
      ),
      color: inPlaylist ? context.accent : AppColors.onSurface,
      tooltip: inPlaylist ? 'Editar playlists' : 'Añadir a playlist',
    );
  }
}

class _ErrorBanner extends StatefulWidget {
  const _ErrorBanner({
    required this.message,
    required this.onRetry,
    this.onRestart,
    this.restarting = false,
  });
  final String message;
  final Future<void> Function() onRetry;

  /// Restarts the yt-dlp engine (re-init + update) and retries. A stale yt-dlp
  /// is the most common cause of sudden errors, so this usually fixes it.
  final Future<void> Function()? onRestart;
  final bool restarting;

  @override
  State<_ErrorBanner> createState() => _ErrorBannerState();
}

class _ErrorBannerState extends State<_ErrorBanner> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final friendly = friendlyErrorMessage(widget.message);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border:
            Border.all(color: AppColors.error.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.error_outline_rounded,
                  color: AppColors.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  friendly,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              IconButton(
                iconSize: 20,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Copiar detalles',
                icon: const Icon(Icons.copy_rounded,
                    color: AppColors.onSurfaceMuted),
                onPressed: () async {
                  await Clipboard.setData(
                      ClipboardData(text: widget.message));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                          content: Text('Detalle del error copiado')),
                    );
                  }
                },
              ),
              IconButton(
                iconSize: 20,
                padding: const EdgeInsets.only(left: 4),
                constraints: const BoxConstraints(),
                icon: Icon(
                  _expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  color: AppColors.onSurfaceMuted,
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
              ),
            ],
          ),
          if (_expanded) ...[
            const SizedBox(height: 8),
            Text(
              widget.message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.onSurfaceMuted,
                  ),
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.onRestart != null)
                  TextButton.icon(
                    onPressed:
                        widget.restarting ? null : () => widget.onRestart!(),
                    icon: widget.restarting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child:
                                CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.restart_alt_rounded, size: 18),
                    label: Text(widget.restarting
                        ? 'Reiniciando…'
                        : 'Reiniciar yt-dlp'),
                  ),
                TextButton.icon(
                  onPressed: widget.restarting ? null : () => widget.onRetry(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Reintentar'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
