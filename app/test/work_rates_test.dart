// Time estimates learned per device per PC (user 2026-11-29: "they must
// adjust per device per pc"; "gpu / cpu can change too per pc so it must be
// accounted").

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/platform/device_names.dart';
import 'package:ownsemble/platform/work_rates.dart';

void main() {
  late Map<String, String> settings;
  WorkRates rates() =>
      WorkRates(read: (key) => settings[key], write: (k, v) => settings[k] = v);
  const pc = DeviceNames(
    cpu: 'AMD Ryzen 7 7840HS w/ Radeon 780M Graphics',
    gpus: 'AMD Radeon(TM) 780M + NVIDIA GeForce RTX 4070 Laptop GPU',
  );

  setUp(() => settings = {});

  test('before any run: the defaults', () {
    final r = rates()..devices = pc;
    expect(r.rateOf(WorkKind.removeBestGpu), 0.4);
    expect(r.learned(WorkKind.removeBestGpu), isFalse);
    expect(r.secondsFor(WorkKind.hearCpu, 100), 130); // 1.2 * 100 + 10
  });

  test(
    'the first run replaces the default, later ones move 40% of the way',
    () {
      final r = rates()..devices = pc;
      r.record(WorkKind.removeBestGpu, 100000, 200); // 0.5 s a second
      expect(r.rateOf(WorkKind.removeBestGpu), closeTo(0.5, 1e-9));
      expect(r.learned(WorkKind.removeBestGpu), isTrue);
      r.record(WorkKind.removeBestGpu, 60000, 200); // 0.3
      expect(r.rateOf(WorkKind.removeBestGpu), closeTo(0.42, 1e-9));
      // Other kinds keep their defaults.
      expect(r.rateOf(WorkKind.removeFastGpu), 0.1);
    },
  );

  test('the fixed part (a model loading) is taken off before the rate', () {
    final r = rates()..devices = pc;
    r.record(WorkKind.hearGpu, 40000, 200); // (40 - 10) / 200
    expect(r.rateOf(WorkKind.hearGpu), closeTo(0.15, 1e-9));
    expect(r.secondsFor(WorkKind.hearGpu, 100), 25);
  });

  test('another GPU starts from the default; the CPU rates stay', () {
    final r = rates()..devices = pc;
    r.record(WorkKind.removeBestGpu, 100000, 200);
    r.record(WorkKind.renderVideo, 60000, 200);
    r.devices = const DeviceNames(
      cpu: 'AMD Ryzen 7 7840HS w/ Radeon 780M Graphics',
      gpus: 'AMD Radeon(TM) 780M + NVIDIA GeForce RTX 5080 Laptop GPU',
    );
    expect(r.rateOf(WorkKind.removeBestGpu), 0.4);
    expect(r.rateOf(WorkKind.renderVideo), closeTo(0.3, 1e-9));
    // And back: the old GPU's rate was kept.
    r.devices = pc;
    expect(r.rateOf(WorkKind.removeBestGpu), closeTo(0.5, 1e-9));
  });

  test('another CPU starts its CPU rates from the defaults', () {
    final r = rates()..devices = pc;
    r.record(WorkKind.removeFastCpu, 300000, 200);
    r.devices = const DeviceNames(cpu: 'Intel Core i7-6498DU', gpus: null);
    expect(r.rateOf(WorkKind.removeFastCpu), 1.0);
  });

  test('kept in the setting and read back with the devices', () {
    rates()
      ..devices = pc
      ..record(WorkKind.fitWords, 38000, 200); // (38 - 8) / 200
    final again = rates();
    expect(again.devices.gpus, pc.gpus);
    expect(again.rateOf(WorkKind.fitWords), closeTo(0.15, 1e-9));
  });

  test('left out: short songs, unknown devices, nonsense', () {
    final r = rates();
    r.record(WorkKind.renderVideo, 60000, 200); // device unknown
    expect(r.learned(WorkKind.renderVideo), isFalse);
    r.devices = pc;
    r.record(WorkKind.renderVideo, 9000, 20); // a 20 s song
    r.record(WorkKind.renderVideo, 0, 200);
    expect(r.learned(WorkKind.renderVideo), isFalse);
    settings[WorkRates.settingKey] = '{not json';
    expect(rates().rateOf(WorkKind.renderVideo), 0.35);
  });

  test('without the app\'s rates set: the defaults', () {
    appWorkRates = null;
    expect(workSeconds(WorkKind.removeFastCpu, 180), 180);
    expect(hearKind(gpu: true), WorkKind.hearGpu);
  });

  test('short time phrases', () {
    expect(aboutTime(2), 'about 5 s');
    expect(aboutTime(72), 'about 1 min 10 s');
    expect(aboutTime(400), 'about 7 min');
  });

  group('device names from reg.exe', () {
    const cpuOut =
        '\r\nHKEY_LOCAL_MACHINE\\HARDWARE\\DESCRIPTION\\System\\'
        'CentralProcessor\\0\r\n    ProcessorNameString    REG_SZ    '
        'AMD Ryzen 7 7840HS w/ Radeon 780M Graphics     \r\n\r\n';
    const gpuOut =
        'HKEY_LOCAL_MACHINE\\...\\0000\r\n'
        '    DriverDesc    REG_SZ    NVIDIA GeForce RTX 4070 Laptop GPU\r\n'
        '\r\nHKEY_LOCAL_MACHINE\\...\\0001\r\n'
        '    DriverDesc    REG_SZ    AMD Radeon(TM) 780M\r\n'
        '\r\nHKEY_LOCAL_MACHINE\\...\\0002\r\n'
        '    DriverDesc    REG_SZ    Microsoft Basic Display Adapter\r\n'
        '\r\nEnd of search: 3 match(es) found.\r\n';

    test('the CPU name, trimmed', () {
      expect(regValues(cpuOut, 'ProcessorNameString'), [
        'AMD Ryzen 7 7840HS w/ Radeon 780M Graphics',
      ]);
    });

    test('the GPUs sorted and joined, Microsoft\'s fallback left out', () {
      expect(
        gpuNameOf(regValues(gpuOut, 'DriverDesc')),
        'AMD Radeon(TM) 780M + NVIDIA GeForce RTX 4070 Laptop GPU',
      );
      expect(gpuNameOf(['Microsoft Basic Display Adapter']), isNull);
    });
  });
}
