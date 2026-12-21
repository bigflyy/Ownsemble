/// Fetches a SoundCloud song's HLS parts several at a time (plan 24 B1).
///
/// mpv alone fetches the parts one by one and buffers several before the
/// first sound: 10-18 s through this PC's line (session 139). The reader
/// asks for [PartReader.parallel] parts at once, the part the player asks
/// for first (a seek jumps ahead), and joins them into one file once all
/// are in. Each part goes to its own file in a folder of the reader's
/// (plan 24 B4b: a 1-hour mix is about 72 MB, not held in memory), which
/// [PartReader.close] deletes. No link is logged or kept.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'hls_playlist.dart';

/// A part the server would not deliver.
class PartFailed implements Exception {
  const PartFailed(this.index, this.status);

  /// Its index in [HlsPlaylist.files] (0 is the init part).
  final int index;

  /// The HTTP status, or 0 when the connection failed.
  final int status;

  @override
  String toString() => 'part $index failed (HTTP $status)';
}

/// Reads every file of one [HlsPlaylist], in order unless one is asked for.
class PartReader {
  PartReader(
    this.playlist, {
    required this._http,
    this.parallel = 4,
    this.tries = 2,
    this.partTimeout = const Duration(seconds: 8),
    this.retryPause = const Duration(milliseconds: 300),
    this._headers = const {},
    required this.folder,
  }) : _files = playlist.files {
    _parts = [for (final _ in _files) _newPart()];
    // Nobody may wait for the whole song (a song skipped early): its
    // failure must not report an unhandled error.
    _whole.future.ignore();
  }

  static Completer<File> _newPart() {
    final part = Completer<File>();
    // A part nobody waits for must not report an unhandled error.
    part.future.ignore();
    return part;
  }

  final HlsPlaylist playlist;
  final HttpClient _http;
  final Map<String, String> _headers;
  final List<Uri> _files;
  late final List<Completer<File>> _parts;

  /// Where the parts are written, one file each; made when the first part
  /// arrives, deleted by [close].
  final Directory folder;

  /// Parts that failed, by index, with the status: asked for again, one
  /// that failed for the line (not a refusal) is fetched anew.
  final _failed = <int, int>{};

  /// Parts fetched at once.
  final int parallel;

  /// Tries per part before it fails.
  final int tries;

  /// The longest one try of one part may take. Two tries with the pause
  /// stay under mpv's own 20 s network timeout for the local request.
  final Duration partTimeout;

  /// The wait before the next try, times the tries so far.
  final Duration retryPause;

  final _started = <int>{};
  final _urgent = <int>[];
  var _next = 0;
  var _running = 0;
  var _closed = false;
  final _whole = Completer<void>();
  var _done = 0;

  /// The files' count (init part included).
  int get count => _files.length;

  /// How many parts are in.
  int get fetched => _done;

  /// Completes once every part is in; fails with the first part that
  /// failed.
  Future<void> get whole => _whole.future;

  /// Starts fetching, from the first file.
  void start() => _fill();

  /// The file of part [index]; fetched before any other not yet started,
  /// and the parts after it follow (a seek plays on from there).
  /// A part that failed for the line is fetched again (the whole song
  /// stays failed: this play saves nothing); a refused one stays failed.
  Future<File> part(int index) {
    final status = _failed[index];
    if (status != null && !_refused(status) && !_closed) {
      _failed.remove(index);
      _started.remove(index);
      _parts[index] = _newPart();
    }
    if (!_started.contains(index)) {
      _urgent
        ..remove(index)
        ..insert(0, index);
      _next = index + 1;
      _fill();
    }
    return _parts[index].future;
  }

  /// Stops fetching and deletes the parts' files; parts not in fail.
  void close() {
    if (_closed) return;
    _closed = true;
    for (final (index, part) in _parts.indexed) {
      if (!part.isCompleted) part.completeError(PartFailed(index, 0));
    }
    if (!_whole.isCompleted) _whole.completeError(const PartFailed(-1, 0));
    try {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    } on FileSystemException {
      // A part still open for the player (Windows): the next start's
      // clean-up of the parts folders takes it.
    }
  }

  int? _take() {
    while (_urgent.isNotEmpty) {
      final index = _urgent.removeAt(0);
      if (_started.add(index)) return index;
    }
    for (var step = 0; step < _files.length; step++) {
      final index = (_next + step) % _files.length;
      if (_started.add(index)) {
        _next = index + 1;
        return index;
      }
    }
    return null;
  }

  void _fill() {
    while (!_closed && _running < parallel) {
      final index = _take();
      if (index == null) return;
      _running++;
      unawaited(
        _fetch(index).whenComplete(() {
          _running--;
          _fill();
        }),
      );
    }
  }

  Future<void> _fetch(int index) async {
    var status = 0;
    for (var attempt = 1; attempt <= tries && !_closed; attempt++) {
      if (attempt > 1) await Future<void>.delayed(retryPause * (attempt - 1));
      try {
        final bytes = await _get(_files[index]);
        if (_closed) return;
        // Written at once, before anything else can run: a close meanwhile
        // cannot delete the folder under the write.
        folder.createSync(recursive: true);
        final file = File('${folder.path}${Platform.pathSeparator}$index.part')
          ..writeAsBytesSync(bytes, flush: false);
        _parts[index].complete(file);
        _done++;
        if (_done == _files.length && !_whole.isCompleted) _whole.complete();
        return;
      } on PartFailed catch (failure) {
        status = failure.status;
        // A refusal (an expired link) does not get better by asking again.
        if (_refused(status)) break;
      } on Object {
        status = 0;
      }
    }
    if (_closed) return;
    final failure = PartFailed(index, status);
    _failed[index] = status;
    _parts[index].completeError(failure);
    if (!_whole.isCompleted) _whole.completeError(failure);
  }

  static bool _refused(int status) =>
      status == 403 || status == 404 || status == 410;

  /// One try; a try past [partTimeout] is aborted, so a stalled download
  /// gives its connection back before the next try starts.
  Future<Uint8List> _get(Uri uri) async {
    HttpClientRequest? request;
    var late = false;
    final timer = Timer(partTimeout, () {
      late = true;
      request?.abort(TimeoutException('part'));
    });
    try {
      request = await _http.getUrl(uri);
      if (late) throw TimeoutException('part');
      _headers.forEach(request.headers.set);
      // Lengths are compared as sent: no compression.
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((_) {});
        throw PartFailed(-1, response.statusCode);
      }
      final builder = BytesBuilder(copy: false);
      await response.forEach(builder.add);
      final bytes = builder.takeBytes();
      final length = response.contentLength;
      if (length >= 0 && bytes.length != length) {
        throw const PartFailed(-1, 0);
      }
      return bytes;
    } finally {
      timer.cancel();
    }
  }

  /// Writes the whole song to [target] once every part is in: through a
  /// temporary file renamed at the end, so a cut-off write never looks like
  /// a song. Returns the bytes written.
  Future<int> saveTo(File target) async {
    await whole;
    final temp = File('${target.path}.part');
    temp.parent.createSync(recursive: true);
    final sink = temp.openWrite();
    var bytes = 0;
    try {
      for (final part in _parts) {
        final file = await part.future;
        await sink.addStream(file.openRead());
        bytes += file.lengthSync();
      }
      await sink.close();
    } on Object {
      await sink.close().catchError((_) {});
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
    if (target.existsSync()) target.deleteSync();
    temp.renameSync(target.path);
    return bytes;
  }
}
