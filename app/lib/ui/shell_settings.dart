import 'dart:io';

import 'package:flutter/foundation.dart';

import '../lyrics/lyrics_hearer.dart' show sttThreadsFor;
import '../lyrics/stt_models.dart' show sttThreadsSetting;

/// Where the player sits: the side panel or the bottom bar (the bar is
/// also used whenever the window is too narrow for the panel).
enum PlayerDock { side, bottom }

/// How calendars (the Custom period's month tiles and days) show how much
/// was heard: a line under each (the default), a green tint, or not at all
/// (the user, 2026-11-07: "i like the line and color").
enum CalendarListening { line, color, off }

/// How the phone lays out its places (plan 17): Classic, the bottom tabs of
/// plan 14, or the Material You layout the user picked on 2026-12-10
/// (Design 2: top tabs, no bottom bar). The user may switch back, so both
/// are kept until they confirm the new one. The PC ignores it.
enum PhoneStyle { classic, material }

/// Look and layout choices of the window, kept between runs, and the
/// simple choices the Settings page changes (plan 13). Each place that
/// changes one (a quick button, Settings) goes through here, so all of them
/// stay in step.
class ShellSettings extends ChangeNotifier {
  /// [cores] is the computer's logical core count, for the Hear threads'
  /// Auto; the computer's own when null.
  ShellSettings({
    required String? Function(String key) read,
    required this._write,
    int? cores,
  }) : autoHearThreads = sttThreadsFor(cores ?? Platform.numberOfProcessors),
       _cores = cores ?? Platform.numberOfProcessors {
    _dark = read(_themeKey) != 'light';
    _thumbnails = read(_thumbsKey) != 'off';
    _rail = read(_railKey) == 'on';
    _dock = read(_dockKey) == 'bottom' ? PlayerDock.bottom : PlayerDock.side;
    _calendar =
        CalendarListening.values.asNameMap()[read(_calendarKey)] ??
        CalendarListening.line;
    _hearOnGpu = read(_hearDeviceKey) != 'cpu';
    _lyricsByWord = read(_lyricsFollowKey) != 'lines';
    _closeToTray = read(_closeKey) == 'tray';
    // New by default since plan 17 C1; Classic stays a choice until the
    // user confirms the new one.
    _phoneStyle =
        PhoneStyle.values.asNameMap()[read(_phoneLayoutKey)] ??
        PhoneStyle.material;
    final threads = int.tryParse(read(sttThreadsSetting) ?? '');
    _hearThreads = threads == null || threads < 1 ? autoHearThreads : threads;
  }

  /// Settings that are not stored anywhere (tests).
  ShellSettings.inMemory() : this(read: (_) => null, write: (_, _) {});

  static const _themeKey = 'ui.theme';
  static const _thumbsKey = 'ui.thumbnails';
  static const _railKey = 'ui.rail';
  static const _dockKey = 'ui.dock';
  static const _calendarKey = 'ui.calendar_listening';
  static const _hearDeviceKey = 'hear.device';
  static const _lyricsFollowKey = 'lyrics.follow';
  static const _closeKey = 'ui.close_button';
  static const _phoneLayoutKey = 'ui.phone_layout';

  final void Function(String key, String? value) _write;
  late bool _dark;
  late bool _thumbnails;
  late bool _rail;
  late PlayerDock _dock;
  late CalendarListening _calendar;
  late bool _hearOnGpu;
  late bool _lyricsByWord;
  late bool _closeToTray;
  late PhoneStyle _phoneStyle;
  late int _hearThreads;
  final int _cores;

  /// The CPU threads "Hear the words" and the karaoke voice remover use
  /// with Auto: half the logical cores, at most 8 (I2c).
  final int autoHearThreads;

  /// The CPU threads "Hear the words" uses on the next run. The heard words
  /// depend on it a little (I2c), so it changes only when the user picks
  /// another number.
  int get hearThreads => _hearThreads;

  /// The numbers Settings offers besides Auto: up to the computer's cores,
  /// without the one Auto stands for.
  List<int> get hearThreadChoices => [
    for (final n in const [2, 4, 8, 16])
      if (n <= _cores && n != autoHearThreads) n,
  ];

  /// Sets the Hear threads; null is Auto. Stored as the number, as the
  /// first start stores Auto's (main.dart), so older data reads the same.
  void setHearThreads(int? threads) {
    final value = threads ?? autoHearThreads;
    if (value == _hearThreads) return;
    _hearThreads = value;
    _write(sttThreadsSetting, '$value');
    notifyListeners();
  }

  /// The phone's layout: Classic or the new Material one (plan 17).
  PhoneStyle get phoneStyle => _phoneStyle;

  void setPhoneStyle(PhoneStyle value) {
    if (value == _phoneStyle) return;
    _phoneStyle = value;
    _write(_phoneLayoutKey, value.name);
    notifyListeners();
  }

  /// The close button hides the window and the app keeps playing in the
  /// tray, or quits the app (the default; plan 13 D4).
  bool get closeToTray => _closeToTray;

  void setCloseToTray(bool value) {
    if (value == _closeToTray) return;
    _closeToTray = value;
    _write(_closeKey, value ? 'tray' : 'quit');
    notifyListeners();
  }

  /// Lyrics with word times light each word as it is sung (the default,
  /// plan 10 J6), or follow by whole lines like other lyrics.
  bool get lyricsByWord => _lyricsByWord;

  void setLyricsByWord(bool value) {
    if (value == _lyricsByWord) return;
    _lyricsByWord = value;
    _write(_lyricsFollowKey, value ? 'words' : 'lines');
    notifyListeners();
  }

  /// "Hear the words" on the GPU when it works (the default; the user,
  /// 2026-11-26: "Auto + CPU switch") or on the CPU only.
  bool get hearOnGpu => _hearOnGpu;

  void setHearOnGpu(bool value) {
    if (value == _hearOnGpu) return;
    _hearOnGpu = value;
    _write(_hearDeviceKey, value ? 'gpu' : 'cpu');
    notifyListeners();
  }

  /// Listening in calendars: line, color or off.
  CalendarListening get calendarListening => _calendar;

  void setCalendarListening(CalendarListening value) {
    if (value == _calendar) return;
    _calendar = value;
    _write(_calendarKey, value.name);
    notifyListeners();
  }

  /// Dark theme (the default) or light.
  bool get dark => _dark;

  /// Song tiles (covers, or stand-in tiles) in lists and the player.
  bool get thumbnails => _thumbnails;

  /// Sidebar collapsed to an icon rail.
  bool get rail => _rail;
  PlayerDock get dock => _dock;

  void toggleTheme() => setDark(!_dark);

  void setDark(bool value) {
    if (value == _dark) return;
    _dark = value;
    _write(_themeKey, _dark ? 'dark' : 'light');
    notifyListeners();
  }

  void toggleThumbnails() => setThumbnails(!_thumbnails);

  void setThumbnails(bool value) {
    if (value == _thumbnails) return;
    _thumbnails = value;
    _write(_thumbsKey, _thumbnails ? 'on' : 'off');
    notifyListeners();
  }

  void toggleRail() => setRail(!_rail);

  void setRail(bool value) {
    if (value == _rail) return;
    _rail = value;
    _write(_railKey, _rail ? 'on' : 'off');
    notifyListeners();
  }

  void dockTo(PlayerDock dock) {
    if (dock == _dock) return;
    _dock = dock;
    _write(_dockKey, dock.name);
    notifyListeners();
  }
}
