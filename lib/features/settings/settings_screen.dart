import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/theme_controller.dart';
import '../../core/utils/formatters.dart';
import '../../providers/app_providers.dart';
import '../../services/settings_service.dart';
import '../home/home_providers.dart';
import '../library/library_screen.dart' as lib;
import '../playlists/playlist_providers.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  int? _cacheBytes;
  String? _ytDlpVersion;
  bool _updatingYtDlp = false;

  @override
  void initState() {
    super.initState();
    _loadCacheSize();
    _loadYtDlpVersion();
  }

  Future<void> _loadYtDlpVersion() async {
    try {
      final version = await ref.read(ytDlpServiceProvider).version();
      if (mounted) setState(() => _ytDlpVersion = version);
    } catch (_) {
      if (mounted) setState(() => _ytDlpVersion = 'no disponible');
    }
  }

  Future<void> _updateYtDlp() async {
    setState(() => _updatingYtDlp = true);
    try {
      final newVersion = await ref.read(ytDlpServiceProvider).updateYtDlp();
      await ref.read(settingsServiceProvider).setYtDlpLastCheck(DateTime.now());
      if (!mounted) return;
      setState(() => _ytDlpVersion = newVersion);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('yt-dlp actualizado a $newVersion')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo actualizar yt-dlp: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _updatingYtDlp = false);
    }
  }

  String _formatRelative(DateTime when) {
    final diff = DateTime.now().difference(when);
    if (diff.inSeconds < 60) return 'hace instantes';
    if (diff.inMinutes < 60) return 'hace ${diff.inMinutes} min';
    if (diff.inHours < 24) return 'hace ${diff.inHours} h';
    if (diff.inDays < 7) return 'hace ${diff.inDays} d';
    return '${when.day}/${when.month}/${when.year}';
  }

  Future<void> _loadCacheSize() async {
    try {
      final support = await getApplicationSupportDirectory();
      final songsDir = Directory(p.join(support.path, 'songs'));
      if (!await songsDir.exists()) {
        setState(() => _cacheBytes = 0);
        return;
      }
      int total = 0;
      await for (final entity in songsDir.list(recursive: true)) {
        if (entity is File) {
          total += await entity.length();
        }
      }
      if (mounted) setState(() => _cacheBytes = total);
    } catch (_) {
      if (mounted) setState(() => _cacheBytes = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsServiceProvider);
    final themeCtrl = ref.watch(themeControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: ListView(
        children: [
          _SectionHeader(title: 'Apariencia'),
          SwitchListTile(
            secondary: const Icon(Icons.palette_outlined),
            title: const Text('Color del sistema (Material You)'),
            subtitle: const Text(
              'Usa el acento que Android genera a partir de tu fondo de '
              'pantalla. Disponible en Android 12+.',
            ),
            value: themeCtrl.useDynamicColor,
            onChanged: (v) => themeCtrl.setUseDynamicColor(v),
          ),
          _AccentColorPicker(
            controller: themeCtrl,
            onCustom: () => _pickCustomColor(context, themeCtrl),
          ),
          const Divider(height: 1),
          _SectionHeader(title: 'Almacenamiento'),
          ListTile(
            leading: const Icon(Icons.storage_rounded),
            title: const Text('Tamaño de caché'),
            subtitle: Text(_cacheBytes == null
                ? 'Calculando…'
                : formatBytes(_cacheBytes)),
          ),
          ListTile(
            leading: const Icon(Icons.auto_delete_outlined),
            title: const Text('Retención automática'),
            subtitle: Text(
              'Elimina canciones no escuchadas en más de ${settings.retentionDays} días (nunca las que tienen like o están en una playlist).',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _chooseRetention(context, settings),
          ),
          ListTile(
            leading: const Icon(Icons.cleaning_services_rounded),
            title: const Text('Limpiar caché ahora'),
            subtitle: const Text(
                'Borra todas las canciones descargadas que no tengan like '
                'ni estén en una playlist (ignora la retención).'),
            onTap: () => _runCleanup(context),
          ),
          ListTile(
            leading: const Icon(Icons.delete_forever_rounded,
                color: AppColors.error),
            title: const Text(
              'Borrar TODA la caché',
              style: TextStyle(color: AppColors.error),
            ),
            subtitle: const Text(
              'Elimina también favoritas y canciones en playlists. '
              'Habrá que volver a descargarlas para escucharlas sin red.',
            ),
            onTap: () => _wipeAll(context),
          ),
          const Divider(height: 1),
          _SectionHeader(title: 'Búsqueda'),
          ListTile(
            leading: const Icon(Icons.history_toggle_off_rounded),
            title: const Text('Limpiar historial de búsqueda'),
            onTap: () async {
              await ref
                  .read(settingsServiceProvider)
                  .clearSearchHistory();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Historial limpiado.')),
              );
            },
          ),
          const Divider(height: 1),
          _SectionHeader(title: 'Motor de descarga (yt-dlp)'),
          ListTile(
            leading: const Icon(Icons.memory_rounded),
            title: const Text('Versión de yt-dlp'),
            subtitle: Text(_ytDlpVersion ?? 'Cargando…'),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.autorenew_rounded),
            title: const Text('Auto-actualizar al abrir'),
            subtitle: Text(
              settings.ytDlpAutoUpdate
                  ? 'Comprobamos actualizaciones una vez al día en segundo plano. '
                      '${settings.ytDlpLastCheck == null ? 'Aún sin comprobar.' : 'Última: ${_formatRelative(settings.ytDlpLastCheck!)}.'}'
                  : 'Solo se actualizará cuando pulses el botón de abajo.',
            ),
            value: settings.ytDlpAutoUpdate,
            onChanged: (v) async {
              await settings.setYtDlpAutoUpdate(v);
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            leading: _updatingYtDlp
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: Padding(
                      padding: EdgeInsets.all(4),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : const Icon(Icons.system_update_alt_rounded),
            title: const Text('Actualizar yt-dlp ahora'),
            subtitle: const Text(
              'Descarga la última versión de yt-dlp sin recompilar la app. '
              'Útil si una canción falla tras un cambio de YouTube.',
            ),
            enabled: !_updatingYtDlp,
            onTap: _updatingYtDlp ? null : _updateYtDlp,
          ),
          const Divider(height: 1),
          _SectionHeader(title: 'Acerca de'),
          const ListTile(
            leading: Icon(Icons.info_outline_rounded),
            title: Text('Kasett'),
            subtitle:
                Text('Reproductor personal basado en YouTube.\nVersión 1.0.0'),
          ),
          const ListTile(
            leading: Icon(Icons.support_rounded),
            title: Text('¿La app no reproduce?'),
            subtitle: Text(
              'YouTube rota sus firmas cada pocas semanas. Cuando pase, '
              'pulsa "Actualizar yt-dlp" arriba; suele resolver el fallo '
              'en segundos sin tener que actualizar la app completa.',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickCustomColor(
    BuildContext context,
    ThemeController controller,
  ) async {
    var temp = context.accent;
    final chosen = await showDialog<Color>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        title: const Text('Color personalizado'),
        content: SingleChildScrollView(
          child: ColorPicker(
            pickerColor: temp,
            onColorChanged: (c) => temp = c,
            enableAlpha: false,
            displayThumbColor: true,
            hexInputBar: true,
            paletteType: PaletteType.hsvWithHue,
            labelTypes: const [],
            pickerAreaBorderRadius: BorderRadius.circular(12),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, temp),
            child: const Text('Aplicar'),
          ),
        ],
      ),
    );
    if (chosen != null) {
      await controller.setCustomAccent(chosen);
    }
  }

  Future<void> _chooseRetention(
    BuildContext context,
    SettingsService settings,
  ) async {
    const options = [3, 7, 14, 30, 90];
    final selected = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.surfaceElevated,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Borrar tras…',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
            for (final d in options)
              ListTile(
                title: Text('$d días'),
                trailing: d == settings.retentionDays
                    ? Icon(Icons.check_rounded, color: context.accent)
                    : null,
                onTap: () => Navigator.pop(context, d),
              ),
          ],
        ),
      ),
    );
    if (selected != null) {
      await settings.setRetentionDays(selected);
      if (!mounted) return;
      setState(() {});
    }
  }

  Set<String> _currentlyPlayingIds() {
    final controller = ref.read(audioPlayerControllerProvider);
    final current = controller.snapshot.current?.id;
    return current == null ? const {} : {current};
  }

  Future<void> _runCleanup(BuildContext context) async {
    final service = ref.read(cacheCleanupServiceProvider);
    final stats = await service.runCleanup(
      retention: Duration.zero,
      excludeIds: _currentlyPlayingIds(),
    );
    if (!context.mounted) return;
    final msg = stats.removedCount == 0
        ? 'No había canciones que borrar.'
        : 'Se eliminaron ${stats.removedCount} canciones '
            '(${formatBytes(stats.freedBytes)} liberados).';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    _invalidateLibraryViews();
    await _loadCacheSize();
  }

  Future<void> _wipeAll(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Borrar TODA la caché'),
        content: const Text(
          '¿Seguro? Se eliminarán todas las canciones descargadas incluidas '
          'las que tienen like o están en playlists. La canción que esté '
          'sonando ahora no se borrará.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            style:
                TextButton.styleFrom(foregroundColor: AppColors.error),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Borrar todo'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;

    final service = ref.read(cacheCleanupServiceProvider);
    final stats =
        await service.wipeAll(excludeIds: _currentlyPlayingIds());
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Se eliminaron ${stats.removedCount} canciones '
          '(${formatBytes(stats.freedBytes)} liberados).',
        ),
      ),
    );
    _invalidateLibraryViews();
    await _loadCacheSize();
  }

  void _invalidateLibraryViews() {
    ref
      ..invalidate(homeDataProvider)
      ..invalidate(playlistsProvider)
      ..invalidate(lib.libraryDownloadedQueryProvider)
      ..invalidate(lib.libraryLikedQueryProvider);
  }
}

/// Row of preset accent swatches plus a "custom" entry that opens a full
/// HSV picker with hex input. Selecting any swatch switches the app to a fixed
/// (non-dynamic) accent.
class _AccentColorPicker extends StatelessWidget {
  const _AccentColorPicker({
    required this.controller,
    required this.onCustom,
  });

  final ThemeController controller;
  final VoidCallback onCustom;

  static const List<Color> _presets = [
    Color(0xFF1DB954), // verde original
    Color(0xFF1E88E5), // azul
    Color(0xFF7C4DFF), // violeta
    Color(0xFFE53935), // rojo
    Color(0xFFFB8C00), // naranja
    Color(0xFFFFD600), // amarillo
    Color(0xFF00BCD4), // cian
    Color(0xFFEC407A), // rosa
    Color(0xFF26A69A), // teal
    Color(0xFF8D6E63), // marrón
  ];

  @override
  Widget build(BuildContext context) {
    final useDynamic = controller.useDynamicColor;
    final liveAccent = context.accent;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Opacity(
            opacity: useDynamic ? 0.45 : 1.0,
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final c in _presets)
                  _Swatch(
                    color: c,
                    selected: !useDynamic &&
                        controller.customAccent.toARGB32() == c.toARGB32(),
                    onTap: () => controller.setCustomAccent(c),
                  ),
                _CustomSwatch(
                  // Show the live colour when a non-preset custom colour is in
                  // use so the user sees their pick reflected here.
                  color: !useDynamic &&
                          !_presets.any((p) =>
                              p.toARGB32() == controller.customAccent.toARGB32())
                      ? liveAccent
                      : null,
                  onTap: onCustom,
                ),
              ],
            ),
          ),
          if (useDynamic)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                'Desactiva "Color del sistema" para elegir un color fijo.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: selected
              ? Border.all(color: AppColors.onSurface, width: 3)
              : null,
        ),
        child: selected
            ? Icon(Icons.check_rounded,
                size: 22, color: AppTheme.onColorFor(color))
            : null,
      ),
    );
  }
}

class _CustomSwatch extends StatelessWidget {
  const _CustomSwatch({required this.color, required this.onTap});

  /// Non-null when an off-preset custom colour is active (shows it as fill).
  final Color? color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = color != null;
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          gradient: active
              ? null
              : const SweepGradient(
                  colors: [
                    Color(0xFFE53935),
                    Color(0xFFFFD600),
                    Color(0xFF43A047),
                    Color(0xFF1E88E5),
                    Color(0xFF7C4DFF),
                    Color(0xFFE53935),
                  ],
                ),
          color: color,
          shape: BoxShape.circle,
          border: active
              ? Border.all(color: AppColors.onSurface, width: 3)
              : null,
        ),
        child: Icon(
          Icons.tune_rounded,
          size: 20,
          color: active ? AppTheme.onColorFor(color!) : Colors.white,
        ),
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
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        title.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              letterSpacing: 1.2,
              color: AppColors.onSurfaceMuted,
            ),
      ),
    );
  }
}
