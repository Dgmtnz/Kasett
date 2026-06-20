import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_theme.dart';
import '../providers/app_providers.dart';
import 'app_router.dart';

class KasettApp extends ConsumerWidget {
  const KasettApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watching the controller rebuilds the whole app (and thus the theme)
    // whenever the user changes the accent colour in settings.
    final theme = ref.watch(themeControllerProvider);

    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        // Prefer the dark dynamic scheme's primary as the Material You accent;
        // fall back to the light one if only that is available.
        final Color? dynamicAccent =
            darkDynamic?.primary ?? lightDynamic?.primary;
        final accent = theme.resolveAccent(dynamicAccent);

        return MaterialApp.router(
          title: 'Kasett',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(accent: accent),
          routerConfig: appRouter,
        );
      },
    );
  }
}
