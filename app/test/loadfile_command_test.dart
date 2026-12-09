// A song started at a position (Continue, a resumed place) must carry the
// position as an option of that one file: media_kit's unload hook sets
// mpv's global `start` back to none when the song before it unloads, which
// happens after loadfile, so a global `start` was lost whenever another song
// was loaded (plan 15 E1g run 103c: no sound for 20 s on the emulator).
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/playback/player_service.dart';

void main() {
  test('a start position is an option of the file, before mpv 0.38', () {
    expect(
      loadfileCommand(
        'http://127.0.0.1:1/a',
        const Duration(milliseconds: 45250),
        mpvVersion: 'mpv 0.35.1-dirty',
      ),
      ['loadfile', 'http://127.0.0.1:1/a', 'replace', 'start=45.250'],
    );
    expect(
      loadfileCommand(
        'x',
        const Duration(seconds: 3),
        mpvVersion: 'mpv v0.36.0-403-g652a1dd907',
      ),
      ['loadfile', 'x', 'replace', 'start=3.000'],
    );
  });

  test('mpv 0.38 and later take an index before the options', () {
    for (final version in ['mpv v0.38.0', 'mpv 0.39.1-git', 'mpv v1.0.2']) {
      expect(
        loadfileCommand('x', const Duration(seconds: 3), mpvVersion: version),
        ['loadfile', 'x', 'replace', '-1', 'start=3.000'],
        reason: version,
      );
    }
  });

  test('no position: a plain loadfile', () {
    expect(loadfileCommand('x', null, mpvVersion: 'mpv 0.35.1'), [
      'loadfile',
      'x',
      'replace',
    ]);
  });
}
