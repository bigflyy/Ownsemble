import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/media_session.dart';

/// Plan 14 C3: the lock screen and the notification show the song and
/// control it; a call, another app's sound or unplugged headphones pause it.

/// The Android side as the session sees it.
class _FakePort implements MediaSessionPort {
  final shows = <NowPlaying>[];
  var focusAnswer = true;
  var focusAsks = 0;
  void Function(MediaEvent event)? handler;

  @override
  set onEvent(void Function(MediaEvent event)? handler) =>
      this.handler = handler;

  @override
  Future<void> show(NowPlaying now) async => shows.add(now);

  @override
  Future<bool> requestFocus() async {
    focusAsks++;
    return focusAnswer;
  }

  void send(MediaEvent event) => handler!(event);
}

/// The player: [SessionPlayer.play] and [SessionPlayer.pause] ask for a
/// state (asking twice changes nothing), which mpv reports a moment later
/// through [playing], as the real one does. [userPause] and [userPlay] are
/// the app's own buttons.
class _FakePlayer {
  final playing = ValueNotifier(false);
  final changed = ChangeNotifier();
  final moments = StreamController<Object?>.broadcast();
  final positions = StreamController<Duration>.broadcast();
  Track? current;
  var wanted = false;
  var loading = false;
  var position = Duration.zero;
  var duration = const Duration(seconds: 200);
  final calls = <String>[];

  /// Starts sound as a click on a song would.
  Future<void> start(Track track) async {
    current = track;
    wanted = true;
    moments.add(track);
    await _report();
  }

  Future<void> _report() async {
    await Future<void>.delayed(Duration.zero);
    playing.value = wanted;
  }

  Future<void> userPause() async {
    wanted = false;
    await _report();
  }

  Future<void> userPlay() async {
    wanted = true;
    await _report();
  }

  SessionPlayer get session => SessionPlayer(
    current: () => current,
    // As PlayerService: while a song starts, what was asked; once it plays,
    // what mpv last reported.
    soundWanted: () => loading ? wanted : playing.value,
    loading: () => loading,
    position: () => position,
    duration: () => duration,
    play: () async {
      calls.add('play');
      wanted = true;
      unawaited(_report());
    },
    pause: () async {
      calls.add('pause');
      wanted = false;
      unawaited(_report());
    },
    next: () async => calls.add('next'),
    previous: () async => calls.add('previous'),
    seek: (to) async {
      calls.add('seek ${to.inMilliseconds}');
      position = to;
    },
  );
}

Track _song({
  int id = 7,
  String title = 'Song',
  String artist = 'Artist',
  String? cover,
  String? smallCover,
}) => Track(
  id: id,
  sourceId: 1,
  source: TrackSource.vk,
  artist: artist,
  title: title,
  album: 'Album',
  durationSec: 200,
  coverLargeUrl: cover,
  coverUrl: smallCover,
);

/// Lets the session's awaited steps and mpv's late reports run.
Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late _FakePort port;
  late _FakePlayer player;
  late PhoneMediaSession session;
  var clock = 0;
  final stored = <String, String>{};
  final fetches = <String, void Function(String? path)>{};

  setUp(() {
    clock = 0;
    stored.clear();
    fetches.clear();
    port = _FakePort();
    player = _FakePlayer();
    session = PhoneMediaSession(
      port: port,
      player: player.session,
      playing: player.playing,
      changed: player.changed,
      moments: [player.moments.stream],
      positions: player.positions.stream,
      storedCover: (url) => stored[url],
      fetchCover: (url, done) => fetches[url] = done,
      clockMs: () => clock,
    );
  });

  tearDown(() => session.dispose());

  group('what the lock screen shows', () {
    test('nothing before a song plays; a restored song is not shown', () async {
      player.current = _song();
      player.position = const Duration(seconds: 40);
      session.refresh();
      player.moments.add(player.current);
      await _settle();
      expect(port.shows, isEmpty);
    });

    test(
      'a song that starts shows its name, album, length and place',
      () async {
        await player.start(_song(title: 'Name', artist: 'Band'));
        await _settle();
        final now = port.shows.last;
        expect(now.id, 7);
        expect(now.title, 'Name');
        expect(now.artist, 'Band');
        expect(now.album, 'Album');
        expect(now.durationMs, 200000);
        expect(now.positionMs, 0);
        expect(now.playing, isTrue);
        expect(now.loading, isFalse);
      },
    );

    test('Cyrillic names reach the channel message unchanged', () async {
      await player.start(
        _song(title: 'Звезда по имени Солнце', artist: 'Кино'),
      );
      await _settle();
      final map = port.shows.last.toMap();
      expect(map['title'], 'Звезда по имени Солнце');
      expect(map['artist'], 'Кино');
      final codec = const StandardMethodCodec();
      final back = codec.decodeMethodCall(
        codec.encodeMethodCall(MethodCall('show', map)),
      );
      expect((back.arguments as Map)['title'], 'Звезда по имени Солнце');
    });

    test('a pause shows the song paused where it stopped', () async {
      await player.start(_song());
      await _settle();
      player.position = const Duration(seconds: 12);
      await player.userPause();
      await _settle();
      final now = port.shows.last;
      expect(now.playing, isFalse);
      expect(now.positionMs, 12000);
    });

    test('a song still starting shows as about to play', () async {
      player.loading = true;
      await player.start(_song());
      player.playing.value = false;
      session.refresh();
      await _settle();
      expect(port.shows.last.loading, isTrue);
      expect(port.shows.last.playing, isTrue);
    });

    test('the same state is not sent twice', () async {
      await player.start(_song());
      await _settle();
      final count = port.shows.length;
      clock += 1000;
      player.position = const Duration(seconds: 1);
      session.refresh();
      player.changed.notifyListeners();
      expect(port.shows.length, count);
    });

    test(
      'a seek far from the expected place is sent; playing on is not',
      () async {
        await player.start(_song());
        await _settle();
        final count = port.shows.length;
        for (var ms = 100; ms <= 3000; ms += 100) {
          clock = ms;
          player.position = Duration(milliseconds: ms);
          player.positions.add(Duration(milliseconds: ms));
          await _settle();
        }
        expect(port.shows.length, count, reason: 'normal progress');
        clock = 3100;
        player.position = const Duration(seconds: 90);
        player.positions.add(const Duration(seconds: 90));
        await _settle();
        expect(port.shows.length, count + 1);
        expect(port.shows.last.positionMs, 90000);
      },
    );

    test('a seek while paused is sent', () async {
      await player.start(_song());
      await _settle();
      await player.userPause();
      await _settle();
      final count = port.shows.length;
      clock += 60000;
      player.positions.add(Duration.zero);
      await _settle();
      expect(port.shows.length, count, reason: 'paused: nothing moved');
      player.position = const Duration(seconds: 30);
      player.positions.add(const Duration(seconds: 30));
      await _settle();
      expect(port.shows.length, count + 1);
    });

    test('the next song replaces the shown one', () async {
      await player.start(_song());
      await _settle();
      await player.start(_song(id: 8, title: 'Second'));
      await _settle();
      expect(port.shows.last.id, 8);
      expect(port.shows.last.title, 'Second');
    });
  });

  group('the cover', () {
    test('a stored big cover is shown', () async {
      stored['https://img/big.jpg'] = '/data/covers/big.jpg';
      await player.start(
        _song(cover: 'https://img/big.jpg', smallCover: 'https://img/s.jpg'),
      );
      await _settle();
      expect(port.shows.last.coverFile, '/data/covers/big.jpg');
      expect(fetches, isEmpty);
    });

    test('the small cover stands in while the big one is fetched', () async {
      stored['https://img/s.jpg'] = '/data/covers/s.jpg';
      await player.start(
        _song(cover: 'https://img/big.jpg', smallCover: 'https://img/s.jpg'),
      );
      await _settle();
      expect(port.shows.last.coverFile, '/data/covers/s.jpg');
      expect(fetches.keys, ['https://img/big.jpg']);
      stored['https://img/big.jpg'] = '/data/covers/big.jpg';
      fetches['https://img/big.jpg']!('/data/covers/big.jpg');
      await _settle();
      expect(port.shows.last.coverFile, '/data/covers/big.jpg');
    });

    test('a cover not stored is fetched once, then shown', () async {
      await player.start(_song(cover: 'https://img/big.jpg'));
      await _settle();
      expect(port.shows.last.coverFile, isNull);
      expect(fetches.keys, ['https://img/big.jpg']);
      session.refresh(force: true);
      expect(fetches, hasLength(1), reason: 'asked once per song');
      stored['https://img/big.jpg'] = '/data/covers/big.jpg';
      fetches['https://img/big.jpg']!('/data/covers/big.jpg');
      await _settle();
      expect(port.shows.last.coverFile, '/data/covers/big.jpg');
    });

    test('a cover that comes after the song changed is not shown', () async {
      await player.start(_song(cover: 'https://img/big.jpg'));
      await _settle();
      await player.start(_song(id: 8));
      await _settle();
      final count = port.shows.length;
      stored['https://img/big.jpg'] = '/data/covers/big.jpg';
      fetches['https://img/big.jpg']!('/data/covers/big.jpg');
      await _settle();
      expect(port.shows.length, count);
    });

    test('a song with no cover shows none and fetches nothing', () async {
      await player.start(_song());
      await _settle();
      expect(port.shows.last.coverFile, isNull);
      expect(fetches, isEmpty);
    });
  });

  group('the buttons', () {
    test('Pause pauses a playing song, Play resumes it', () async {
      await player.start(_song());
      await _settle();
      port.send(const MediaButton(MediaCommand.pause));
      await _settle();
      expect(player.calls, ['pause']);
      expect(player.wanted, isFalse);
      expect(port.shows.last.playing, isFalse);
      port.send(const MediaButton(MediaCommand.play));
      await _settle();
      expect(player.calls, ['pause', 'play']);
      expect(port.shows.last.playing, isTrue);
    });

    test(
      'Play and Pause ask for a state, so pressing again changes nothing',
      () async {
        // A toggle read the song's state, which mpv reports late, and while a
        // song starts the toggle let it go instead of holding it paused.
        await player.start(_song());
        await _settle();
        port.send(const MediaButton(MediaCommand.play));
        await _settle();
        expect(player.calls, ['play']);
        expect(player.wanted, isTrue);
        await player.userPause();
        await _settle();
        player.calls.clear();
        port.send(const MediaButton(MediaCommand.pause));
        port.send(const MediaButton(MediaCommand.stop));
        await _settle();
        expect(player.calls, ['pause', 'pause']);
        expect(player.wanted, isFalse);
      },
    );

    test(
      'Pause while a song still starts asks to pause, not to toggle',
      () async {
        player.loading = true;
        await player.start(_song());
        player.playing.value = false;
        await _settle();
        port.send(const MediaButton(MediaCommand.pause));
        await _settle();
        expect(player.calls, ['pause']);
        expect(port.shows.last.playing, isFalse);
      },
    );

    test('Stop (the notification swiped away) pauses', () async {
      await player.start(_song());
      await _settle();
      port.send(const MediaButton(MediaCommand.stop));
      await _settle();
      expect(player.wanted, isFalse);
    });

    test('Next, Previous and a seek reach the player', () async {
      await player.start(_song());
      await _settle();
      port.send(const MediaButton(MediaCommand.next));
      port.send(const MediaButton(MediaCommand.previous));
      port.send(
        const MediaButton(MediaCommand.seek, to: Duration(seconds: 61)),
      );
      await _settle();
      expect(player.calls, ['next', 'previous', 'seek 61000']);
      expect(port.shows.last.positionMs, 61000);
    });
  });

  group('calls, other apps and headphones', () {
    test('sound that starts asks for the focus once', () async {
      await player.start(_song());
      await _settle();
      expect(port.focusAsks, 1);
      expect(session.hasFocus, isTrue);
      await player.userPause();
      await _settle();
      await player.userPlay();
      await _settle();
      expect(port.focusAsks, 1, reason: 'still held');
    });

    test('refused focus (a call is on) pauses the song', () async {
      port.focusAnswer = false;
      await player.start(_song());
      await _settle();
      expect(player.wanted, isFalse);
      expect(port.shows.last.playing, isFalse);
    });

    test('a call pauses the song and it goes on after the call', () async {
      await player.start(_song());
      await _settle();
      port.send(const FocusChanged(FocusChange.lossTransient));
      await _settle();
      expect(player.wanted, isFalse);
      expect(player.playing.value, isFalse);
      port.send(const FocusChanged(FocusChange.gain));
      await _settle();
      expect(player.wanted, isTrue);
      expect(player.calls, ['pause', 'play']);
    });

    test('a call while paused leaves it paused after the call', () async {
      await player.start(_song());
      await _settle();
      await player.userPause();
      await _settle();
      player.calls.clear();
      port.send(const FocusChanged(FocusChange.lossTransient));
      await _settle();
      port.send(const FocusChanged(FocusChange.gain));
      await _settle();
      expect(player.calls, isNot(contains('play')));
      expect(player.wanted, isFalse);
    });

    test('a call while a song starts holds it paused, then goes on', () async {
      player.loading = true;
      await player.start(_song());
      player.playing.value = false;
      await _settle();
      port.send(const FocusChanged(FocusChange.lossTransient));
      await _settle();
      expect(player.wanted, isFalse);
      port.send(const FocusChanged(FocusChange.gain));
      await _settle();
      expect(player.wanted, isTrue);
    });

    test(
      'a button pressed during a call: the call end resumes nothing',
      () async {
        await player.start(_song());
        await _settle();
        port.send(const FocusChanged(FocusChange.lossTransient));
        await _settle();
        port.send(const MediaButton(MediaCommand.pause));
        await _settle();
        player.calls.clear();
        port.send(const FocusChanged(FocusChange.gain));
        await _settle();
        expect(player.calls, isEmpty);
      },
    );

    test('Play during a call asks again and is refused', () async {
      await player.start(_song());
      await _settle();
      port.send(const FocusChanged(FocusChange.lossTransient));
      await _settle();
      port.focusAnswer = false;
      port.send(const MediaButton(MediaCommand.play));
      await _settle();
      expect(port.focusAsks, 2);
      expect(player.wanted, isFalse, reason: 'no sound over a call');
    });

    test('another app that starts playing pauses it for good', () async {
      await player.start(_song());
      await _settle();
      port.send(const FocusChanged(FocusChange.loss));
      await _settle();
      expect(player.wanted, isFalse);
      expect(session.hasFocus, isFalse);
      port.send(const MediaButton(MediaCommand.play));
      await _settle();
      expect(player.wanted, isTrue);
      expect(port.focusAsks, 2, reason: 'playing again takes the focus back');
    });

    test('a focus gain after a loss for good resumes nothing', () async {
      // Android sends none after a loss for good; if it did, the user's
      // pause stands.
      await player.start(_song());
      await _settle();
      port.send(const FocusChanged(FocusChange.loss));
      await _settle();
      port.send(const FocusChanged(FocusChange.gain));
      await _settle();
      expect(player.wanted, isFalse);
    });

    test('a short sound over ours changes nothing', () async {
      await player.start(_song());
      await _settle();
      port.send(const FocusChanged(FocusChange.duck));
      await _settle();
      expect(player.calls, isEmpty);
      expect(player.wanted, isTrue);
    });

    test(
      'unplugged headphones pause it, and a call end does not resume',
      () async {
        await player.start(_song());
        await _settle();
        port.send(const FocusChanged(FocusChange.lossTransient));
        await _settle();
        port.send(const FocusChanged(FocusChange.gain));
        await _settle();
        port.send(const BecameNoisy());
        await _settle();
        expect(player.wanted, isFalse);
        player.calls.clear();
        port.send(const FocusChanged(FocusChange.lossTransient));
        port.send(const FocusChanged(FocusChange.gain));
        await _settle();
        expect(player.calls, isNot(contains('play')));
      },
    );

    test('unplugged headphones while paused leave it paused', () async {
      await player.start(_song());
      await _settle();
      await player.userPause();
      await _settle();
      port.send(const BecameNoisy());
      await _settle();
      expect(player.calls, isNot(contains('play')));
      expect(player.wanted, isFalse);
    });

    test(
      'a second call right after the first one ended pauses again',
      () async {
        // The resume after the first call is not reported by mpv yet when the
        // second call comes.
        await player.start(_song());
        await _settle();
        port.send(const FocusChanged(FocusChange.lossTransient));
        await _settle();
        port.send(const FocusChanged(FocusChange.gain));
        port.send(const FocusChanged(FocusChange.lossTransient));
        await _settle();
        expect(player.wanted, isFalse, reason: 'no sound over the second call');
        port.send(const FocusChanged(FocusChange.gain));
        await _settle();
        expect(player.wanted, isTrue, reason: 'and it goes on after it');
      },
    );

    test('a call longer than the resume limit does not resume', () async {
      // Past it Android may refuse to bring the playback service back to
      // the foreground from the background (Media3's own limit).
      await player.start(_song());
      await _settle();
      port.send(const FocusChanged(FocusChange.lossTransient));
      await _settle();
      clock += PhoneMediaSession.resumeWithin.inMilliseconds + 1;
      port.send(const FocusChanged(FocusChange.gain));
      await _settle();
      expect(player.calls, ['pause']);
      expect(player.wanted, isFalse);
    });

    test('a call just under the resume limit resumes', () async {
      await player.start(_song());
      await _settle();
      port.send(const FocusChanged(FocusChange.lossTransient));
      await _settle();
      clock += PhoneMediaSession.resumeWithin.inMilliseconds - 1000;
      port.send(const FocusChanged(FocusChange.gain));
      await _settle();
      expect(player.wanted, isTrue);
    });
  });

  group('the channel messages', () {
    test('buttons, focus and unplugging are read', () {
      expect(
        (mediaEventOf('button', {'command': 'next'}) as MediaButton).command,
        MediaCommand.next,
      );
      final seek = mediaEventOf('button', {'command': 'seek', 'ms': 5000});
      expect((seek as MediaButton).to, const Duration(seconds: 5));
      expect(
        (mediaEventOf('focus', {
          'change': 'lossTransient',
        }) as FocusChanged).change,
        FocusChange.lossTransient,
      );
      expect(mediaEventOf('noisy', null), isA<BecameNoisy>());
    });

    test('unknown or broken messages are dropped', () {
      expect(mediaEventOf('button', {'command': 'eject'}), isNull);
      expect(mediaEventOf('button', {'command': 'seek'}), isNull);
      expect(mediaEventOf('button', {'command': 'seek', 'ms': -1}), isNull);
      expect(mediaEventOf('button', null), isNull);
      expect(mediaEventOf('focus', {'change': 'maybe'}), isNull);
      expect(mediaEventOf('other', {}), isNull);
    });

    test('the channel port passes Android calls on as events', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('ownsemble/media-test');
      final events = <MediaEvent>[];
      ChannelMediaPort(channel: channel).onEvent = events.add;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('button', {'command': 'pause'}),
        ),
        (_) {},
      );
      expect(events.single, isA<MediaButton>());
    });
  });
}
