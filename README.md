# Kasett 🎵

A Flutter-based YouTube music player with local caching and offline playback — built for personal use.

## Features

| Feature | Description |
|---|---|
| 🔍 **YouTube Search** | Search for any song using `youtube_explode_dart` |
| 🎵 **Audio Extraction** | Extracts the highest-quality audio stream (M4A/WebM) without downloading video |
| 💾 **Local Caching** | Songs are downloaded to device storage via `dio` and tracked in SQLite (`sqflite`) |
| 📴 **Offline Playback** | Once downloaded, songs play without an internet connection |
| 🗑️ **Cache Retention** | Cached songs older than **7 days** are deleted automatically on startup, unless marked as liked or in a playlist |
| ⏩ **Pre-fetching** | The next **3 songs** in the queue are downloaded in the background while you listen |
| 🎛️ **Background Playback** | Continues playing when the screen turns off or the app is backgrounded (`audio_service`) |
| ❤️ **Like Button** | Mark any song as liked — liked songs are never auto-deleted from cache |

## Project Structure

```
lib/
├── main.dart                         # Entry point + app theme
├── models/
│   └── song.dart                     # Song data model
├── services/
│   ├── audio_player_service.dart     # AudioHandler (just_audio + audio_service)
│   ├── cache_manager_service.dart    # Cache eviction + pre-fetch logic
│   ├── database_service.dart         # SQLite CRUD via sqflite
│   └── youtube_service.dart          # YouTube search + audio download
├── screens/
│   ├── home_screen.dart              # Search bar + results list
│   └── player_screen.dart            # Player controls + like button
└── widgets/
    └── song_tile.dart                # Reusable result/track tile
```

## Database Schema

Table: `cached_songs`

| Column | Type | Notes |
|---|---|---|
| `id` | TEXT PK | YouTube video ID |
| `title` | TEXT | Video title |
| `artist` | TEXT | Channel/uploader name |
| `thumbnail` | TEXT | High-res thumbnail URL |
| `file_path` | TEXT | Local path to audio file |
| `downloaded_at` | TEXT | ISO-8601 timestamp |
| `is_liked` | INTEGER | `1` = liked (never auto-deleted) |
| `is_in_playlist` | INTEGER | `1` = in playlist (never auto-deleted) |

## Getting Started

### Prerequisites

- Flutter SDK ≥ 3.0.0
- Android SDK 21+ or iOS 12+

### Run

```bash
flutter pub get
flutter run
```

### Build (release APK)

```bash
flutter build apk --release
```

## Dependencies

| Package | Purpose |
|---|---|
| `youtube_explode_dart` | YouTube search & audio stream extraction |
| `just_audio` | Local & streamed audio playback |
| `audio_service` | Background playback + media notification |
| `sqflite` | SQLite database for cache metadata |
| `dio` | Fast HTTP file downloads |
| `path_provider` | Platform-aware storage directories |
| `path` | File path utilities |

## Why Apps Like This Stop Working

YouTube periodically rotates the cryptographic signatures used to protect media
URLs (the "n-parameter" obfuscation). When that happens, `youtube_explode_dart`
usually publishes an updated version within days. If the app stops playing audio,
run:

```bash
flutter pub upgrade youtube_explode_dart
flutter run
```

and that typically fixes it.
