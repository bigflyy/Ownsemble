// The two installs the sync tests exchange changes between (plan 15, B2
// and B3): each its own library in memory, with a clock the test moves.
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/devices/sync_ids.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/library/track.dart';

const pcId = '0189abcd-ef01-7000-8000-00000000000a';
const phoneId = '0189abcd-ef01-7000-8000-00000000000b';
const viewsKey = savedViewsSetting;

NewTrack song(String key, String artist, String title) => NewTrack(
  sourceKey: key,
  artist: artist,
  title: title,
  durationSec: 200,
  addedAt: 0,
);

/// One install: its own library and change log, with a clock it moves.
class Install {
  Install(this.device, List<NewTrack> songs, {required int account}) {
    store.changes.wallMs = () => now;
    final vk = store.ensureSource(
      TrackSource.vk,
      account: '$account',
      name: 'VK',
    );
    source = vk;
    ids = store.upsertAll(vk, songs);
    store.changes.start(DeviceIdentity(device));
  }

  final String device;
  final store = LibraryStore.open(':memory:');
  late final List<int> ids;

  /// The account's source row, for a VK sync that adds songs later.
  late final int source;
  int now = 1700000000000;

  /// Every change this install holds, of every device.
  List<SyncChange> held() => [
    for (final device in store.changes.summary().keys)
      ...store.changes.changesOf(device),
  ];

  /// Takes every change [other] holds.
  void takeFrom(Install other) => store.applyReceived(other.held());

  int idOf(String songKey) => store.trackOfSong(songKey)!;

  /// What the user sees of the synced kinds, by names every device shares.
  Map<String, Object?> state() => {
    'favorites': [for (final f in store.favorites()) store.songKeyOf(f.trackId)]
      ..sort(),
    'plays': {
      for (final h in store.history())
        store.playSyncId(h.id): [
          store.songKeyOf(h.trackId),
          h.playedAtMs,
          h.listenedMs,
          h.ended?.name,
        ],
    },
    'stacks': {
      for (final s in store.stacks())
        s.name: [
          for (final e in store.stackEntries(s.id)) store.songKeyOf(e.trackId),
        ],
    },
    'pick': store.lyricsPickOf('-1_2'),
    'offset': store.lyricsOffsetOf('-1_2', 'lrclib'),
    'fit': store.lyricsFitOf('-1_2', 'lrclib')?.starts,
    'language': store.hearLanguageOf('-1_2'),
    'edit': store.editOf('-1_2')?.lines.map((l) => l.text).toList(),
    'versions': {
      for (final v in store.versionChoices().values)
        if (v.state == VersionState.picked)
          store.songKeyOf(v.trackId): v.fileKey,
    },
    'views': store.readSetting(viewsKey),
  };

  void close() => store.close();
}
