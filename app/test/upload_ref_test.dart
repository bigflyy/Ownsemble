import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/library/upload_ref.dart';
import 'package:ownsemble/ui/playlist_actions.dart';
import 'package:ownsemble/vk/vk_catalog.dart' as catalog;
import 'package:ownsemble/vk/vk_playlist_edits.dart' as edits;

/// Plan 24 B2b: an upload key names its service, and VK-only actions refuse
/// the others.
void main() {
  test('keys are read once: VK, SoundCloud, and unknown services', () {
    final vk = UploadRef.parse('-123_456');
    expect(vk.provider, UploadProvider.vk);
    expect(vk.id, '-123_456');
    expect(vk.key, '-123_456');

    final sc = UploadRef.parse('sc:98765');
    expect(sc.provider, UploadProvider.soundcloud);
    expect(sc.soundCloudId, 98765);
    expect(sc.key, 'sc:98765');
    expect(sc, UploadRef.soundCloud(98765));
    expect(sc.isVk, isFalse);

    final later = UploadRef.parse('yt:abc_DEF');
    expect(later.provider, UploadProvider.unknown);
    expect(later.key, 'yt:abc_DEF', reason: 'kept as it came');
    expect(later.soundCloudId, isNull);

    expect(isVkUploadKey('1_2'), isTrue);
    expect(isVkUploadKey('sc:1'), isFalse);
  });

  test('VK key readers refuse a SoundCloud key', () {
    expect(() => catalog.splitVkKey('sc:98765'), throwsFormatException);
    expect(() => edits.splitVkKey('sc:98765'), throwsArgumentError);
  });

  test('a SoundCloud version is not offered for a VK playlist', () {
    const version = Track(
      id: -1000000001,
      sourceId: 1,
      source: TrackSource.vk,
      artist: 'A',
      title: 'B',
      durationSec: 200,
      sourceKey: 'sc:98765',
    );
    expect(isVkPlaylistSong(version), isFalse);
    expect(
      isVkPlaylistSong(
        const Track(
          id: 1,
          sourceId: 1,
          source: TrackSource.vk,
          artist: 'A',
          title: 'B',
          durationSec: 200,
          sourceKey: '1_2',
        ),
      ),
      isTrue,
    );
  });
}
