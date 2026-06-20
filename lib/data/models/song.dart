import 'package:flutter/foundation.dart';

/// Core song model shared by search results and cached entries.
///
/// A `Song` can come from YouTube (no local file yet) or from the cache
/// (file_path populated). Equality is based on [id] (YouTube video id).
@immutable
class Song {
  const Song({
    required this.id,
    required this.title,
    required this.artist,
    this.thumbnailUrl,
    this.durationMs,
    this.filePath,
    this.fileSizeBytes,
    this.downloadedAt,
    this.lastPlayedAt,
    this.isLiked = false,
    this.isInPlaylist = false,
  });

  final String id;
  final String title;
  final String artist;
  final String? thumbnailUrl;
  final int? durationMs;
  final String? filePath;
  final int? fileSizeBytes;
  final DateTime? downloadedAt;
  final DateTime? lastPlayedAt;
  final bool isLiked;
  final bool isInPlaylist;

  bool get isDownloaded => filePath != null && filePath!.isNotEmpty;

  Song copyWith({
    String? title,
    String? artist,
    String? thumbnailUrl,
    int? durationMs,
    String? filePath,
    int? fileSizeBytes,
    DateTime? downloadedAt,
    DateTime? lastPlayedAt,
    bool? isLiked,
    bool? isInPlaylist,
  }) {
    return Song(
      id: id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      durationMs: durationMs ?? this.durationMs,
      filePath: filePath ?? this.filePath,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      downloadedAt: downloadedAt ?? this.downloadedAt,
      lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
      isLiked: isLiked ?? this.isLiked,
      isInPlaylist: isInPlaylist ?? this.isInPlaylist,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'title': title,
        'artist': artist,
        'thumbnail_url': thumbnailUrl,
        'duration_ms': durationMs,
        'file_path': filePath,
        'file_size_bytes': fileSizeBytes,
        'downloaded_at': downloadedAt?.millisecondsSinceEpoch,
        'last_played_at': lastPlayedAt?.millisecondsSinceEpoch,
        'is_liked': isLiked ? 1 : 0,
        'is_in_playlist': isInPlaylist ? 1 : 0,
      };

  factory Song.fromMap(Map<String, Object?> map) {
    return Song(
      id: map['id'] as String,
      title: (map['title'] as String?) ?? '',
      artist: (map['artist'] as String?) ?? '',
      thumbnailUrl: map['thumbnail_url'] as String?,
      durationMs: map['duration_ms'] as int?,
      filePath: map['file_path'] as String?,
      fileSizeBytes: map['file_size_bytes'] as int?,
      downloadedAt: _toDate(map['downloaded_at']),
      lastPlayedAt: _toDate(map['last_played_at']),
      isLiked: (map['is_liked'] as int? ?? 0) == 1,
      isInPlaylist: (map['is_in_playlist'] as int? ?? 0) == 1,
    );
  }

  static DateTime? _toDate(Object? value) {
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is Song && other.id == id);

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'Song($id, $title - $artist)';
}
