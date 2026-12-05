import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../library/track.dart';
import '../ui/shell_settings.dart';

/// What the tray icon's menu asks for. "Open" is the native side's own: it
/// shows the window without asking Dart.
enum TrayCommand { playPause, next, quit }

/// The tray icon by the clock and the main window, as the native side
/// (windows/runner/app_tray.cpp) keeps them.
abstract interface class TrayWindow {
  /// Shows the icon with [tooltip] (its menu says Pause when [playing]),
  /// or removes it.
  Future<void> setIcon({
    required bool on,
    required String tooltip,
    required bool playing,
  });

  /// Hides the main window; the tray icon brings it back.
  Future<void> hideWindow();

  /// Told when a menu item is picked.
  set onCommand(void Function(TrayCommand command)? handler);
}

/// [TrayWindow] over the "ownsemble/tray" channel.
class ChannelTrayWindow implements TrayWindow {
  ChannelTrayWindow() {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'command') return;
      final command = TrayCommand.values.asNameMap()[call.arguments];
      if (command != null) _onCommand?.call(command);
    });
  }

  static const _channel = MethodChannel('ownsemble/tray');
  void Function(TrayCommand command)? _onCommand;

  @override
  set onCommand(void Function(TrayCommand command)? handler) =>
      _onCommand = handler;

  @override
  Future<void> setIcon({
    required bool on,
    required String tooltip,
    required bool playing,
  }) => _channel.invokeMethod('setIcon', {
    'on': on,
    'tooltip': tooltip,
    'playing': playing,
  });

  @override
  Future<void> hideWindow() => _channel.invokeMethod('hideWindow');
}

/// The longest tooltip a tray icon shows (szTip holds 128 UTF-16 units).
const _tooltipMax = 127;

/// The tray icon's tooltip: the app's name and the song playing.
String trayTooltip(Track? track) {
  const name = 'Ownsemble';
  if (track == null) return name;
  final text = '$name\n${track.artist} - ${track.title}';
  if (text.length <= _tooltipMax) return text;
  return '${text.substring(0, _tooltipMax - 3)}...';
}

/// The close button and the tray (plan 13 D4; the rows of the Settings
/// mock-up's Windows section): with "Keeps playing in the tray" the close
/// button hides the window and the song plays on; the icon by the clock
/// plays, pauses, skips, opens the window and quits. With "Quits the app"
/// (the default) there is no icon and the close button quits.
class AppTray {
  /// [startedByWindows]: the app was started at sign-in (--autostart);
  /// with the tray chosen it then starts hidden in the tray.
  AppTray({
    required this.settings,
    required this.window,
    required ValueListenable<bool> playing,
    required Stream<Track?> current,
    Track? initial,
    required Future<void> Function() playOrPause,
    required Future<void> Function() next,
    required void Function() quit,
    bool startedByWindows = false,
  }) : _playing = playing,
       _track = initial {
    window.onCommand = (command) {
      switch (command) {
        case TrayCommand.playPause:
          unawaited(playOrPause());
        case TrayCommand.next:
          unawaited(next());
        case TrayCommand.quit:
          // The icon first: a process ended at once leaves its icon by the
          // clock until the mouse passes over it.
          unawaited(
            window
                .setIcon(on: false, tooltip: '', playing: false)
                .whenComplete(quit),
          );
      }
    };
    settings.addListener(_update);
    _playing.addListener(_update);
    _currentSubscription = current.listen((track) {
      _track = track;
      _update();
    });
    _update();
    if (startedByWindows && settings.closeToTray)
      unawaited(window.hideWindow());
  }

  final ShellSettings settings;
  final TrayWindow window;
  final ValueListenable<bool> _playing;
  late final StreamSubscription<Track?> _currentSubscription;
  Track? _track;

  /// What the native side shows now, so an unchanged state is not sent.
  ({bool on, String tooltip, bool playing})? _shown;

  void _update() {
    final on = settings.closeToTray;
    final state = on
        ? (on: true, tooltip: trayTooltip(_track), playing: _playing.value)
        : (on: false, tooltip: '', playing: false);
    if (state == _shown || (_shown == null && !on)) {
      _shown ??= state;
      return;
    }
    _shown = state;
    unawaited(
      window.setIcon(
        on: state.on,
        tooltip: state.tooltip,
        playing: state.playing,
      ),
    );
  }

  /// The window's close button: true when the window hid and the app goes
  /// on in the tray, false when the app should quit.
  bool closeRequested() {
    if (!settings.closeToTray) return false;
    unawaited(window.hideWindow());
    return true;
  }

  void dispose() {
    settings.removeListener(_update);
    _playing.removeListener(_update);
    unawaited(_currentSubscription.cancel());
    window.onCommand = null;
  }
}
