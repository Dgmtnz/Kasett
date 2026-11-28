import 'dart:async';

import 'package:chincharabincha/data/models/song.dart';
import 'package:chincharabincha/services/audio_player_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_fakes.dart';

void main() {
  group('AudioPlayerController', () {
    late FakeAudioPlayer player;
    late FakeCachedSongsDao dao;
    late FakeDownloadService downloadService;
    late FakePrefetchService prefetchService;

    setUp(() {
      player = FakeAudioPlayer();
      dao = FakeCachedSongsDao();
      downloadService = FakeDownloadService();
      prefetchService = FakePrefetchService(downloadService);
    });

    tearDown(() async {
      await dao.close();
    });

    test(
      'playQueue returns immediately even when AudioPlayer.play() stays pending and auto-seeds Mix',
      () async {
        final s1 = makeSong('s1');
        final m1 = makeSong('m1');
        final m2 = makeSong('m2');
        dao.seed(s1);

        final fetchedSeeds = <String>[];
        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
          relatedFetcher: (seedId) async {
            fetchedSeeds.add(seedId);
            // Include duplicate s1 to verify deduplication.
            return [s1, m1, m2];
          },
        );
        addTearDown(controller.dispose);

        await controller
            .playQueue([s1], startIndex: 0)
            .timeout(const Duration(seconds: 2));

        // Let the unawaited _extendQueue microtasks finish.
        await Future<void>.delayed(Duration.zero);

        expect(controller.snapshot.state, CrPlaybackState.playing);
        expect(controller.snapshot.current?.id, 's1');
        expect(fetchedSeeds, ['s1']);
        expect(controller.snapshot.queue.map((s) => s.id), ['s1', 'm1', 'm2']);
        expect(prefetchService.prefetchCalls, isNotEmpty);
      },
    );

    test(
      'playQueue with autoSeedMix: false does not double-fetch Mix for single song',
      () async {
        final s1 = makeSong('s1');
        dao.seed(s1);

        var fetchCount = 0;
        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
          relatedFetcher: (_) async {
            fetchCount++;
            return [makeSong('m1')];
          },
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1], startIndex: 0, autoSeedMix: false);
        await Future<void>.delayed(Duration.zero);

        expect(fetchCount, 0);
        expect(controller.snapshot.queue.map((s) => s.id), ['s1']);
      },
    );

    test(
      'race guard discards stale Mix results when queue changes and allows new queue to extend',
      () async {
        final s1 = makeSong('s1');
        final s2 = makeSong('s2');
        final staleRec = makeSong('stale_rec');
        final freshRec = makeSong('fresh_rec');
        dao
          ..seed(s1)
          ..seed(s2);

        final firstFetch = Completer<List<Song>>();
        final secondFetch = Completer<List<Song>>();

        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
          relatedFetcher: (seedId) {
            if (seedId == 's1') return firstFetch.future;
            return secondFetch.future;
          },
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1], startIndex: 0);
        // Switch queue while s1's Mix fetch is still pending.
        await controller.playQueue([s2], startIndex: 0);

        // Complete the stale s1 fetch first: it must be ignored.
        firstFetch.complete([staleRec]);
        await Future<void>.delayed(Duration.zero);
        expect(controller.snapshot.queue.map((s) => s.id), ['s2']);

        // Complete the fresh s2 fetch: it must apply cleanly.
        secondFetch.complete([freshRec]);
        await Future<void>.delayed(Duration.zero);
        expect(controller.snapshot.queue.map((s) => s.id), ['s2', 'fresh_rec']);
      },
    );

    test(
      'race guard discards in-flight Mix when replaceUpcoming or stop is called',
      () async {
        final s1 = makeSong('s1');
        final u1 = makeSong('u1');
        final staleRec = makeSong('stale');
        dao.seed(s1);

        final fetchCompleter = Completer<List<Song>>();
        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
          relatedFetcher: (_) => fetchCompleter.future,
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1], startIndex: 0);
        controller.replaceUpcoming([u1]);

        fetchCompleter.complete([staleRec]);
        await Future<void>.delayed(Duration.zero);
        expect(controller.snapshot.queue.map((s) => s.id), ['s1', 'u1']);

        await controller.stop();
        expect(controller.snapshot.state, CrPlaybackState.idle);
        expect(controller.snapshot.queue, isEmpty);
      },
    );

    test(
      'resume() returns immediately even when AudioPlayer.play() stays pending',
      () async {
        final s1 = makeSong('s1');
        dao.seed(s1);
        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1], startIndex: 0);
        await controller.pause();
        await Future<void>.delayed(Duration.zero);
        expect(controller.snapshot.state, CrPlaybackState.paused);

        await controller.resume().timeout(const Duration(seconds: 2));
        await Future<void>.delayed(Duration.zero);
        expect(controller.snapshot.state, CrPlaybackState.playing);
      },
    );

    test(
      'updateSongFlags syncs current and queue entries and notifies only on change',
      () async {
        final s1 = makeSong('s1', isLiked: false, isInPlaylist: false);
        final s2 = makeSong('s2', isLiked: false, isInPlaylist: false);
        dao
          ..seed(s1)
          ..seed(s2);

        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1, s2], startIndex: 0);
        await Future<void>.delayed(Duration.zero);

        var notifications = 0;
        controller.addListener(() => notifications++);

        controller.updateSongFlags('s1', isLiked: true);
        expect(notifications, 1);
        expect(controller.snapshot.current?.isLiked, isTrue);
        expect(controller.snapshot.queue[0].isLiked, isTrue);
        expect(controller.snapshot.queue[1].isLiked, isFalse);

        // No-op update must not notify.
        controller.updateSongFlags('s1', isLiked: true);
        expect(notifications, 1);

        // Updating another song in the queue updates that entry only.
        controller.updateSongFlags('s2', isInPlaylist: true);
        expect(notifications, 2);
        expect(controller.snapshot.current?.isInPlaylist, isFalse);
        expect(controller.snapshot.queue[1].isInPlaylist, isTrue);
      },
    );

    test(
      'completing the last track extends the queue via Mix and advances automatically',
      () async {
        final s1 = makeSong('s1');
        final m1 = makeSong('m1');
        dao
          ..seed(s1)
          ..seed(m1);

        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
          relatedFetcher: (_) async => [m1],
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1], startIndex: 0, autoSeedMix: false);
        expect(controller.snapshot.queue.map((s) => s.id), ['s1']);

        player.completeTrack();
        for (var i = 0; i < 6; i++) {
          await Future<void>.delayed(Duration.zero);
        }

        expect(controller.snapshot.current?.id, 'm1');
        expect(controller.snapshot.queue.map((s) => s.id), ['s1', 'm1']);
        expect(controller.snapshot.state, CrPlaybackState.playing);
      },
    );

    test(
      '_onTrackCompleted does not force paused when a new queue starts during _extendQueue and ignores duplicate completions',
      () async {
        final s1 = makeSong('s1');
        final s2 = makeSong('s2');
        dao
          ..seed(s1)
          ..seed(s2);

        final extendCompleter = Completer<List<Song>>();
        var fetchCalls = 0;
        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
          relatedFetcher: (seedId) {
            fetchCalls++;
            if (seedId == 's1') return extendCompleter.future;
            return Future.value(const []);
          },
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1], startIndex: 0, autoSeedMix: false);

        // Emit two back-to-back completed events for the same track.
        player.completeTrack();
        player.completeTrack();
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 1);

        // User starts a new queue while the old _extendQueue() is still awaiting.
        await controller.playQueue([s2], startIndex: 0, autoSeedMix: false);
        expect(controller.snapshot.current?.id, 's2');
        expect(controller.snapshot.state, CrPlaybackState.playing);

        // Old _extendQueue() resolves with empty recs; it must NOT pause s2.
        extendCompleter.complete(const []);
        for (var i = 0; i < 6; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(controller.snapshot.current?.id, 's2');
        expect(controller.snapshot.state, CrPlaybackState.playing);
      },
    );
  });
}
