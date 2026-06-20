import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Loading indicator with rotating tips, shown during long operations
/// like first-time search or downloads.
class LoadingTipsView extends StatefulWidget {
  const LoadingTipsView({
    super.key,
    this.tips = defaultTips,
    this.interval = const Duration(seconds: 4),
    this.label,
  });

  final List<String> tips;
  final Duration interval;
  final String? label;

  static const List<String> defaultTips = [
    'La primera reproducción descarga la canción; después funciona sin internet.',
    'Pulsa el corazón para proteger una canción del borrado automático.',
    'Las canciones no escuchadas en 7 días se limpian para ahorrar espacio.',
    'Mientras escuchas, se descargan las próximas canciones de tu cola.',
    'La reproducción continúa aunque bloquees la pantalla o minimices la app.',
    'Si YouTube rota sus firmas, basta con actualizar la app para volver a oír.',
  ];

  @override
  State<LoadingTipsView> createState() => _LoadingTipsViewState();
}

class _LoadingTipsViewState extends State<LoadingTipsView> {
  int _index = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.interval, (_) {
      if (!mounted) return;
      setState(() => _index = (_index + 1) % widget.tips.length);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tip = widget.tips[_index];
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: CircularProgressIndicator(
                color: context.accent,
                strokeWidth: 3,
              ),
            ),
            if (widget.label != null) ...[
              const SizedBox(height: 20),
              Text(
                widget.label!,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 24),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 400),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.1),
                    end: Offset.zero,
                  ).animate(anim),
                  child: child,
                ),
              ),
              child: Text(
                tip,
                key: ValueKey(tip),
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: AppColors.onSurfaceMuted),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
