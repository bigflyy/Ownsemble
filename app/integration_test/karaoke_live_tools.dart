// Small helpers shared by the karaoke live checks (plan 11 Stage E).

import 'dart:io';

import 'package:path/path.dart' as p;

int rssMb() => ProcessInfo.currentRss ~/ (1 << 20);

void copyFolder(Directory from, String to) {
  for (final file in from.listSync(recursive: true).whereType<File>()) {
    final target = p.join(to, p.relative(file.path, from: from.path));
    Directory(p.dirname(target)).createSync(recursive: true);
    file.copySync(target);
  }
}

/// A hard link at [target] to [source] (a copy when a link cannot be
/// made). Returns whether it had to copy.
bool linkFile(String source, String target) {
  Directory(p.dirname(target)).createSync(recursive: true);
  final made = Process.runSync('cmd', ['/c', 'mklink', '/H', target, source]);
  if (made.exitCode != 0 || !File(target).existsSync()) {
    File(source).copySync(target);
    return true;
  }
  return false;
}

/// The memory of each ownsemble_hear.exe this test's app started (its
/// children only: the user's own app may run one meanwhile), working set
/// and private bytes in MB.
Future<List<(int, int)>> helperMemory() async {
  final list = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    "Get-CimInstance Win32_Process -Filter \"Name='ownsemble_hear.exe' "
        "AND ParentProcessId=$pid\" | ForEach-Object "
        '{ "\$(\$_.WorkingSetSize) \$(\$_.PrivatePageCount)" }',
  ]);
  return [
    for (final line in '${list.stdout}'.split('\n'))
      if (line.trim().split(' ') case [final ws, final private])
        (
          (int.tryParse(ws) ?? 0) ~/ (1 << 20),
          (int.tryParse(private) ?? 0) ~/ (1 << 20),
        ),
  ];
}

/// The NVIDIA card's dedicated memory in use (MB, every process), or null
/// without nvidia-smi.
Future<int?> gpuUsedMb() async {
  try {
    final run = await Process.run('nvidia-smi', [
      '--query-gpu=memory.used',
      '--format=csv,noheader,nounits',
    ]);
    return int.tryParse('${run.stdout}'.trim().split('\n').first.trim());
  } on ProcessException {
    return null;
  }
}

/// The GPU memory [pids] use, MB, from Windows' GPU counters, per adapter
/// (its LUID): dedicated (the card's own) and shared (system RAM lent to
/// the GPU). Empty when the counters cannot be read.
Future<Map<String, ({int dedicated, int shared})>> gpuProcessMb(
  List<int> pids,
) async {
  if (pids.isEmpty) return {};
  final filter = pids.map((id) => "\$_.InstanceName -like 'pid_${id}_*'");
  final run = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    "(Get-Counter '\\GPU Process Memory(*)\\Dedicated Usage',"
        "'\\GPU Process Memory(*)\\Shared Usage' -ErrorAction "
        'SilentlyContinue).CounterSamples | Where-Object { '
        '${filter.join(' -or ')} } | ForEach-Object { '
        '"\$(\$_.Path) \$([long]\$_.CookedValue)" }',
  ]);
  final out = <String, ({int dedicated, int shared})>{};
  for (final line in '${run.stdout}'.split('\n')) {
    final match = RegExp(
      r'luid_(0x[0-9a-f]+_0x[0-9a-f]+)_phys_\d+\)\\(dedicated|shared) usage (\d+)',
    ).firstMatch(line.trim().toLowerCase());
    if (match == null) continue;
    final luid = match[1]!;
    final mb = int.parse(match[3]!) ~/ (1 << 20);
    final had = out[luid] ?? (dedicated: 0, shared: 0);
    out[luid] = match[2] == 'dedicated'
        ? (dedicated: had.dedicated + mb, shared: had.shared)
        : (dedicated: had.dedicated, shared: had.shared + mb);
  }
  return out;
}

/// The process ids of this test's app and its helpers.
Future<List<int>> appAndHelperPids() async {
  final list = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    "(Get-CimInstance Win32_Process -Filter \"Name='ownsemble_hear.exe' "
        "AND ParentProcessId=$pid\").ProcessId",
  ]);
  return [
    pid,
    for (final line in '${list.stdout}'.split('\n'))
      ?int.tryParse(line.trim()),
  ];
}
