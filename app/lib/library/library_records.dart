import '../lyrics/lyrics.dart';
import 'track.dart';

/// One place songs come from: a VK account, the generator, later a folder.
class SourceInfo {
  const SourceInfo({
    required this.id,
    required this.kind,
    required this.name,
    required this.songCount,
    required this.goneCount,
    this.account,
    this.lastSyncAtMs,
    this.lastSyncError,
    this.color = 1,
  });

  final int id;
  final TrackSource kind;

  /// VK user id; null for a VK source carried over from the speed-gate
  /// library, until the first sync claims it.
  final String? account;
  final String name;

  /// When the last sync finished (with or without error), Unix milliseconds.
  final int? lastSyncAtMs;

  /// Why the last sync failed; null when it succeeded or never ran.
  final String? lastSyncError;

  /// Songs from this source, including those gone from it.
  final int songCount;

  /// Songs the source no longer has.
  final int goneCount;

  /// The source's color slot, from 1 (see `OwnColors.sourceColor`).
  final int color;
}

/// How a play started, stored by name in `history.started`.
enum PlayStart {
  /// The user picked the song: a click in a list, Up next or an album.
  chosen,

  /// The Next button.
  next,

  /// The Previous button.
  previous,

  /// The song before it ended and this one came next in the list (in shuffle
  /// order when shuffle is on).
  auto,

  /// The song before it ended (or nothing played) and this one came from the
  /// queue (Play next, Add to queue).
  queued,
}

/// How a play ended, stored by name in `history.ended`.
enum PlayEnd {
  /// The song played to its end.
  finished,

  /// Another song started before this one ended.
  skipped,

  /// The app closed while the song was loaded. Played again in the next run,
  /// the play goes on and this mark is taken off.
  closed,
}

/// One play in the History, newest first in lists. The details after
/// [playedAtMs] exist from schema 9 (2026-11-06); plays recorded before say
/// nothing (null).
class HistoryEntry {
  const HistoryEntry(
    this.id,
    this.trackId,
    this.playedAtMs, {
    this.started,
    this.shuffle,
    this.listenedMs,
    this.ended,
    this.device,
  });

  final int id;
  final int trackId;

  /// When the song started to sound, Unix milliseconds.
  final int playedAtMs;

  final PlayStart? started;

  /// Whether shuffle was on when the song started.
  final bool? shuffle;

  /// How long the song was actually heard: paused time is left out, and a
  /// seek neither adds nor takes away. Written as the song plays, so a crash
  /// loses only the last few seconds.
  final int? listenedMs;

  /// Null while the play goes on, after a crash, or before schema 9.
  final PlayEnd? ended;

  /// The sync id of the device the song was heard on (plan 16); null is
  /// this device (sync never turned on, or a play from before Turn on).
  final String? device;
}

/// Where the player writes its plays: the History table in the app, a
/// stand-in in tests.
abstract interface class PlayLog {
  /// Records that [trackId] started to sound; returns the play's id.
  int beginPlay(int trackId, {required PlayStart start, required bool shuffle});

  /// Writes how long play [playId] was heard so far and how it ended (null:
  /// it goes on). [checkpoint]: the player's write every few seconds, kept
  /// so a crash loses little, which is not sent to the user's other devices
  /// (plan 15); a pause, seek or end is.
  void updatePlay(
    int playId, {
    required int listenedMs,
    PlayEnd? ended,
    bool checkpoint = false,
  });

  /// The newest play, or null when nothing ever played.
  HistoryEntry? lastPlay();
}

/// A named Stack: a list that only grows on top.
class StackInfo {
  const StackInfo({
    required this.id,
    required this.name,
    required this.createdAtMs,
    required this.entryCount,
  });

  final int id;
  final String name;
  final int createdAtMs;
  final int entryCount;
}

/// One song placed on a Stack. The same song can be on a Stack many times;
/// each placement is its own entry.
class StackEntry {
  const StackEntry(this.id, this.trackId, this.addedAtMs);

  final int id;
  final int trackId;
  final int addedAtMs;
}

/// What [LibraryStore.upsertTracks] wrote.
class UpsertResult {
  const UpsertResult(this.ids, this.changedIds, {this.creditsChanged = false});

  /// Library ids of all given songs, in input order.
  final List<int> ids;

  /// Ids of songs that were added or whose stored fields changed (a cleared
  /// gone mark counts as a change).
  final List<int> changedIds;

  /// Whether the stored artists of any given song changed (plan 09). Not a
  /// song change, but the artist places must be rebuilt.
  final bool creditsChanged;
}

/// A song key's state in the library: its VK access key, stored cover links
/// and when it was marked gone (null while the source still has it).
/// A favorite song and when it was made one (plan 05).
typedef Favorite = ({int trackId, int addedAtMs});

typedef KnownTrack = ({
  String? accessKey,
  String? coverUrl,
  String? coverLargeUrl,
  String? coverMidUrl,
  String? coverFullUrl,
  int? goneAtMs,
});

/// A VK album as a song's row links to it: the account (source) whose reply
/// named it, its "ownerId_albumId" key and the access key VK needs to list
/// its songs.
typedef VkAlbumLink = ({int sourceId, String key, String? accessKey});

/// A VK artist's stored photo (plan 09): small and large links, both null
/// when VK had none, and when that was read (Unix milliseconds).
typedef StoredArtistPhoto = ({String? small, String? large, int fetchedAtMs});

/// A song's stored lyrics from one source (plan 10): the lyrics, or null
/// when the source said it has none; VK's change mark; when it was asked.
typedef StoredLyrics = ({
  Lyrics? lyrics,
  String? md5,
  int fetchedAtMs,

  /// An outside source's facts of the song (LyricsCandidate.metaToJson).
  String? meta,
});

/// What [LibraryStore.mergeSameSongs] did.
class MergeResult {
  const MergeResult(
    this.merged,
    this.unusedFiles, {
    this.unmerged = 0,
    this.marked = 0,
  });

  /// Rows that became copies of another row.
  final int merged;

  /// Copies listed on their own again: their rule no longer holds.
  final int unmerged;

  /// Copies that only moved between the certain and the likely rule.
  final int marked;

  /// Stored audio no row points at any more; the caller deletes the files.
  final List<String> unusedFiles;

  /// Whether the listed library changed, so it has to be loaded again.
  bool get changed => merged > 0 || unmerged > 0 || marked > 0;
}

/// A row whose VK file the sync prints (Stage L): its id, its account, and
/// the song's key and access key in that account.
typedef PrintRequest = ({
  int trackId,
  int sourceId,
  String sourceKey,
  String? accessKey,
});

/// A listed VK song whose file plays more than 3 s off its listed length
/// and that has no version chosen for that length yet (Stage M2): what VK's
/// search needs to find its uploads.
class SwappedSong {
  const SwappedSong({
    required this.trackId,
    required this.sourceId,
    required this.sourceKey,
    required this.artist,
    required this.title,
    required this.listedSec,
    required this.ownSeconds,
    required this.ownKeys,
    this.accessKey,
    this.ownBytes,
    this.vkTrackId,
  });

  /// The listed row, its account and its key there.
  final int trackId;
  final int sourceId;
  final String sourceKey;
  final String? accessKey;
  final String artist;
  final String title;
  final int listedSec;

  /// How long VK's file for the row plays, and its size.
  final double ownSeconds;
  final int? ownBytes;

  /// VK's `track_id` of the row; null when VK gives none.
  final int? vkTrackId;

  /// The keys of the row and of its merged copies in every account: VK's
  /// current file, never offered as another upload.
  final Set<String> ownKeys;
}

/// A cached song's stored file, as the cache limit sees it.
class CachedAudio {
  const CachedAudio({
    required this.trackId,
    required this.path,
    required this.bytes,
    required this.lastUsedMs,
  });

  final int trackId;

  /// Stored path, relative to the data folder (or absolute).
  final String path;
  final int bytes;

  /// Last play, or when the file was stored if never played; Unix ms.
  final int lastUsedMs;
}
