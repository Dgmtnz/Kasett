# Kasett — Technical Notes

## Local Build & Test Environment

- **Flutter SDK:** `/home/dgmtnz/flutter/bin`
- **Android SDK:** `$HOME/Android/Sdk`
- **JDK for Gradle 8.14:** Use `/home/dgmtnz/.jdks/temurin-21`. Do **not** use `/opt/android-studio/jbr` (OpenJDK 25.0.4), which fails immediately under Gradle 8.14.
- **Note on Gradle wrapper:** `android/gradlew` is not tracked in git; use `flutter build apk` (or invoke the cached Gradle 8.14 binary directly when running targeted Android tasks).

### Verified Commands

```bash
export PATH="$HOME/flutter/bin:$HOME/Android/Sdk/platform-tools:$PATH"
export JAVA_HOME="/home/dgmtnz/.jdks/temurin-21"
export ANDROID_HOME="$HOME/Android/Sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub
# Release split APKs:
flutter build apk --release --split-per-abi
```

## Architecture & Critical Gotchas

### `just_audio` `AudioPlayer.play()` Semantics
- On Android, `AudioPlayer.play()` returns a `Future` that does **not** complete until playback is paused, stopped, or finishes.
- Never `await _player.play()` inside `AudioPlayerController._playInternal()` or `resume()`. Fire-and-forget with error logging (`unawaited(_player.play().catchError(...))`) so `playQueue()` returns immediately and prefetch + background Mix seeding run while the current track is playing.
- Guard async queue transitions with `_playSeq`, `_queueGen`, `_completedSeq`, and `_disposed` so stale downloads, duplicate `ProcessingState.completed` events, or slow Mix fetches cannot overwrite a newer queue or force `paused`.

### Android Auto (`CrAudioHandler` & `audio_service` 0.18.18)
- **No `parentMediaId` in `playFromMediaId` extras:** Android Auto only forwards `mediaId` (not `extras['parentMediaId']`). Browse leaves encode their parent node directly as `ctx::<parentId>::song_<videoId>` (`CrAudioHandler.contextualMediaId` / `parseSongMediaId`), allowing `playFromMediaId` to reconstruct the full playlist or category queue starting at the tapped song.
- **Keep root tabs <= 4:** `_rootChildren()` exposes 4 top-level tabs (`Recientes`, `Favoritos`, `Descargadas`, `Listas`). The quick browse entry `cat_add_to_playlist` lives inside `cat_playlists` (`Listas`).
- **Auto-Mix activation:** `AudioPlayerController.playQueue(..., autoSeedMix: true)` seeds a YouTube Mix automatically even for single-song queues (e.g., direct `song_<id>`, 1-song playlist, or single-match voice search). `SearchScreen` passes `autoSeedMix: false` because it manages its own Mix fetch with search-results fallback.
- **Preventing Now Playing background flicker:** `AudioPlayerController` notifies listeners on every ~200ms `positionStream` tick and on download progress updates. Calling `mediaItem.add(...)` repeatedly triggers `audio_service._observeMediaItem` -> `AudioService.setMetadata`, cancelling in-flight artwork loads and forcing Android Auto's Now Playing view to repeatedly reload/crossfade the blurred artwork background.
  - `CrAudioHandler._syncFromController()` deduplicates `mediaItem` (semantic fields + 1s duration tolerance), `queue`, and `playbackState` (publishing only on state/control/media/queueIndex changes, explicit seeks via `controller.seekSeq`, or >1.5s position discontinuities).
- **Custom actions (Like, Shuffle & Playlists):**
  - `MediaControl.custom` icons reference white 24dp vector drawables in `android/app/src/main/res/drawable/`: `ic_aa_favorite`, `ic_aa_favorite_border`, `ic_aa_shuffle`, `ic_aa_shuffle_on`, `ic_aa_playlist_add`, `ic_aa_playlist_add_check`.
  - Keep `androidCompactActionIndices: const [0, 1, 2]` (in `audio_service`, compact indices apply to `nativeActions`, while `MediaControl.custom` maps to `PlaybackStateCompat.CustomAction`).
  - Vary both `androidIcon` and `label` when toggling state so `MediaControl.operator ==` and `AudioService.java` propagate UI updates.
- **No-repeat Shuffle mode (`AudioPlayerController` & `CrAudioHandler`):**
  - Persisted via `SettingsService.shuffleEnabled` (`'shuffle_enabled'`).
  - `AudioPlayerController` maintains deduplicated `_originalQueue` and `_playedInSession` so Fisher-Yates shuffling (`playShuffled`, `playQueue(..., shuffle:)`, live `setShuffleEnabled`/`toggleShuffle`) never repeats already-heard songs (including across `ON -> OFF -> navigate -> ON` transitions) and restores canonical order cleanly when disabled.
  - Android Auto exposes both `setShuffleMode` + `MediaControl.custom` (`kasett.toggle_shuffle`) on Now Playing and playable `shuffle::<parentId>` (`Reproducir en aleatorio`) entries inside `playlist_<id>`, `cat_liked`, and `cat_downloaded` when `songs.length > 1`.
- **Cold-start `YtDlpBridge` registration:** When Android Auto launches `AudioService` without opening `MainActivity`, `AudioServicePlugin.getFlutterEngine` creates the engine headlessly. `KasettApplication` pre-warms that shared engine and attaches `YtDlpBridge` once via `YtDlpBridgeRegistry` (shared with `MainActivity.configureFlutterEngine`), so online Mix seeding and downloads of uncached tracks work on Android Auto cold start.

### Reactive DB Synchronization
- `CachedSongsDao.changes` (`SongChangeKind`) and `PlaylistsDao.changes` (`PlaylistChangeEvent`) broadcast SQLite mutations so Riverpod providers (`homeDataProvider`, `libraryLikedQueryProvider`, `libraryDownloadedQueryProvider`, `playlistsProvider`, `playlistSongsProvider`, `playlistsForSongProvider`) and `CrAudioHandler` (`subscribeToChildren` notifications + custom actions) stay synchronized regardless of whether changes originate from the phone UI or Android Auto.
