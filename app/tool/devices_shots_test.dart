// Renders Your devices (plan 15 E1f) to PNG files with the real fonts, so
// every state can be checked against the mock-ups (canvas pages Revision 3
// and 4) without opening the app on screen. A stand-in controller
// (test/devices_fake.dart) holds each state; the dialogs and pages are
// opened by tapping their buttons where a tap reaches them.
//
// Run from app/:
//   flutter test tool/devices_shots_test.dart \
//       --dart-define=OWNSEMBLE_SHOTS=<folder>

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/pairing.dart' show PairCode;
import 'package:ownsemble/devices/recovery_code.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_flows.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/storage/cover_store.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sources_scope.dart';
import 'package:ownsemble/ui/sync_controller.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:path/path.dart' as p;

import '../test/devices_fake.dart';

const shotsDir = String.fromEnvironment(
  'OWNSEMBLE_SHOTS',
  defaultValue: 'build/shots-devices',
);

class _ShotPlayer extends PlayerService {
  _ShotPlayer({super.storage}) : super(muted: true, dataDir: '.');

  Track? _track;
  final _changes = StreamController<Track?>.broadcast();

  @override
  bool get isReady => true;
  @override
  Track? get current => _track;
  @override
  bool get currentLoaded => _track != null;
  @override
  Stream<Duration> get positions => const Stream.empty();
  @override
  Duration get position => const Duration(seconds: 151);
  @override
  Duration get duration => const Duration(seconds: 289);
  @override
  Stream<Track?> get currentStream => _changes.stream;

  @override
  Future<PlayTiming> play(
    Track track, {
    Duration? from,
    bool retry = false,
  }) async {
    _track = track;
    _changes.add(track);
    return const PlayTiming(ok: true, cached: true, resolveMs: 0, toSoundMs: 1);
  }

  @override
  Future<void> playOrPause() async {}
  @override
  Future<void> seekBy(Duration offset) async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setMuted(bool mute) async {}
}

class _SilentCovers extends CoverStore {
  _SilentCovers() : super(dataDir: '.');

  @override
  String? storedPath(String url) => null;

  @override
  CoverRequest? fetch(String url, void Function(String? path) onDone) => null;
}

Future<void> loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    loader.addFont(
      Future.value(ByteData.sublistView(File(file).readAsBytesSync())),
    );
  }
  await loader.load();
}

/// A sample pairing code of the real length, for the QR's look.
const _sampleQr =
    'ownsemble:1:https://ownsemble.example.org:'
    'Zq3xL0aT9mVb2Kc7Rj5Ns8Wd1Hf4Yp6Ue0Gi3Ob7Ta2Mx9Lc5Vn8Qk1Rs4Wd7Hj0Fg3';

void main() {
  setUpAll(() async {
    await loadFont('Golos Text', [
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/GolosText-$w.ttf',
    ]);
    final icons = p.normalize(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        '..',
        '..',
        'material_fonts',
        'materialicons-regular.otf',
      ),
    );
    if (File(icons).existsSync()) await loadFont('MaterialIcons', [icons]);
  });

  late Directory dir;
  late LibraryStore store;
  late CollectionsController collections;
  late LibraryController library;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('devices_shots_');
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      for (final (i, (artist, title)) in const [
        ('Goo Goo Dolls', 'Iris'),
        ('Northern Lines', 'Morning Song'),
        ('Ada Reyes', 'Glass Harbour'),
        ('Кино', 'Группа крови'),
        ('Mira', 'Slow'),
        (
          'Оркестр с очень длинным названием',
          'Всё, что я никогда не говорил тебе о том лете',
        ),
      ].indexed)
        NewTrack(
          sourceKey: '1_$i',
          artist: artist,
          title: title,
          durationSec: 200 + i * 17,
          addedAt: 100 - i,
        ),
    ]);
    collections = CollectionsController(store);
    library = LibraryController(store.loadAll(), collections: collections);
  });
  tearDown(() {
    store.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Cleared later.
    }
  });

  final now = DateTime.now().millisecondsSinceEpoch;
  const pcId = 'pc';
  const phoneId = 'phone';

  FakeDevices devicesFor(String state, {required bool phone}) {
    final devices = FakeDevices(store);
    devices.names = {
      pcId: 'PC (Windows)',
      phoneId: 'Redmi Note 14 Pro (Android)',
      'old-pc': 'Home PC (Windows)',
      'old-phone': 'Redmi Note 13 (Android)',
    };
    devices.seen = {
      pcId: now - 3 * 60000,
      phoneId: now - 5 * 60000,
      'old-pc': now - 12 * 86400000,
      'old-phone': now - 12 * 86400000,
    };
    final thisRow = DeviceRow(
      device: phone ? phoneId : pcId,
      name: phone ? 'Redmi Note 14 Pro (Android)' : 'PC (Windows)',
      isThis: true,
    );
    final otherRow = DeviceRow(
      device: phone ? pcId : phoneId,
      name: phone ? 'PC (Windows)' : 'Redmi Note 14 Pro (Android)',
      isThis: false,
      lastSeenMs: now - (phone ? 3 : 5) * 60000,
    );
    devices.rows = [thisRow, otherRow];
    devices.trackOf = (key) {
      final id = store.trackOfSong(key);
      return id == null ? null : library.byId(id);
    };
    final checked = DateTime.now()
        .copyWith(hour: 14, minute: 32)
        .millisecondsSinceEpoch;
    switch (state) {
      case 'off':
        devices.set(on: false);
      case 'checking':
        devices.set(on: true, busy: true);
      case 'rolledBack':
        devices.rolledBack = true;
        devices.set(on: true);
      default:
        devices.set(
          on: true,
          state: switch (state) {
            'offline' => SyncState.offline,
            'update' => SyncState.updateApp,
            'error' => SyncState.failed,
            'removed' => SyncState.removed,
            'noGroup' => SyncState.noGroup,
            'behind' => SyncState.behind,
            _ => SyncState.upToDate,
          },
          held: state == 'update' ? 2 : 0,
          checkedMs: checked,
        );
    }
    if (state == 'continue') {
      devices.others = [
        (
          device: phone ? pcId : phoneId,
          now: NowPlaying(
            song: 'vk:1_0',
            positionMs: 151000,
            playing: false,
            queue: const ['vk:1_0', 'vk:1_1', 'vk:1_2'],
            index: 0,
            atMs: now - 3 * 60000,
          ),
        ),
      ];
    }
    return devices;
  }

  Future<void> save(
    WidgetTester tester,
    GlobalKey boundary,
    String name,
  ) async {
    expect(tester.takeException(), isNull, reason: name);
    // Every text in the app's font (or the icons'); only the recovery code
    // is in a monospace font, which this test does not load.
    for (final paragraph
        in tester.allRenderObjects.whereType<RenderParagraph>()) {
      final family = paragraph.text.style?.fontFamily;
      expect(
        family == appFontFamily ||
            family == 'MaterialIcons' ||
            family == 'Consolas' ||
            family == 'monospace',
        isTrue,
        reason: '$name: "${paragraph.text.toPlainText()}" is drawn in $family',
      );
    }
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(
        pixelRatio: tester.view.devicePixelRatio,
      );
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(shotsDir).createSync(recursive: true);
      File(p.join(shotsDir, '$name.png'))
          .writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  /// Pumps the app screen at [size] with Settings open (or the song list
  /// for [continueShot]), a song playing below.
  Future<GlobalKey> pumpScreen(
    WidgetTester tester,
    FakeDevices devices, {
    required bool phone,
    required Size size,
    bool dark = true,
    bool settingsOpen = true,
    bool playing = true,
  }) async {
    final ratio = phone ? 2.625 : 1.0;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = Size(size.width * ratio, size.height * ratio);
    if (phone) {
      tester.view.padding = FakeViewPadding(
        top: 24 * ratio,
        bottom: 16 * ratio,
      );
    }
    addTearDown(tester.view.reset);
    final settings = ShellSettings.inMemory();
    if (!dark) settings.toggleTheme();
    final player = _ShotPlayer(
      storage: AudioStorage(dataDir: dir.path, store: store),
    );
    final playback = PlaybackController(player: player, plays: collections);
    final source = SourceInfo(
      id: 1,
      kind: TrackSource.vk,
      account: '1',
      name: 'VK',
      color: 0,
      songCount: 126,
      goneCount: 0,
      lastSyncAtMs: now - 30 * 60000,
    );
    final sync = SyncController(
      sources: [source],
      runner: null,
      onLibraryChanged: (_) {},
    );
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: CoverScope(
          store: _SilentCovers(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(dark ? OwnColors.dark : OwnColors.light),
            home: SourcesScope(
              sources: sync.sourceList,
              child: LibraryScreen(
                library: library,
                playback: playback,
                collections: collections,
                settings: settings,
                sync: phone ? null : sync,
                devices: devices,
                features: PlatformFeatures.of(
                  phone ? AppPlatform.android : AppPlatform.windows,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    if (playing) {
      await playback.playFrom(library.visible, phone ? 2 : 0);
      await tester.pump();
    }
    if (settingsOpen) {
      library.showView(const LibraryView(ViewKind.settings));
    }
    await settle(tester);
    return boundary;
  }

  BuildContext screenContext(WidgetTester tester) =>
      tester.element(find.byType(LibraryScreen));

  const pcSize = Size(1280, 800);
  const phoneSize = Size(412, 915);

  group('PC', () {
    for (final state in [
      'off',
      'checking',
      'on',
      'offline',
      'behind',
      'update',
      'error',
      'removed',
      'noGroup',
      'rolledBack',
    ]) {
      testWidgets('settings $state', (tester) async {
        final devices = devicesFor(state, phone: false);
        final boundary = await pumpScreen(
          tester,
          devices,
          phone: false,
          size: pcSize,
        );
        await save(tester, boundary, 'pc-$state');
      });
    }

    testWidgets('settings on, light, narrow', (tester) async {
      final devices = devicesFor('on', phone: false);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: const Size(900, 700),
        dark: false,
      );
      await save(tester, boundary, 'pc-on-light-narrow');
    });

    testWidgets('Turn on: pass, its problems, the code', (tester) async {
      final devices = devicesFor('off', phone: false);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: pcSize,
      );
      await tester.tap(find.byKey(const ValueKey('devices-turn-on-open')));
      await settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('devices-pass')),
        'cobalt-harbour-41',
      );
      await settle(tester);
      await save(tester, boundary, 'pc-turnon');
      for (final (name, problem) in [
        ('wrong', TurnOnProblem.wrongPass),
        ('full', TurnOnProblem.serverFull),
        ('noserver', TurnOnProblem.noServer),
      ]) {
        devices.turnOnError = TurnOnFailed(problem, '');
        await tester.tap(find.byKey(const ValueKey('devices-turn-on-confirm')));
        await settle(tester);
        await save(tester, boundary, 'pc-turnon-$name');
      }
      devices.turnOnError = null;
      await tester.tap(find.byKey(const ValueKey('devices-turn-on-confirm')));
      await settle(tester);
      expect(find.byKey(const ValueKey('devices-recovery-code')), findsOne);
      await save(tester, boundary, 'pc-code');
      await tester.tap(find.byKey(const ValueKey('devices-code-saved')));
      await settle(tester);
      expect(find.byKey(const ValueKey('devices-recovery-code')), findsNothing);
    });

    testWidgets('Add a device: the QR, expired, added', (tester) async {
      final devices = devicesFor('on', phone: false);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: pcSize,
      );
      final context = screenContext(tester);
      for (final (name, qr, expired) in [
        ('pc-add', _sampleQr, false),
        ('pc-add-expired', null, true),
      ]) {
        unawaited(
          showDialog<void>(
            context: context,
            builder: (context) => AddDeviceView(
              qrText: qr,
              expired: expired,
              error: null,
              phone: false,
              onAgain: () {},
              onCancel: () => Navigator.of(context).pop(),
            ),
          ),
        );
        await settle(tester);
        await save(tester, boundary, name);
        await tester.tap(find.byKey(const ValueKey('devices-add-cancel')));
        await settle(tester);
      }
    });

    // Plan 15 E2 (mock-ups PC-join-r5, PC-add-r5): a PC joins by a pasted
    // code; Add a device copies its code as text and asks before adding.
    testWidgets('Paste a code: filled, not a code, waiting, joined, refused', (
      tester,
    ) async {
      // A pairing text of the real form (made-up keys).
      final pairText = PairCode(
        server: 'https://ownsemble.example.org',
        token: Uint8List(16)..fillRange(0, 16, 3),
        key: Uint8List(32)..fillRange(0, 32, 5),
        secret: Uint8List(32)..fillRange(0, 32, 7),
      ).text;
      var clip = pairText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? <String, Object?>{'text': clip}
            : null,
      );
      final devices = devicesFor('off', phone: false);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: pcSize,
      );
      await tester.tap(find.byKey(const ValueKey('devices-paste-open')));
      await settle(tester);
      expect(find.text(pairText), findsOne);
      await save(tester, boundary, 'pc-paste');
      clip = 'https://vk.com/audios123456';
      await tester.tap(find.byKey(const ValueKey('devices-paste-clipboard')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('devices-paste-join')));
      await settle(tester);
      await save(tester, boundary, 'pc-paste-notcode');
      clip = pairText;
      await tester.tap(find.byKey(const ValueKey('devices-paste-clipboard')));
      await settle(tester);
      devices.joinWelcome = Completer<void>();
      devices.joinLibrary = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('devices-paste-join')));
      await settle(tester);
      expect(find.text('4821'), findsOne);
      await save(tester, boundary, 'pc-paste-waiting');
      devices.joinWelcome!.complete();
      await settle(tester);
      await save(tester, boundary, 'pc-paste-joined');
      devices.joinLibrary!.complete();
      await settle(tester);
      await save(tester, boundary, 'pc-paste-done');
      expect(devices.joinedCodes, [pairText]);
      await tester.tap(find.byKey(const ValueKey('devices-paste-ok')));
      await settle(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    testWidgets('Paste a code: the phone refused', (tester) async {
      final pairText = PairCode(
        server: 'https://ownsemble.example.org',
        token: Uint8List(16)..fillRange(0, 16, 3),
        key: Uint8List(32)..fillRange(0, 32, 5),
        secret: Uint8List(32)..fillRange(0, 32, 7),
      ).text;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? <String, Object?>{'text': pairText}
            : null,
      );
      final devices = devicesFor('off', phone: false)
        ..joinError = const FlowFailed(FlowProblem.declined, '');
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: pcSize,
      );
      await tester.tap(find.byKey(const ValueKey('devices-paste-open')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('devices-paste-join')));
      await settle(tester);
      await save(tester, boundary, 'pc-paste-declined');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    testWidgets('Add a device copied, then Add PC (Windows)?', (tester) async {
      final devices = devicesFor('on', phone: false);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: pcSize,
      );
      final context = screenContext(tester);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (context) => AddDeviceView(
            qrText: _sampleQr,
            expired: false,
            error: null,
            phone: false,
            onAgain: () {},
            onCancel: () => Navigator.of(context).pop(),
            copied: true,
            onCopy: () {},
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'pc-add-copied');
      unawaited(
        showDialog<bool>(
          context: context,
          builder: (context) => ConfirmJoinView(
            name: 'PC (Windows)',
            number: '7305',
            phone: false,
            onAnswer: (yes) => Navigator.of(context).pop(yes),
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'pc-confirm');
    });

    testWidgets('Remove, New code and Stop ask first', (tester) async {
      final devices = devicesFor('on', phone: false);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: pcSize,
      );
      await tester.tap(find.byKey(const ValueKey('devices-remove-phone')));
      await settle(tester);
      await save(tester, boundary, 'pc-remove-ask');
      await tester.tap(find.byKey(const ValueKey('devices-remove-confirm')));
      await settle(tester);
      expect(devices.removed, {'phone'});
      await tester.tap(find.byKey(const ValueKey('devices-stop')));
      await settle(tester);
      await save(tester, boundary, 'pc-stop-ask');
      await tester.tap(find.byKey(const ValueKey('devices-stop-confirm')));
      await settle(tester);
      expect(devices.stopped, isTrue);
      await save(tester, boundary, 'pc-after-stop');
    });

    testWidgets('Continue from the phone', (tester) async {
      final devices = devicesFor('continue', phone: false);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: false,
        size: pcSize,
        settingsOpen: false,
      );
      expect(find.byKey(const ValueKey('devices-continue')), findsOne);
      await save(tester, boundary, 'pc-continue');
    });
  });

  group('phone', () {
    for (final state in ['off', 'on', 'offline', 'removed']) {
      testWidgets('settings $state', (tester) async {
        final devices = devicesFor(state, phone: true);
        final boundary = await pumpScreen(
          tester,
          devices,
          phone: true,
          size: phoneSize,
        );
        await save(tester, boundary, 'phone-$state');
      });
    }

    testWidgets('scan, recovery code, old devices, joining', (tester) async {
      final devices = devicesFor('off', phone: true);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: true,
        size: phoneSize,
      );
      final navigator = Navigator.of(screenContext(tester));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => ScanCodePage(
              devices: devices,
              camera: (_) => const ColoredBox(color: Color(0xFF2A2F3A)),
            ),
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'phone-scan');
      navigator.pop();
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);

      await tester.ensureVisible(
        find.byKey(const ValueKey('devices-recovery-open')),
      );
      await tester.tap(find.byKey(const ValueKey('devices-recovery-open')));
      await settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('devices-recovery-field')),
        'K7QM-2XRP-9VDA-4HTW-LN3E-8CJ',
      );
      await settle(tester);
      await save(tester, boundary, 'phone-recovery');
      await tester.tap(find.byKey(const ValueKey('devices-recovery-next')));
      await settle(tester);
      await save(tester, boundary, 'phone-recovery-short');
      devices.recoveryError = const RecoveryCodeError(
        CodeProblem.neverInCode,
        character: 'O',
      );
      await tester.tap(find.byKey(const ValueKey('devices-recovery-next')));
      await settle(tester);
      await save(tester, boundary, 'phone-recovery-o');
      navigator.pop();
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);

      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => OldDevicesPage(
              devices: devices,
              old: const ['old-pc', 'old-phone'],
            ),
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'phone-old-all');
      await tester.tap(find.byKey(const ValueKey('devices-old-old-phone')));
      await settle(tester);
      await save(tester, boundary, 'phone-old-one');
      await tester.tap(find.byKey(const ValueKey('devices-old-old-pc')));
      await settle(tester);
      await save(tester, boundary, 'phone-old-none');
      navigator.pop();
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);

      final joining = Completer<void>();
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                JoiningPage(devices: devices, join: (_) => joining.future),
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'phone-joining');
      devices.set(state: SyncState.upToDate, received: 12480);
      joining.complete();
      await settle(tester);
      await save(tester, boundary, 'phone-joined');
      navigator.pop();
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    });

    testWidgets('Add a device on the phone', (tester) async {
      final devices = devicesFor('on', phone: true);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: true,
        size: phoneSize,
      );
      unawaited(
        showDialog<void>(
          context: screenContext(tester),
          builder: (context) => AddDeviceView(
            qrText: _sampleQr,
            expired: false,
            error: null,
            phone: true,
            onAgain: () {},
            onCancel: () => Navigator.of(context).pop(),
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'phone-add');
    });

    testWidgets('Add a device copied, Add PC?, joining with a number', (
      tester,
    ) async {
      final devices = devicesFor('on', phone: true);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: true,
        size: phoneSize,
      );
      final context = screenContext(tester);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (context) => AddDeviceView(
            qrText: _sampleQr,
            expired: false,
            error: null,
            phone: true,
            onAgain: () {},
            onCancel: () => Navigator.of(context).pop(),
            copied: true,
            onCopy: () {},
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'phone-add-copied');
      unawaited(
        showDialog<bool>(
          context: context,
          builder: (context) => ConfirmJoinView(
            name: 'PC (Windows)',
            number: '4821',
            phone: true,
            onAnswer: (yes) => Navigator.of(context).pop(yes),
          ),
        ),
      );
      await settle(tester);
      await save(tester, boundary, 'phone-confirm');
      Navigator.of(context).pop();
      Navigator.of(context).pop();
      await settle(tester);
      final joining = Completer<void>();
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => JoiningPage(
              devices: devices,
              join: (onNumber) {
                onNumber('4821');
                return joining.future;
              },
            ),
          ),
        ),
      );
      await settle(tester); // the page opens and starts its 3 s timer
      await tester.pump(const Duration(seconds: 4));
      await settle(tester);
      expect(find.text('4821'), findsOne);
      await save(tester, boundary, 'phone-joining-number');
      joining.complete();
      await settle(tester);
    });

    testWidgets('Continue from PC', (tester) async {
      final devices = devicesFor('continue', phone: true);
      final boundary = await pumpScreen(
        tester,
        devices,
        phone: true,
        size: phoneSize,
        settingsOpen: false,
      );
      expect(find.byKey(const ValueKey('devices-continue')), findsOne);
      await save(tester, boundary, 'phone-continue');
    });
  });
}
