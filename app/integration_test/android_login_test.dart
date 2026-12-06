// Real check of plan 14 B3 on the Android emulator: the login page
// (android/.../VkLoginWindow.kt) opens VK's page, hands its cookies to the
// Dart side with domains the VK client can use, closes on request with the
// "closed" call, and keeps nothing: the made-up cookies it was given are gone
// from the WebView's cookie file once it closes. Uses made-up cookies, never
// a real session; nobody types into the page.
//
//   flutter test integration_test/android_login_test.dart -d emulator-5660
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:ownsemble/vk/vk_login_window.dart';
import 'package:path/path.dart' as p;

/// A value VK never sets, to find in the cookie file.
const probeValue = 'ownsemble-login-check-7f3a';

Future<T> waitFor<T>(
  Future<T> Function() look,
  bool Function(T value) done, {
  Duration within = const Duration(seconds: 30),
}) async {
  final until = DateTime.now().add(within);
  while (true) {
    final value = await look();
    if (done(value) || DateTime.now().isAfter(until)) return value;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('the login page opens, gives its cookies and keeps nothing', () async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    final appDir = p.dirname(await defaultDataDir());
    final checkDir = Directory(p.join(appDir, 'login-check'))
      ..createSync(recursive: true);
    addTearDown(() => checkDir.deleteSync(recursive: true));
    final seed = File(p.join(checkDir.path, 'seed.json'))
      ..writeAsStringSync(
        SessionCookie.listToJson(const [
          SessionCookie('ownsemble_probe', probeValue, '.vk.ru'),
          SessionCookie('ownsemble_login_probe', probeValue, 'login.vk.ru'),
        ]),
        encoding: utf8,
      );
    final window = NativeLoginWindow(
      userDataDir: p.join(checkDir.path, 'webview'),
      seedFile: seed,
    );
    var closedCalls = 0;
    window.onClosed = () => closedCalls++;

    await window.open();
    // A second open finds it open.
    await window.open();

    final location = await waitFor(
      window.location,
      (l) => l.isNotEmpty && l != 'about:blank',
    );
    // ignore: avoid_print
    print('page: $location');
    expect(location, contains('vk.ru'));

    // The seeded cookies come back, each with a domain that reaches the host
    // the VK client sends it to, and none twice for the same host.
    final cookies = await waitFor(
      window.cookies,
      (list) => list.any((c) => c.name == 'ownsemble_login_probe'),
    );
    final probe = cookies.where((c) => c.name == 'ownsemble_probe').toList();
    expect(probe, hasLength(1), reason: 'the .vk.ru cookie once');
    expect(probe.single.value, probeValue);
    expect(probe.single.appliesTo('vk.ru'), isTrue);
    expect(probe.single.appliesTo('login.vk.ru'), isTrue);
    final loginProbe = cookies
        .where((c) => c.name == 'ownsemble_login_probe')
        .single;
    expect(loginProbe.appliesTo('login.vk.ru'), isTrue);
    expect(loginProbe.appliesTo('vk.ru'), isFalse);
    for (final host in ['vk.ru', 'login.vk.ru', 'api.vk.ru', 'vk.com']) {
      final names = [
        for (final c in cookies)
          if (c.appliesTo(host)) '${c.name}=${c.value}',
      ];
      expect(names.toSet(), hasLength(names.length), reason: 'twice on $host');
    }
    // ignore: avoid_print
    print(
      'cookies: ${cookies.length} '
      '(${{for (final c in cookies) c.domain}.join(', ')})',
    );

    // Let the page draw, then print a picture of it for a look: flutter test
    // removes the app afterwards, so the log is the way out.
    await Future<void>.delayed(const Duration(seconds: 20));
    final picture = p.join(checkDir.path, 'page.png');
    expect(await window.capture(picture), isTrue);
    final png = File(picture).readAsBytesSync();
    expect(png.take(4).toList(), [0x89, 0x50, 0x4E, 0x47]);
    final text = base64.encode(png);
    for (var at = 0; at < text.length; at += 800) {
      // ignore: avoid_print
      print('PNG:${text.substring(at, (at + 800).clamp(0, text.length))}');
    }

    await window.close();
    await waitFor(() async => closedCalls, (n) => n > 0);
    expect(closedCalls, 1);
    expect(await window.cookies(), isEmpty);

    // Nothing of the page is left on disk: no file of the WebView's own
    // folder (beside files/, app_webview) holds the made-up value any more.
    final webDir = Directory(p.join(p.dirname(appDir), 'app_webview'));
    expect(webDir.existsSync(), isTrue, reason: 'no ${webDir.path}');
    // The WebView makes and removes its own temporary files meanwhile: one
    // gone between listing and reading holds nothing.
    bool holds(File file) {
      try {
        return latin1.decode(file.readAsBytesSync()).contains(probeValue);
      } on FileSystemException {
        return false;
      }
    }

    List<String> holding() => [
      for (final file in webDir.listSync(recursive: true).whereType<File>())
        if (holds(file)) p.relative(file.path, from: webDir.path),
    ];
    final leftover = await waitFor(
      () async => holding(),
      (files) => files.isEmpty,
      within: const Duration(seconds: 10),
    );
    // ignore: avoid_print
    print(
      'webview files: ${webDir.listSync(recursive: true).whereType<File>().length}, '
      'holding the probe: ${leftover.isEmpty ? 'none' : leftover.join(', ')}',
    );
    expect(leftover, isEmpty, reason: 'the page left the probe on disk');
    // VK's own cookies of the page (remixlang and others) go too, also those
    // a last request sets after the first wipe.
    final cookieFile = File(p.join(webDir.path, 'Default', 'Cookies'));
    final vkLeft = await waitFor(
      () async => latin1.decode(cookieFile.readAsBytesSync()).contains('remix'),
      (found) => !found,
      within: const Duration(seconds: 10),
    );
    expect(vkLeft, isFalse, reason: 'VK cookies left in the cookie file');

    // Opening again, with no seed this time, starts with no cookies of the
    // last time.
    seed.deleteSync();
    await window.open();
    final again = await waitFor(
      window.cookies,
      (list) => list.isNotEmpty,
      within: const Duration(seconds: 15),
    );
    expect(again.where((c) => c.value == probeValue), isEmpty);
    await window.close();
    await waitFor(() async => closedCalls, (n) => n > 1);
    expect(closedCalls, 2);
  });
}
