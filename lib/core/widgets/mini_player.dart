import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/app_providers.dart';
import '../../services/audio_player_controller.dart';
import '../navigation/open_player.dart';
import '../theme/app_colors.dart';
import 'song_artwork.dart';

class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(audioPlayerControllerProvider);
    final snap = controller.snapshot;
    final song = snap.current;

    if (song == null) return const SizedBox.shrink();

    final duration = snap.duration;
    final position = snap.position;
    final progress = (duration != null && duration.inMilliseconds > 0)
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    final isPreparing = snap.state == CrPlaybackState.preparing;
    final isDownloading = snap.state == CrPlaybackState.downloading;
    final isBusy = isPreparing || isDownloading;
    final isLoading = snap.state == CrPlaybackState.loading || isBusy;

    return Material(
      color: AppColors.surfaceElevated,
      child: InkWell(
        onTap: () => openPlayer(context),
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(4),
                      child: SongArtwork(
                        url: song.thumbnailUrl,
                        size: 48,
                        radius: 6,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            song.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            isPreparing
                                ? 'Preparando…'
                                : isDownloading
                                    ? 'Descargando…'
                                    : song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: isLoading
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: AppColors.onSurface,
                              ),
                            )
                          : Icon(
                              snap.state == CrPlaybackState.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: 32,
                            ),
                      onPressed: isLoading
                          ? null
                          : controller.togglePlayPause,
                    ),
                  ],
                ),
              ),
              LinearProgressIndicator(
                value: isBusy
                    ? snap.downloadProgress?.clamp(0.0, 1.0)
                    : progress,
                minHeight: 2,
                backgroundColor: AppColors.surfaceHigh,
                valueColor: AlwaysStoppedAnimation<Color>(
                  isBusy ? context.accent : AppColors.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
