import 'dart:async';
import 'dart:math';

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

    group('shuffle mode (no-repeat)', () {
      test(
        'playShuffled produces a valid zero-repeat permutation of all songs and persists shuffle=true',
        () async {
          final songs = [
            for (var i = 1; i <= 6; i++) makeSong('s$i'),
          ];
          for (final s in songs) {
            dao.seed(s);
          }

          final persisted = <bool>[];
          final controller = AudioPlayerController(
            downloadService: downloadService,
            dao: dao,
            prefetchService: prefetchService,
            player: player,
            random: Random(42),
            onShuffleChanged: (enabled) async => persisted.add(enabled),
          );
          addTearDown(controller.dispose);

          // Pass a duplicate song to verify deduplication too.
          await controller.playShuffled(
            [...songs, songs[2]],
            autoSeedMix: false,
          );

          expect(controller.shuffleEnabled, isTrue);
          expect(controller.snapshot.shuffleEnabled, isTrue);
          expect(persisted, [true]);
          expect(controller.snapshot.queueIndex, 0);

          final queuedIds = controller.snapshot.queue.map((s) => s.id).toList();
          expect(queuedIds.length, 6);
          expect(queuedIds.toSet(), {'s1', 's2', 's3', 's4', 's5', 's6'});
          expect(queuedIds, isNot(['s1', 's2', 's3', 's4', 's5', 's6']));
          expect(controller.snapshot.current?.id, queuedIds.first);

          // Stepping through the whole playlist visits every song exactly once.
          final visited = <String>[controller.snapshot.current!.id];
          while (controller.snapshot.hasNext) {
            await controller.next();
            visited.add(controller.snapshot.current!.id);
          }
          expect(visited.length, 6);
          expect(visited.toSet().length, 6);
          expect(visited, queuedIds);
        },
      );

      test(
        'playQueue with shuffle ON puts tapped song first and shuffles remaining with zero repeats',
        () async {
          final songs = [
            for (var i = 1; i <= 6; i++) makeSong('s$i'),
          ];
          for (final s in songs) {
            dao.seed(s);
          }

          final persisted = <bool>[];
          final controller = AudioPlayerController(
            downloadService: downloadService,
            dao: dao,
            prefetchService: prefetchService,
            player: player,
            initialShuffleEnabled: true,
            random: Random(7),
            onShuffleChanged: (enabled) async => persisted.add(enabled),
          );
          addTearDown(controller.dispose);

          await controller.playQueue(songs, startIndex: 3, autoSeedMix: false);

          expect(controller.shuffleEnabled, isTrue);
          expect(controller.snapshot.current?.id, 's4');
          expect(controller.snapshot.queueIndex, 0);
          final ids = controller.snapshot.queue.map((s) => s.id).toList();
          expect(ids.first, 's4');
          expect(ids.length, 6);
          expect(ids.toSet(), {'s1', 's2', 's3', 's4', 's5', 's6'});
          expect(ids.sublist(1), isNot(['s1', 's2', 's3', 's5', 's6']));
          expect(persisted, isEmpty);

          // Explicit shuffle: false switches back to sequential order & persists.
          await controller.playQueue(
            songs,
            startIndex: 0,
            autoSeedMix: false,
            shuffle: false,
          );
          expect(controller.shuffleEnabled, isFalse);
          expect(persisted, [false]);
          expect(
            controller.snapshot.queue.map((s) => s.id).toList(),
            ['s1', 's2', 's3', 's4', 's5', 's6'],
          );
        },
      );

      test(
        'toggling shuffle ON mid-playback keeps current track playing, preserves played history without repeats, and toggling OFF restores original order',
        () async {
          final songs = [
            for (var i = 1; i <= 7; i++) makeSong('s$i'),
          ];
          for (final s in songs) {
            dao.seed(s);
          }

          final persisted = <bool>[];
          final controller = AudioPlayerController(
            downloadService: downloadService,
            dao: dao,
            prefetchService: prefetchService,
            player: player,
            random: Random(99),
            onShuffleChanged: (enabled) async => persisted.add(enabled),
          );
          addTearDown(controller.dispose);

          // Start at s3 (index 2), then advance to s4 (index 3).
          // Played in session: {s3, s4}. Unplayed before current: s1, s2.
          await controller.playQueue(songs, startIndex: 2, autoSeedMix: false);
          await controller.next();
          expect(controller.snapshot.current?.id, 's4');
          expect(controller.snapshot.queueIndex, 3);

          final sourceCountBefore = player.setAudioSourceCount;
          final genBefore = controller.queueGeneration;

          // Toggle shuffle ON mid-playback.
          controller.toggleShuffle();

          expect(controller.shuffleEnabled, isTrue);
          expect(persisted, [true]);
          expect(player.setAudioSourceCount, sourceCountBefore);
          expect(controller.queueGeneration, genBefore);
          expect(controller.snapshot.current?.id, 's4');

          // History prefix before current must contain only already-played s3.
          final shuffledIds =
              controller.snapshot.queue.map((s) => s.id).toList();
          expect(controller.snapshot.queueIndex, 1);
          expect(shuffledIds[0], 's3');
          expect(shuffledIds[1], 's4');

          // Remaining tracks include unplayed s1, s2, s5, s6, s7 with zero repeats.
          final remaining = shuffledIds.sublist(2);
          expect(remaining.length, 5);
          expect(remaining.toSet(), {'s1', 's2', 's5', 's6', 's7'});
          expect(remaining, isNot(['s1', 's2', 's5', 's6', 's7']));

          // Advance to next track while shuffled, then toggle shuffle OFF.
          await controller.next();
          final activeAfterNext = controller.snapshot.current!.id;
          final sourceCountBeforeOff = player.setAudioSourceCount;
          final genBeforeOff = controller.queueGeneration;

          controller.toggleShuffle();

          expect(controller.shuffleEnabled, isFalse);
          expect(persisted, [true, false]);
          expect(player.setAudioSourceCount, sourceCountBeforeOff);
          expect(controller.queueGeneration, genBeforeOff);
          expect(controller.snapshot.current?.id, activeAfterNext);
          expect(
            controller.snapshot.queue.map((s) => s.id).toList(),
            ['s1', 's2', 's3', 's4', 's5', 's6', 's7'],
          );
          expect(
            controller.snapshot.queueIndex,
            songs.indexWhere((s) => s.id == activeAfterNext),
          );
        },
      );

      test('stop() preserves shuffleEnabled and clears queue state', () async {
        final s1 = makeSong('s1');
        final s2 = makeSong('s2');
        dao
          ..seed(s1)
          ..seed(s2);

        final controller = AudioPlayerController(
          downloadService: downloadService,
          dao: dao,
          prefetchService: prefetchService,
          player: player,
          initialShuffleEnabled: true,
          random: Random(1),
        );
        addTearDown(controller.dispose);

        await controller.playQueue([s1, s2], startIndex: 0, autoSeedMix: false);
        expect(controller.shuffleEnabled, isTrue);

        await controller.stop();
        expect(controller.snapshot.state, CrPlaybackState.idle);
        expect(controller.snapshot.queue, isEmpty);
        expect(controller.shuffleEnabled, isTrue);
        expect(controller.snapshot.shuffleEnabled, isTrue);
      });

      test(
        'ON -> OFF -> jump earlier -> ON keeps all heard tracks before current with zero repeats and cancels stale prefetch',
        () async {
          final songs = [
            for (var i = 1; i <= 7; i++) makeSong('s$i'),
          ];
          for (final s in songs) {
            dao.seed(s);
          }

          final controller = AudioPlayerController(
            downloadService: downloadService,
            dao: dao,
            prefetchService: prefetchService,
            player: player,
            random: Random(42),
          );
          addTearDown(controller.dispose);

          // 1. Start shuffled and play 3 tracks.
          await controller.playShuffled(songs, autoSeedMix: false);
          final firstHeard = controller.snapshot.current!.id;
          await controller.next();
          final secondHeard = controller.snapshot.current!.id;
          await controller.next();
          final thirdHeard = controller.snapshot.current!.id;
          final heardBeforeJump = {firstHeard, secondHeard, thirdHeard};

          // 2. Toggle OFF -> restores canonical [s1..s7] and cancels stale prefetch.
          final cancelsBeforeOff = prefetchService.cancelAllCount;
          controller.setShuffleEnabled(false);
          expect(prefetchService.cancelAllCount, cancelsBeforeOff + 1);
          expect(
            controller.snapshot.queue.map((s) => s.id).toList(),
            ['s1', 's2', 's3', 's4', 's5', 's6', 's7'],
          );

          // 3. Jump to an earlier unplayed song in canonical order so at least
          //    one previously-heard song now sits AFTER current in _originalQueue.
          final jumpIndex =
              songs.indexWhere((s) => !heardBeforeJump.contains(s.id));
          await controller.playFromQueueIndex(jumpIndex);
          final jumpedSongId = controller.snapshot.current!.id;
          final allHeard = {...heardBeforeJump, jumpedSongId};
          final expectedUnplayed = songs
              .map((s) => s.id)
              .where((id) => !allHeard.contains(id))
              .toSet();

          // 4. Toggle ON again -> every previously-heard song stays before current,
          //    and every unplayed song appears after current with zero repeats or drops.
          final cancelsBeforeOn = prefetchService.cancelAllCount;
          controller.setShuffleEnabled(true);
          expect(prefetchService.cancelAllCount, cancelsBeforeOn + 1);

          final newIds = controller.snapshot.queue.map((s) => s.id).toList();
          final curIdx = controller.snapshot.queueIndex;
          expect(newIds[curIdx], jumpedSongId);
          expect(newIds.length, 7);
          expect(newIds.toSet(), {'s1', 's2', 's3', 's4', 's5', 's6', 's7'});

          final beforeCurrent = newIds.sublist(0, curIdx).toSet();
          final afterCurrent = newIds.sublist(curIdx + 1).toSet();
          expect(beforeCurrent, heardBeforeJump);
          expect(afterCurrent, expectedUnplayed);
          expect(afterCurrent.intersection(allHeard), isEmpty);
        },
      );

      test(
        'toggling shuffle on a 1-song queue started with autoSeedMix: false does not trigger auto-extend',
        () async {
          final s1 = makeSong('s1');
          dao.seed(s1);

          var relatedCalls = 0;
          final controller = AudioPlayerController(
            downloadService: downloadService,
            dao: dao,
            prefetchService: prefetchService,
            player: player,
            relatedFetcher: (_) async {
              relatedCalls++;
              return [makeSong('rec_1')];
            },
          );
          addTearDown(controller.dispose);

          await controller.playQueue(
            [s1],
            startIndex: 0,
            autoSeedMix: false,
            shuffle: false,
          );
          controller.toggleShuffle();
          await Future<void>.delayed(Duration.zero);
          expect(relatedCalls, 0);
        },
      );
    });
  });
}
