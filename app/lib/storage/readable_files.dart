/// Readable song files (plan 13 D3): with the setting on, every downloaded
/// song is also kept as "Artist - Title.mp3" with tags and cover in a folder
/// the user picks (Music\Ownsemble at first), for other players, phones and
/// backups. The app's own stored audio stays where it is; these are copies.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../library/library_store.dart';
import '../library/track.dart';
import '../platform/file_names.dart';
import '../platform/free_space.dart';
import '../playback/mp3_length.dart';
import 'audio_storage.dart';
import 'cover_store.dart';
import 'id3_tag.dart';

/// The file name of [track]'s readable copy: "Artist - Title.mp3", with the
/// characters Windows refuses replaced; "Song.mp3" when both are empty.
String readableFileName(Track track) {
  final a = track.artist.trim(), t = track.title.trim();
  final song = a.isEmpty
      ? t
      : t.isEmpty
      ? a
      : '$a - $t';
  final stem = safeFileNamePart(song);
  return '${stem.isEmpty ? 'Song' : stem}.mp3';
}

/// The id written into [track]'s readable copy: "vk_OWNER_AUDIO".
String readableOwnId(Track track) => '${track.source.name}_${track.sourceKey}';

/// Ownsemble in the user's Music folder (the known folder, which OneDrive
/// or the user may have moved), or USERPROFILE\Music when Windows does not
/// say; on Linux the XDG Music folder.
String musicOwnsembleFolder() {
  if (!Platform.isWindows) {
    return p.join(xdgUserFolder('MUSIC', 'Music'), 'Ownsemble');
  }
  final music =
      knownFolderPath(0x4BD8D571, 0x6D19, 0x48D3, const [
        0xBE, 0x97, 0x42, 0x22, 0x20, 0x08, 0x0E, 0x43, //
      ]) ??
      p.join(Platform.environment['USERPROFILE'] ?? '.', 'Music');
  return p.join(music, 'Ownsemble');
}

/// [track]'s cover for its readable copy, biggest first: a size already on
/// disk in [covers], else fetched straight from VK and not kept (the
/// tiles' cover cache has no limit, and full-size covers for every download
/// would grow it by hundreds of MB: review of D3); the list row's small one
/// only when no bigger one can be had.
Future<Uint8List?> readableCover(CoverStore covers, Track track) async {
  final big = [?track.coverFullUrl, ?track.coverLargeUrl, ?track.coverMidUrl];
  for (final url in big) {
    final path = covers.storedPath(url);
    if (path != null) return File(path).readAsBytes();
  }
  for (final url in big) {
    if (covers.isUnavailable(url)) continue;
    final bytes = await _fetchImage(url);
    if (bytes != null) return bytes;
  }
  final small = track.coverUrl;
  final path = small == null ? null : covers.storedPath(small);
  return path == null ? null : File(path).readAsBytes();
}

/// The JPEG or PNG image at [url], or null on any failure or anything else
/// (an error page, more than 8 MB).
Future<Uint8List?> _fetchImage(String url) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final response = await (await http.getUrl(Uri.parse(url)))
        .close()
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 15))) {
      bytes.add(chunk);
      if (bytes.length > 8 * 1024 * 1024) return null;
    }
    final image = bytes.takeBytes();
    return imageMimeOf(image) == null ? null : image;
  } on Object {
    return null;
  } finally {
    http.close(force: true);
  }
}

/// The readable copies of downloaded songs, kept in step with the
/// downloads: a pass writes the copy of a new download, removes the copy of
/// a removed one, renames it when the song's name changed, writes it again
/// when its audio changed and moves it when the folder changed. Off, no
/// pass runs and the folder is left as it is.
class ReadableFiles extends ChangeNotifier {
  ReadableFiles({
    required this._store,
    required this._storage,
    this._cover,
    String Function()? defaultFolder,
    int? Function(String folder)? freeBytes,
    this._quickDelay = const Duration(seconds: 2),
  }) : _defaultFolder = defaultFolder ?? musicOwnsembleFolder,
       _freeBytes = freeBytes ?? freeBytesAt {
    _storage.addListener(_storageChanged);
  }

  /// Setting: 'on' while readable copies are kept.
  static const onSetting = 'files.readable';

  /// Setting: the folder the user picked; Music\Ownsemble when unset.
  static const folderSetting = 'files.readable_folder';

  /// What must stay free on the folder's drive: a pass stops before a copy
  /// that would leave less.
  static const reserveBytes = 1024 * 1024 * 1024;

  final LibraryStore _store;
  final AudioStorage _storage;
  final Future<Uint8List?> Function(Track track)? _cover;
  final String Function() _defaultFolder;
  final int? Function(String folder) _freeBytes;
  final Duration _quickDelay;
  late final String _default = _defaultFolder();

  Timer? _quick;
  Future<void>? _loop;
  bool _wanted = false;
  bool _wantedFull = false;
  bool _disposed = false;

  bool _running = false;
  int _done = 0;
  int _total = 0;
  String? _error;

  /// Whether readable copies are kept.
  bool get on => _store.readSetting(onSetting) == 'on';

  /// The folder the copies go to.
  String get folder => _store.readSetting(folderSetting) ?? _default;

  /// Whether a pass is writing or removing copies now.
  bool get running => _running;

  /// Copies written or removed so far in the running pass, of [total].
  int get done => _done;
  int get total => _total;

  /// Why the last pass did not finish everything, in words; null when it
  /// did.
  String? get error => _error;

  /// The copies in the folder now: how many and their bytes.
  ({int songs, int bytes}) get written {
    final here = folder;
    var songs = 0, bytes = 0;
    for (final record in _store.readableFiles()) {
      if (!_samePath(record.folder, here)) continue;
      songs++;
      bytes += record.bytes;
    }
    return (songs: songs, bytes: bytes);
  }

  /// Turns readable copies on or off. On, a full pass copies every download
  /// made so far; off leaves the folder as it is.
  void setOn(bool on) {
    _store.writeSetting(onSetting, on ? 'on' : null);
    if (!on) _error = null;
    notifyListeners();
    if (on) unawaited(sync(full: true));
  }

  /// Picks the folder; while on, the copies move there.
  void setFolder(String folder) {
    _store.writeSetting(folderSetting, folder);
    _error = null;
    notifyListeners();
    if (on) unawaited(sync(full: true));
  }

  /// Songs' names may have changed (a sync ran): a quick pass soon renames
  /// their copies.
  void songsChanged() => _storageChanged();

  void _storageChanged() {
    if (_disposed || !on) return;
    _quick?.cancel();
    _quick = Timer(_quickDelay, () => unawaited(sync()));
  }

  /// Runs a pass; one asked for while a pass runs runs after it, and the
  /// returned future waits for that one too. A [full] pass also looks for
  /// copies the user deleted, which costs a look at every file.
  Future<void> sync({bool full = false}) {
    _wanted = true;
    _wantedFull |= full;
    return _loop ??= _run();
  }

  /// Completes when no pass runs or waits.
  Future<void> whenIdle() => _loop ?? Future<void>.value();

  Future<void> _run() async {
    // Let [sync] store this future before a pass that has nothing to do
    // returns.
    await Future<void>.value();
    try {
      while (_wanted && !_disposed) {
        final full = _wantedFull;
        _wanted = false;
        _wantedFull = false;
        await _pass(full: full);
      }
    } finally {
      _loop = null;
    }
  }

  /// Whether [a] and [b] name one folder: Windows names ignore case, and a
  /// trailing separator or a "." changes nothing (review of D3).
  static bool _samePath(String a, String b) =>
      p.normalize(a).toLowerCase() == p.normalize(b).toLowerCase();

  /// Lets the app draw a frame: a pass over thousands of songs must not
  /// hold the UI thread (review of D3).
  static Future<void> _yield() => Future<void>.delayed(Duration.zero);

  Future<void> _pass({required bool full}) async {
    if (!on) return;
    final here = folder;
    if (full) await _sweepParts(here);
    // One copy per stored file: songs merged into one point at one file.
    final wanted = <int, ({Track track, int bytes})>{};
    final paths = <String>{};
    for (final song in _store.downloadedSongs()) {
      final path = song.track.localPath;
      // A SoundCloud version is MP4 audio: an ID3 tag in front would break
      // it, so it gets no readable copy yet (plan 24 B4b).
      if (path == null ||
          path.endsWith(AudioStorage.m4aExtension) ||
          !paths.add(path)) {
        continue;
      }
      wanted[song.track.id] = song;
    }
    final records = {
      for (final record in _store.readableFiles()) record.trackId: record,
    };
    // A record in a folder that is not there (a drive unplugged) stays, so
    // its copy goes once the drive is back (review of D3).
    final folders = <String, bool>{};
    bool reachable(String folder) =>
        folders[folder] ??= Directory(folder).existsSync();
    final gone = [
      for (final record in records.values)
        if (!wanted.containsKey(record.trackId) && reachable(record.folder))
          record,
    ];
    final work = <({Track track, int bytes, ReadableFileRecord? record})>[];
    var looked = 0;
    for (final song in wanted.values) {
      final record = records[song.track.id];
      final missing =
          full &&
          record != null &&
          _samePath(record.folder, here) &&
          !File(p.join(here, record.name)).existsSync();
      if (full && ++looked % 200 == 0) await _yield();
      if (record == null ||
          !_samePath(record.folder, here) ||
          record.audioPath != song.track.localPath ||
          record.audioBytes != song.bytes ||
          !_nameFits(record.name, readableFileName(song.track)) ||
          missing) {
        work.add((track: song.track, bytes: song.bytes, record: record));
      }
    }
    if (gone.isEmpty && work.isEmpty) {
      if (_error != null) {
        _error = null;
        notifyListeners();
      }
      return;
    }
    _running = true;
    _done = 0;
    _total = gone.length + work.length;
    notifyListeners();
    var failed = 0;
    String? why;
    String? stopped;
    try {
      // Removals first: they free space for the copies.
      for (final record in gone) {
        await _yield();
        if (_disposed || !on) return;
        try {
          _deleteIfOurs(File(p.join(record.folder, record.name)), record.ownId);
          _store.removeReadableFile(record.trackId);
        } on FileSystemException catch (error) {
          failed++;
          why ??= error.osError?.message ?? error.message;
        }
        _done++;
        notifyListeners();
      }
      for (final item in work) {
        await _yield();
        // Switched off or moved meanwhile: stop; the setter asked for the
        // next pass (review of D3).
        if (_disposed || !on || !_samePath(folder, here)) return;
        final free = _freeBytes(_existingAncestor(here));
        if (free != null && free - item.bytes < reserveBytes) {
          stopped =
              'Stopped: less than 1 GB would stay free on '
              '${p.rootPrefix(here)}';
          break;
        }
        try {
          await _place(item.track, item.bytes, item.record, here);
        } on FileSystemException catch (error) {
          failed++;
          why ??= error.osError?.message ?? error.message;
        }
        _done++;
        notifyListeners();
      }
    } finally {
      _running = false;
      _error =
          stopped ??
          (failed == 0
              ? null
              : '$failed ${failed == 1 ? 'song' : 'songs'} could not be '
                    'written: $why');
      if (!_disposed) notifyListeners();
    }
  }

  /// [folder] or its nearest parent that exists: Windows tells the free
  /// space only of a folder that is there.
  static String _existingAncestor(String folder) {
    var at = folder;
    while (!Directory(at).existsSync()) {
      final up = p.dirname(at);
      if (up == at) break;
      at = up;
    }
    return at;
  }

  /// Whether [name] is [wanted], or [wanted] with a number that kept it
  /// apart from a file of the same name ("Name (2).mp3"). Windows names
  /// differ only in letters' case, so case does not count.
  static bool _nameFits(String name, String wanted) {
    final have = name.toLowerCase(), want = wanted.toLowerCase();
    if (have == want) return true;
    final stem = p.basenameWithoutExtension(want);
    return RegExp('^${RegExp.escape(stem)} \\(\\d+\\)\\.mp3\$').hasMatch(have);
  }

  /// The id in [file]'s tag, read from its first 4 KB; null when it has
  /// none of ours or cannot be read.
  static String? _idIn(File file) {
    RandomAccessFile? open;
    try {
      open = file.openSync();
      return ownIdOf(open.readSync(4096));
    } on FileSystemException {
      return null;
    } finally {
      open?.closeSync();
    }
  }

  /// Deletes [file] when it is there and still carries [ownId]; a file the
  /// user replaced is left alone.
  static void _deleteIfOurs(File file, String ownId) {
    if (!file.existsSync()) return;
    if (_idIn(file) != ownId) return;
    file.deleteSync();
  }

  /// Where [track]'s copy goes in [folder]: [record]'s own file when it is
  /// there under a fitting name; else the song's name, or the first
  /// numbered name that is free or already ours.
  File _targetFor(Track track, ReadableFileRecord? record, String folder) {
    final wanted = readableFileName(track);
    final id = readableOwnId(track);
    if (record != null &&
        _samePath(record.folder, folder) &&
        _nameFits(record.name, wanted)) {
      final own = File(p.join(folder, record.name));
      // A file the user put there instead is never overwritten (review of
      // D3): the copy then takes a free numbered name.
      if (!own.existsSync() || _idIn(own) == id) return own;
    }
    final stem = p.basenameWithoutExtension(wanted);
    for (var n = 1; ; n++) {
      final file = File(p.join(folder, n == 1 ? wanted : '$stem ($n).mp3'));
      if (!file.existsSync() || _idIn(file) == id) return file;
    }
  }

  /// Writes (or moves) [track]'s copy into [folder] and records it; the
  /// copy it replaces, elsewhere or under another name, goes.
  Future<void> _place(
    Track track,
    int audioBytes,
    ReadableFileRecord? record,
    String folder,
  ) async {
    final audioPath = track.localPath!;
    final id = readableOwnId(track);
    Directory(folder).createSync(recursive: true);
    final target = _targetFor(track, record, folder);
    final old = record == null
        ? null
        : File(p.join(record.folder, record.name));
    final sameFile = old != null && _samePath(old.path, target.path);
    int bytes;
    final onlyMoved =
        record != null &&
        !_samePath(record.folder, folder) &&
        record.audioPath == audioPath &&
        record.audioBytes == audioBytes &&
        _nameFits(record.name, readableFileName(track)) &&
        old!.existsSync() &&
        _idIn(old) == id &&
        !target.existsSync();
    if (onlyMoved) {
      bytes = await _move(old, target);
    } else {
      bytes = await _write(track, audioPath, target);
      if (old != null && !sameFile) {
        try {
          _deleteIfOurs(old, record!.ownId);
        } on FileSystemException {
          // Open in another player: the new copy is in place anyway.
        }
      }
    }
    _store.saveReadableFile(
      ReadableFileRecord(
        trackId: track.id,
        ownId: id,
        folder: folder,
        name: p.basename(target.path),
        audioPath: audioPath,
        audioBytes: audioBytes,
        bytes: bytes,
      ),
    );
  }

  /// Moves [from] to [to]: a rename on one drive, else a copy through a
  /// ".part" name and a delete. Returns the size.
  static Future<int> _move(File from, File to) async {
    try {
      return from.renameSync(to.path).lengthSync();
    } on FileSystemException {
      // Another drive.
    }
    final part = File('${to.path}.part');
    try {
      await from.copy(part.path);
      part.renameSync(to.path);
    } on FileSystemException {
      if (part.existsSync()) part.deleteSync();
      rethrow;
    }
    try {
      from.deleteSync();
    } on FileSystemException {
      // Open elsewhere: the copy is in place; the old one stays.
    }
    return to.lengthSync();
  }

  /// Writes [track]'s copy to [target]: the tag, then the stored audio
  /// without VK's own tag, through a ".part" file, so the folder only ever
  /// holds whole files. Returns the size.
  Future<int> _write(Track track, String audioPath, File target) async {
    final source = _storage.fileAt(audioPath);
    final open = source.openSync();
    final int start;
    try {
      start = audioStartOf(open.readSync(10)) ?? 0;
    } finally {
      open.closeSync();
    }
    Uint8List? cover;
    final getCover = _cover;
    if (getCover != null) {
      try {
        cover = await getCover(track).timeout(const Duration(seconds: 20));
      } on Object {
        // No cover: the file is written without a picture.
      }
    }
    final tag = id3v23Tag(
      SongTags(
        title: track.title,
        artist: track.artist,
        album: track.album,
        cover: cover,
        ownId: readableOwnId(track),
      ),
    );
    final part = File('${target.path}.part');
    final sink = part.openWrite();
    try {
      sink.add(tag);
      await sink.addStream(source.openRead(start));
      await sink.close();
    } on Object {
      try {
        await sink.close();
      } on Object {
        // The write already failed; that error is the one to tell.
      }
      if (part.existsSync()) part.deleteSync();
      rethrow;
    }
    try {
      if (target.existsSync()) target.deleteSync();
      return part.renameSync(target.path).lengthSync();
    } on FileSystemException {
      // The old copy is open in another player: no half-done file stays.
      if (part.existsSync()) part.deleteSync();
      rethrow;
    }
  }

  /// Deletes ".part" files of the app's in [folder], left by a write cut
  /// short (the app closed or killed); another program's are left alone.
  static Future<void> _sweepParts(String folder) async {
    final dir = Directory(folder);
    if (!dir.existsSync()) return;
    try {
      await for (final entry in dir.list()) {
        if (entry is! File || !entry.path.endsWith('.part')) continue;
        if (_idIn(entry) == null) continue;
        try {
          entry.deleteSync();
        } on FileSystemException {
          // Being written right now, or open: the next full pass.
        }
      }
    } on FileSystemException {
      // The folder went away meanwhile: nothing to sweep.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _quick?.cancel();
    _storage.removeListener(_storageChanged);
    super.dispose();
  }
}
