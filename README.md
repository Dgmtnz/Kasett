# Kasett

An open-source, Spotify-inspired YouTube music player for Android — with local caching, offline playback, and a personal-library feel.

When looking for a simple way to listen to YouTube music on my phone without ads, with downloads that survive spotty connectivity, and without relying on fragile in-app extractors that break every few weeks, I kept hitting the same wall: either closed apps, subscription paywalls, or projects that died the moment YouTube rotated a signature. Kasett was built to solve that — a clean, fast player that downloads audio locally, keeps working offline, and can recover from YouTube changes without reinstalling the whole app.

Flutter · Android · Personal use

## Features

- **YouTube search** — Find any song or artist; results come from embedded **yt-dlp** (not a brittle Dart-only extractor).
- **Mix / autoplay queue** — Selecting a track seeds the queue with YouTube recommendations (radio-style mix), not just the rest of the search results.
- **Continuous playback** — When you reach the end of a playlist or mix, Kasett automatically appends another chunk of recommended songs (session-only for user playlists; nothing is written to disk permanently).
- **Local caching** — Audio is downloaded to device storage and tracked in SQLite (`sqflite`).
- **Offline playback** — Once cached, songs play without a network connection.
- **Smart retention** — Cached songs older than the configured window are removed on startup, unless they are liked or belong to a playlist.
- **Pre-fetching** — Upcoming tracks in the queue are downloaded sequentially in the background to reduce stalls and anti-bot triggers.
- **Background playback** — Keeps playing with the screen off or the app in the background (`audio_service`).
- **Android Auto** — Browsable media tree (recent, liked, downloaded, playlists) on compatible head units.
- **Landscape split view** — In horizontal orientation, navigation on the left and the full player on the right.
- **Configurable accent colour** — Material You dynamic colour by default (Android 12+), plus preset swatches and a 2D HSV picker with hex input in Settings.
- **In-app yt-dlp updates** — Update the download engine from Settings without recompiling or reinstalling the APK; optional daily auto-check on launch.
- **yt-dlp recovery** — On playback/download errors, Kasett can restart and refresh yt-dlp automatically and offers a manual **Reiniciar yt-dlp** button in the player.

## Target Environment

| Component | Supported |
|---|---|
| OS | Android 7.0+ (API 24+) |
| Architectures | `arm64-v8a`, `armeabi-v7a`, `x86_64` (split APKs) |
| Dynamic colour | Android 12+ (Material You wallpaper palette) |
| Android Auto | Physical head units & DHU; sideloaded builds may need developer “Unknown sources” |
| iOS | Not supported (engine is Android-native via `youtubedl-android`) |

## Controls

| Action | Behaviour |
|---|---|
| Tap a search result | Play immediately and build a Mix queue |
| Mini player tap | Open full player |
| Like / playlist | Persisted in SQLite; liked & playlist tracks skip auto-deletion |
| Settings → Actualizar yt-dlp | Pull latest yt-dlp Python sources in-app |
| Settings → Apariencia | Toggle Material You accent or pick a custom colour |

## Installation

### Prerequisites

- Flutter SDK ≥ 3.11
- Android SDK (API 24+)

### Run (debug)

```bash
git clone <your-repo-url>
cd ChinchaRabinchaApp
flutter pub get
flutter run
```

### Build (release APK, split per ABI)

```bash
flutter build apk --release --split-per-abi
```

Outputs land in `build/app/outputs/flutter-apk/` — use `app-arm64-v8a-release.apk` on most modern phones.

## Project Structure

```
lib/
├── main.dart                    # Bootstrap, AudioService, Riverpod overrides
├── app/
│   ├── app.dart                 # MaterialApp + DynamicColorBuilder
│   └── app_router.dart          # GoRouter shell + landscape split view
├── core/
│   ├── theme/                   # Dark theme, accent controller
│   ├── navigation/              # Safe player navigation helpers
│   └── widgets/                 # Song tiles, mini player, empty states
├── data/
│   ├── models/                  # Song, Playlist
│   └── database/                # SQLite DAOs
├── features/
│   ├── home/                    # Recents & quick access
│   ├── search/                  # YouTube search + Mix seeding
│   ├── library/                 # Liked, downloaded, playlists
│   ├── player/                  # Full player + options sheet
│   ├── playlists/               # CRUD + add-to-playlist sheet
│   ├── settings/                # Cache, yt-dlp, appearance
│   └── splash/                  # Branded splash (logo on accent square)
├── providers/                   # Riverpod DI
└── services/
    ├── ytdlp_service.dart       # Dart ↔ Kotlin MethodChannel
    ├── youtube_service.dart     # Search / mix façade
    ├── audio_player_controller.dart
    ├── cr_audio_handler.dart    # Android Auto media browser
    ├── download_service.dart
    ├── prefetch_service.dart
    └── cache_cleanup_service.dart

android/.../YtDlpBridge.kt         # Native yt-dlp bridge (youtubedl-android)
```

## Configuration

Most behaviour is controlled from **Settings** inside the app:

| Setting | What it does |
|---|---|
| Retención automática | Days before unused cache entries are eligible for cleanup |
| Limpiar caché / Borrar TODA la caché | Manual cache wipe (with safeguards for liked/playlist tracks) |
| Auto-actualizar yt-dlp al abrir | Daily background check for a newer yt-dlp |
| Actualizar yt-dlp ahora | Force an immediate in-app update |
| Color del sistema (Material You) | Follow wallpaper-derived accent (Android 12+) |
| Colour presets / custom picker | Fixed accent via swatches or HSV + hex |

Persistent values are stored with `shared_preferences`; song metadata and paths live in SQLite under app support storage.

## Why Apps Like This Stop Working

YouTube changes its player internals, API shapes, and anti-bot rules often — sometimes several times a month. Downloaders and extractors (including **yt-dlp**) need matching updates; when they lag behind, searches fail, streams 403, or you see errors like *“Sign in to confirm you're not a bot”*.

Historically the only fix was to wait for a new app release or rebuild with updated dependencies. **Kasett avoids that for the download engine:** the embedded **yt-dlp** stack can be refreshed **from inside the running app** (Settings → **Actualizar yt-dlp ahora**), with an optional **auto-update on launch** (throttled to once per day). If playback still fails, the player can **restart yt-dlp** automatically and retry, and you can trigger **Reiniciar yt-dlp** manually from the error banner — often enough to recover without reinstalling the APK.

If problems persist after an in-app update, check that you are on the latest Kasett build; the native bridge or Flutter UI may still need a full app update.

## Credits & Acknowledgments

Kasett would not work without the excellent work of these projects and their maintainers:

| Project | Role in Kasett | Notes |
|---|---|---|
| [**youtubedl-android**](https://github.com/yausername/youtubedl-android) | Embeds Python + **yt-dlp** on Android | Original library by **yausername** |
| [**youtubedl-android (junkfood02 fork)**](https://github.com/junkfood02/youtubedl-android) | Actively maintained fork used in this app (`io.github.junkfood02.youtubedl-android`) | In-app update channel, stable packaging |
| [**yt-dlp**](https://github.com/yt-dlp/yt-dlp) | YouTube search, mix extraction, audio download | Updated in-app via the bridge above |
| **Flutter** ecosystem | UI, state (`flutter_riverpod`), routing (`go_router`), playback (`just_audio`, `audio_service`) | — |

Thank you to the **youtubedl-android** and **yt-dlp** communities for keeping independent clients viable as YouTube evolves.

## Author

Diego Martinez Fernandez — [@Dgmtnz](https://github.com/Dgmtnz)

## License

Personal / private project. Third-party components (including **yt-dlp** and **youtubedl-android**) are subject to their own licenses — review those repositories before redistribution.

---

# Kasett (Español)

Reproductor de música inspirado en Spotify para Android, basado en YouTube, con caché local y reproducción sin conexión.

Cuando busqué una forma sencilla de escuchar música de YouTube en el móvil sin anuncios, con descargas que aguanten mala cobertura y sin depender de extractores frágiles que se rompen cada pocas semanas, siempre acababa en lo mismo: apps cerradas, suscripciones o proyectos que morían en cuanto YouTube cambiaba una firma. Kasett nació para eso — un reproductor limpio y rápido que descarga el audio en local, sigue funcionando offline y puede recuperarse de los cambios de YouTube **sin reinstalar la app entera**.

## Características

- **Búsqueda en YouTube** — Cualquier canción o artista; los resultados usan **yt-dlp** embebido.
- **Cola tipo Mix** — Al elegir una pista se rellena la cola con recomendaciones de YouTube, no solo con el resto de la búsqueda.
- **Reproducción continua** — Al llegar al final de una playlist o mix, se añade otro bloque de recomendaciones (en playlists propias solo en sesión, sin guardar en disco).
- **Caché local** — El audio se guarda en el dispositivo y se indexa en SQLite.
- **Modo offline** — Las canciones descargadas suenan sin red.
- **Retención inteligente** — Las descargas antiguas se purgan salvo que tengan like o estén en una playlist.
- **Pre-descarga** — Las siguientes pistas de la cola se descargan en segundo plano de forma secuencial.
- **Reproducción en segundo plano** — Sigue sonando con la pantalla apagada (`audio_service`).
- **Android Auto** — Árbol de medios (recientes, favoritas, descargadas, playlists).
- **Vista dividida en horizontal** — Navegación a la izquierda y reproductor a la derecha.
- **Color de acento configurable** — Material You por defecto (Android 12+), presets y selector 2D con hexadecimal en Ajustes.
- **Actualización de yt-dlp en la app** — Desde Ajustes, sin recompilar ni reinstalar el APK; comprobación automática opcional al abrir.
- **Recuperación de yt-dlp** — Ante errores, reinicio automático con reintento y botón manual **Reiniciar yt-dlp** en el reproductor.

## Entorno objetivo

| Componente | Soportado |
|---|---|
| SO | Android 7.0+ (API 24+) |
| Arquitecturas | `arm64-v8a`, `armeabi-v7a`, `x86_64` |
| Color dinámico | Android 12+ (paleta del fondo de pantalla) |
| Android Auto | Radios compatibles y DHU; APKs sideload pueden requerir “Fuentes desconocidas” |
| iOS | No soportado (motor nativo Android) |

## Instalación

```bash
flutter pub get
flutter run
```

APK de release (por ABI):

```bash
flutter build apk --release --split-per-abi
```

## Por qué apps así dejan de funcionar

YouTube cambia a menudo su reproductor, las APIs y las medidas anti-bot. Los extractores (**yt-dlp** incluido) necesitan actualizaciones; cuando van retrasados aparecen fallos de búsqueda, errores 403 o mensajes del tipo *“Sign in to confirm you're not a bot”*.

Antes la única solución era esperar una nueva versión de la app o recompilar dependencias. **Kasett incluye un mecanismo para actualizar yt-dlp con la app ya instalada y en uso:** en **Ajustes → Actualizar yt-dlp ahora** (y opcionalmente **auto-actualizar al abrir**, una vez al día). Si sigue fallando la reproducción, la app puede **reiniciar yt-dlp** sola y reintentar, o puedes pulsar **Reiniciar yt-dlp** en el banner de error — muchas veces basta para volver a funcionar sin reinstalar el APK.

Si tras actualizar yt-dlp en la app el problema continúa, conviene instalar la última build de Kasett; el puente nativo o la interfaz pueden necesitar una actualización completa.

## Créditos y agradecimientos

| Proyecto | Uso en Kasett |
|---|---|
| [**youtubedl-android**](https://github.com/yausername/youtubedl-android) | Python + **yt-dlp** en Android (yausername) |
| [**youtubedl-android (fork junkfood02)**](https://github.com/junkfood02/youtubedl-android) | Fork mantenido usado en esta app |
| [**yt-dlp**](https://github.com/yt-dlp/yt-dlp) | Búsqueda, mix y descarga de audio |
| Ecosistema **Flutter** | UI, estado, audio en segundo plano |

Gracias a las comunidades de **youtubedl-android** y **yt-dlp** por mantener clientes independientes viables.

## Autor

Diego Martinez Fernandez — [@Dgmtnz](https://github.com/Dgmtnz)

## Licencia

Proyecto personal / privado. Los componentes de terceros tienen sus propias licencias.
