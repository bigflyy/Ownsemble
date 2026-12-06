// Real login check of plan 14 B3 on the Android emulator, with no typing:
// the test account's kept session (sealed in the app's own data folder after
// the user typed the login once) is put into the login page as cookies, the
// way the Windows login check does. Then everything is the real path: VK's
// page loads logged in, the accounts see its session cookie, VK gives a web
// token, the page closes, and afterwards no VK cookie is left in the
// WebView's cookie file, also none the closing page set after the first wipe.
//
// The kept session is only read; the login lands in a throwaway vault, so the
// kept one is never replaced. Prints counts, never cookies or tokens.
//
// Run with --no-uninstall: uninstalling the app deletes its Keystore key and
// so the kept session.
//
//   flutter test integration_test/android_login_live_test.dart \
//       -d emulator-5660 --no-uninstall
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/ui/vk_accounts.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:ownsemble/vk/vk_login_window.dart';
import 'package:ownsemble/vk/vk_session.dart';
import 'package:path/path.dart' as p;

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

  test('a kept session logs in through the real page, which keeps nothing', () async {
    final dataDir = await defaultDataDir();
    final kept = (await SealedSessionFolder.open(
      dataDir,
      const AndroidKeystoreCipher(),
    )).load();
    expect(kept, isNotEmpty, reason: 'no kept session: type the login once');
    final session = kept.first;

    final appDir = p.dirname(dataDir);
    final checkDir = Directory(p.join(appDir, 'login-live-check'))
      ..createSync(recursive: true);
    final seed = File(p.join(checkDir.path, 'seed.json'));
    // The seed holds real cookies: gone as soon as the page has them.
    addTearDown(() {
      if (checkDir.existsSync()) checkDir.deleteSync(recursive: true);
    });
    seed.writeAsStringSync(
      SessionCookie.listToJson(session.cookies),
      encoding: utf8,
      flush: true,
    );

    final window = NativeLoginWindow(
      userDataDir: p.join(checkDir.path, 'webview'),
      seedFile: seed,
    );
    var closedCalls = 0;
    final accounts = VkAccounts(
      vault: PlainSessionFiles(const []),
      window: window,
    );
    // Counts the closings in place of VkAccounts' own listener, which only
    // matters when the page closes before a login finishes (then the login
    // times out here).
    window.onClosed = () => closedCalls++;

    final clock = Stopwatch()..start();
    final login = accounts.logIn();
    await waitFor(() async => window.location(), (l) => l.isNotEmpty);
    seed.deleteSync();
    final loggedIn = await login.timeout(const Duration(seconds: 60));
    // ignore: avoid_print
    print('login: $loggedIn in ${clock.elapsedMilliseconds} ms');
    expect(loggedIn, isTrue);
    expect(accounts.lastLogin, session.account);
    await waitFor(() async => closedCalls, (n) => n > 0);
    expect(closedCalls, 1);

    // No VK cookie stays in the WebView's cookie file: wait past the late
    // wipe (3 s after closing).
    final cookieFile = File(
      // The WebView's folder is beside files/, not in it.
      p.join(p.dirname(appDir), 'app_webview', 'Default', 'Cookies'),
    );
    expect(cookieFile.existsSync(), isTrue, reason: 'no ${cookieFile.path}');
    bool holdsVk() =>
        latin1.decode(cookieFile.readAsBytesSync()).contains('remix');
    final atClose = holdsVk();
    final left = await waitFor(
      () async => holdsVk(),
      (found) => !found,
      within: const Duration(seconds: 10),
    );
    // ignore: avoid_print
    print(
      'VK cookies in the cookie file: at close $atClose, after ${left ? 'still there' : 'none'}',
    );
    expect(left, isFalse, reason: 'VK cookies left in the cookie file');
    // And they stay gone.
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(holdsVk(), isFalse, reason: 'VK cookies came back');
    for (final s in accounts.sessions) {
      s.client.close();
    }
  });
}
