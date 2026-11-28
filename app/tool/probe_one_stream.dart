// Read-only: why one song's VK stream does not answer (session 69: the
// acceptance test's song 11 failed four 3 s connects in a row on four runs).
// Resolves the song's link the way the app does, then times the name lookup,
// a plain connect to every address with a long timeout, and a 16 KB range
// read; the same for a control song that plays. Prints row ids, address
// kinds, times and error types only: no title, host, address or link.
//
//   dart run tool/probe_one_stream.dart --data-dir DIR --vk-session FILE
//       --row N [--control M]
// ignore_for_file: avoid_print

import 'dart:io';

import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final index = args.indexOf(name);
    return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
  }

  final dataDir = valueOf('--data-dir')!;
  final sessionPath = valueOf('--vk-session')!;
  final rows = [
    int.parse(valueOf('--row')!),
    if (valueOf('--control') case final control?) int.parse(control),
  ];
  final db = sqlite3.open(
    p.join(dataDir, 'library.db'),
    mode: OpenMode.readOnly,
  );
  final vk = VkClient(SessionCookie.loadAll(File(sessionPath)));
  final hosts = <String>[];
  for (final id in rows) {
    final found = db.select(
      'SELECT source_key, access_key FROM tracks WHERE id = ?',
      [id],
    );
    if (found.isEmpty) {
      print('#$id: no such row');
      continue;
    }
    final clock = Stopwatch()..start();
    Uri? link;
    try {
      link = (await vk.resolveStream(
        found.first['source_key'] as String,
        found.first['access_key'] as String?,
      )).link;
    } on Object catch (error) {
      print('#$id: resolve failed ${error.runtimeType}');
      continue;
    }
    print(
      '#$id: resolved in ${clock.elapsedMilliseconds} ms, '
      'link ${link == null ? 'none' : 'given (${link.scheme})'}',
    );
    if (link == null) continue;
    hosts.add(link.host);
    clock.reset();
    List<InternetAddress> addresses;
    try {
      addresses = await InternetAddress.lookup(link.host);
    } on Object catch (error) {
      print(
        '  lookup failed ${error.runtimeType} '
        '${clock.elapsedMilliseconds} ms',
      );
      continue;
    }
    final v4 = addresses.where((a) => a.type == InternetAddressType.IPv4);
    print(
      '  lookup ${clock.elapsedMilliseconds} ms: ${v4.length} IPv4, '
      '${addresses.length - v4.length} IPv6',
    );
    final port = link.hasPort ? link.port : (link.scheme == 'https' ? 443 : 80);
    for (final (i, address) in addresses.indexed) {
      clock.reset();
      try {
        final socket = await Socket.connect(
          address,
          port,
          timeout: const Duration(seconds: 20),
        );
        socket.destroy();
        print(
          '  address ${i + 1} (${address.type.name}): connected in '
          '${clock.elapsedMilliseconds} ms',
        );
      } on Object catch (error) {
        final os = error is SocketException ? error.osError?.errorCode : null;
        print(
          '  address ${i + 1} (${address.type.name}): '
          '${error.runtimeType}${os == null ? '' : ' os $os'} after '
          '${clock.elapsedMilliseconds} ms',
        );
      }
    }
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    clock.reset();
    try {
      final request = await http.getUrl(link);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-16383');
      final response = await request.close();
      var bytes = 0;
      await for (final chunk in response) {
        bytes += chunk.length;
      }
      print(
        '  range read: status ${response.statusCode}, $bytes bytes in '
        '${clock.elapsedMilliseconds} ms',
      );
    } on Object catch (error) {
      print(
        '  range read failed ${error.runtimeType} after '
        '${clock.elapsedMilliseconds} ms',
      );
    } finally {
      http.close(force: true);
    }
  }
  db.close();
  if (hosts.length == 2) {
    print('same audio host as the control: ${hosts[0] == hosts[1]}');
  }
}
