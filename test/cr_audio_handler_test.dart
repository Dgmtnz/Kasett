import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:chincharabincha/data/models/song.dart';
import 'package:chincharabincha/services/audio_player_controller.dart';
import 'package:chincharabincha/services/cr_audio_handler.dart';
import 'package:chincharabincha/services/download_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_fakes.dart';

Future<void> _flushMicrotasks() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('CrAudioHandler mediaId helpers', () {
    test('contextualMediaId / parseSongMediaId / songIdFromMediaId', () {
      final ctxId = CrAudioHandler.contextualMediaId('playlist_7', 'abc_123');
      expect(ctxId, 'ctx::playlist_7::song_abc_123');

      final parsedCtx = CrAudioHandler.parseSongMediaId(ctxId);
      expect(parsedCtx?.parentId, 'playlist_7');
      expect(parsedCtx?.songId, 'abc_123');
      expect(CrAudioHandler.songIdFromMediaId(ctxId), 'abc_123');

      final parsedPlain = CrAudioHandler.parseSongMediaId('song_xyz');
      expect(parsedPlain?.parentId, isNull);
      expect(parsedPlain?.songId, 'xyz');
      expect(CrAudioHandler.songIdFromMediaId('song_xyz'), 'xyz');

      expect(CrAudioHandler.parseSongMediaId('cat_liked'), isNull);
      expect(CrAudioHandler.parseSongMediaId('song_'), isNull);
      expect(CrAudioHandler.parseSongMediaId('ctx::::song_abc'), isNull);
      expect(CrAudioHandler.songIdFromMediaId('playlist_1'), isNull);
      expect(
        CrAudioHandler.shuffleMediaId('playlist_7'),
        'shuffle::playlist_7',
      );
      expect(CrAudioHandler.parseSongMediaId('shuffle::playlist_7'), isNull);
    });
  });

  group('CrAudioHandler Android Auto fixes', () {
    late FakeAudioPlayer player;
    late FakeCachedSongsDao dao;
    late FakePlaylistsDao playlistsDao;
    late FakeDownloadService downloadService;
    late FakePrefetchService prefetchService;
    late AudioPlayerController controller;
    late CrAudioHandler handler;
    late DateTime fakeNow;
    late List<String> mixSeeds;
    late List<Song> mixResults;
    late List<String> onlineQueries;
    late List<Song> onlineResults;

    void createStack({
      DownloadBehavior? onDownload,
      bool initialShuffleEnabled = false,
      Random? random,
    }) {
      fakeNow = DateTime(2026, 5, 1, 12, 0, 0);
      mixSeeds = [];
      mixResults = [makeSong('mix_1'), makeSong('mix_2')];
      onlineQueries = [];
      onlineResults = [];
      player = FakeAudioPlayer();
      dao = FakeCachedSongsDao();
      playlistsDao = FakePlaylistsDao(dao);
      downloadService = FakeDownloadService(onDownload: onDownload);
      prefetchService = FakePrefetchService(downloadService);
      controller = AudioPlayerController(
        downloadService: downloadService,
        dao: dao,
        prefetchService: prefetchService,
        player: player,
        initialShuffleEnabled: initialShuffleEnabled,
        random: random,
        relatedFetcher: (seedId) async {
          mixSeeds.add(seedId);
          return mixResults;
        },
      );
      handler = CrAudioHandler(
        controller: controller,
        cachedSongsDao: dao,
        playlistsDao: playlistsDao,
        searchFetcher: (q) async {
          onlineQueries.add(q);
          return onlineResults;
        },
        now: () => fakeNow,
      );
    }

    tearDown(() async {
      handler.dispose();
      controller.dispose();
      await playlistsDao.close();
      await dao.close();
    });

    test('root browse tree exposes the 4 expected category tabs', () async {
      createStack();
      final rootItems = await handler.getChildren(AudioService.browsableRootId);
      expect(
        rootItems.map((m) => (m.id, m.title, m.playable)),
        [
          ('cat_recent', 'Recientes', false),
          ('cat_liked', 'Favoritos', false),
          ('cat_downloaded', 'Descargadas', false),
          ('cat_playlists', 'Listas', false),
        ],
      );
    });

    test(
      'selecting a song from a playlist plays the full playlist at tapped index without extras',
      () async {
        createStack();
        final s1 = makeSong('s1');
        final s2 = makeSong('s2');
        final s3 = makeSong('s3');
        final s4 = makeSong('s4');
        final pl = await playlistsDao.create('Road Trip');
        for (final s in [s1, s2, s3, s4]) {
          await playlistsDao.addSong(playlistId: pl.id, song: s);
        }

        final children = await handler.getChildren('playlist_${pl.id}');
        expect(children.map((m) => m.id), [
          'shuffle::playlist_${pl.id}',
          'ctx::playlist_${pl.id}::song_s1',
          'ctx::playlist_${pl.id}::song_s2',
          'ctx::playlist_${pl.id}::song_s3',
          'ctx::playlist_${pl.id}::song_s4',
        ]);

        // Tap the 2nd song without passing any extras (mirrors Android Auto).
        await handler.playFromMediaId(children[2].id);
        await _flushMicrotasks();

        expect(controller.snapshot.current?.id, 's2');
        expect(controller.snapshot.queueIndex, 1);
        expect(
          controller.snapshot.queue.take(4).map((s) => s.id),
          ['s1', 's2', 's3', 's4'],
        );
        expect(handler.mediaItem.value?.id, 'ctx::playlist_${pl.id}::song_s2');

        // getMediaItem resolves contextual IDs cleanly as well.
        final item = await handler.getMediaItem(children[3].id);
        expect(item?.id, children[3].id);
        expect(item?.title, s3.title);
      },
    );

    test(
      'cat_liked, cat_downloaded, cat_recent, and recent root load full context queue at tapped index',
      () async {
        createStack();
        final s1 = makeSong(
          's1',
          isLiked: true,
          lastPlayedAt: DateTime(2026, 5, 1, 10, 0),
        );
        final s2 = makeSong(
          's2',
          isLiked: true,
          lastPlayedAt: DateTime(2026, 5, 1, 11, 0),
        );
        final s3 = makeSong(
          's3',
          isLiked: false,
          lastPlayedAt: DateTime(2026, 5, 1, 9, 0),
        );
        dao
          ..seed(s1)
          ..seed(s2)
          ..seed(s3);

        // Favoritos (prepends shuffle::cat_liked when >1 songs)
        final likedChildren = await handler.getChildren('cat_liked');
        expect(likedChildren.length, 3);
        expect(likedChildren.first.id, 'shuffle::cat_liked');
        await handler.playFromMediaId(likedChildren[2].id);
        await _flushMicrotasks();
        expect(controller.snapshot.current?.id, 's2');
        expect(controller.snapshot.queue.take(2).map((s) => s.id), ['s1', 's2']);
        expect(handler.mediaItem.value?.id, 'ctx::cat_liked::song_s2');

        // Descargadas (prepends shuffle::cat_downloaded when >1 songs)
        final dlChildren = await handler.getChildren('cat_downloaded');
        expect(dlChildren.length, 4);
        expect(dlChildren.first.id, 'shuffle::cat_downloaded');
        await handler.playFromMediaId(dlChildren[3].id);
        await _flushMicrotasks();
        expect(controller.snapshot.current?.id, 's3');
        expect(controller.snapshot.queueIndex, 2);
        expect(handler.mediaItem.value?.id, 'ctx::cat_downloaded::song_s3');

        // Recientes (ordered DESC by lastPlayedAt)
        final recentChildren = await handler.getChildren('cat_recent');
        expect(recentChildren.map((m) => m.id).first, startsWith('ctx::cat_recent::song_'));
        await handler.playFromMediaId(recentChildren[1].id);
        await _flushMicrotasks();
        expect(controller.snapshot.queueIndex, 1);
        expect(
          handler.mediaItem.value?.id,
          startsWith('ctx::cat_recent::song_'),
        );

        // AudioService.recentRootId
        final rootRecent = await handler.getChildren(AudioService.recentRootId);
        expect(rootRecent.first.id, startsWith('ctx::recent::song_'));
        await handler.playFromMediaId(rootRecent[1].id);
        await _flushMicrotasks();
        expect(controller.snapshot.queueIndex, 1);
        expect(handler.mediaItem.value?.id, startsWith('ctx::recent::song_'));
      },
    );

    test(
      'single-song playback in Android Auto immediately activates auto-Mix',
      () async {
        createStack();
        final solo = makeSong('solo');
        dao.seed(solo);

        // 1. Plain song_<id>
        await handler.playFromMediaId('song_solo');
        await _flushMicrotasks();
        expect(mixSeeds, ['solo']);
        expect(
          controller.snapshot.queue.map((s) => s.id),
          ['solo', 'mix_1', 'mix_2'],
        );
        expect(
          handler.queue.value.map((m) => m.id),
          ['song_solo', 'song_mix_1', 'song_mix_2'],
        );

        // 2. 1-song playlist also triggers auto-Mix while preserving context on seed
        mixSeeds.clear();
        final pl = await playlistsDao.create('Solo List');
        await playlistsDao.addSong(playlistId: pl.id, song: solo);
        final plChildren = await handler.getChildren('playlist_${pl.id}');
        await handler.playFromMediaId(plChildren.single.id);
        await _flushMicrotasks();
        expect(mixSeeds, ['solo']);
        expect(
          controller.snapshot.queue.map((s) => s.id),
          ['solo', 'mix_1', 'mix_2'],
        );
        expect(
          handler.mediaItem.value?.id,
          'ctx::playlist_${pl.id}::song_solo',
        );
      },
    );

    test(
      'playFromSearch handles playlist match, local cache match, online fallback, and empty query',
      () async {
        createStack();
        final s1 = makeSong('s1', title: 'Bohemian Rhapsody', artist: 'Queen');
        final s2 = makeSong('s2', title: 'Another One', artist: 'Queen');
        final s3 = makeSong('s3', title: 'Chill Track', artist: 'LoFi');
        dao
          ..seed(s1)
          ..seed(s2)
          ..seed(s3);
        final pl = await playlistsDao.create('Gym Mix');
        await playlistsDao.addSong(playlistId: pl.id, song: s3);
        await playlistsDao.addSong(playlistId: pl.id, song: s2);

        // 1. Playlist name match (case-insensitive)
        await handler.playFromSearch('gym mix');
        await _flushMicrotasks();
        expect(controller.snapshot.current?.id, 's3');
        expect(controller.snapshot.queue.take(2).map((s) => s.id), ['s3', 's2']);

        // 2. Local song match (single match -> triggers auto-Mix)
        mixSeeds.clear();
        await handler.playFromSearch('bohemian');
        await _flushMicrotasks();
        expect(controller.snapshot.current?.id, 's1');
        expect(mixSeeds, ['s1']);
        expect(
          controller.snapshot.queue.map((s) => s.id),
          ['s1', 'mix_1', 'mix_2'],
        );

        // 3. Online fallback when nothing matches locally
        mixSeeds.clear();
        final remote = makeSong('yt_remote', title: 'Remote Hit');
        onlineResults = [remote, makeSong('yt_other')];
        await handler.playFromSearch('remote hit');
        await _flushMicrotasks();
        expect(onlineQueries, ['remote hit']);
        expect(controller.snapshot.current?.id, 'yt_remote');
        expect(mixSeeds, ['yt_remote']);
        expect(
          controller.snapshot.queue.map((s) => s.id),
          ['yt_remote', 'mix_1', 'mix_2'],
        );

        // 4. Empty query resumes when a track is paused
        await handler.pause();
        await _flushMicrotasks();
        expect(controller.isPlaying, isFalse);
        await handler.playFromSearch('   ');
        await _flushMicrotasks();
        expect(controller.isPlaying, isTrue);

        // 5. Empty query when stopped falls back to Recientes
        await handler.stop();
        await _flushMicrotasks();
        expect(controller.currentSong, isNull);
        await handler.playFromSearch('');
        await _flushMicrotasks();
        expect(controller.currentSong, isNotNull);
        expect(controller.isPlaying, isTrue);
      },
    );

    test(
      'like custom action and setRating persist to DAO, sync controller, flip controls, and notify cat_liked',
      () async {
        createStack();
        final s1 = makeSong('s1', isLiked: false);
        dao.seed(s1);

        final likedNotifications = <Map<String, dynamic>>[];
        final sub = handler
            .subscribeToChildren('cat_liked')
            .skip(1)
            .listen(likedNotifications.add);
        addTearDown(sub.cancel);

        await handler.playFromMediaId('song_s1');
        await _flushMicrotasks();

        MediaControl findLikeControl() => handler.playbackState.value.controls
            .firstWhere((c) => c.customAction?.name == CrAudioHandler.customActionToggleLike);

        expect(findLikeControl().androidIcon, 'drawable/ic_aa_favorite_border');
        expect(findLikeControl().label, 'Me gusta');
        expect(handler.mediaItem.value?.rating, const Rating.newHeartRating(false));

        // Like via customAction
        await handler.customAction(CrAudioHandler.customActionToggleLike);
        await _flushMicrotasks();

        expect((await dao.getById('s1'))?.isLiked, isTrue);
        expect(controller.currentSong?.isLiked, isTrue);
        expect(findLikeControl().androidIcon, 'drawable/ic_aa_favorite');
        expect(findLikeControl().label, 'Quitar de favoritos');
        expect(handler.mediaItem.value?.rating, const Rating.newHeartRating(true));
        expect(likedNotifications, isNotEmpty);

        // Unlike via setRating
        likedNotifications.clear();
        await handler.setRating(const Rating.newHeartRating(false));
        await _flushMicrotasks();

        expect((await dao.getById('s1'))?.isLiked, isFalse);
        expect(controller.currentSong?.isLiked, isFalse);
        expect(findLikeControl().androidIcon, 'drawable/ic_aa_favorite_border');
        expect(findLikeControl().label, 'Me gusta');
        expect(handler.mediaItem.value?.rating, const Rating.newHeartRating(false));
        expect(likedNotifications, isNotEmpty);
      },
    );

    test(
      'add-to-playlist custom actions and browse toggles update membership without interrupting playback',
      () async {
        createStack();
        final s1 = makeSong('s1');
        dao.seed(s1);

        final playlistsNotified = <Map<String, dynamic>>[];
        final addMenuNotified = <Map<String, dynamic>>[];
        final sub1 = handler
            .subscribeToChildren('cat_playlists')
            .skip(1)
            .listen(playlistsNotified.add);
        final sub2 = handler
            .subscribeToChildren('cat_add_to_playlist')
            .skip(1)
            .listen(addMenuNotified.add);
        addTearDown(sub1.cancel);
        addTearDown(sub2.cancel);

        await handler.playFromMediaId('song_s1');
        await _flushMicrotasks();

        final initialSourceCount = player.setAudioSourceCount;

        // With 0 playlists: custom action offers creating "Android Auto".
        expect(
          handler.playbackState.value.controls.any(
            (c) =>
                c.customAction?.name ==
                    CrAudioHandler.customActionCreateDefaultPlaylist &&
                c.androidIcon == 'drawable/ic_aa_playlist_add' &&
                c.label == 'Crear lista "Android Auto"',
          ),
          isTrue,
        );

        // Invoke create_default_playlist: creates playlist, adds current song, no playback restart.
        await handler
            .customAction(CrAudioHandler.customActionCreateDefaultPlaylist);
        await _flushMicrotasks();

        expect(player.setAudioSourceCount, initialSourceCount);
        expect(controller.isPlaying, isTrue);
        expect(controller.currentSong?.isInPlaylist, isTrue);

        final allPlaylists = await playlistsDao.getAll();
        expect(allPlaylists.length, 1);
        expect(allPlaylists.first.name, 'Android Auto');
        final plId = allPlaylists.first.id;
        expect(await playlistsDao.containsSong(plId, 's1'), isTrue);
        expect(playlistsNotified, isNotEmpty);
        expect(addMenuNotified, isNotEmpty);

        // Control flipped to toggle_playlist_<id> with check icon & "Quitar de ..." label.
        final toggleName =
            '${CrAudioHandler.customActionTogglePlaylistPrefix}$plId';
        MediaControl findPlControl() => handler.playbackState.value.controls
            .firstWhere((c) => c.customAction?.name == toggleName);
        expect(findPlControl().androidIcon, 'drawable/ic_aa_playlist_add_check');
        expect(findPlControl().label, 'Quitar de Android Auto');

        // Create a second playlist and toggle via customAction; last-used should move first.
        final pl2 = await playlistsDao.create('Favoritas Coche');
        await _flushMicrotasks();

        await handler.customAction(
          '${CrAudioHandler.customActionTogglePlaylistPrefix}${pl2.id}',
        );
        await _flushMicrotasks();

        expect(player.setAudioSourceCount, initialSourceCount);
        expect(await playlistsDao.containsSong(pl2.id, 's1'), isTrue);

        final customPlActions = handler.playbackState.value.controls
            .where(
              (c) =>
                  c.customAction?.name
                      .startsWith(CrAudioHandler.customActionTogglePlaylistPrefix) ??
                  false,
            )
            .toList();
        expect(
          customPlActions.first.customAction?.name,
          '${CrAudioHandler.customActionTogglePlaylistPrefix}${pl2.id}',
        );

        // Browse-tree quick action under cat_playlists -> cat_add_to_playlist.
        final catPlChildren = await handler.getChildren('cat_playlists');
        expect(catPlChildren.first.id, 'cat_add_to_playlist');
        expect(catPlChildren.first.title, 'Añadir canción actual a lista');
        expect(catPlChildren.first.playable, isFalse);

        final addItems = await handler.getChildren('cat_add_to_playlist');
        final pl2Item =
            addItems.firstWhere((m) => m.id == 'add_to_playlist_${pl2.id}');
        expect(pl2Item.title, '✓ Favoritas Coche');
        expect(pl2Item.playable, isTrue);

        // Tapping browse toggle removes from pl2 WITHOUT restarting playback.
        final pl2Notified = <Map<String, dynamic>>[];
        final sub3 = handler
            .subscribeToChildren('playlist_${pl2.id}')
            .skip(1)
            .listen(pl2Notified.add);
        addTearDown(sub3.cancel);

        await handler.playFromMediaId(pl2Item.id);
        await _flushMicrotasks();

        expect(player.setAudioSourceCount, initialSourceCount);
        expect(controller.isPlaying, isTrue);
        expect(await playlistsDao.containsSong(pl2.id, 's1'), isFalse);
        expect(pl2Notified, isNotEmpty);

        // Still in plId, so isInPlaylist stays true; toggling plId removes last membership.
        expect(controller.currentSong?.isInPlaylist, isTrue);
        await handler.customAction(toggleName);
        await _flushMicrotasks();
        expect(await playlistsDao.containsSong(plId, 's1'), isFalse);
        expect(controller.currentSong?.isInPlaylist, isFalse);
        expect(findPlControl().androidIcon, 'drawable/ic_aa_playlist_add');
        expect(findPlControl().label, 'Añadir a Android Auto');
      },
    );

    test(
      'anti-flicker: rapid position ticks and download progress emit zero redundant stream updates, while seek/pause/like/track-change emit immediately',
      () async {
        final downloadDone = Completer<void>();
        late void Function(int received, int? total) emitProgress;
        late void Function(int? total) emitResolved;

        createStack(
          onDownload: (song, {onProgress, onResolved}) async {
            emitResolved = onResolved!;
            emitProgress = onProgress!;
            await downloadDone.future;
            return DownloadResult(
              filePath: '/tmp/${song.id}.m4a',
              fileSizeBytes: 100000,
            );
          },
        );

        final s1 = makeSong('s1', filePath: '');
        final s2 = makeSong('s2');
        dao
          ..seed(s1)
          ..seed(s2);

        // Start playback of uncached song s1 so it enters downloading state.
        final playFuture = controller.playQueue([s1, s2], startIndex: 0);
        await _flushMicrotasks();

        var mediaItemEvents = 0;
        var queueEvents = 0;
        var playbackStateEvents = 0;

        final subMedia =
            handler.mediaItem.skip(1).listen((_) => mediaItemEvents++);
        final subQueue = handler.queue.skip(1).listen((_) => queueEvents++);
        final subState =
            handler.playbackState.skip(1).listen((_) => playbackStateEvents++);
        addTearDown(subMedia.cancel);
        addTearDown(subQueue.cancel);
        addTearDown(subState.cancel);

        // Simulate 25 download progress callbacks while downloading.
        emitResolved(100000);
        for (var i = 1; i <= 25; i++) {
          emitProgress(i * 4000, 100000);
        }
        await _flushMicrotasks();

        expect(mediaItemEvents, 0);
        expect(queueEvents, 0);
        expect(playbackStateEvents, 0);

        // Finish download -> transitions to playing (1 state event).
        downloadDone.complete();
        await playFuture;
        await _flushMicrotasks();

        // Reset counters once track is stably playing.
        mediaItemEvents = 0;
        queueEvents = 0;
        playbackStateEvents = 0;

        // Duration update within 1s tolerance of metadata (180000ms vs 180400ms) -> 0 mediaItem emits.
        player.emitDuration(const Duration(milliseconds: 180400));
        await _flushMicrotasks();
        expect(mediaItemEvents, 0);

        // 50 rapid position ticks (200ms apart, matching real playback time) -> 0 redundant emits!
        for (var i = 1; i <= 50; i++) {
          fakeNow = fakeNow.add(const Duration(milliseconds: 200));
          player.emitPosition(Duration(milliseconds: i * 200));
          await Future<void>.delayed(Duration.zero);
        }
        await _flushMicrotasks();

        expect(mediaItemEvents, 0);
        expect(queueEvents, 0);
        expect(playbackStateEvents, 0);

        // Explicit seek (>1.5s jump) DOES emit playbackState immediately.
        await handler.seek(const Duration(seconds: 45));
        await _flushMicrotasks();
        expect(playbackStateEvents, greaterThanOrEqualTo(1));
        expect(
          handler.playbackState.value.updatePosition,
          const Duration(seconds: 45),
        );
        expect(mediaItemEvents, 0);
        expect(queueEvents, 0);

        // Pause and resume DO emit playbackState immediately.
        playbackStateEvents = 0;
        await handler.pause();
        await _flushMicrotasks();
        expect(playbackStateEvents, 1);
        expect(handler.playbackState.value.playing, isFalse);

        await handler.play();
        await _flushMicrotasks();
        expect(playbackStateEvents, 2);
        expect(handler.playbackState.value.playing, isTrue);

        // Like toggle DOES emit playbackState + mediaItem immediately.
        mediaItemEvents = 0;
        playbackStateEvents = 0;
        await handler.customAction(CrAudioHandler.customActionToggleLike);
        await _flushMicrotasks();
        expect(playbackStateEvents, greaterThanOrEqualTo(1));
        expect(mediaItemEvents, 1);

        // Track change DOES emit mediaItem + playbackState immediately.
        mediaItemEvents = 0;
        playbackStateEvents = 0;
        await handler.skipToNext();
        await _flushMicrotasks();
        expect(mediaItemEvents, 1);
        expect(playbackStateEvents, greaterThanOrEqualTo(1));
        expect(handler.mediaItem.value?.id, 'song_s2');
      },
    );

    test(
      'custom playlist actions are capped at 10 and external DAO changes refresh controls',
      () async {
        createStack();
        final s1 = makeSong('s1', isLiked: false);
        dao.seed(s1);
        for (var i = 1; i <= 12; i++) {
          await playlistsDao.create('List $i');
        }

        await handler.playFromMediaId('song_s1');
        await _flushMicrotasks();

        final plActions = handler.playbackState.value.controls
            .where(
              (c) =>
                  c.customAction?.name.startsWith(
                    CrAudioHandler.customActionTogglePlaylistPrefix,
                  ) ??
                  false,
            )
            .toList();
        expect(plActions.length, 10);

        // External like mutation via DAO updates handler controls and rating.
        await dao.setLiked('s1', true);
        await _flushMicrotasks();

        final likeCtrl = handler.playbackState.value.controls.firstWhere(
          (c) => c.customAction?.name == CrAudioHandler.customActionToggleLike,
        );
        expect(likeCtrl.androidIcon, 'drawable/ic_aa_favorite');
        expect(handler.mediaItem.value?.rating, const Rating.newHeartRating(true));
      },
    );

    test(
      'starting a new queue from phone UI clears stale Android Auto ctx:: mediaId even for overlapping songs',
      () async {
        createStack();
        final s1 = makeSong('s1');
        final s2 = makeSong('s2');
        final pl = await playlistsDao.create('Car Playlist');
        await playlistsDao.addSong(playlistId: pl.id, song: s1);
        await playlistsDao.addSong(playlistId: pl.id, song: s2);

        final children = await handler.getChildren('playlist_${pl.id}');
        await handler.playFromMediaId(children[1].id);
        await _flushMicrotasks();
        expect(
          handler.mediaItem.value?.id,
          'ctx::playlist_${pl.id}::song_s1',
        );

        // Phone UI starts a fresh queue containing the same song s1.
        await controller.playQueue([s1], startIndex: 0, autoSeedMix: false);
        await _flushMicrotasks();
        expect(handler.mediaItem.value?.id, 'song_s1');
      },
    );

    test(
      'small seek (<= 1.5s) from Android Auto or phone UI publishes playbackState immediately',
      () async {
        createStack();
        final s1 = makeSong('s1');
        dao.seed(s1);

        await handler.playFromMediaId('song_s1');
        await _flushMicrotasks();

        var stateEvents = 0;
        final sub = handler.playbackState.skip(1).listen((_) => stateEvents++);
        addTearDown(sub.cancel);

        // +500ms seek via Android Auto handler (well below 1.5s drift threshold).
        await handler.seek(const Duration(milliseconds: 500));
        await _flushMicrotasks();
        expect(stateEvents, 1);
        expect(
          handler.playbackState.value.updatePosition,
          const Duration(milliseconds: 500),
        );

        // Another +500ms seek via phone UI scrubber (controller.seek).
        await controller.seek(const Duration(milliseconds: 1000));
        await _flushMicrotasks();
        expect(stateEvents, 2);
        expect(
          handler.playbackState.value.updatePosition,
          const Duration(milliseconds: 1000),
        );
      },
    );

    test(
      'Android Auto shuffle browse entries appear for >1 songs and playFromMediaId plays full zero-repeat shuffled queue',
      () async {
        createStack(random: Random(42));
        final songs = [
          for (var i = 1; i <= 5; i++) makeSong('s$i', isLiked: true),
        ];
        final pl = await playlistsDao.create('Driving Mix');
        for (final s in songs) {
          await playlistsDao.addSong(playlistId: pl.id, song: s);
        }

        // Single-song playlist must NOT prepend a shuffle entry.
        final soloPl = await playlistsDao.create('One Track');
        await playlistsDao.addSong(playlistId: soloPl.id, song: songs.first);
        final soloChildren = await handler.getChildren('playlist_${soloPl.id}');
        expect(soloChildren.length, 1);
        expect(soloChildren.first.id, 'ctx::playlist_${soloPl.id}::song_s1');

        // Multi-song playlist, cat_liked, and cat_downloaded prepend shuffle::*.
        for (final parentId in [
          'playlist_${pl.id}',
          CrAudioHandler.catLiked,
          CrAudioHandler.catDownloaded,
        ]) {
          final items = await handler.getChildren(parentId);
          expect(items.first.id, CrAudioHandler.shuffleMediaId(parentId));
          expect(items.first.title, 'Reproducir en aleatorio');
          expect(items.first.album, '5 canciones mezcladas');
          expect(items.first.playable, isTrue);
          expect(items.length, 6);
        }

        // Trigger shuffle playback from playlist browse leaf.
        await handler.playFromMediaId('shuffle::playlist_${pl.id}');
        await _flushMicrotasks();

        expect(controller.shuffleEnabled, isTrue);
        expect(
          handler.playbackState.value.shuffleMode,
          AudioServiceShuffleMode.all,
        );
        final activeIds = controller.snapshot.queue.map((s) => s.id).toList();
        expect(activeIds.length, 5);
        expect(activeIds.toSet(), {'s1', 's2', 's3', 's4', 's5'});
        expect(activeIds, isNot(['s1', 's2', 's3', 's4', 's5']));
        expect(
          handler.mediaItem.value?.id,
          'ctx::playlist_${pl.id}::song_${activeIds.first}',
        );
      },
    );

    test(
      'customActionToggleShuffle and setShuffleMode toggle shuffle live, flip icon/label, and emit zero redundant mediaItem events',
      () async {
        createStack(random: Random(17));
        final songs = [
          for (var i = 1; i <= 5; i++) makeSong('s$i'),
        ];
        final pl = await playlistsDao.create('Auto List');
        for (final s in songs) {
          await playlistsDao.addSong(playlistId: pl.id, song: s);
        }

        await handler.playFromMediaId('ctx::playlist_${pl.id}::song_s1');
        await _flushMicrotasks();

        MediaControl findShuffleControl() => handler.playbackState.value.controls
            .firstWhere(
              (c) =>
                  c.customAction?.name ==
                  CrAudioHandler.customActionToggleShuffle,
            );

        expect(
          handler.playbackState.value.systemActions,
          contains(MediaAction.setShuffleMode),
        );
        expect(
          handler.playbackState.value.shuffleMode,
          AudioServiceShuffleMode.none,
        );
        expect(findShuffleControl().androidIcon, 'drawable/ic_aa_shuffle');
        expect(findShuffleControl().label, 'Modo aleatorio');

        var mediaItemEvents = 0;
        var playbackStateEvents = 0;
        final subMedia =
            handler.mediaItem.skip(1).listen((_) => mediaItemEvents++);
        final subState =
            handler.playbackState.skip(1).listen((_) => playbackStateEvents++);
        addTearDown(subMedia.cancel);
        addTearDown(subState.cancel);

        final sourceCountBefore = player.setAudioSourceCount;

        // Toggle ON via customAction.
        await handler.customAction(CrAudioHandler.customActionToggleShuffle);
        await _flushMicrotasks();

        expect(player.setAudioSourceCount, sourceCountBefore);
        expect(controller.shuffleEnabled, isTrue);
        expect(
          handler.playbackState.value.shuffleMode,
          AudioServiceShuffleMode.all,
        );
        expect(findShuffleControl().androidIcon, 'drawable/ic_aa_shuffle_on');
        expect(findShuffleControl().label, 'Aleatorio: activado');
        expect(mediaItemEvents, 0);
        expect(playbackStateEvents, 1);

        // Toggle OFF via setShuffleMode.
        await handler.setShuffleMode(AudioServiceShuffleMode.none);
        await _flushMicrotasks();

        expect(player.setAudioSourceCount, sourceCountBefore);
        expect(controller.shuffleEnabled, isFalse);
        expect(
          handler.playbackState.value.shuffleMode,
          AudioServiceShuffleMode.none,
        );
        expect(findShuffleControl().androidIcon, 'drawable/ic_aa_shuffle');
        expect(findShuffleControl().label, 'Modo aleatorio');
        expect(mediaItemEvents, 0);
        expect(playbackStateEvents, 2);
        expect(
          controller.snapshot.queue.map((s) => s.id).toList(),
          ['s1', 's2', 's3', 's4', 's5'],
        );

        // Toggle ON via setShuffleMode(AudioServiceShuffleMode.all).
        await handler.setShuffleMode(AudioServiceShuffleMode.all);
        await _flushMicrotasks();

        expect(controller.shuffleEnabled, isTrue);
        expect(
          handler.playbackState.value.shuffleMode,
          AudioServiceShuffleMode.all,
        );
        expect(findShuffleControl().androidIcon, 'drawable/ic_aa_shuffle_on');
        expect(mediaItemEvents, 0);
        expect(playbackStateEvents, 3);
      },
    );

    test(
      'playFromSearch matching a playlist with shuffle ON starts on a shuffled order with zero repeats',
      () async {
        createStack(initialShuffleEnabled: true, random: Random(42));
        final songs = [
          for (var i = 1; i <= 5; i++) makeSong('s$i'),
        ];
        final pl = await playlistsDao.create('Car Vibes');
        for (final s in songs) {
          await playlistsDao.addSong(playlistId: pl.id, song: s);
        }

        await handler.playFromSearch('car vibes');
        await _flushMicrotasks();

        final ids = controller.snapshot.queue.map((s) => s.id).toList();
        expect(controller.shuffleEnabled, isTrue);
        expect(ids.length, 5);
        expect(ids.toSet(), {'s1', 's2', 's3', 's4', 's5'});
        expect(ids, isNot(['s1', 's2', 's3', 's4', 's5']));
        expect(
          handler.mediaItem.value?.id,
          'ctx::playlist_${pl.id}::song_${ids.first}',
        );
      },
    );
  });
}
