// Fakes the phone tests share (phone_layout_test.dart for navigation,
// phone_material_test.dart for the screens of plan 17).

import 'dart:async';

import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/cover_store.dart';

/// A player that takes songs without opening any audio, so the mini player
/// and the full player show a song as they do in the app. It never reports
/// sound: a playing song starts the controller's 5 s save timer, which would
/// outlive the test.
class PhonePlayer extends PlayerService {
  PhonePlayer({super.storage}) : super(muted: true, dataDir: '.');

  Track? _track;
  final _changes = StreamController<Track?>.broadcast();
  final played = <int>[];
  var pauseToggles = 0;

  @override
  bool get isReady => true;
  @override
  Track? get current => _track;
  @override
  bool get currentLoaded => _track != null;
  @override
  Stream<Duration> get positions => const Stream.empty();
  @override
  Duration get position => const Duration(seconds: 20);
  @override
  Duration get duration => const Duration(seconds: 200);
  @override
  Stream<Track?> get currentStream => _changes.stream;

  @override
  Future<PlayTiming> play(
    Track track, {
    Duration? from,
    bool retry = false,
  }) async {
    _track = track;
    played.add(track.id);
    _changes.add(track);
    return const PlayTiming(ok: true, cached: true, resolveMs: 0, toSoundMs: 1);
  }

  @override
  Future<void> playOrPause() async => pauseToggles++;

  @override
  Future<void> seekBy(Duration offset) async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setMuted(bool mute) async {}
}

/// A cover store with nothing stored that never answers: no network.
class SilentCovers extends CoverStore {
  SilentCovers() : super(dataDir: '.');

  @override
  String? storedPath(String url) => null;

  @override
  CoverRequest? fetch(String url, void Function(String? path) onDone) => null;
}
