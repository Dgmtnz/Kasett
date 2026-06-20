import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../services/audio_player_controller.dart';

Future<void> showPlayerOptions(
  BuildContext context, {
  required AudioPlayerController controller,
}) {
  return showModalBottomSheet(
    context: context,
    backgroundColor: AppColors.surfaceElevated,
    showDragHandle: true,
    builder: (_) => _PlayerOptionsSheet(controller: controller),
  );
}

class _PlayerOptionsSheet extends StatefulWidget {
  const _PlayerOptionsSheet({required this.controller});
  final AudioPlayerController controller;

  @override
  State<_PlayerOptionsSheet> createState() => _PlayerOptionsSheetState();
}

class _PlayerOptionsSheetState extends State<_PlayerOptionsSheet> {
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
    final speed = widget.controller.speed;
    final sleepRemaining = widget.controller.sleepRemaining;

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Row(
              children: [
                Text('Opciones',
                    style: Theme.of(context).textTheme.titleLarge),
              ],
            ),
          ),
          const Divider(height: 1),
          _SectionLabel(label: 'Velocidad'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in const [0.75, 1.0, 1.25, 1.5, 2.0])
                  ChoiceChip(
                    label: Text('${s}x'),
                    selected: (speed - s).abs() < 0.01,
                    selectedColor: context.accent,
                    labelStyle: TextStyle(
                      color: (speed - s).abs() < 0.01
                          ? AppTheme.onColorFor(context.accent)
                          : AppColors.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                    onSelected: (_) => widget.controller.setSpeed(s),
                  ),
              ],
            ),
          ),
          _SectionLabel(label: 'Temporizador para dormir'),
          if (sleepRemaining != null && sleepRemaining > Duration.zero)
            ListTile(
              leading: Icon(Icons.bedtime_rounded,
                  color: context.accent),
              title: Text(
                'Pausa en ${sleepRemaining.inMinutes} min '
                '${sleepRemaining.inSeconds.remainder(60)}s',
              ),
              trailing: TextButton(
                onPressed: widget.controller.cancelSleepTimer,
                child: const Text('Cancelar'),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final min in const [10, 20, 30, 45, 60, 90])
                  ActionChip(
                    label: Text('$min min'),
                    onPressed: () {
                      widget.controller
                          .startSleepTimer(Duration(minutes: min));
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          label.toUpperCase(),
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                letterSpacing: 1.2,
                color: AppColors.onSurfaceMuted,
              ),
        ),
      ),
    );
  }
}
