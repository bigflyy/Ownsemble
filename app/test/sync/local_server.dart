// Starts the real sync server code (OracleServer's
// infra/services/ownsemble-sync/app, branch ownsemble-sync) on a free local
// port, so the app's sync tests talk to what will be deployed, never to a
// hand-made fake of it (plan 15 E1).
//
// The server folder is OWNSEMBLE_SYNC_SERVER_DIR or the worktree at
// ../.local/oracleserver-sync; without it the tests that need it skip. On
// Windows it loads libsodium.dll and sqlite3.dll from the app's Release build;
// on Linux the distro's libsodium.so.23 and libsqlite3, as in the server's
// Docker image (apt install libsodium23 libsqlite3-0).
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

/// The pass the local server creates groups with.
const localServerPass = 'local-test-pass';

/// The server's folder, or null when this checkout has none.
String? syncServerDir() {
  final dir =
      Platform.environment['OWNSEMBLE_SYNC_SERVER_DIR'] ??
      p.normalize(
        p.join(
          Directory.current.path,
          '..',
          '.local',
          'oracleserver-sync',
          'infra',
          'services',
          'ownsemble-sync',
          'app',
        ),
      );
  return File(p.join(dir, 'bin', 'server.dart')).existsSync() ? dir : null;
}

/// Why the server tests cannot run here, or null when they can.
String? localServerMissing() {
  final dir = syncServerDir();
  if (dir == null) return 'no sync server checkout';
  if (!File(p.join(dir, '.dart_tool', 'package_config.json')).existsSync()) {
    return 'sync server packages missing: run dart pub get in $dir';
  }
  if (Platform.isWindows) {
    if (!File(p.join(_releaseDir, 'libsodium.dll')).existsSync()) {
      return 'no Release build with libsodium.dll';
    }
  } else {
    for (final lib in ['libsodium.so.23', 'libsqlite3.so.0']) {
      try {
        DynamicLibrary.open(lib);
      } on ArgumentError {
        return 'no $lib (apt install libsodium23 libsqlite3-0)';
      }
    }
  }
  if (!File(_dart).existsSync()) return 'no Dart SDK at $_dart';
  return null;
}

String get _releaseDir => p.normalize(
  p.join(
    Directory.current.path,
    'build',
    'windows',
    'x64',
    'runner',
    'Release',
  ),
);

String get _dart => p.normalize(
  p.join(
    Directory.current.path,
    '..',
    '.local',
    'toolchains',
    'flutter',
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    Platform.isWindows ? 'dart.exe' : 'dart',
  ),
);

/// One running server with its own empty data folder.
class LocalSyncServer {
  LocalSyncServer._(this._process, this.port, this._data, this.output);

  final Process _process;
  final int port;
  final Directory _data;

  /// What the server printed, for a failing test's message.
  final List<String> output;

  String get url => 'http://127.0.0.1:$port';

  /// Starts a server on a free port (or [port]) with an empty data folder
  /// (or [data], to start again from a copy: a server restored from a
  /// backup). [shortLimits] (batch age, snapshot age) starts the worktree's
  /// own launcher bin/short_limits_server.dart instead, which only this
  /// checkout has (plan 15 F1c).
  static Future<LocalSyncServer> start({
    String pass = localServerPass,
    int maxGroups = 3,
    Directory? data,
    int? port,
    (Duration, Duration)? shortLimits,
  }) async {
    final dir = syncServerDir()!;
    if (port == null) {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      port = probe.port;
      await probe.close();
    }
    data ??= Directory.systemTemp.createTempSync('ownsemble_sync_');
    final process = await Process.start(
      _dart,
      [
        'run',
        shortLimits == null
            ? 'bin/server.dart'
            : 'bin/short_limits_server.dart',
      ],
      workingDirectory: dir,
      environment: {
        if (shortLimits != null) ...{
          'OWNSEMBLE_SYNC_BATCH_MAX_AGE_S': '${shortLimits.$1.inSeconds}',
          'OWNSEMBLE_SYNC_SNAPSHOT_AGE_S': '${shortLimits.$2.inSeconds}',
        },
        'OWNSEMBLE_SYNC_PORT': '$port',
        'OWNSEMBLE_SYNC_DATA': data.path,
        'OWNSEMBLE_SYNC_CREATE_PASS': pass,
        'OWNSEMBLE_SYNC_MAX_GROUPS': '$maxGroups',
        if (Platform.isWindows) ...{
          'OWNSEMBLE_SODIUM_LIB': p.join(_releaseDir, 'libsodium.dll'),
          'PATH': '$_releaseDir;${Platform.environment['PATH']}',
        },
      },
    );
    final output = <String>[];
    final ready = Completer<void>();
    void read(Stream<List<int>> stream) => stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          output.add(line);
          if (line.contains('listening on') && !ready.isCompleted) {
            ready.complete();
          }
        });
    read(process.stdout);
    read(process.stderr);
    unawaited(
      process.exitCode.then((code) {
        if (!ready.isCompleted) {
          ready.completeError(
            StateError('server ended with $code:\n${output.join('\n')}'),
          );
        }
      }),
    );
    await ready.future.timeout(
      const Duration(minutes: 3),
      onTimeout: () {
        process.kill();
        throw StateError('server did not start:\n${output.join('\n')}');
      },
    );
    return LocalSyncServer._(process, port, data, output);
  }

  /// The data folder, to copy as a backup while the server is stopped.
  Directory get data => _data;

  /// Stops the server; [keepData] leaves its data folder for a restart.
  Future<void> stop({bool keepData = false}) async {
    // On Windows `dart run` starts the server as a child process: end the
    // whole tree, or the child keeps the port and the data folder. On Linux
    // it becomes the server itself (checked session 131), so kill is enough.
    if (Platform.isWindows) {
      await Process.run('taskkill', ['/PID', '${_process.pid}', '/T', '/F']);
    } else {
      _process.kill();
    }
    await _process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () => -1,
    );
    if (keepData) return;
    try {
      _data.deleteSync(recursive: true);
    } on FileSystemException {
      // The database file may stay locked a moment; it is a temp folder.
    }
  }
}
