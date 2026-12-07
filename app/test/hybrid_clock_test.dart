import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';

void main() {
  late int wall;
  HybridClock clockAt(Hlc last, {int offsetMs = 0}) =>
      HybridClock(last: last, wallMs: () => wall, offsetMs: offsetMs);

  setUp(() => wall = 1000000);

  test('a stamp is the corrected time when that is ahead', () {
    final clock = clockAt(const Hlc(0, 0), offsetMs: 250);
    expect(clock.stamp(), const Hlc(1000250, 0));
    expect(clock.last, const Hlc(1000250, 0));
  });

  test('never goes back when the wall clock does', () {
    final clock = clockAt(const Hlc(2000000, 3));
    expect(clock.stamp(), const Hlc(2000000, 4));
    wall = 500;
    expect(clock.stamp(), const Hlc(2000000, 5));
  });

  test('two stamps in the same millisecond differ', () {
    final clock = clockAt(const Hlc(0, 0));
    final a = clock.stamp();
    final b = clock.stamp();
    expect(b.compareTo(a), greaterThan(0));
    expect(b, const Hlc(1000000, 1));
  });

  test('a local edit stamps above the winner it replaces, even far ahead', () {
    final clock = clockAt(const Hlc(0, 0));
    const yearAhead = Hlc(1000000 + 365 * 24 * 3600 * 1000, 7);
    final edit = clock.stamp(above: yearAhead);
    expect(edit, Hlc(yearAhead.ms, 8));
    // Later stamps do not jump there: only the edited item was ahead.
    final next = clockAt(const Hlc(0, 0)).stamp(above: const Hlc(10, 0));
    expect(next, const Hlc(1000000, 0));
  });

  test('a stamp above a winner behind the clock is just the clock', () {
    final clock = clockAt(const Hlc(0, 0));
    expect(clock.stamp(above: const Hlc(999999, 50)), const Hlc(1000000, 0));
    expect(clock.stamp(above: Hlc(clock.last.ms, 9)), const Hlc(1000000, 10));
  });

  test('a received stamp moves the clock past it', () {
    final clock = clockAt(const Hlc(0, 0));
    clock.receive(const Hlc(1000400, 2));
    expect(clock.stamp(), const Hlc(1000400, 3));
  });

  test('a received stamp more than 5 minutes ahead is ignored', () {
    final clock = clockAt(const Hlc(0, 0), offsetMs: 1000);
    clock.receive(Hlc(1000000 + 1000 + 5 * 60 * 1000 + 1, 0));
    expect(clock.stamp(), const Hlc(1001000, 0));
    // Exactly 5 minutes ahead still counts.
    clock.receive(const Hlc(1001000 + 5 * 60 * 1000, 0));
    expect(clock.stamp(), const Hlc(1001000 + 5 * 60 * 1000, 1));
  });

  test('stamps order by ms, then n', () {
    expect(const Hlc(1, 9).compareTo(const Hlc(2, 0)), lessThan(0));
    expect(const Hlc(2, 1).compareTo(const Hlc(2, 0)), greaterThan(0));
    expect(const Hlc(2, 1).compareTo(const Hlc(2, 1)), 0);
  });
}
