import 'package:flutter/foundation.dart';

import '../library/track.dart';

/// Why offline mode is on.
enum OfflineReason {
  /// The user turned it on; it stays on until they turn it off.
  byHand,

  /// VK cannot be reached; it goes off by itself when the connection is back.
  noInternet,
}

/// Offline mode (plan 20): while it is on, the app shows and plays only the
/// songs that play without internet, that is songs whose audio is stored
/// (downloaded or cached).
///
/// It is on when the user turned it on by hand (a saved setting) or when the
/// connection is lost ([noInternet]). The hand switch wins: turned on by hand
/// it stays on when the connection comes back.
class OfflineMode extends ChangeNotifier {
  OfflineMode({
    required this._isStored,
    String? Function(String key)? readSetting,
    this._writeSetting,
  }) : _byHand = readSetting?.call(setting) == 'on';

  /// Setting that holds "on" while offline mode is on by hand.
  static const setting = 'offline.mode';

  final bool Function(Track track) _isStored;
  final void Function(String key, String? value)? _writeSetting;
  bool _byHand;
  bool _noInternet = false;
  bool _offered = false;
  bool _declined = false;

  /// Whether the app offers offline mode now, for a slow connection
  /// ([offer]): the bar asks while offline mode is off.
  bool get offered => _offered && !on;

  /// Whether the user turned offline mode on by hand.
  bool get byHand => _byHand;

  /// Whether the connection is lost, as the connection watch last said.
  bool get noInternet => _noInternet;

  /// Whether only songs that play without internet are shown and played.
  bool get on => _byHand || _noInternet;

  /// Why it is on; null while it is off. By hand comes first: it is the
  /// one the user must turn off.
  OfflineReason? get reason => _byHand
      ? OfflineReason.byHand
      : _noInternet
      ? OfflineReason.noInternet
      : null;

  /// Whether [track] plays without internet: its audio is stored.
  bool playsOffline(Track track) => _isStored(track);

  /// Whether [track] is shown and played now: always while offline mode is
  /// off, else only when it plays without internet.
  bool keeps(Track track) => !on || _isStored(track);

  /// Turns offline mode on or off by hand, and saves it. Turning it off by
  /// hand also clears a lost connection: the user wants every song back,
  /// and the next failed request marks the connection lost again.
  void setByHand(bool value) {
    if (value == _byHand && (value || !_noInternet)) return;
    _byHand = value;
    _offered = false;
    if (!value) _noInternet = false;
    _writeSetting?.call(setting, value ? 'on' : null);
    notifyListeners();
  }

  /// The connection is slow (plan 20 B3): the bar offers offline mode,
  /// unless it is on already or the user said Not now in this run.
  void offer() {
    if (on || _declined || _offered) return;
    _offered = true;
    notifyListeners();
  }

  /// Not now: no more offers until the app starts again.
  void decline() {
    _declined = true;
    if (!_offered) return;
    _offered = false;
    notifyListeners();
  }

  /// The connection watch says whether VK can be reached.
  void setNoInternet(bool value) {
    if (value == _noInternet) return;
    _noInternet = value;
    // An offer from before the connection went is old news when it is back.
    if (value) _offered = false;
    notifyListeners();
  }
}
