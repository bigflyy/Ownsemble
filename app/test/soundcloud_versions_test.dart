import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/library/upload_ref.dart';
import 'package:ownsemble/playback/mp3_length.dart';
import 'package:ownsemble/playback/stream_route.dart';
import 'package:ownsemble/playback/version_book.dart';
import 'package:ownsemble/soundcloud/soundcloud_client.dart';
import 'package:ownsemble/soundcloud/soundcloud_versions.dart';
import 'package:ownsemble/vk/vk_client.dart';

/// Plan 24 B3: SoundCloud's full copies of a library song are its versions
/// too, listed apart from VK's uploads and kept apart in the library.
void main() {
  SoundCloudTrack track(
    int id,
    String title, {
    String uploader = 'fan',
    String? artist,
    double seconds = 219.4,
    bool full = true,
    String mime = 'audio/mp4; codecs="mp4a.40.2"',
  }) => SoundCloudTrack(
    id: id,
    title: title,
    uploader: uploader,
    artist: artist,
    seconds: seconds,
    full: full,
    streams: [
      SoundCloudStream(
        resolveUrl: Uri.parse('https://api-v2.soundcloud.example/$id/hls'),
        protocol: 'hls',
        mimeType: mime,
        preset: 'aac_160k',
      ),
    ],
    coverUrl: 'https://i1.sndcdn.example/$id-large.jpg',
  );

  const song = Track(
    id: 1,
    sourceId: 1,
    source: TrackSource.vk,
    artist: 'Операция Пластилин',
    title: 'Ты и я',
    durationSec: 219,
    sourceKey: '1_10788',
  );

  group('what a search becomes', () {
    test('full copies of the song, closest length first', () async {
      String? asked;
      final found = await findSoundCloudVersions((query) async {
        asked = query;
        return [
          track(1, 'Операция Пластилин - Ты и я (live)', seconds: 260),
          track(2, 'Ты и я', uploader: 'Операция Пластилин', seconds: 219.6),
          track(3, 'Операция Пластилин - Ты и я', full: false),
          track(4, 'Операция Пластилин - Другая песня'),
          track(
            6,
            'Операция Пластилин - Ты и я',
            seconds: 219,
            mime: 'audio/mpeg',
          ),
          track(
            5,
            'Ты и я',
            uploader: 'label',
            artist: 'Операция Пластилин',
            seconds: 218.9,
          ),
        ];
      }, song);
      expect(asked, 'Операция Пластилин Ты и я');
      expect(found.map((v) => v.key), [
        'sc:5',
        'sc:2',
        'sc:1',
      ], reason: 'the MP3-only upload (sc:6) is not listed');
      final first = found.first;
      expect(first.artist, 'Операция Пластилин', reason: 'the listed artist');
      expect(found[1].artist, 'Операция Пластилин', reason: 'the uploader');
      expect(first.title, 'Ты и я');
      expect(first.listedSec, 219);
      expect(first.file?.seconds, 218.9, reason: 'the whole song plays');
      expect(first.matches(219), isTrue);
      expect(found.last.matches(219), isFalse, reason: 'a live cut, 260 s');
      expect(first.coverUrl, 'https://i1.sndcdn.example/5-large.jpg');
      expect(UploadRef.parse(first.key).soundCloudId, 5);
    });
  });

  group('the version book', () {
    late LibraryStore store;
    late Track row;
    late StreamRoute route;
    var scSearches = 0;
    var vkSearches = 0;
    Object? scFails;
    var scNone = false;
    var now = 1000;

    VersionBook book() => VersionBook(
      store: store,
      find: (track, route, progress) async {
        vkSearches++;
        return [
          const SongVersion(
            key: '5_1',
            artist: 'Операция Пластилин',
            title: 'Ты и я',
            listedSec: 219,
          ),
        ];
      },
      measure: (route) async => null,
      findSoundCloud: (track) async {
        scSearches++;
        if (scFails != null) throw scFails!;
        if (scNone) return [];
        return [
          SongVersion(
            key: 'sc:5',
            artist: track.artist,
            title: track.title,
            listedSec: 219,
            file: const FileFacts(bytes: 0, seconds: 218.9),
          ),
        ];
      },
      now: () => now,
    );

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    setUp(() {
      store = LibraryStore.open(':memory:');
      final source = store.ensureSource(
        TrackSource.vk,
        account: '1',
        name: 'VK',
      );
      store.upsertTracks(source, [
        const NewTrack(
          sourceKey: '1_10788',
          artist: 'Операция Пластилин',
          title: 'Ты и я',
          durationSec: 219,
          addedAt: 1,
        ),
      ]);
      row = store.loadAll().single;
      route = StreamRoute(
        sourceId: source,
        client: VkClient(const []),
        sourceKey: '1_10788',
      );
      scSearches = 0;
      vkSearches = 0;
      scFails = null;
      scNone = false;
      now = 1000;
    });
    tearDown(() => store.close());

    test('SoundCloud is searched next to VK and kept apart', () async {
      final list = book().listOf(row, route);
      await settle();
      expect(vkSearches, 1);
      expect(scSearches, 1);
      expect(list.uploads.map((v) => v.key), ['5_1']);
      expect(list.soundCloudUploads.map((v) => v.key), ['sc:5']);
      expect(list.soundCloudSearching, isFalse);
      expect(
        store
            .foundVersions(row.id, provider: UploadProvider.soundcloud)!
            .versions
            .map((v) => v.key),
        ['sc:5'],
      );
      expect(store.foundVersions(row.id)!.versions.map((v) => v.key), ['5_1']);
    });

    test('without a VK account SoundCloud is still asked', () async {
      final list = book().listOf(row, null);
      await settle();
      expect(vkSearches, 0);
      expect(list.soundCloudUploads.map((v) => v.key), ['sc:5']);
    });

    test('a list found today opens again without asking', () async {
      book().listOf(row, route);
      await settle();
      final again = book().listOf(row, route);
      expect(again.soundCloudUploads.map((v) => v.key), ['sc:5']);
      await settle();
      expect(scSearches, 1);
      now += LibraryStore.foundVersionsLifetime.inMilliseconds + 1;
      book().listOf(row, route);
      await settle();
      expect(scSearches, 2);
    });

    test('a song SoundCloud lacks is not asked again for a week', () async {
      scNone = true;
      book().listOf(row, route);
      await settle();
      final again = book().listOf(row, route);
      await settle();
      expect(scSearches, 1);
      expect(again.soundCloudUploads, isEmpty);
    });

    test('a failed search waits a minute before asking by itself', () async {
      scFails = const SoundCloudException('search', 429);
      final versions = book();
      versions.listOf(row, route);
      await settle();
      versions.listOf(row, route);
      await settle();
      expect(scSearches, 1);
      now += 61000;
      scFails = null;
      final list = versions.listOf(row, route);
      await settle();
      expect(scSearches, 2);
      expect(list.soundCloudUploads, hasLength(1));
      expect(list.soundCloudError, isNull);
    });

    test('a SoundCloud failure shows apart; VK\'s list is untouched', () async {
      scFails = const SoundCloudException('search', 429);
      final list = book().listOf(row, route);
      await settle();
      expect(list.uploads.map((v) => v.key), ['5_1']);
      expect(list.error, isNull);
      expect(list.soundCloudError, isA<SoundCloudException>());
      expect(list.soundCloudUploads, isEmpty);
    });

    test('a SoundCloud upload is picked like a VK one', () async {
      final versions = book();
      final list = versions.listOf(row, route);
      await settle();
      versions.pick(row, list.soundCloudUploads.single);
      final choice = book().choiceFor(row)!;
      expect(choice.fileKey, 'sc:5');
      expect(choice.fileSeconds, 218.9);
      expect(choice.state, VersionState.picked);
    });
  });
}
