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
  final made = Platform.isWindows
      ? Process.runSync('cmd', ['/c', 'mklink', '/H', target, source])
      : Process.runSync('ln', [source, target]);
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
  if (!Platform.isWindows) {
    // Linux: resident and private (RssAnon + VmSwap) from /proc.
    return [
      for (final child in _helperChildren())
        if (_procStatus(child) case final status?)
          (
            (status['VmRSS'] ?? 0) ~/ 1024,
            ((status['RssAnon'] ?? 0) + (status['VmSwap'] ?? 0)) ~/ 1024,
          ),
    ];
  }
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
  if (!Platform.isWindows) {
    // Linux: the NVIDIA card's memory per process (nvidia-smi lists the
    // compute users, Vulkan ones included); no shared-memory figure.
    try {
      final run = await Process.run('nvidia-smi', [
        '--query-compute-apps=pid,used_memory',
        '--format=csv,noheader,nounits',
      ]);
      var dedicated = 0;
      for (final line in '${run.stdout}'.split('\n')) {
        final [id, mb, ...] = [...line.split(','), '', ''];
        if (pids.contains(int.tryParse(id.trim()))) {
          dedicated += int.tryParse(mb.trim()) ?? 0;
        }
      }
      return {'nvidia': (dedicated: dedicated, shared: 0)};
    } on ProcessException {
      return {};
    }
  }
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
  if (!Platform.isWindows) return [pid, ..._helperChildren()];
  final list = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    "(Get-CimInstance Win32_Process -Filter \"Name='ownsemble_hear.exe' "
        "AND ParentProcessId=$pid\").ProcessId",
  ]);
  return [
    pid,
    for (final line in '${list.stdout}'.split('\n')) ?int.tryParse(line.trim()),
  ];
}

/// Linux: the ownsemble_hear processes this test's app started. Matched by
/// the program path: the Dart runtime renames the process itself
/// ("dart:ownsemble_"), so its name in /proc/ID/stat does not say.
List<int> _helperChildren() => [
  for (final entry in Directory('/proc').listSync())
    if (int.tryParse(p.basename(entry.path)) case final id?)
      if (_parentAndProgram(id) case (final parent, 'ownsemble_hear'))
        if (parent == pid) id,
];

/// A process's parent id (/proc/ID/stat) and the file name of its program
/// (the first word of /proc/ID/cmdline), or null when it has ended.
(int, String)? _parentAndProgram(int id) {
  try {
    final stat = File('/proc/$id/stat').readAsStringSync();
    // "pid (name) state ppid ...": the name may hold spaces and brackets.
    final rest = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
    final command = File('/proc/$id/cmdline').readAsStringSync();
    return (int.parse(rest[1]), p.basename(command.split('\x00').first));
  } on Object {
    return null;
  }
}

/// The kB fields of /proc/ID/status, or null when it has ended.
Map<String, int>? _procStatus(int id) {
  try {
    return {
      for (final line in File('/proc/$id/status').readAsLinesSync())
        if (RegExp(r'^(\w+):\s+(\d+) kB').firstMatch(line) case final m?)
          m[1]!: int.parse(m[2]!),
    };
  } on Object {
    return null;
  }
}

/// Linux checks run on their own Xvfb (X11): sizes this process's window
/// with xdotool, which finds only windows of this process id.
Future<void> resizeOwnX11Window(int width, int height) async {
  final run = await Process.run('xdotool', [
    // '.' matches any name; without it xdotool takes the next word as the
    // pattern. No --sync: it waits forever when nothing matches.
    'search', '--onlyvisible', '--pid', '$pid', '.', //
    'windowsize', '%@', '$width', '$height',
  ]);
  if (run.exitCode != 0) {
    throw StateError('xdotool: exit ${run.exitCode} ${run.stderr}');
  }
}
