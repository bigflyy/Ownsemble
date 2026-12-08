// What the player sends the other devices (plan 15 E1e): songs named by
// their song keys, at most 500 of the list around the song.
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/ui/devices_controller.dart';

Track vk(int i) => Track(
  id: i,
  sourceId: 1,
  source: TrackSource.vk,
  artist: 'Артист $i',
  title: 'Песня $i',
  durationSec: 200,
  sourceKey: '-1_$i',
);

Track made(int i) => Track(
  id: i,
  sourceId: 2,
  source: TrackSource.generated,
  artist: 'a',
  title: 't',
  durationSec: 200,
);

void main() {
  test('song keys are vk:owner_audio; made-up songs have none', () {
    expect(songKeyOfTrack(vk(5)), 'vk:-1_5');
    expect(songKeyOfTrack(made(5)), isNull);
  });

  test('a short list goes whole, index at the song', () {
    final list = [for (var i = 0; i < 10; i++) vk(i)];
    final now = nowPlayingOf(
      current: list[3],
      list: list,
      index: 3,
      position: const Duration(seconds: 42),
      playing: true,
      atMs: 1000,
    )!;
    expect(now.song, 'vk:-1_3');
    expect(now.queue.length, 10);
    expect(now.index, 3);
    expect(now.queue[now.index], now.song);
    expect(now.positionMs, 42000);
    expect(now.playing, isTrue);
  });

  test('a long list sends 500 from 50 before the song', () {
    final list = [for (var i = 0; i < 10000; i++) vk(i)];
    final now = nowPlayingOf(
      current: list[4000],
      list: list,
      index: 4000,
      position: Duration.zero,
      playing: false,
      atMs: 1,
    )!;
    expect(now.queue.length, NowPlaying.maxQueue);
    expect(now.index, 50);
    expect(now.queue[now.index], 'vk:-1_4000');
  });

  test('near the end of a long list the window ends at the last song', () {
    final list = [for (var i = 0; i < 10000; i++) vk(i)];
    final now = nowPlayingOf(
      current: list[9990],
      list: list,
      index: 9990,
      position: Duration.zero,
      playing: true,
      atMs: 1,
    )!;
    expect(now.queue.length, NowPlaying.maxQueue);
    expect(now.queue.last, 'vk:-1_9999');
    expect(now.queue[now.index], 'vk:-1_9990');
  });

  test('songs without keys are skipped and the index follows', () {
    final list = [made(0), vk(1), made(2), vk(3)];
    final now = nowPlayingOf(
      current: list[3],
      list: list,
      index: 3,
      position: Duration.zero,
      playing: true,
      atMs: 1,
    )!;
    expect(now.queue, ['vk:-1_1', 'vk:-1_3']);
    expect(now.index, 1);
  });

  test('a song without a key sends nothing; no list index gives -1', () {
    expect(
      nowPlayingOf(
        current: made(1),
        list: const [],
        index: -1,
        position: Duration.zero,
        playing: true,
        atMs: 1,
      ),
      isNull,
    );
    final now = nowPlayingOf(
      current: vk(1),
      list: const [],
      index: -1,
      position: Duration.zero,
      playing: true,
      atMs: 1,
    )!;
    expect(now.queue, isEmpty);
    expect(now.index, -1);
  });
}
