// Plan 11 F3: picking songs in a list. Ctrl-click toggles one song,
// Shift-click adds the range from the last clicked row, Pick all, the
// picks kept in the order they were made and refreshed after a sync.
// The names are made up.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/ui/song_picks.dart';

Track _song(int id, {String title = 'Песня'}) => Track(
  id: id,
  sourceId: 1,
  source: TrackSource.vk,
  artist: 'Артист',
  title: '$title $id',
  durationSec: 180,
  sourceKey: '1_$id',
);

void main() {
  final rows = [for (var id = 1; id <= 6; id++) _song(id)];

  test('toggle picks and unpicks one song, in the order picked', () {
    final picks = SongPicks();
    var changes = 0;
    picks.addListener(() => changes++);
    expect(picks.active, isFalse);
    picks.toggle(rows[3]);
    picks.toggle(rows[1]);
    expect(picks.active, isTrue);
    expect(picks.count, 2);
    expect(picks.isPicked(rows[3]), isTrue);
    expect(picks.tracks.map((t) => t.id), [4, 2]);
    picks.toggle(rows[3]);
    expect(picks.tracks.map((t) => t.id), [2]);
    expect(changes, 3);
  });

  test('a range adds every row between the last clicked one and this', () {
    final picks = SongPicks();
    picks.toggle(rows[1]);
    picks.pickRange(rows, 4);
    expect(picks.tracks.map((t) => t.id), [2, 3, 4, 5]);
    // Upwards from the new anchor (row 5), keeping what is picked.
    picks.pickRange(rows, 0);
    expect(picks.tracks.map((t) => t.id).toSet(), {1, 2, 3, 4, 5});
  });

  test('a range with no last row, or one no longer shown, picks one', () {
    final picks = SongPicks();
    picks.pickRange(rows, 2);
    expect(picks.tracks.map((t) => t.id), [3]);
    // The anchor (song 3) is not among these rows (a new search).
    picks.pickRange([rows[0], rows[4], rows[5]], 2);
    expect(picks.tracks.map((t) => t.id), [3, 6]);
  });

  test('a range from an unpicked anchor still picks the rows', () {
    final picks = SongPicks();
    picks.toggle(rows[0]);
    picks.toggle(rows[0]);
    picks.pickRange(rows, 2);
    expect(picks.tracks.map((t) => t.id), [1, 2, 3]);
  });

  test('pickAll adds the shown rows, clear ends picking', () {
    final picks = SongPicks();
    picks.toggle(rows[5]);
    picks.pickAll(rows.take(3).toList());
    expect(picks.tracks.map((t) => t.id), [6, 1, 2, 3]);
    expect(picks.allPicked(rows.take(3).toList()), isTrue);
    expect(picks.allPicked(rows), isFalse);
    picks.clear();
    expect(picks.active, isFalse);
    expect(picks.tracks, isEmpty);
    // A clear with nothing picked tells nobody.
    var changes = 0;
    picks.addListener(() => changes++);
    picks.clear();
    expect(changes, 0);
  });

  test('a song twice in a list counts once', () {
    final picks = SongPicks();
    final twice = [rows[0], rows[1], rows[0]];
    picks.pickRange(twice, 0);
    picks.pickRange(twice, 2);
    expect(picks.tracks.map((t) => t.id), [1, 2]);
    expect(picks.count, 2);
  });

  test('a range starts at the row clicked, not the first row of the same '
      'song (History lists a song twice; review finding)', () {
    final picks = SongPicks();
    final history = [rows[0], rows[1], rows[2], rows[3], rows[0], rows[4]];
    picks.toggle(history[4], row: 4);
    picks.pickRange(history, 5);
    expect(picks.tracks.map((t) => t.id), [1, 5]);
  });

  test('refresh swaps in the new copies and drops songs gone', () {
    final picks = SongPicks();
    picks.toggle(rows[0]);
    picks.toggle(rows[1]);
    final renamed = _song(1, title: 'Новая');
    picks.refresh((id) => id == 1 ? renamed : null);
    expect(picks.tracks.single.title, 'Новая 1');
  });
}
