import 'dart:async';
import 'dart:io';

import '../playback/player_service.dart';
import '../storage/offline_mode.dart';
import 'vk_client.dart';

/// Whether [error] may mean the connection is gone: a failure on the way to
/// VK, not an answer from VK. Only a check ([ConnectionWatch.probe]) decides.
bool mayBeNoConnection(Object error) => switch (error) {
  SocketException() ||
  HandshakeException() ||
  HttpException() ||
  TimeoutException() => true,
  // A stalled request; VK's own refusals carry a code.
  VkException(:final transient, :final code) => transient && code == null,
  _ => false,
};

/// Whether VK can be reached at all: a secure connection to its API server
/// opens within [timeout]. Sends nothing. Secure, because some networks'
/// name servers answer for any name: a plain connection to a made-up host
/// opened on the PC's network (session 121), a secure one cannot.
Future<bool> canReachVk({Duration timeout = const Duration(seconds: 5)}) async {
  try {
    final socket = await SecureSocket.connect(
      'api.vk.ru',
      443,
      timeout: timeout,
      // The handshake has no limit of its own.
    ).timeout(timeout * 2);
    socket.destroy();
    return true;
  } on Object {
    return false;
  }
}

/// Turns offline mode on by itself when VK cannot be reached, and off again
/// when it can (plan 20 B1, B2).
///
/// A failed request that may mean no connection ([mayBeNoConnection]) makes
/// it check once ([probe]); when the check fails too, the connection counts
/// as lost ([OfflineMode.setNoInternet]) and is checked every [every] until
/// a check or a request gets through. Turning offline mode off by hand while
/// the connection counts as lost starts over: the next failure checks again.
class ConnectionWatch {
  ConnectionWatch({
    required this.mode,
    Future<bool> Function()? probe,
    this.every = const Duration(seconds: 30),
    this.log,
  }) : probe = probe ?? canReachVk {
    mode.addListener(_onModeChanged);
  }

  final OfflineMode mode;

  /// Whether VK can be reached now.
  final Future<bool> Function() probe;

  /// How often a lost connection is checked again.
  final Duration every;

  final void Function(String line)? log;

  bool _lost = false;
  bool _checking = false;
  Timer? _again;

  /// Whether the connection counts as lost.
  bool get lost => _lost;

  /// A VK request ended: [error] is null when VK answered.
  void report(Object? error) {
    if (error == null) {
      if (_lost) _back('a request got through');
      // VK answered while a check runs: the check does not count as lost.
      if (_checking) _answered = true;
      return;
    }
    if (_lost || _checking || !mayBeNoConnection(error)) return;
    unawaited(_checkAfterFailure(error.runtimeType.toString()));
  }

  /// Checks once whether VK can be reached, with no failed request to go
  /// on: at start and after a failed sync, whose requests run in another
  /// isolate and so are not reported here.
  void checkNow(String why) {
    if (_lost || _checking || _disposed) return;
    unawaited(_checkAfterFailure(why));
  }

  /// Set when VK answers a request while a check runs.
  bool _answered = false;

  Future<void> _checkAfterFailure(String why) async {
    _checking = true;
    _answered = false;
    final reachable = await probe();
    _checking = false;
    if (reachable || _answered || _lost || _disposed) return;
    _lost = true;
    log?.call('connection: lost ($why); offline mode on');
    mode.setNoInternet(true);
    _again = Timer.periodic(every, (_) => unawaited(_checkAgain()));
  }

  Future<void> _checkAgain() async {
    if (_checking || !_lost) return;
    _checking = true;
    final reachable = await probe();
    _checking = false;
    if (reachable && _lost && !_disposed) _back('VK can be reached again');
  }

  void _back(String why) {
    _lost = false;
    _again?.cancel();
    _again = null;
    log?.call('connection: back ($why); offline mode off unless by hand');
    mode.setNoInternet(false);
  }

  /// Turned off by hand while lost: start over, so the next failure checks
  /// again instead of being taken as already known.
  void _onModeChanged() {
    if (_lost && !mode.noInternet) {
      _lost = false;
      _again?.cancel();
      _again = null;
    }
  }

  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _again?.cancel();
    mode.removeListener(_onModeChanged);
  }
}

/// Offers offline mode when songs keep taking long to start (plan 20 B3).
///
/// A streamed song that took [slowMs] or longer from the click to sound, or
/// failed after that long, is slow; [inARow] slow ones in a row make the
/// offer ([OfflineMode.offer]). A song that starts sooner starts the count
/// over; songs from disk and quick failures (VK refusing a song) leave it.
/// Real starts (5,549 in the test logs, session 121): half under 1.3 s, 95 %
/// under 2.7 s, 99 % under 6 s, so three of 5 s in a row hardly ever happen
/// on a working line.
class SlowStarts {
  SlowStarts({
    required this.mode,
    this.slowMs = 5000,
    this.inARow = 3,
    this.log,
  });

  final OfflineMode mode;
  final int slowMs;
  final int inARow;
  final void Function(String line)? log;

  int _slow = 0;

  /// Slow starts in a row so far.
  int get slowInARow => _slow;

  /// A play request ended.
  void add(PlayTiming timing) {
    // Tries at a song waiting for the connection say nothing about speed.
    if (timing.cached || timing.retry) return;
    if (timing.toSoundMs < slowMs) {
      if (timing.ok) _slow = 0;
      return;
    }
    _slow++;
    if (_slow < inARow) return;
    _slow = 0;
    if (mode.on || mode.offered) return;
    log?.call('connection: $inARow slow starts in a row; offline mode offered');
    mode.offer();
  }
}
