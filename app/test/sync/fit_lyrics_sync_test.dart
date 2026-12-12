// Plan 18 A3 (session 115): a fit of a source's lyrics to the recording
// syncs with the text it was made for, so another device whose own LRCLIB
// answer differs (another record, a text changed since) shows the fit and
// not the source's own times. A fit is made for one exact text
// (StoredFit.lyricsHash): without the text the other device dropped it.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/lyrics.dart';

import '../sync_support.dart';

const pcText = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Белый снег, серый лёд', startMs: 10000),
    LyricLine('На растрескавшейся земле', startMs: 20000),
  ],
);

const phoneText = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Белый снег серый лед', startMs: 9000),
    LyricLine('На растрескавшейся земле', startMs: 19000),
  ],
);

StoredFit fitOf(Lyrics lyrics) => StoredFit(
  lyricsHash: lyricsHashOf(lyrics),
  audioBytes: 9,
  starts: const [12000, 23000],
  sureShare: 0.9,
  fittedAtMs: 3,
);

void main() {
  late Install pc;
  late Install phone;

  setUp(() {
    final songs = [
      song('-1_1', 'Кино', 'Группа крови'),
      song('-1_2', 'Кино', 'Звезда по имени Солнце'),
    ];
    pc = Install(pcId, songs, account: 1);
    phone = Install(phoneId, songs, account: 1);
  });
  tearDown(() {
    pc.close();
    phone.close();
  });

  test('the phone gets the text the PC fitted, over its own LRCLIB answer', () {
    pc.store
      ..saveLyrics('lrclib', '-1_2', pcText, meta: '{"exact":true}')
      ..saveLyricsFit('-1_2', 'lrclib', fitOf(pcText));
    phone.store.saveLyrics('lrclib', '-1_2', phoneText);
    phone.takeFrom(pc);
    final stored = phone.store.lyricsOf('lrclib', '-1_2')!;
    expect(stored.lyrics!.lines, pcText.lines);
    expect(stored.meta, '{"exact":true}');
    expect(
      phone.store.lyricsFitOf('-1_2', 'lrclib')!.isFor(stored.lyrics!),
      isTrue,
    );
  });

  test("a fit that did not fit sends no text: the phone's own answer stays "
      '(review)', () {
    pc.store
      ..saveLyrics('lrclib', '-1_2', pcText)
      ..saveLyricsFit(
        '-1_2',
        'lrclib',
        StoredFit(
          lyricsHash: lyricsHashOf(pcText),
          audioBytes: 9,
          starts: null,
          sureShare: 0.2,
          fittedAtMs: 3,
        ),
      );
    final change = pc.held().lastWhere(
      (c) => c.kind == ChangeKind.lyricsFit.name,
    );
    expect((change.value! as Map).containsKey('body'), isFalse);
    phone.store.saveLyrics('lrclib', '-1_2', phoneText);
    phone.takeFrom(pc);
    expect(
      phone.store.lyricsOf('lrclib', '-1_2')!.lyrics!.lines,
      phoneText.lines,
    );
  });

  test('a phone that never asked LRCLIB gets the text too', () {
    pc.store
      ..saveLyrics('lrclib', '-1_2', pcText)
      ..saveLyricsFit('-1_2', 'lrclib', fitOf(pcText));
    phone.takeFrom(pc);
    expect(phone.store.lyricsOf('lrclib', '-1_2')!.lyrics!.lines, pcText.lines);
  });

  test('the change is format 2 and carries the body and its facts', () {
    pc.store
      ..saveLyrics('lrclib', '-1_2', pcText, meta: '{"exact":true}')
      ..saveLyricsFit('-1_2', 'lrclib', fitOf(pcText));
    final change = pc.held().lastWhere(
      (c) => c.kind == ChangeKind.lyricsFit.name,
    );
    expect(change.format, 2);
    final value = change.value! as Map<String, Object?>;
    expect(value['body'], pcText.linesToJson());
    expect(value['meta'], '{"exact":true}');
  });

  test('an older fit without its text applies as before and leaves the '
      'stored text alone', () {
    phone.store.saveLyrics('lrclib', '-1_2', phoneText);
    // Written as a build before plan 18 wrote it: format 1.
    debugFormatAhead = 1 - ChangeKind.lyricsFit.format;
    addTearDown(() => debugFormatAhead = 0);
    final older = SyncChange.write(
      device: pcId,
      seq: 1,
      kind: ChangeKind.lyricsFit,
      key: 'vk:-1_2/lrclib',
      atMs: 1,
      offsetSec: 0,
      hlc: const Hlc(5000, 0),
      value: {
        'lyricsHash': lyricsHashOf(pcText),
        'audioBytes': 9,
        'starts': [12000, 23000],
        'words': null,
        'placed': null,
        'sureShare': 0.9,
        'fittedMs': 3,
      },
    );
    debugFormatAhead = 0;
    expect(older.format, 1);
    phone.store.applyReceived([older]);
    expect(phone.store.lyricsFitOf('-1_2', 'lrclib')!.starts, [12000, 23000]);
    expect(
      phone.store.lyricsOf('lrclib', '-1_2')!.lyrics!.lines,
      phoneText.lines,
    );
  });

  test('after the update the PC sends its older fits again with their '
      'text, once', () {
    // A fit recorded before fits carried their text: its change has none.
    pc.store
      ..saveLyricsFit('-1_2', 'lrclib', fitOf(pcText))
      ..saveLyrics('lrclib', '-1_2', pcText);
    expect(pc.store.reapplyAfterUpdate(), 0, reason: 'notes what it reads');
    pc.store.writeSetting(
      LibraryMerge.readFormatsSetting,
      jsonEncode({
        for (final kind in ChangeKind.values) kind.name: kind.format,
        'lyricsFit': 1,
      }),
    );
    List<SyncChange> fits() => [
      for (final c in pc.held())
        if (c.kind == ChangeKind.lyricsFit.name) c,
    ];
    expect(fits(), hasLength(1));
    pc.store.reapplyAfterUpdate();
    expect(fits(), hasLength(1), reason: 'only after the next download');
    expect(pc.store.sendFitsWithTextIfDue(), 1);
    expect(fits(), hasLength(2));
    expect((fits().last.value! as Map)['body'], pcText.linesToJson());
    pc.store.reapplyAfterUpdate();
    expect(pc.store.sendFitsWithTextIfDue(), 0, reason: 'once');
    expect(fits(), hasLength(2));
    phone.takeFrom(pc);
    expect(phone.store.lyricsOf('lrclib', '-1_2')!.lyrics!.lines, pcText.lines);
  });
}
