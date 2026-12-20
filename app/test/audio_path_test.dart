import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_schema.dart';
import 'package:path/path.dart' as p;

void main() {
  test('cached paths are relative to the data folder', () {
    final dataDir = p.join('C:', 'Users', 'x', 'data');
    expect(
      resolveAudioPath(dataDir, p.join('cache', 'vk_1_2.mp3')),
      p.join(dataDir, 'cache', 'vk_1_2.mp3'),
    );
  });

  test('absolute cached paths are used as they are', () {
    final absolute = p.join(p.current, 'Музыка', 'песня.mp3');
    expect(resolveAudioPath('elsewhere', absolute), absolute);
  });

  // B44: a data folder made on Windows stores `cache\vk_....mp3`; copied to
  // Linux, the backslash must still part the folder from the file name, or
  // every stored song is missed and streamed again.
  test('a Windows-made stored path finds its file on Linux', () {
    expect(
      resolveAudioPath('/home/x/data', r'cache\vk_1_2.mp3', context: p.posix),
      '/home/x/data/cache/vk_1_2.mp3',
    );
  });

  test('a Linux-made stored path finds its file on Windows', () {
    final resolved = resolveAudioPath(
      r'C:\Users\x\data',
      'cache/vk_1_2.mp3',
      context: p.windows,
    );
    expect(p.windows.normalize(resolved), r'C:\Users\x\data\cache\vk_1_2.mp3');
  });

  test('a Windows stored path stays as it is on Windows', () {
    expect(
      resolveAudioPath(
        r'C:\Users\x\data',
        r'cache\vk_1_2.mp3',
        context: p.windows,
      ),
      r'C:\Users\x\data\cache\vk_1_2.mp3',
    );
  });

  test('a Cyrillic Windows-made path keeps its letters on Linux', () {
    expect(
      resolveAudioPath('/data', r'cache\Музыка\песня.mp3', context: p.posix),
      '/data/cache/Музыка/песня.mp3',
    );
  });
}
