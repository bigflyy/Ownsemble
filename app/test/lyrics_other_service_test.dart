// Plan 24 B2b: a song that plays a version on another service (a SoundCloud
// upload, key "sc:<id>") never sends that key to VK's lyrics; the other
// lyrics sources still answer. The words are made up.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';

class _StoredOnly implements OutsideLyricsSource {
  const _StoredOnly();

  @override
  String get id => 'lrclib';

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}

void main() {
  test('a SoundCloud upload is not asked of VK', () async {
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_0',
        artist: 'Артист',
        title: 'Песня',
        durationSec: 200,
        addedAt: 1,
      ),
    ]);
    final song = store.loadAll().single;
    store.saveLyrics(
      'lrclib',
      'sc:98765',
      const Lyrics(
        source: 'lrclib',
        lines: [LyricLine('Строка один', startMs: 10000)],
      ),
      meta: '{"exact":true}',
    );
    final asked = <String>[];
    final lyrics = LyricsController(
      load: store.lyricsOf,
      save: store.saveLyrics,
      sources: const [_StoredOnly()],
      routeOf: (track) => (
        key: 'sc:98765',
        accessKey: null,
        call: (method, params) async {
          asked.add(method);
          return null;
        },
      ),
    )..show(song);
    await pumpEventQueue();
    expect(asked, isEmpty);
    expect(lyrics.state, isA<LyricsShown>());
    expect(store.lyricsOf('vk', 'sc:98765'), isNull, reason: 'nothing kept');
  });
}
