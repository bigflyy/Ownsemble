// Plan 23 C4a: where the lyrics tools' native files sit, per platform.
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/platform/native_files.dart';
import 'package:path/path.dart' as p;

void main() {
  test('Windows keeps every file beside ownsemble.exe', () {
    const dir = 'app';
    const files = NativeFiles(dir, windows: true);
    expect(files.onnxRuntime, p.join(dir, 'onnxruntime.dll'));
    expect(files.mpv, p.join(dir, 'libmpv-2.dll'));
    expect(files.whisperBridge, p.join(dir, 'ownsemble_whisper.dll'));
    expect(files.hearHelper, p.join(dir, 'ownsemble_hear.exe'));
  });

  test('Linux keeps libraries in lib/ and uses the system libmpv', () {
    const dir = 'opt';
    const files = NativeFiles(dir, windows: false);
    expect(files.onnxRuntime, p.join(dir, 'lib', 'libonnxruntime.so.1'));
    expect(files.mpv, 'libmpv.so.2');
    expect(files.whisperBridge, p.join(dir, 'lib', 'libownsemble_whisper.so'));
    expect(files.hearHelper, p.join(dir, 'ownsemble_hear'));
  });
}
