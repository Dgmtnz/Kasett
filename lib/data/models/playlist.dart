import 'package:flutter/foundation.dart';

@immutable
class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    required this.createdAt,
    this.songCount = 0,
  });

  final int id;
  final String name;
  final DateTime createdAt;
  final int songCount;

  factory Playlist.fromMap(Map<String, Object?> map) {
    return Playlist(
      id: map['id'] as int,
      name: map['name'] as String,
      createdAt:
          DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      songCount: (map['song_count'] as int?) ?? 0,
    );
  }

  Playlist copyWith({String? name, int? songCount}) => Playlist(
        id: id,
        name: name ?? this.name,
        createdAt: createdAt,
        songCount: songCount ?? this.songCount,
      );
}
