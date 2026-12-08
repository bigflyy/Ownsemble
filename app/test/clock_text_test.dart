import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/clock_text.dart';

void main() {
  test('under an hour: m:ss', () {
    expect(clockText(0), '0:00');
    expect(clockText(241), '4:01');
    expect(clockText(3599), '59:59');
  });

  test('from an hour: h:mm:ss, never 64:01', () {
    expect(clockText(3600), '1:00:00');
    expect(clockText(3841), '1:04:01');
    expect(clockText(36005), '10:00:05');
  });

  test('a negative length shows 0:00', () {
    expect(clockText(-5), '0:00');
  });
}
