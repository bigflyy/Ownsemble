// Host side of the real sync check (plan 15 E1g): the PC app and the app on
// the emulator, each driven by its own integration test, take turns through
// this program.
//
//   dart run tool/sync_check_host.dart [--server URL] [--adb PATH]
//       [--serial emulator-5660] [--minutes 60] [--short-limits B,S]
//
// --short-limits starts the local server with batches kept B seconds and a
// snapshot replaced after S seconds (plan 15 F1c: a phone offline "for
// months" in minutes), through the worktree's own launcher.
//
// Without --server it starts the real server code (test/sync/local_server.dart)
// on 127.0.0.1:18933 and puts two proxies in front of it, one per device, so
// either device can be cut off and let back in:
//
//   PC app     -> 127.0.0.1:18936 (PC proxy)    -> 18933
//   emulator   -> its 127.0.0.1:18936 -> adb reverse -> 18935 (phone proxy)
//
// Both apps name the server http://127.0.0.1:18936, so the QR code the PC
// shows works on the phone too. With --server (the deployed one) there are
// no proxies: the phone goes offline by turning its Wi-Fi and data off, the
// PC cannot go offline.
//
// The message board (127.0.0.1:18932, reached by the phone through adb
// reverse too):
//   PUT /k/NAME   body = value       GET /k/NAME  -> 200 value, 404 not yet
//   POST /do/pc-offline, pc-online, phone-offline, phone-online
// It prints names and actions only, never values (QR texts and recovery
// codes pass through it). It ends when both tests PUT done-pc and
// done-phone, or after --minutes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../test/sync/local_server.dart';

const boardPort = 18932;
const serverPort = 18933;
const phoneProxyPort = 18935;
const pcProxyPort = 18936;

/// A TCP proxy that can refuse everyone and drop what is open.
class SwitchProxy {
  SwitchProxy(this.name, this._server, this.targetPort);

  final String name;
  final ServerSocket _server;
  final int targetPort;
  final _open = <Socket>{};
  bool online = true;

  static Future<SwitchProxy> start(String name, int port, int target) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    final proxy = SwitchProxy(name, server, target);
    server.listen(proxy._accept);
    return proxy;
  }

  Future<void> _accept(Socket client) async {
    if (!online) {
      client.destroy();
      return;
    }
    Socket upstream;
    try {
      upstream = await Socket.connect(InternetAddress.loopbackIPv4, targetPort);
    } on SocketException {
      client.destroy();
      return;
    }
    _open
      ..add(client)
      ..add(upstream);
    void close() {
      client.destroy();
      upstream.destroy();
      _open
        ..remove(client)
        ..remove(upstream);
    }

    client.listen(
      upstream.add,
      onDone: close,
      onError: (_) => close(),
      cancelOnError: true,
    );
    upstream.listen(
      client.add,
      onDone: close,
      onError: (_) => close(),
      cancelOnError: true,
    );
  }

  void setOnline(bool value) {
    online = value;
    if (!value) {
      for (final socket in _open.toList()) {
        socket.destroy();
      }
      _open.clear();
    }
  }

  Future<void> close() async {
    setOnline(false);
    await _server.close();
  }
}

String? _arg(List<String> args, String name) {
  final at = args.indexOf(name);
  return at >= 0 && at + 1 < args.length ? args[at + 1] : null;
}

void say(String line) {
  final now = DateTime.now().toIso8601String().substring(11, 19);
  stdout.writeln('host $now: $line');
}

Future<void> main(List<String> args) async {
  final deployed = _arg(args, '--server');
  final env = Platform.environment;
  final adb =
      _arg(args, '--adb') ??
      (Platform.isWindows
          ? r'C:\Users\User\AppData\Local\Android\Sdk\platform-tools\adb.exe'
          : '${env['ANDROID_HOME'] ?? '${env['HOME']}/Android/Sdk'}'
                '/platform-tools/adb');
  final serial = _arg(args, '--serial') ?? 'emulator-5660';
  final minutes = int.parse(_arg(args, '--minutes') ?? '60');
  final short = _arg(args, '--short-limits')?.split(',').map(int.parse);
  final shortLimits = short == null
      ? null
      : (Duration(seconds: short.first), Duration(seconds: short.last));

  Future<String> adbRun(List<String> words) async {
    final result = await Process.run(adb, ['-s', serial, ...words]);
    return '${result.exitCode} ${result.stdout}${result.stderr}'.trim();
  }

  LocalSyncServer? server;
  SwitchProxy? pcProxy;
  SwitchProxy? phoneProxy;
  if (deployed == null) {
    final missing = localServerMissing();
    if (missing != null) {
      say('cannot start the local server: $missing');
      exit(2);
    }
    server = await LocalSyncServer.start(
      port: serverPort,
      maxGroups: 3,
      shortLimits: shortLimits,
    );
    pcProxy = await SwitchProxy.start('pc', pcProxyPort, serverPort);
    phoneProxy = await SwitchProxy.start('phone', phoneProxyPort, serverPort);
    if (shortLimits != null) {
      say(server.output.firstWhere((l) => l.contains('listening on')));
    }
    say(
      'local server on $serverPort, PC proxy $pcProxyPort, phone proxy '
      '$phoneProxyPort; adb reverse: '
      '${await adbRun(['reverse', 'tcp:$pcProxyPort', 'tcp:$phoneProxyPort'])}',
    );
  } else {
    say('deployed server, no proxies');
  }
  say(
    'board on $boardPort; adb reverse: '
    '${await adbRun(['reverse', 'tcp:$boardPort', 'tcp:$boardPort'])}',
  );

  final board = <String, String>{};
  final finished = Completer<void>();
  final http = await HttpServer.bind(InternetAddress.loopbackIPv4, boardPort);
  http.listen((request) async {
    final path = request.uri.path;
    final response = request.response;
    try {
      if (path.startsWith('/k/') && request.method == 'PUT') {
        final name = path.substring(3);
        board[name] = await utf8.decodeStream(request);
        say('put $name');
        if (board.containsKey('done-pc') &&
            board.containsKey('done-phone') &&
            !finished.isCompleted) {
          finished.complete();
        }
      } else if (path.startsWith('/k/') && request.method == 'GET') {
        final value = board[path.substring(3)];
        if (value == null) {
          response.statusCode = HttpStatus.notFound;
        } else {
          response.write(value);
        }
      } else if (path.startsWith('/do/') && request.method == 'POST') {
        final action = path.substring(4);
        String done;
        switch (action) {
          case 'pc-offline' || 'pc-online':
            if (pcProxy == null) {
              response.statusCode = HttpStatus.notImplemented;
              done = 'not possible with the deployed server';
            } else {
              pcProxy.setOnline(action == 'pc-online');
              done = 'ok';
            }
          case 'phone-offline' || 'phone-online':
            final on = action == 'phone-online';
            if (phoneProxy != null) {
              phoneProxy.setOnline(on);
              done = 'ok';
            } else {
              final state = on ? 'enable' : 'disable';
              done =
                  'wifi ${await adbRun(['shell', 'svc', 'wifi', state])}, '
                  'data ${await adbRun(['shell', 'svc', 'data', state])}';
            }
          default:
            response.statusCode = HttpStatus.notFound;
            done = 'unknown';
        }
        say('do $action: $done');
        response.write(done);
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    } on Object catch (error) {
      response.statusCode = HttpStatus.internalServerError;
      say('board error ${error.runtimeType}');
    }
    await response.close();
  });

  await finished.future.timeout(
    Duration(minutes: minutes),
    onTimeout: () => say('time is up after $minutes minutes'),
  );
  say('ending: ${board.keys.join(', ')}');
  await http.close(force: true);
  await pcProxy?.close();
  await phoneProxy?.close();
  if (deployed != null) {
    await adbRun(['shell', 'svc', 'wifi', 'enable']);
    await adbRun(['shell', 'svc', 'data', 'enable']);
  }
  say('adb reverse removed: ${await adbRun(['reverse', '--remove-all'])}');
  if (server != null) {
    // Pruned batches (counts only): with short limits, the proof that the
    // server dropped batches by age.
    for (final line in server.output) {
      if (line.startsWith('maintenance')) say('server $line');
    }
    final lines = server.output.where((l) => l.isNotEmpty).length;
    await server.stop();
    say('local server stopped ($lines lines of output)');
  }
  exit(0);
}
