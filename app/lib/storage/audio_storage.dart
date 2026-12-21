import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../library/library_store.dart';
import '../library/track.dart';

/// Where a song's audio is stored right now: its path (relative to the data
/// folder, or absolute) and whether it is downloaded. Null path: not stored.
typedef StoredState = ({String? path, bool pinned});

/// Fetches a song's whole audio into [target] (whole, or nothing written)
/// and returns its size; [onProgress] hears how far it got, in any unit.
/// A SoundCloud version's download (plan 24 B4); VK's goes by link.
typedef AudioFetch = Future<int> Function(
  File target,
  void Function(int done, int total) onProgress,
);

/// The app's stored audio: songs cached while streaming and downloaded
/// songs, both in the data folder's `cache` folder under internal names.
///
/// Everything that decides where audio files live goes through here, so a
/// later setting (readable names and tags in a folder the user picks) is a
/// change to this class, not to the player or the UI.
///
/// The library list holds the songs as loaded at start or after a sync; what
/// changed since (cached, downloaded, removed) is kept here and wins.
class AudioStorage extends ChangeNotifier {
  AudioStorage({required this.dataDir, required this._store});

  /// Setting with the cache limit in bytes.
  static const limitSetting = 'cache_limit_bytes';

  /// Default limit for cached (not downloaded) songs: 5 GB.
  static const defaultLimitBytes = 5 * 1024 * 1024 * 1024;

  final String dataDir;
  final LibraryStore _store;
  final _changed = <int, StoredState>{};
  final _downloading = <int>{};

  /// Saves running while songs stream (track id to the save's result).
  final _saving = <int, Future<int?>>{};

  /// How far running saves and downloads are (track id to whole percent).
  final _percent = <int, int>{};
  final _progress = ValueNotifier<int>(0);

  /// Fires when a running save or download gets further. Apart from this
  /// notifier itself, which rebuilds the song list: a save reports up to a
  /// hundred times.
  Listenable get progress => _progress;

  /// Marks [track]'s stored file as holding the version chosen before
  /// (plan 24 B0): a play streams the version chosen now instead, and a
  /// download stays until a new file takes its place.
  void markOutdated(Track track) => _store.markAudioOutdated(track.id);

  /// Whether [track]'s stored file holds the version chosen before.
  bool isOutdated(Track track) => _store.audioOutdated(track.id);

  /// How [track]'s audio is stored now.
  StoredState stateOf(Track track) =>
      _changed[track.id] ?? (path: track.localPath, pinned: track.pinned);

  /// Whether a Download of [track] is in progress.
  bool isDownloading(Track track) => _downloading.contains(track.id);

  /// The save of [track] running while it streams (completes with the
  /// size once saved, or null); null when none runs.
  Future<int?>? savingOf(Track track) => _saving[track.id];

  /// Whether [track] is being saved while it streams.
  bool isSaving(Track track) => _saving.containsKey(track.id);

  /// Whether [track]'s audio is on disk now, so a Download only marks it.
  bool hasFile(Track track) {
    final path = stateOf(track).path;
    return path != null && fileAt(path).existsSync();
  }

  /// How much of [track]'s audio is stored, 0 to 1: the part saved so far
  /// during a save or download, else all or nothing.
  double savedShare(Track track) {
    final percent = _percent[track.id];
    if (percent != null) return percent / 100;
    return stateOf(track).path == null ? 0 : 1;
  }

  /// Notes that a save of [track] reached [bytes] of [total] (negative:
  /// size unknown, no progress to show).
  void noteProgress(Track track, int bytes, int total) {
    if (total <= 0) return;
    final percent = bytes * 100 ~/ total;
    if (_percent[track.id] == percent) return;
    _percent[track.id] = percent;
    _progress.value++;
  }

  /// The stored limit's value for No limit (Settings, plan 13).
  static const noLimit = 'none';

  /// Cache limit for songs that are not downloaded, in bytes; null for no
  /// limit.
  int? get limitBytes {
    final text = _store.readSetting(limitSetting);
    if (text == noLimit) return null;
    return int.tryParse(text ?? '') ?? defaultLimitBytes;
  }

  /// Bytes of cached songs (each file once), the part the limit counts.
  int get cachedBytes => _store.cachedBytes();

  /// Bytes of downloaded songs (each file once): never counted, never
  /// removed by the limit or Clear cache.
  int get downloadedBytes => _store.downloadedBytes();

  /// Sets the cache limit ([bytes] null: no limit) and trims the cache down
  /// to it at once; [keep] (the song playing) stays. Returns the ids of
  /// songs removed.
  List<int> setLimit(int? bytes, {Set<int> keep = const {}}) {
    _store.writeSetting(limitSetting, bytes == null ? noLimit : '$bytes');
    final removed = applyLimit(keep: keep);
    notifyListeners();
    return removed;
  }

  /// Removes every cached song except [keep] (the songs in use: the one
  /// playing keeps playing) and songs being saved or downloaded now.
  /// Downloaded songs stay. Returns how many songs lost their stored audio
  /// and the bytes of the files deleted.
  ({int songs, int bytes}) clearCache({Set<int> keep = const {}}) {
    final evicted = _evict(keep: keep);
    return (songs: evicted.ids.length, bytes: evicted.bytes);
  }

  /// What [clearCache] would remove now: songs and bytes, for its question.
  ({int songs, int bytes}) clearable({Set<int> keep = const {}}) {
    final users = _store.audioPathUseCounts();
    var songs = 0;
    var bytes = 0;
    for (final cached in _store.evictionOrder()) {
      if (_spared(cached.trackId, keep)) continue;
      songs++;
      final others = (users[cached.path] ?? 1) - 1;
      users[cached.path] = others;
      if (others == 0) bytes += cached.bytes;
    }
    return (songs: songs, bytes: bytes);
  }

  bool _spared(int trackId, Set<int> keep) =>
      keep.contains(trackId) ||
      _saving.containsKey(trackId) ||
      _downloading.contains(trackId);

  /// Takes cached songs' audio away in the limit's order (played longest ago
  /// first), skipping [_spared] ones, until [enough] (given the bytes gone
  /// so far) says so. A file goes with its last song; a file that cannot be
  /// deleted (open elsewhere, on Windows) keeps its song cached, so no file
  /// is left that nothing counts. One read of the users, one transaction.
  ({List<int> ids, int bytes}) _evict({
    required Set<int> keep,
    bool Function(int gone)? enough,
  }) {
    final users = _store.audioPathUseCounts();
    final ids = <int>[];
    var gone = 0;
    for (final cached in _store.evictionOrder()) {
      if (enough != null && enough(gone)) break;
      if (_spared(cached.trackId, keep)) continue;
      final others = (users[cached.path] ?? 1) - 1;
      if (others == 0) {
        try {
          fileAt(cached.path).deleteSync();
        } on PathNotFoundException {
          // Already gone: only the row is left to forget.
        } on FileSystemException {
          continue;
        }
        gone += cached.bytes;
      }
      users[cached.path] = others;
      ids.add(cached.trackId);
    }
    if (ids.isNotEmpty) {
      _store.removeAudioFiles(ids);
      for (final id in ids) {
        _changed[id] = (path: null, pinned: false);
      }
      notifyListeners();
    }
    return (ids: ids, bytes: gone);
  }

  /// Where [track]'s audio is stored, relative to the data folder: an MP3
  /// from VK, or [m4aExtension] for a SoundCloud version (plan 24 B4).
  String relativePathFor(Track track, {String extension = '.mp3'}) =>
      p.join('cache', '${track.source.name}_${track.sourceKey}$extension');

  /// The extension of a SoundCloud version's file: MP4 audio (AAC).
  static const m4aExtension = '.m4a';

  /// Where to save [track] while it streams; null while a Download fetches
  /// it or an earlier play still saves it in the background, because both
  /// would write the same `.part` file.
  String? streamSavePath(Track track, {String extension = '.mp3'}) =>
      isDownloading(track) || isSaving(track)
      ? null
      : relativePathFor(track, extension: extension);

  /// The file at a stored [path].
  File fileAt(String path) => File(resolveAudioPath(dataDir, path));

  /// Notes that [track] is being saved while it streams; [stored] completes
  /// with the size once saved, or null. A Download meanwhile waits for it
  /// instead of fetching the song a second time.
  void noteSaving(Track track, Future<int?> stored) {
    _saving[track.id] = stored;
    notifyListeners();
    stored.whenComplete(() {
      if (!identical(_saving[track.id], stored)) return;
      _saving.remove(track.id);
      _percent.remove(track.id);
      notifyListeners();
    });
  }

  /// Records that [track]'s whole audio is now at [path] ([bytes] long),
  /// then removes the oldest cached songs if the cache is over its limit;
  /// [keep] (the song playing now) and [track] itself stay. A file stored
  /// before under another name goes, unless another song points at it (the
  /// save of a stream took the place of an outdated download).
  void recordStored(
    Track track,
    String path,
    int bytes, {
    bool pinned = false,
    Set<int> keep = const {},
  }) {
    final before = stateOf(track);
    _store.saveAudioFile(track.id, path, bytes, pinned: pinned);
    _changed[track.id] = (path: path, pinned: pinned || before.pinned);
    final old = before.path;
    if (old != null && fileAt(old).path != fileAt(path).path) {
      _deleteIfUnused(old);
    }
    applyLimit(keep: {...keep, track.id});
    notifyListeners();
  }

  /// Removes cached songs, played longest ago first, until the cache fits
  /// its limit. Downloaded songs and [keep] are never removed, nor a file
  /// another song still points at. Returns the ids of songs removed.
  List<int> applyLimit({Set<int> keep = const {}}) {
    final limit = limitBytes;
    if (limit == null) return [];
    final cached = _store.cachedBytes();
    if (cached <= limit) return [];
    return _evict(keep: keep, enough: (gone) => cached - gone <= limit).ids;
  }

  /// Downloads [track]: keeps its audio until the user removes it. A song
  /// already cached is just marked downloaded; otherwise its audio is
  /// fetched from the link [resolveUrl] gives, and only from it: no other
  /// copy's file is ever kept instead. Throws when that fails.
  ///
  /// Without [pin] the song is only saved, as plain cache (lyrics fitting
  /// needs its file, plan 10 G2): a stored file stays as it is.
  Future<void> download(
    Track track,
    Future<Uri?> Function() resolveUrl, {
    bool pin = true,
    AudioFetch? fetch,
    String extension = '.mp3',
  }) async {
    if (hasFile(track)) {
      if (!pin) return;
      final path = stateOf(track).path;
      _store.setPinned(track.id, true);
      _changed[track.id] = (path: path, pinned: true);
      notifyListeners();
      return;
    }
    if (!_downloading.add(track.id)) {
      // A save or download of this song runs already (a Download during a
      // fit's save, or the other way round): wait for it, then pin what it
      // stored when asked to (Codex review: one returned at once, so a fit
      // found no file, or a Download was left unpinned).
      final running = _runs[track.id];
      if (running != null) {
        try {
          await running;
        } on Object {
          if (!pin) rethrow;
          return;
        }
      }
      if (pin && hasFile(track)) {
        _store.setPinned(track.id, true);
        _changed[track.id] = (path: stateOf(track).path, pinned: true);
        notifyListeners();
      }
      return;
    }
    notifyListeners();
    final run = _fetch(
      track,
      resolveUrl,
      pin: pin,
      fetch: fetch,
      extension: extension,
    );
    _runs[track.id] = run;
    try {
      await run;
    } finally {
      if (identical(_runs[track.id], run)) _runs.remove(track.id);
    }
  }

  /// Downloads running, by track id, so a second ask can wait for one.
  final _runs = <int, Future<void>>{};

  /// The Download (or save for lyrics fitting) of [track] running now;
  /// null when none runs.
  Future<void>? downloadOf(Track track) => _runs[track.id];

  /// Downloads [track] anew in the version that plays now (another one was
  /// chosen, B46) and keeps it downloaded. The old file stays, downloaded,
  /// until the new one is whole, so a failed download leaves the song
  /// playable offline. The new file gets the other of two names: the old
  /// one may be open in the player, which Windows does not let go.
  Future<void> replaceDownload(
    Track track,
    Future<Uri?> Function() resolveUrl, {
    AudioFetch? fetch,
    String extension = '.mp3',
  }) async {
    final running = _runs[track.id];
    if (running != null) {
      try {
        await running;
      } on Object {
        // The old version's download: its error does not matter now.
      }
    }
    if (!_downloading.add(track.id)) {
      throw StateError('another download of this song is running');
    }
    notifyListeners();
    final old = stateOf(track).path;
    // Compared as files: a path stored on Windows (cache\vk_1_1.mp3) is
    // the usual name's file here too (B44), and must not be deleted as the
    // old one after the new download took that name (live check 137i).
    bool sameFile(String a, String b) => fileAt(a).path == fileAt(b).path;
    final usual = relativePathFor(track, extension: extension);
    final target = old != null && sameFile(old, usual)
        ? p.setExtension(usual, '.v2$extension')
        : usual;
    final run = _fetch(
      track,
      resolveUrl,
      pin: true,
      into: target,
      fetch: fetch,
      extension: extension,
    );
    _runs[track.id] = run;
    try {
      await run;
    } finally {
      if (identical(_runs[track.id], run)) _runs.remove(track.id);
    }
    if (old != null && !sameFile(old, target)) _deleteIfUnused(old);
  }

  /// Deletes the file at [path] unless a song still points at it.
  void _deleteIfUnused(String path) {
    if (_store.audioPathUsers(path) != 0) return;
    try {
      fileAt(path).deleteSync();
    } on FileSystemException {
      // Already gone, or open in mpv: no row points at it, so it is unused.
    }
  }

  /// Deletes [path] once no song points at it any more: the file a removal
  /// could not delete while the player held it open (Windows).
  void deleteLeftover(String path) => _deleteIfUnused(path);

  Future<void> _fetch(
    Track track,
    Future<Uri?> Function() resolveUrl, {
    required bool pin,
    String? into,
    AudioFetch? fetch,
    String extension = '.mp3',
  }) async {
    try {
      // The song is being saved while it streams: wait for that save. A
      // replacement ([into]) fetches the version chosen now instead.
      final saving = into == null ? _saving[track.id] : null;
      if (saving != null && await saving != null) {
        final path = stateOf(track).path;
        if (path != null && !pin) return;
        if (path != null) {
          _store.setPinned(track.id, true);
          _changed[track.id] = (path: path, pinned: true);
          return;
        }
      }
      final path = into ?? relativePathFor(track, extension: extension);
      void onProgress(int bytes, int total) =>
          noteProgress(track, bytes, total);
      final int bytes;
      if (fetch != null) {
        bytes = await fetch(fileAt(path), onProgress);
      } else {
        final url = await resolveUrl();
        if (url == null) throw StateError('VK has no stream for this song');
        bytes = await fetchToFile(url, fileAt(path), onProgress: onProgress);
      }
      recordStored(track, path, bytes, pinned: pin);
    } finally {
      _downloading.remove(track.id);
      _percent.remove(track.id);
      notifyListeners();
    }
  }

  /// Makes a downloaded song plain cache again: it stays stored until the
  /// cache limit needs the space. [keep] is the song playing now.
  /// Forgets [track]'s stored audio, downloaded or cached, and deletes the
  /// file unless another song still points at it. The song streams again.
  void removeStored(Track track) {
    final path = stateOf(track).path;
    if (path == null) return;
    _store.removeAudioFile(track.id);
    _changed[track.id] = (path: null, pinned: false);
    _deleteIfUnused(path);
    notifyListeners();
  }

  void removeDownload(Track track, {Set<int> keep = const {}}) {
    final state = stateOf(track);
    if (state.path == null || !state.pinned) return;
    _store.setPinned(track.id, false);
    _changed[track.id] = (path: state.path, pinned: false);
    applyLimit(keep: keep);
    notifyListeners();
  }
}

/// [AudioServerException.status] when the audio server refused the
/// connection on every try (no HTTP status): VK's server for that file is
/// down for this network, while the line and other songs work (session 69:
/// one song failed so on every acceptance run).
const audioServerRefused = -1;

/// [AudioServerException.status] when the audio server took the connection
/// but broke off the secure (TLS) handshake on every try: VK's server for
/// that file, not the line (session 84: TCP connected in 2 ms and TLS ended
/// at 5 s on every try for one song, for days, while the others played).
const audioServerBrokeTls = -2;

/// Whether [error] is a connection the other side refused (Windows
/// ERROR_CONNECTION_REFUSED and WSAECONNREFUSED, Linux and Android
/// ECONNREFUSED, macOS ECONNREFUSED).
bool isConnectionRefused(Object error) =>
    error is SocketException &&
    const {1225, 10061, 111, 61}.contains(error.osError?.errorCode);

/// The audio server answered with an error instead of audio, or not at all
/// ([status] 0), refused the connection ([audioServerRefused]) or broke off
/// the secure handshake ([audioServerBrokeTls]).
class AudioServerException extends HttpException {
  AudioServerException(this.status) : super('audio server answered $status');

  final int status;
}

/// Fetches [url] completely into [target] through a `.part` file; returns
/// the size. Fails on an HTTP error, a stall of 30 s or a short body, and
/// then leaves no file behind. [onProgress] gets the bytes so far and the
/// whole size (negative when unknown).
Future<int> fetchToFile(
  Uri url,
  File target, {
  HttpClient? client,
  void Function(int bytes, int total)? onProgress,
}) async {
  final http =
      client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10));
  final part = File('${target.path}.part');
  try {
    final response = await (await http.getUrl(url))
        .close()
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw AudioServerException(response.statusCode);
    }
    part.parent.createSync(recursive: true);
    final sink = part.openWrite();
    var bytes = 0;
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        bytes += chunk.length;
        onProgress?.call(bytes, response.contentLength);
      }
    } finally {
      await sink.close();
    }
    if (response.contentLength >= 0 && bytes != response.contentLength) {
      throw HttpException(
        'download ended early: $bytes of ${response.contentLength} bytes',
      );
    }
    if (target.existsSync()) target.deleteSync();
    part.renameSync(target.path);
    return bytes;
  } catch (_) {
    if (part.existsSync()) part.deleteSync();
    rethrow;
  } finally {
    if (client == null) http.close(force: true);
  }
}
