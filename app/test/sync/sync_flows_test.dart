// The device-list flows (plan 15 E1d) against the real server code on a
// local port: adding a device by QR (both sides at once), recovering with
// the code and removing the old devices, a new code retiring the old one,
// and a device leaving.
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/recovery_code.dart';
import 'package:ownsemble/devices/sync_api.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_flows.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:sodium/sodium.dart';

import 'device_support.dart';
import 'local_server.dart';

void main() {
  final missing = localServerMissing();
  late Sodium sodium;
  late LocalSyncServer server;

  setUpAll(() async {
    if (missing != null) return;
    sodium = await SodiumInit.init();
    server = await LocalSyncServer.start(maxGroups: 10);
  });
  tearDownAll(() async {
    if (missing != null) return;
    await server.stop();
  });

  /// Every client talks to the local server, whatever server the
  /// identity or QR names.
  SyncApi local(String _, SyncAuth? auth) => SyncApi(server.url, auth: auth);

  /// [joiner] joins [shower]'s group by QR: the shower shows the code and
  /// waits while the joiner scans it.
  Future<String> pair(Device joiner, Device shower) async {
    final showerApi = shower.api(server.url);
    final showing = await ShowingPairing.open(
      sodium,
      showerApi,
      shower.identity!,
    );
    expect(showing.qrText, startsWith('ownsemble:pair?v=1&r=https%3A%2F%2F'));
    final welcomed = showing.waitAndWelcome(shower.identity!);
    final joined = await joinByCode(
      sodium: sodium,
      qrText: showing.qrText,
      deviceName: joiner.name,
      apiFor: local,
    );
    final result = (await welcomed)!;
    showerApi.close();
    shower.identity = result.identity;
    joiner.identity = joined;
    startRecording(
      joiner.store,
      joined,
      deviceName: joiner.name,
      existingRows: true,
    );
    return result.name;
  }

  test('a phone joins by QR and gets the library; its own older plays '
      'reach the PC', () async {
    final pc = Device('PC (Windows)');
    final phone = Device('Redmi Note 14 Pro');
    pc.store.addFavorite(pc.ids[0], atMs: 1000);
    phone.store.addPlay(phone.ids[2], atMs: 500); // before it synced
    await pc.turnOnAt(sodium, server.url);
    expect((await pc.round(sodium, server.url)).state, SyncState.upToDate);

    expect(await pair(phone, pc), 'Redmi Note 14 Pro');
    expect(phone.identity!.lists.length, 2);
    expect(phone.identity!.server, testServerName);
    final report = await phone.round(sodium, server.url);
    expect(report.state, SyncState.upToDate, reason: report.detail);
    expect(phone.favorites(), {'vk:1_1'});
    expect((await pc.round(sodium, server.url)).state, SyncState.upToDate);
    expect(pc.plays(), 1);
    expect(pc.store.deviceNames().values, contains('Redmi Note 14 Pro'));
  }, skip: missing);

  // Plan 15 E2: a code copied as text; the device in the group asks its
  // user, who compares the number the joining PC shows.
  test('a pasted code joins after a yes with the same number; a no adds '
      'nothing and the PC hears it', () async {
    final phone = Device('Redmi Note 14 Pro');
    await phone.turnOnAt(sodium, server.url);
    final api = phone.api(server.url);

    var showing = await ShowingPairing.open(sodium, api, phone.identity!);
    final asked = <String>[];
    var welcomed = showing.waitAndWelcome(
      phone.identity!,
      confirm: (name, number) async {
        asked.add('$name $number');
        return true;
      },
    );
    String? shown;
    final pcIdentity = await joinByCode(
      sodium: sodium,
      qrText: showing.qrText,
      deviceName: 'PC (Windows)',
      apiFor: local,
      wait: pairConfirmJoinWait,
      onNumber: (number) => shown = number,
    );
    final result = (await welcomed)!;
    expect(asked, ['PC (Windows) $shown']);
    expect(result.name, 'PC (Windows)');
    expect(pcIdentity.lists.last.list.current(pcIdentity.device), isNotNull);
    phone.identity = result.identity;

    // A no: the joining device hears it, and the list stays as it was.
    final listsBefore = phone.identity!.lists.length;
    showing = await ShowingPairing.open(sodium, api, phone.identity!);
    welcomed = showing.waitAndWelcome(
      phone.identity!,
      confirm: (name, number) async => false,
    );
    await expectLater(
      joinByCode(
        sodium: sodium,
        qrText: showing.qrText,
        deviceName: 'Stranger',
        apiFor: local,
        wait: pairConfirmJoinWait,
      ),
      throwsA(
        isA<FlowFailed>().having((e) => e.problem, 'p', FlowProblem.declined),
      ),
    );
    expect(await welcomed, isNull);
    expect(phone.identity!.lists.length, listsBefore);
    api.close();
  }, skip: missing);

  test('a code someone else used first says so, not "expired"', () async {
    final phone = Device('Redmi Note 14 Pro');
    await phone.turnOnAt(sodium, server.url);
    final api = phone.api(server.url);
    final showing = await ShowingPairing.open(sodium, api, phone.identity!);
    // The stranger's hello is in; nobody answers it here.
    final stranger = joinByCode(
      sodium: sodium,
      qrText: showing.qrText,
      deviceName: 'PC (Windows)',
      apiFor: local,
      wait: const Duration(seconds: 2),
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await expectLater(
      joinByCode(
        sodium: sodium,
        qrText: showing.qrText,
        deviceName: 'PC (Windows)',
        apiFor: local,
      ),
      throwsA(
        isA<FlowFailed>().having((e) => e.problem, 'p', FlowProblem.taken),
      ),
    );
    await expectLater(
      stranger,
      throwsA(
        isA<FlowFailed>().having((e) => e.problem, 'p', FlowProblem.expired),
      ),
    );
    showing.cancel();
    api.close();
  }, skip: missing);

  test('not a code, and a code whose mailbox is gone', () async {
    await expectLater(
      joinByCode(sodium: sodium, qrText: 'hello', deviceName: 'X'),
      throwsA(
        isA<FlowFailed>().having((e) => e.problem, 'p', FlowProblem.notACode),
      ),
    );
    final pc = Device('PC');
    await pc.turnOnAt(sodium, server.url);
    final api = pc.api(server.url);
    final showing = await ShowingPairing.open(sodium, api, pc.identity!);
    final first = Device('Phone');
    final waiting = showing.waitAndWelcome(pc.identity!);
    await joinByCode(
      sodium: sodium,
      qrText: showing.qrText,
      deviceName: first.name,
      apiFor: local,
    );
    pc.identity = (await waiting)!.identity;
    // The same code again: its mailbox is used up.
    await expectLater(
      joinByCode(
        sodium: sodium,
        qrText: showing.qrText,
        deviceName: 'Second',
        apiFor: local,
      ),
      throwsA(
        isA<FlowFailed>().having((e) => e.problem, 'p', FlowProblem.expired),
      ),
    );
    api.close();
  }, skip: missing);

  test(
    'every device lost: the recovery code joins a new one, which then '
    'removes the old devices; a new code retires the old one',
    () async {
      final pc = Device('PC (Windows)');
      final phone = Device('Old phone');
      pc.store.addFavorite(pc.ids[0], atMs: 1000);
      final on = await pc.turnOnAt(sodium, server.url);
      await pc.round(sodium, server.url);
      await pair(phone, pc);
      phone.store.addFavorite(phone.ids[1]);
      expect((await phone.round(sodium, server.url)).state, SyncState.upToDate);

      // A mistyped code is refused before any request.
      expect(
        () => findByRecoveryCode(
          sodium: sodium,
          server: testServerName,
          typed: on.recoveryCode.replaceFirst(RegExp('[2-9A-Z]'), '0'),
        ),
        throwsA(isA<RecoveryCodeError>()),
      );

      final fresh = Device('New phone');
      final client = SyncApi(server.url);
      final found = await findByRecoveryCode(
        sodium: sodium,
        server: testServerName,
        typed: on.recoveryCode.toLowerCase().replaceAll('-', ' '),
        api: client,
      );
      expect(found.oldDevices, {pc.identity!.device, phone.identity!.device});
      fresh.identity = await joinByRecovery(
        sodium: sodium,
        found: found,
        typed: on.recoveryCode,
        api: client,
      );
      startRecording(fresh.store, fresh.identity!, deviceName: fresh.name);
      var report = await fresh.round(sodium, server.url);
      expect(report.state, SyncState.upToDate, reason: report.detail);
      expect(fresh.favorites(), {'vk:1_1', 'vk:1_2'});
      // The "Your old devices" screen can name them now.
      expect(
        fresh.store.deviceNames().values,
        containsAll(['PC (Windows)', 'Old phone']),
      );

      final held = fresh.store.changes.summary();
      final api = fresh.api(server.url);
      fresh.identity = await removeDevicesFromList(
        sodium,
        api,
        fresh.identity!,
        {
          pc.identity!.device: held[pc.identity!.device]!,
          phone.identity!.device: held[phone.identity!.device]!,
        },
      );
      report = await fresh.round(sodium, server.url, forceSnapshot: true);
      expect(report.state, SyncState.upToDate, reason: report.detail);
      expect(report.wroteSnapshot, isTrue);
      // The removed PC is refused from now on.
      expect((await pc.round(sodium, server.url)).state, SyncState.removed);

      // A new code: the old one finds nothing, the new one finds the group.
      final renewed = await newRecoveryCode(sodium, api, fresh.identity!);
      fresh.identity = renewed.identity;
      await expectLater(
        findByRecoveryCode(
          sodium: sodium,
          server: testServerName,
          typed: on.recoveryCode,
          api: client,
        ),
        throwsA(
          isA<FlowFailed>().having((e) => e.problem, 'p', FlowProblem.noGroup),
        ),
      );
      final again = await findByRecoveryCode(
        sodium: sodium,
        server: testServerName,
        typed: renewed.code,
        api: client,
      );
      expect(again.group, fresh.identity!.group);
      api.close();
      client.close();
    },
    skip: missing,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('a device that leaves is refused; the other follows the list', () async {
    final pc = Device('PC');
    final phone = Device('Phone');
    await pc.turnOnAt(sodium, server.url);
    await pair(phone, pc);
    phone.store.addFavorite(phone.ids[2]);
    expect((await phone.round(sodium, server.url)).state, SyncState.upToDate);
    final api = phone.api(server.url);
    await leaveGroup(
      sodium,
      api,
      phone.identity!,
      ownSeq: phone.store.changes.ownSeq,
    );
    api.close();
    expect((await phone.round(sodium, server.url)).state, SyncState.removed);
    final report = await pc.round(sodium, server.url);
    expect(report.state, SyncState.upToDate, reason: report.detail);
    expect(pc.identity!.current!.devices.length, 1);
    expect(pc.favorites(), {'vk:1_3'});
  }, skip: missing);
}
