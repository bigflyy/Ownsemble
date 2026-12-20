// Searches VK for each query and prints a short table of what VK lists:
// artist, title, length, whether VK gives a stream link, and the
// restriction code when it gives none. Allowlisted fields only: never a
// link, key or raw reply. Read-only.
//
// Run from app/:
//   dart run tool/probe_source_check.dart --vk-session FILE --q TEXT [--q TEXT ...]

// ignore_for_file: avoid_print

import 'dart:io';

import 'package:ownsemble/vk/vk_client.dart';

Future<void> main(List<String> args) async {
  String? session;
  final queries = <String>[];
  for (var i = 0; i + 1 < args.length; i++) {
    if (args[i] == '--vk-session') session = args[i + 1];
    if (args[i] == '--q') queries.add(args[i + 1]);
  }
  final vk = VkClient(SessionCookie.loadAll(File(session!)));
  for (final q in queries) {
    print('== $q');
    try {
      final reply = await vk.call('audio.search', {'q': q, 'count': '10'});
      final map = reply as Map<String, dynamic>;
      final items = (map['items'] as List).cast<Map<String, dynamic>>();
      print('  count ${map['count']}, shown ${items.length}');
      for (final item in items) {
        final hasLink = (item['url'] as String? ?? '').isNotEmpty;
        final restricted = item['content_restricted'];
        print(
          '  ${item['artist']} | ${item['title']} | ${item['duration']} s'
          ' | link ${hasLink ? 'yes' : 'no'}'
          '${restricted == null ? '' : ' | restricted $restricted'}',
        );
      }
    } catch (e) {
      print('  error ${e.runtimeType}');
    }
    await Future<void>.delayed(const Duration(seconds: 3));
  }
}
