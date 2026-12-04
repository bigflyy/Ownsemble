import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/backup/backup_remote.dart';
import 'package:ownsemble/backup/library_backup.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/ui/settings_page.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:path/path.dart' as p;

/// Plan 13 D2: the Backup section of Settings (mock-up "Sections", BACKUP):
/// on/off, how often, the last backup or its error, Back up now, the token.

const _good = 'github_pat_GOOD';

class _Remote implements BackupRemote {
  final commits = <String>[];
  Uint8List? stored;
  Object? failWith;

  @override
  String get place => 'tester/ownsemble-backup';

  @override
  DateTime? tokenExpires = DateTime(2027, 12, 4);

  @override
  Future<String?> storedSha() async {
    if (failWith case final failure?) throw failure;
    return stored == null ? null : gitBlobSha(stored!);
  }

  @override
  Future<void> store(
    Uint8List bytes, {
    required String message,
    String? replacing,
  }) async {
    stored = bytes;
    commits.add(message);
  }
}

class _Tokens implements TokenVault {
  String? token;

  @override
  String? read() => token;

  @override
  void save(String token) => this.token = token;

  @override
  void forget() => token = null;
}

void main() {
  late Directory dir;
  late LibraryStore store;
  late Map<String, String?> saved;
  late _Remote remote;
  late _Tokens tokens;
  late DateTime now;
  late LibraryBackup backup;
  late List<String> opened;

  LibraryBackup makeBackup() => LibraryBackup(
    store: store,
    dataDir: dir.path,
    tokens: tokens,
    connect: (token) async {
      if (token != _good) {
        throw BackupException(
          'GitHub did not accept the token.',
          tokenRefused: true,
        );
      }
      return remote;
    },
    clock: () => now,
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ownsemble_settings_backup');
    store = LibraryStore.open(p.join(dir.path, 'library.db'));
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Земфира',
        title: 'Искала',
        durationSec: 200,
        addedAt: 0,
      ),
    ]);
    saved = {};
    remote = _Remote();
    tokens = _Tokens();
    now = DateTime(2026, 12, 4, 12);
    opened = [];
    backup = makeBackup();
  });

  tearDown(() {
    backup.dispose();
    store.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: SettingsPage(
            settings: ShellSettings(
              read: (key) => saved[key],
              write: (key, value) => saved[key] = value,
              cores: 16,
            ),
            backup: backup,
            openLink: opened.add,
            clock: () => now,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder key(String name) => find.byKey(ValueKey(name));

  bool switchedOn(WidgetTester tester) =>
      tester.widget<Switch>(key('setting-backup')).value;

  bool picked(WidgetTester tester, String name) =>
      tester.widget<SettingSegment>(key('setting-$name')).selected;

  /// Runs what [action] starts until the backup is done.
  Future<void> settle(WidgetTester tester, Future<void> Function() action) =>
      tester.runAsync(() async {
        await action();
        for (var i = 0; i < 400 && backup.running; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });

  testWidgets('with nothing set up: off, every day, not backed up yet', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(find.text('Backup'.toUpperCase()), findsOneWidget);
    expect(switchedOn(tester), isFalse);
    expect(picked(tester, 'backup-day'), isTrue);
    expect(find.text('Not backed up yet'), findsOneWidget);
    expect(find.textContaining('Never logins or audio'), findsOneWidget);
    expect(find.textContaining('ownsemble-backup'), findsWidgets);
    expect(
      tester.widget<OutlinedButton>(key('settings-backup-now')).onPressed,
      isNull,
      reason: 'no token yet',
    );
  });

  testWidgets('switching on without a token asks for one first', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(key('setting-backup'));
    await tester.pumpAndSettle();
    expect(key('backup-token-field'), findsOneWidget);
    // The steps say where to make it, and the page opens.
    expect(find.textContaining('Contents'), findsOneWidget);
    await tester.tap(key('backup-token-page'));
    expect(opened, [backupTokenPage]);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(switchedOn(tester), isFalse);
    expect(tokens.token, isNull);
  });

  testWidgets('a refused token shows why and keeps nothing; a good one '
      'switches backups on', (tester) async {
    await pumpPage(tester);
    await tester.tap(key('setting-backup'));
    await tester.pumpAndSettle();
    await tester.enterText(key('backup-token-field'), 'wrong');
    await settle(tester, () async => tester.tap(key('backup-token-save')));
    await tester.pumpAndSettle();
    expect(find.text('GitHub did not accept the token.'), findsOneWidget);
    expect(tokens.token, isNull);
    // The field hides what is typed.
    expect(
      tester.widget<TextField>(key('backup-token-field')).obscureText,
      isTrue,
    );

    await tester.enterText(key('backup-token-field'), ' $_good ');
    await settle(tester, () async => tester.tap(key('backup-token-save')));
    await tester.pumpAndSettle();
    expect(key('backup-token-field'), findsNothing);
    expect(tokens.token, _good);
    expect(switchedOn(tester), isTrue);
    expect(backup.on, isTrue);
    expect(find.textContaining('tester/ownsemble-backup'), findsOneWidget);
    expect(find.textContaining('works until 4 Dec 2027'), findsOneWidget);
  });

  testWidgets('the expiry shows in local time (review 8)', (tester) async {
    tokens.token = _good;
    // 23:30 UTC on 4 Dec is already 5 Dec east of Greenwich.
    final utc = DateTime.utc(2027, 12, 4, 23, 30);
    remote.tokenExpires = utc;
    backup.dispose();
    backup = makeBackup();
    await tester.runAsync(() => backup.setToken(_good));
    await pumpPage(tester);
    expect(
      find.textContaining('works until ${dateText(utc.toLocal())}'),
      findsOneWidget,
    );
  });

  testWidgets('how often changes at once and is kept', (tester) async {
    await pumpPage(tester);
    await tester.tap(key('setting-backup-week'));
    await tester.pumpAndSettle();
    expect(backup.often, BackupOften.week);
    expect(picked(tester, 'backup-week'), isTrue);
    await tester.tap(key('setting-backup-hand'));
    await tester.pumpAndSettle();
    expect(store.readSetting(LibraryBackup.oftenSetting), 'hand');
  });

  testWidgets('Back up now shows the last backup; a failure shows its '
      'reason and when it tries again', (tester) async {
    tokens.token = _good;
    backup.dispose();
    backup = makeBackup()..setOn(true);
    await pumpPage(tester);
    await settle(tester, () async => tester.tap(key('settings-backup-now')));
    await tester.pumpAndSettle();
    expect(remote.commits, hasLength(1));
    expect(find.text('Last backup: today 12:00'), findsOneWidget);

    remote.failWith = BackupException('No connection to GitHub.');
    now = DateTime(2026, 12, 5, 12, 30);
    await settle(tester, () async => tester.tap(key('settings-backup-now')));
    await tester.pumpAndSettle();
    expect(find.text('Last backup: yesterday 12:00'), findsOneWidget);
    expect(
      find.textContaining('No connection to GitHub. Tries again at 13:30.'),
      findsOneWidget,
    );
  });

  testWidgets('a token close to its end warns', (tester) async {
    tokens.token = _good;
    remote.tokenExpires = DateTime(2026, 12, 10);
    backup.dispose();
    backup = makeBackup();
    await tester.runAsync(() => backup.setToken(_good));
    await pumpPage(tester);
    expect(
      find.textContaining('The token stops working on 10 Dec 2026'),
      findsOneWidget,
    );
  });

  testWidgets('the token can be replaced or forgotten', (tester) async {
    tokens.token = _good;
    backup.dispose();
    backup = makeBackup()..setOn(true);
    await pumpPage(tester);
    await tester.tap(key('settings-backup-token'));
    await tester.pumpAndSettle();
    await tester.tap(key('backup-token-forget'));
    await tester.pumpAndSettle();
    expect(tokens.token, isNull);
    expect(
      tester.widget<OutlinedButton>(key('settings-backup-now')).onPressed,
      isNull,
    );
  });

  testWidgets('without a backup there is no Backup section', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: SettingsPage(
            settings: ShellSettings(
              read: (key) => saved[key],
              write: (key, value) => saved[key] = value,
              cores: 16,
            ),
          ),
        ),
      ),
    );
    expect(key('setting-backup'), findsNothing);
  });

  test('times read as people say them', () {
    final at = DateTime(2026, 12, 4, 15);
    expect(backupTimeText(DateTime(2026, 12, 4, 9, 5), at), 'today 09:05');
    expect(backupTimeText(DateTime(2026, 12, 3, 23), at), 'yesterday 23:00');
    expect(backupTimeText(DateTime(2026, 11, 20, 8), at), '20 Nov 2026 08:00');
  });
}
