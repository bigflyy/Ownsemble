import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/karaoke_exports.dart';

void main() {
  group('Show in folder on Linux (FileManager1.ShowItems)', () {
    test('the file list is one GVariant string, quotes escaped', () {
      // A title with an apostrophe ended the single-quoted GVariant string
      // early: gdbus refused it and only the folder opened (review, C4h).
      expect(
        showItemsArgument("/home/u/Videos/Ownsemble/Don't Stop (karaoke).mp4"),
        "['file:///home/u/Videos/Ownsemble/Don%27t%20Stop%20(karaoke).mp4']",
      );
    });

    test('Cyrillic names and spaces are percent-encoded', () {
      expect(
        showItemsArgument('/home/u/Videos/Ownsemble/Лето (karaoke).mp4'),
        "['file:///home/u/Videos/Ownsemble/"
        "%D0%9B%D0%B5%D1%82%D0%BE%20(karaoke).mp4']",
      );
    });
  });
}
