/// The names of this PC's CPU and GPUs, so times learned on one device are
/// not used for another (user 2026-11-29: "gpu / cpu can change too per pc
/// so it must be accounted"). Windows: read from the registry with reg.exe
/// (no extra package); other systems: unknown for now.
library;

import 'dart:io';

/// The CPU's name and the GPUs' names; null where unknown.
class DeviceNames {
  const DeviceNames({this.cpu, this.gpus});

  /// "AMD Ryzen 7 7840HS w/ Radeon 780M Graphics".
  final String? cpu;

  /// Every display adapter's name, sorted, joined by " + " (Windows picks
  /// the GPU it runs on among them, so all of them name the GPU side):
  /// "AMD Radeon(TM) 780M + NVIDIA GeForce RTX 4070 Laptop GPU".
  final String? gpus;

  Map<String, Object?> toJson() => {'cpu': cpu, 'gpus': gpus};

  static DeviceNames fromJson(Map<String, Object?> json) =>
      DeviceNames(cpu: json['cpu'] as String?, gpus: json['gpus'] as String?);
}

/// The value of [name] in reg.exe's [output] lines ("    Name    REG_SZ
/// value"), every match in order.
List<String> regValues(String output, String name) => [
  for (final line in output.split(RegExp(r'\r?\n')))
    if (RegExp('^\\s*${RegExp.escape(name)}\\s+REG_SZ\\s+(.*)\$')
            .firstMatch(line)
        case final match?)
      if (match.group(1)!.trim() case final value when value.isNotEmpty) value,
];

/// The GPU side's name from the adapters' names: Microsoft's own fallback
/// adapters left out, the rest sorted and joined; null when none is left.
String? gpuNameOf(List<String> adapters) {
  final real = {
    for (final name in adapters)
      if (!name.toLowerCase().startsWith('microsoft basic')) name,
  }.toList()..sort();
  return real.isEmpty ? null : real.join(' + ');
}

/// Reads this PC's device names; unknown parts stay null (never throws).
Future<DeviceNames> readDeviceNames() async {
  if (!Platform.isWindows) return const DeviceNames();
  Future<String?> reg(List<String> args) async {
    try {
      final result = await Process.run('reg.exe', [
        'query',
        ...args,
      ]).timeout(const Duration(seconds: 10));
      return result.exitCode == 0 ? result.stdout as String : null;
    } on Object {
      return null;
    }
  }

  final cpu = await reg([
    r'HKLM\HARDWARE\DESCRIPTION\System\CentralProcessor\0',
    '/v',
    'ProcessorNameString',
  ]);
  final gpus = await reg([
    r'HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}',
    '/s',
    '/v',
    'DriverDesc',
  ]);
  final cpuNames = cpu == null
      ? const <String>[]
      : regValues(cpu, 'ProcessorNameString');
  return DeviceNames(
    cpu: cpuNames.isEmpty ? null : cpuNames.first,
    gpus: gpus == null ? null : gpuNameOf(regValues(gpus, 'DriverDesc')),
  );
}
