// Device lists, the recovery code and pairing (docs/SYNC-PROTOCOL.md section
// 7) against Ownsemble's own vectors, test/sync/vectors/sealed.json, made by
// make_sealed.py with PyNaCl and hashlib apart from this code.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/device_list.dart';
import 'package:ownsemble/devices/pairing.dart';
import 'package:ownsemble/devices/recovery_code.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:sodium/sodium.dart';

Uint8List unhex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Matcher refusedFor(SealRefusal reason) =>
    throwsA(isA<SealRefused>().having((e) => e.reason, 'reason', reason));

void main() {
  late Sodium sodium;
  late Map<String, dynamic> v;
  late String groupId;
  late Uint8List groupKey;
  late Map<String, SyncSigner> signers;
  late List<SignedDeviceList> lists;

  const pc = '019ae0c0-0000-7000-8000-0000000000d1';
  const phone = '019ae0c0-0000-7000-8000-0000000000d2';
  const newPhone = '019ae0c0-0000-7000-8000-0000000000d3';
  const fresh = '019ae0c0-0000-7000-8000-0000000000d4';

  SignedDeviceList readSigned(Map<String, dynamic> item) =>
      SignedDeviceList.read(
        item['list'] as String,
        fromB64url(item['signature'] as String),
      );

  Map<String, dynamic> deviceVector(String device) =>
      (v['deviceSigners'] as Map<String, dynamic>)[device]
          as Map<String, dynamic>;

  /// The entry of [device] as the vectors list it.
  ListedDevice entryOf(String device) => ListedDevice(
    device: device,
    sign: signers[device]!.publicKey,
    token: fromB64url(
      DeviceToken(unhex(deviceVector(device)['token'] as String)).hash,
    ),
  );

  setUpAll(() async {
    sodium = await SodiumInit.init();
    v = jsonDecode(
      File('test/sync/vectors/sealed.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    groupId = v['group'] as String;
    groupKey = unhex(v['groupKey'] as String);
    signers = {
      for (final MapEntry(:key, :value)
          in (v['deviceSigners'] as Map<String, dynamic>).entries)
        key: SyncSigner.fromSeed(sodium, unhex(value['seed'] as String)),
    };
    lists = [
      for (final item in v['lists'] as List)
        readSigned(item as Map<String, dynamic>),
    ];
  });

  group('device lists', () {
    test('signing keys are the ones Python made', () {
      for (final MapEntry(:key, :value) in signers.entries) {
        expect(hex(value.publicKey), deviceVector(key)['publicKey']);
      }
    });

    test('Dart writes every list byte for byte and signs it the same', () {
      final recovery = RecoveryKeys.of(
        sodium,
        RecoveryCode(unhex(v['recovery']['raw'] as String)),
      );
      final entry = recovery.seal(
        group: groupId,
        groupKey: groupKey,
        nonce: unhex(v['recovery']['nonce'] as String),
      );
      final e1 = DeviceList.first(
        group: groupId,
        device: entryOf(pc),
        recovery: entry,
      );
      final e2 = e1.next(by: pc, add: entryOf(phone));
      final e3 = e2.next(by: pc, remove: {phone: 7}, add: entryOf(newPhone));
      final e4 = e3.next(
        by: recoveryBy,
        remove: {pc: 20, newPhone: 3},
        add: entryOf(fresh),
      );
      final made = [
        SignedDeviceList.sign(e1, signers[pc]!),
        SignedDeviceList.sign(e2, signers[pc]!),
        SignedDeviceList.sign(e3, signers[pc]!),
        SignedDeviceList.sign(e4, recovery.signer),
      ];
      for (var i = 0; i < 4; i++) {
        expect(made[i].text, lists[i].text, reason: 'epoch ${i + 1}');
        expect(hex(made[i].signature), hex(lists[i].signature));
      }
    });

    test('the chain checks: epoch 1, then each next list', () {
      final last = checkChain(sodium, lists, group: groupId);
      expect(last.epoch, 4);
      expect(lists[3].list.by, recoveryBy);
      expect(lists[3].list.devices.single.device, fresh);
    });

    test('every wrong next list is refused for its reason', () {
      const reasons = {
        'epoch': [SealRefusal.notNext],
        'changed': [SealRefusal.notNext],
        'added': [SealRefusal.notNext],
        'left': [SealRefusal.notNext],
        'signer': [SealRefusal.unknownDevice, SealRefusal.signature],
        'form': [SealRefusal.form],
      };
      final cases = v['wrongLists'] as List;
      expect(cases, hasLength(9));
      for (final raw in cases) {
        final c = raw as Map<String, dynamic>;
        final previous = lists[(c['after'] as int) - 1].list;
        final allowed = reasons[c['why']]!;
        expect(
          () => checkNext(sodium, previous, readSigned(c)),
          throwsA(
            isA<SealRefused>().having((e) => e.reason, 'reason', isIn(allowed)),
          ),
          reason: c['name'] as String,
        );
      }
    });

    test('epoch 1 must be one device signed by itself', () {
      final two = lists[1];
      expect(
        () => checkFirst(sodium, two, group: groupId),
        refusedFor(SealRefusal.notNext),
      );
      expect(
        () => checkFirst(sodium, lists[0], group: 'another'),
        refusedFor(SealRefusal.form),
      );
      final forged = SignedDeviceList.read(lists[0].text, lists[1].signature);
      expect(
        () => checkFirst(sodium, forged, group: groupId),
        refusedFor(SealRefusal.signature),
      );
    });

    test('a chain with a list missing, made up or of another group', () {
      expect(
        () => checkChain(sodium, [lists[0], lists[2]], group: groupId),
        refusedFor(SealRefusal.notNext),
      );
      expect(
        () => checkChain(sodium, lists.sublist(1), group: groupId),
        refusedFor(SealRefusal.notNext),
      );
      expect(
        () => checkChain(sodium, lists, group: 'another'),
        refusedFor(SealRefusal.form),
      );
      expect(
        () => checkChain(sodium, const [], group: groupId),
        refusedFor(SealRefusal.form),
      );
      // A server makes up an epoch 1 list that keeps only the real recovery
      // entry, with a device of its own: signed by that device, so
      // checkFirst takes it, but the real next list does not follow it.
      final fake = SignedDeviceList.sign(
        DeviceList.first(
          group: groupId,
          device: entryOf(fresh),
          recovery: lists[0].list.recovery,
        ),
        signers[fresh]!,
      );
      expect(
        () => checkChain(sodium, [fake, lists[1]], group: groupId),
        refusedFor(SealRefusal.unknownDevice),
      );
    });

    test('rules the vectors do not reach', () {
      final e2 = lists[1].list;
      SignedDeviceList byPc(DeviceList list) =>
          SignedDeviceList.sign(list, signers[pc]!);
      DeviceList shaped({
        List<ListedDevice>? devices,
        List<LeftDevice>? left,
        int epoch = 3,
      }) => DeviceList(
        group: groupId,
        epoch: epoch,
        by: pc,
        devices: devices ?? e2.devices,
        left: left ?? e2.left,
        recovery: e2.recovery,
      );
      LeftDevice gone(String device, String keyOf, int last) => LeftDevice(
        device: device,
        sign: signers[keyOf]!.publicKey,
        last: last,
      );
      // Left gains a device that was never current.
      expect(
        () =>
            checkNext(sodium, e2, byPc(shaped(left: [gone(fresh, fresh, 0)]))),
        refusedFor(SealRefusal.notNext),
      );
      // A device moved to left with another key.
      expect(
        () => checkNext(
          sodium,
          e2,
          byPc(shaped(devices: [entryOf(pc)], left: [gone(phone, fresh, 2)])),
        ),
        refusedFor(SealRefusal.notNext),
      );
      // An epoch 1 list with someone in left.
      final firstWithLeft = byPc(
        shaped(epoch: 1, devices: [entryOf(pc)], left: [gone(phone, phone, 0)]),
      );
      expect(
        () => checkFirst(sodium, firstWithLeft, group: groupId),
        refusedFor(SealRefusal.notNext),
      );
      // 11 devices, and ids that are not device ids, do not even read.
      String id(int i) =>
          '019ae0c0-0000-7000-8000-0000000001${i.toRadixString(16).padLeft(2, '0')}';
      ListedDevice numbered(int i) => ListedDevice(
        device: id(i),
        sign: signers[pc]!.publicKey,
        token: Uint8List(32),
      );
      final eleven = shaped(
        devices: [for (var i = 0; i < 11; i++) numbered(i)],
      );
      for (final text in [
        eleven.toWire(),
        e2.toWire().replaceFirst(phone, recoveryBy),
        e2.toWire().replaceFirst(phone, '$phone:1'),
        e2.toWire().replaceFirst(phone, phone.toUpperCase()),
      ]) {
        expect(
          () => SignedDeviceList.read(text, lists[1].signature),
          refusedFor(SealRefusal.form),
        );
      }
      // Building: an 11th device or a seen id from a hello is refused.
      var full = lists[0].list;
      for (var i = 1; i < 10; i++) {
        full = full.next(by: pc, add: numbered(i));
      }
      expect(full.devices, hasLength(10));
      expect(
        () => full.next(by: pc, add: entryOf(fresh)),
        refusedFor(SealRefusal.notNext),
      );
    });

    test('hostile list texts are refused, never a crash', () {
      final base = lists[2].text;
      final texts = [
        '',
        'null',
        '[]',
        '{"protocol":"1"}',
        '{"protocol":0}',
        for (var cut = 1; cut < base.length; cut += 37) base.substring(0, cut),
        base.replaceFirst('"last":7', '"last":-1'),
        base.replaceFirst('"last":7', '"last":7.5'),
        base.replaceFirst('"epoch":3', '"epoch":0'),
        base.replaceFirst('"devices":[', '"devices":[1,'),
        base.replaceFirst('"recovery":{', '"recovery":{"x":1,"y":'),
      ];
      for (final text in texts) {
        expect(
          () => SignedDeviceList.read(text, lists[2].signature),
          throwsA(isA<SealRefused>()),
          reason: text,
        );
      }
    });

    test('a list of a newer protocol is refused whole', () {
      final text = lists[0].text.replaceFirst('"protocol":1', '"protocol":2');
      expect(
        () => SignedDeviceList.read(text, lists[0].signature),
        refusedFor(SealRefusal.newerProtocol),
      );
    });

    test('a removed device\'s batch opens up to its last, not past it', () {
      final seal = SyncSeal(
        sodium,
        SyncKeys.fromGroupKey(sodium, groupKey),
        group: groupId,
      );
      final removed = v['removedBatches'] as Map<String, dynamic>;
      final list = lists[(removed['list'] as int) - 1].list;
      expect(list.batchSigner(phone)?.last, 7);
      expect(list.currentKey(phone), isNull);
      SealedBatch sealed(String name) {
        final b = removed[name] as Map<String, dynamic>;
        return SealedBatch(
          b['header'] as String,
          unhex(b['body'] as String),
          unhex(b['signature'] as String),
        );
      }

      final within = seal.openBatch(sealed('within'), list.batchSigner);
      expect((within.from, within.to), (6, 7));
      expect(within.changes, removed['within']['changes']);
      expect(
        () => seal.openBatch(sealed('beyond'), list.batchSigner),
        refusedFor(SealRefusal.range),
      );
      // While it was a current device the same batch opened.
      expect(seal.openBatch(sealed('beyond'), lists[1].list.batchSigner).to, 8);
    });

    test('building a next list refuses what checkNext would refuse', () {
      final e2 = lists[1].list;
      expect(() => e2.next(by: newPhone), throwsArgumentError);
      expect(
        () => e2.next(by: pc, add: entryOf(phone)),
        refusedFor(SealRefusal.notNext),
      );
      expect(() => e2.next(by: pc, remove: {fresh: 1}), throwsArgumentError);
      expect(
        () => e2.next(by: pc, remove: {pc: 1, phone: 1}),
        throwsArgumentError,
      );
      final e3 = lists[2].list;
      expect(
        () => e3.next(by: pc, add: entryOf(phone)),
        refusedFor(SealRefusal.notNext),
      );
    });
  });

  group('recovery code', () {
    late Map<String, dynamic> r;
    setUpAll(() => r = v['recovery'] as Map<String, dynamic>);

    test('shows the bytes as Python does and reads them back', () {
      final code = RecoveryCode(unhex(r['raw'] as String));
      expect(code.text, r['code']);
      expect(hex(RecoveryCode.read(r['code'] as String).bytes), r['raw']);
      expect(
        hex(RecoveryCode.read(r['typedLoosely'] as String).bytes),
        r['raw'],
      );
    });

    test('0, O, 1 and I are refused as never in a code', () {
      for (final raw in r['refusedTyped'] as List) {
        final c = raw as Map<String, dynamic>;
        expect(
          () => RecoveryCode.read(c['typed'] as String),
          throwsA(
            isA<RecoveryCodeError>()
                .having((e) => e.problem, 'problem', CodeProblem.neverInCode)
                .having((e) => e.character, 'character', c['character']),
          ),
        );
      }
    });

    test('other characters and lengths are refused', () {
      final code = r['code'] as String;
      expect(
        () => RecoveryCode.read(code.replaceFirst(code[0], 'К')),
        throwsA(
          isA<RecoveryCodeError>().having(
            (e) => e.problem,
            'problem',
            CodeProblem.notInCode,
          ),
        ),
      );
      for (final typed in [code.substring(0, 28), '${code}A', '']) {
        expect(
          () => RecoveryCode.read(typed),
          throwsA(
            isA<RecoveryCodeError>().having(
              (e) => e.problem,
              'problem',
              CodeProblem.length,
            ),
          ),
        );
      }
    });

    test('master, subkeys, lookup id, key and box are Python\'s', () {
      final keys = RecoveryKeys.of(
        sodium,
        RecoveryCode(unhex(r['raw'] as String)),
      );
      expect(keys.lookup, r['lookup']);
      expect(hex(keys.box.extractBytes()), r['boxKey']);
      expect(hex(keys.signer.publicKey), r['signPublicKey']);
      final entry = keys.seal(
        group: groupId,
        groupKey: groupKey,
        nonce: unhex(r['nonce'] as String),
      );
      expect(hex(entry.box), r['box']);
      expect(entry.toJson(), r['entry']);
      final opened = keys.open(lists[2].list.recovery);
      expect(opened.group, groupId);
      expect(hex(opened.groupKey), hex(groupKey));
    });

    test('another code does not open the box', () {
      final other = RecoveryKeys.of(sodium, RecoveryCode.random(sodium));
      expect(
        () => other.open(lists[0].list.recovery),
        refusedFor(SealRefusal.form),
      );
      final keys = RecoveryKeys.of(
        sodium,
        RecoveryCode(unhex(r['raw'] as String)),
      );
      final entry = lists[0].list.recovery;
      final cut = RecoveryEntry(
        id: entry.id,
        sign: entry.sign,
        nonce: entry.nonce,
        box: Uint8List.fromList([...entry.box]..[0] ^= 1),
      );
      expect(() => keys.open(cut), refusedFor(SealRefusal.open));
    });

    test(
      'a fresh install recovers: lookup, box, a list signed by the code',
      () {
        final typed = RecoveryCode.read(r['typedLoosely'] as String);
        final keys = RecoveryKeys.of(sodium, typed);
        // The server answers the lookup with the chain, checked whole.
        final current = lists[2];
        expect(
          checkChain(sodium, lists.sublist(0, 3), group: groupId).epoch,
          3,
        );
        expect(current.list.recovery.id, keys.lookup);
        final group = keys.open(current.list.recovery);
        final token = DeviceToken.random(sodium);
        final me = SyncSigner.fromSeed(sodium, sodium.randombytes.buf(32));
        const id = '019ae0c0-0000-7000-8000-0000000000e9';
        final next = current.list.next(
          by: recoveryBy,
          add: ListedDevice(
            device: id,
            sign: me.publicKey,
            token: fromB64url(token.hash),
          ),
        );
        final signed = SignedDeviceList.sign(next, keys.signer);
        checkNext(sodium, current.list, signed);
        expect(group.group, groupId);
        // A new code: the next list carries another entry; the old code's key
        // no longer signs a list after it.
        final newCode = RecoveryKeys.of(sodium, RecoveryCode.random(sodium));
        final renewed = SignedDeviceList.sign(
          signed.list.next(
            by: id,
            recovery: newCode.seal(group: groupId, groupKey: groupKey),
          ),
          me,
        );
        checkNext(sodium, signed.list, renewed);
        final byOld = SignedDeviceList.sign(
          renewed.list.next(by: recoveryBy, remove: {pc: 0}),
          keys.signer,
        );
        expect(
          () => checkNext(sodium, renewed.list, byOld),
          refusedFor(SealRefusal.signature),
        );
      },
    );
  });

  group('pairing', () {
    late Map<String, dynamic> p;
    late PairCode code;
    late PairHello hello;
    setUpAll(() {
      p = v['pairing'] as Map<String, dynamic>;
      code = PairCode.parse(p['qr'] as String)!;
      hello = PairHello(
        device: phone,
        name: 'Redmi Note 14 Pro',
        sign: signers[phone]!.publicKey,
        token: entryOf(phone).token,
      );
    });

    PairShower shower() => PairShower(
      sodium,
      server: p['server'] as String,
      token: unhex(p['token'] as String),
      seed: unhex(p['showerSeed'] as String),
      secret: unhex(p['secret'] as String),
    );

    PairJoiner joiner() =>
        PairJoiner(sodium, code, hello, seed: unhex(p['joinerSeed'] as String));

    test('the QR is Python\'s and reads back', () {
      expect(shower().code.text, p['qr']);
      expect(code.server, p['server']);
      expect(hex(code.token), p['token']);
      expect(hex(code.key), p['showerPublicKey']);
      expect(hex(code.secret), p['secret']);
    });

    test('other texts are not codes', () {
      for (final text in p['notCodes'] as List) {
        expect(PairCode.parse(text as String), isNull, reason: text);
      }
      expect(PairCode.parse('https://example.org'), isNull);
      expect(PairCode.parse('${p['qr']}&v=1'), isNull);
    });

    test('plain http only for a server on this device', () {
      String withServer(String server) => PairCode(
        server: server,
        token: code.token,
        key: code.key,
        secret: code.secret,
      ).text;
      for (final server in [
        'http://127.0.0.1:18936',
        'http://localhost:18936',
        'http://[::1]:18936',
      ]) {
        expect(PairCode.parse(withServer(server))?.server, server);
      }
      for (final server in [
        'http://10.0.2.2:18936',
        'http://127.0.0.1.example.org',
        'ftp://127.0.0.1',
      ]) {
        expect(PairCode.parse(withServer(server)), isNull, reason: server);
      }
    });

    test('message 1 is Python\'s byte for byte, and the PC opens it', () {
      expect(hello.toWire(), p['hello']);
      final m1 = joiner().message1(
        nonce: Uint8List.fromList(List.generate(24, (i) => 0x60 + i)),
      );
      expect(m1, p['message1']);
      final opened = shower().openMessage1(p['message1'] as String);
      expect(opened.toWire(), p['hello']);
    });

    test('message 2 is Python\'s byte for byte, and the phone opens it', () {
      final s = shower();
      s.openMessage1(p['message1'] as String);
      final welcome = PairWelcome(
        group: groupId,
        groupKey: groupKey,
        devices: lists[1],
      );
      expect(welcome.toWire(), p['welcome']);
      final m2 = s.message2(
        welcome,
        nonce: Uint8List.fromList(List.generate(24, (i) => 0x80 + i)),
      );
      expect(m2, p['message2']);
      final got = joiner().openMessage2(p['message2'] as String);
      expect(got.group, groupId);
      expect(hex(got.groupKey), hex(groupKey));
      expect(got.devices.text, lists[1].text);
    });

    test('refused pairing messages', () {
      for (final raw in p['refused'] as List) {
        final c = raw as Map<String, dynamic>;
        final text = c['text'] as String;
        final reason = c['why'] == 'tag' ? SealRefusal.tag : SealRefusal.open;
        if (c['message'] == 1) {
          expect(() => shower().openMessage1(text), refusedFor(reason));
        } else {
          expect(() => joiner().openMessage2(text), refusedFor(reason));
        }
      }
      // Message 1 offered as message 2 does not parse as one.
      expect(
        () => joiner().openMessage2(p['message1'] as String),
        refusedFor(SealRefusal.form),
      );
    });

    test('hostile message 1: too big, fields missing or short, bad hellos', () {
      final m1 = jsonDecode(p['message1'] as String) as Map<String, dynamic>;
      String changed(Map<String, Object?> fields) =>
          jsonEncode({...m1, ...fields});
      final texts = [
        '',
        '{}',
        '[]',
        changed({'protocol': 2}),
        changed({'key': null}),
        changed({'key': b64url(Uint8List(31))}),
        changed({'nonce': '!!'}),
        changed({'hello': ''}),
        changed({'pad': 'x' * pairMessage1MaxBytes}),
      ];
      for (final text in texts) {
        expect(
          () => shower().openMessage1(text),
          throwsA(isA<SealRefused>()),
          reason: text.length > 80 ? text.substring(0, 80) : text,
        );
      }
      final k32 = b64url(Uint8List(32));
      final k31 = b64url(Uint8List(31));
      for (final bad in [
        '{"device":"$phone","name":" ","sign":"$k32","token":"$k32"}',
        '{"device":"$phone","name":"${'x' * 101}","sign":"$k32","token":"$k32"}',
        '{"device":"$phone:9","name":"a","sign":"$k32","token":"$k32"}',
        '{"device":"$phone","name":"a","sign":"$k31","token":"$k32"}',
      ]) {
        expect(() => PairHello.parse(bad), refusedFor(SealRefusal.form));
      }
      expect(
        PairCode.parse((p['qr'] as String).replaceFirst('%3A', '%zz')),
        isNull,
      );
    });

    test('a welcome whose list does not hold the joiner as it said', () {
      final s = shower();
      s.openMessage1(p['message1'] as String);
      // The PC lists the phone with another token.
      final wrong = lists[0].list.next(
        by: pc,
        add: ListedDevice(
          device: phone,
          sign: signers[phone]!.publicKey,
          token: Uint8List(32),
        ),
      );
      final m2 = s.message2(
        PairWelcome(
          group: groupId,
          groupKey: groupKey,
          devices: SignedDeviceList.sign(wrong, signers[pc]!),
        ),
      );
      expect(() => joiner().openMessage2(m2), refusedFor(SealRefusal.notNext));
    });

    test('a welcome list signed by the joiner itself or a stranger', () {
      final next = lists[0].list.next(by: pc, add: hello.entry);
      for (final signer in [signers[newPhone]!, signers[phone]!]) {
        final s = shower();
        s.openMessage1(p['message1'] as String);
        final m2 = s.message2(
          PairWelcome(
            group: groupId,
            groupKey: groupKey,
            devices: SignedDeviceList.sign(next, signer),
          ),
        );
        expect(
          () => joiner().openMessage2(m2),
          refusedFor(SealRefusal.signature),
        );
      }
    });

    test('a whole pairing with random keys, then the list checks', () {
      final token = sodium.randombytes.buf(16);
      final s = PairShower(
        sodium,
        server: 'https://sync.example',
        token: token,
      );
      final scanned = PairCode.parse(s.code.text)!;
      final phoneToken = DeviceToken.random(sodium);
      final phoneKey = SyncSigner.fromSeed(sodium, sodium.randombytes.buf(32));
      final j = PairJoiner(
        sodium,
        scanned,
        PairHello(
          device: phone,
          name: 'Телефон',
          sign: phoneKey.publicKey,
          token: fromB64url(phoneToken.hash),
        ),
      );
      final got = s.openMessage1(j.message1());
      expect(got.name, 'Телефон');
      final next = SignedDeviceList.sign(
        lists[0].list.next(by: pc, add: got.entry),
        signers[pc]!,
      );
      checkNext(sodium, lists[0].list, next);
      final welcome = j.openMessage2(
        s.message2(
          PairWelcome(group: groupId, groupKey: groupKey, devices: next),
        ),
      );
      expect(welcome.devices.list.current(phone)!.sameAs(got.entry), isTrue);
      // Another scanner (the server posing as the joiner without the secret)
      // cannot make a tag the shower takes.
      final stranger = PairJoiner(
        sodium,
        PairCode(
          server: scanned.server,
          token: scanned.token,
          key: scanned.key,
          secret: sodium.randombytes.buf(32),
        ),
        got,
      );
      expect(
        () => s.openMessage1(stranger.message1()),
        refusedFor(SealRefusal.tag),
      );
    });

    // Plan 15 E2: a code copied as text is confirmed by a number both
    // screens show; a no goes back sealed.
    test('both devices show the same check number, a stranger another', () {
      final s = shower();
      final j = joiner();
      s.openMessage1(j.message1());
      expect(s.checkNumber, j.checkNumber);
      expect(s.checkNumber, matches(RegExp(r'^[0-9]{4}$')));
      // Fixed keys give a fixed number on every build.
      expect(j.checkNumber, joiner().checkNumber);
      // A stranger who read the copied text joins with another key: its
      // number differs (fixed seed, so the test never flakes).
      final stranger = PairJoiner(
        sodium,
        code,
        hello,
        seed: Uint8List.fromList(List.filled(32, 7)),
      );
      final s2 = shower()..openMessage1(stranger.message1());
      expect(s2.checkNumber, stranger.checkNumber);
      expect(stranger.checkNumber, isNot(j.checkNumber));
      expect(() => shower().checkNumber, throwsStateError);
    });

    test('a refusal opens as PairRefused, never as a welcome', () {
      final s = shower();
      final j = joiner();
      s.openMessage1(j.message1());
      expect(() => j.openMessage2(s.refusal()), throwsA(isA<PairRefused>()));
      // Only the device that sent message 1 can open it.
      final s2 = shower();
      final j2 = PairJoiner(sodium, code, hello);
      s2.openMessage1(j2.message1());
      expect(() => j.openMessage2(s2.refusal()), refusedFor(SealRefusal.open));
    });
  });
}
