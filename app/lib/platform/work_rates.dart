/// How long the heavy steps take on this PC, learned from the runs that
/// finished here (user 2026-11-29: the time estimates "must adjust per
/// device per pc"; "gpu / cpu can change too per pc so it must be
/// accounted"). The dialogs' estimates read these instead of fixed numbers.
///
/// Each kind of work is timed as seconds per second of song plus a fixed
/// part (loading a model). A rate belongs to the device that did the work:
/// GPU work to the GPUs' names, CPU work to the CPU's name. Another GPU or
/// CPU (a new part, or the data folder on another PC) starts again from the
/// defaults, which were measured on the development PC (RTX 4070 laptop
/// GPU, Ryzen 7 7840HS). The first run on a device replaces the default;
/// later runs move the rate 40% of the way to what they measured, so one
/// odd run does not swing it.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'device_names.dart';

/// A kind of timed work, its device, default rate and fixed part.
enum WorkKind {
  /// Taking the voice out by Best (MelBand) on the GPU: 0.38 s a second
  /// of song measured (plan 11 D1e).
  removeBestGpu(0.4, gpu: true),

  /// By Fast (Inst HQ 4) on the GPU: 0.08 (plan 11 D1h).
  removeFastGpu(0.1, gpu: true),

  /// By Fast on the CPU: about real time at 8 threads (plan 11 D1d).
  removeFastCpu(1.0, gpu: false),

  /// Making one karaoke video (ffmpeg, x264 on the CPU): 42-67 s per 3 min
  /// song at 2 threads (plan 11 D1c).
  renderVideo(0.35, gpu: false),

  /// Hearing a song's words on the GPU: 13-31 s a song (plan 10 I2i).
  hearGpu(0.15, gpu: true, fixedSeconds: 10),

  /// On the CPU: 75-347 s a song.
  hearCpu(1.2, gpu: false, fixedSeconds: 10),

  /// Fitting the words to the recording (the fit model, CPU): 13-40 s for
  /// a 3 min song (plan 10 G/J).
  fitWords(0.15, gpu: false, fixedSeconds: 8);

  const WorkKind(this.defaultRate, {required this.gpu, this.fixedSeconds = 0});

  /// Seconds per second of song before any run on this device.
  final double defaultRate;

  /// Whether the GPU does it (else the CPU).
  final bool gpu;

  /// Seconds that do not grow with the song (a model loading).
  final int fixedSeconds;
}

/// The learned rates, kept in one setting.
class WorkRates {
  /// Reads what [read] holds under [settingKey]; [write] keeps changes.
  WorkRates({required String? Function(String key) read, required this.write}) {
    try {
      final raw = read(settingKey);
      if (raw != null) {
        final json = jsonDecode(raw) as Map<String, Object?>;
        _devices = DeviceNames.fromJson(
          (json['devices'] as Map?)?.cast<String, Object?>() ?? const {},
        );
        for (final MapEntry(:key, :value)
            in ((json['rates'] as Map?) ?? const {}).entries) {
          if (value is num && value.isFinite) {
            _rates[key as String] = value.toDouble();
          }
        }
      }
    } on Object {
      // A damaged setting: start from the defaults.
    }
  }

  static const settingKey = 'work.rates.v1';

  /// Keeps the setting.
  final void Function(String key, String value) write;
  final _rates = <String, double>{};

  /// The names last read (kept, so a start before they are read again
  /// uses the last ones).
  DeviceNames _devices = const DeviceNames();
  DeviceNames get devices => _devices;

  /// The devices as read at this start ([readDeviceNames]).
  set devices(DeviceNames names) {
    _devices = names;
    _save();
  }

  /// The device name [kind]'s rate belongs to; null while unknown.
  String? deviceOf(WorkKind kind) => kind.gpu ? _devices.gpus : _devices.cpu;

  String? _keyOf(WorkKind kind) {
    final device = deviceOf(kind);
    return device == null ? null : '${kind.name}|$device';
  }

  /// Seconds per second of song for [kind] on this PC's device.
  double rateOf(WorkKind kind) => _rates[_keyOf(kind)] ?? kind.defaultRate;

  /// Whether [kind]'s rate was measured on this device (not the default).
  bool learned(WorkKind kind) => _rates.containsKey(_keyOf(kind));

  /// About how many seconds [kind] takes for a song of [songSeconds].
  int secondsFor(WorkKind kind, num songSeconds) =>
      (rateOf(kind) * songSeconds + kind.fixedSeconds).round();

  /// Learns from one finished run of [kind]: [ms] for a song of
  /// [songSeconds]. Runs of songs under 30 s say little and are left out,
  /// and so is any run while the device is unknown.
  void record(WorkKind kind, int ms, num songSeconds) {
    final key = _keyOf(kind);
    if (key == null || songSeconds < 30 || ms <= 0) return;
    final measured = (math.max(0, ms / 1000 - kind.fixedSeconds) / songSeconds)
        .clamp(0.005, 30.0)
        .toDouble();
    final before = _rates[key];
    _rates[key] = before == null ? measured : before * 0.6 + measured * 0.4;
    _save();
  }

  void _save() {
    try {
      write(
        settingKey,
        jsonEncode({'devices': _devices.toJson(), 'rates': _rates}),
      );
    } on Object {
      // Not kept; learned again next time.
    }
  }
}

/// The app's rates (set once in main); null in tests that do not set it,
/// which then get the defaults.
WorkRates? appWorkRates;

/// About how many seconds [kind] takes for a song of [songSeconds] on this
/// PC ([appWorkRates], or the default rate).
int workSeconds(WorkKind kind, num songSeconds) =>
    appWorkRates?.secondsFor(kind, songSeconds) ??
    (kind.defaultRate * songSeconds + kind.fixedSeconds).round();

/// Hearing the words on the GPU or the CPU.
WorkKind hearKind({required bool gpu}) =>
    gpu ? WorkKind.hearGpu : WorkKind.hearCpu;

/// "about 25 s", "about 1 min 20 s", "about 4 min".
String aboutTime(int seconds) {
  if (seconds < 60) return 'about ${math.max(5, (seconds / 5).round() * 5)} s';
  if (seconds < 180) {
    final rounded = (seconds / 10).round() * 10;
    final s = rounded % 60;
    return 'about ${rounded ~/ 60} min${s == 0 ? '' : ' $s s'}';
  }
  return 'about ${(seconds / 60).round()} min';
}
