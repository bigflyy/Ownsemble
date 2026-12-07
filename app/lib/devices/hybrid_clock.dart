/// A hybrid logical clock stamp (docs/SYNC-PROTOCOL.md section 2): Unix
/// milliseconds and a counter for stamps within the same millisecond. "The
/// later change" of an item is the one with the later stamp.
class Hlc implements Comparable<Hlc> {
  const Hlc(this.ms, this.n);

  final int ms;
  final int n;

  @override
  int compareTo(Hlc other) =>
      ms != other.ms ? ms.compareTo(other.ms) : n.compareTo(other.n);

  bool operator >(Hlc other) => compareTo(other) > 0;

  /// The wire form, `{"ms","n"}` in that order.
  Map<String, int> toJson() => {'ms': ms, 'n': n};

  @override
  bool operator ==(Object other) =>
      other is Hlc && other.ms == ms && other.n == n;

  @override
  int get hashCode => Object.hash(ms, n);

  @override
  String toString() => 'Hlc($ms, $n)';
}

/// The device's hybrid logical clock: its own clock corrected by the
/// server's time ([offsetMs], from the `Ownsemble-Time` of each answer),
/// never going back, and past every stamp received unless that stamp was
/// more than [aheadLimitMs] ahead of the corrected time.
class HybridClock {
  HybridClock({required this._last, int Function()? wallMs, this.offsetMs = 0})
    : _wallMs = wallMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// How far ahead a received stamp may be and still move the clock.
  static const aheadLimitMs = 5 * 60 * 1000;

  Hlc _last;
  final int Function() _wallMs;

  /// Server time minus this device's clock, milliseconds.
  int offsetMs;

  /// The highest stamp made or taken so far; stored with each change.
  Hlc get last => _last;

  /// This device's clock corrected by the server's.
  int get correctedNowMs => _wallMs() + offsetMs;

  /// A stamp for a new local change: later than every stamp before it and,
  /// when [above] is given (the stamp of the change it replaces, the shown
  /// winner), later than that one too, however far ahead it is, so an edit
  /// the user makes always beats what they saw. A stamp pushed more than
  /// [aheadLimitMs] ahead is not kept in [last], so one item's odd stamp
  /// does not pull every later change into the future.
  Hlc stamp({Hlc? above}) {
    final now = correctedNowMs;
    var next = _after(_last, now);
    if (above != null && !(next > above)) {
      next = Hlc(above.ms, above.n + 1);
    }
    if (next.ms <= now + aheadLimitMs) {
      _last = next;
    } else {
      _last = _after(_last, now);
    }
    return next;
  }

  /// Takes a stamp of a change received from another device.
  void receive(Hlc remote) {
    if (remote.ms > correctedNowMs + aheadLimitMs) return;
    if (remote > _last) _last = remote;
  }

  static Hlc _after(Hlc last, int nowMs) =>
      nowMs > last.ms ? Hlc(nowMs, 0) : Hlc(last.ms, last.n + 1);
}
