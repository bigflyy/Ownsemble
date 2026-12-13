/// The phone's seek bar in the new layout (plan 17 B10, Design 2's player):
/// the part already played drawn as a gentle wave that moves while the song
/// plays (flat while paused or when the system asks for less motion), the
/// part saved on the phone a lighter band ahead of it, a short upright
/// handle, and the times under it. A tap or a drag seeks. The PC keeps its
/// own slider (SeekRow in player_bar.dart) and draws only its played part as
/// the same wave ([WavySliderTrackShape], plan 17 D8).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../playback/playback_controller.dart';
import 'player_bar.dart' show formatDuration;

/// The wave's height above and below the line, and its length, in dp.
const _waveAmplitude = 3.0;
const _waveLength = 24.0;

class WavySeekBar extends StatefulWidget {
  const WavySeekBar({super.key, required this.playback});

  final PlaybackController playback;

  @override
  State<WavySeekBar> createState() => _WavySeekBarState();
}

class _WavySeekBarState extends State<WavySeekBar>
    with SingleTickerProviderStateMixin {
  /// Moves the wave along: one wave length every 1.6 s.
  late final AnimationController _wave = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  /// Where the handle is while dragging, as a share of the song; null when
  /// not dragging.
  double? _dragShare;

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  /// Runs the wave only while the song plays and motion is welcome.
  void _setWave(bool moving) {
    if (moving && !_wave.isAnimating) {
      _wave.repeat();
    } else if (!moving && _wave.isAnimating) {
      _wave.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final playback = widget.playback;
    final player = playback.player;
    final scheme = Theme.of(context).colorScheme;
    final storage = player.storage;
    final still = MediaQuery.of(context).disableAnimations;
    final style = TextStyle(
      fontSize: 12,
      height: 16 / 12,
      color: scheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return ListenableBuilder(
      // A paused song keeps saving, so the band moves without positions.
      listenable: Listenable.merge([?storage?.progress, player.playing]),
      builder: (context, _) => StreamBuilder<Duration>(
        stream: player.isReady ? player.positions : null,
        builder: (context, _) {
          final hasSong = player.current != null;
          final total = hasSong ? player.duration : Duration.zero;
          final totalMs = total.inMilliseconds;
          final playedShare = !hasSong || totalMs <= 0
              ? 0.0
              : (player.position.inMilliseconds / totalMs).clamp(0.0, 1.0);
          final share = _dragShare ?? playedShare;
          final saved = hasSong && storage != null
              ? storage.savedShare(player.current!).clamp(0.0, 1.0)
              : 0.0;
          final playing = player.playing.value;
          // After the frame: starting a ticker is no work for a build.
          final moving = playing && !still && _dragShare == null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _setWave(moving);
          });
          final at = Duration(milliseconds: (share * totalMs).round());
          final end = playback.showRemaining
              ? '-${formatDuration(total - at)}'
              : formatDuration(total);
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, box) {
                  final width = box.maxWidth;
                  double shareAt(double x) => (x / width).clamp(0.0, 1.0);
                  final canSeek = totalMs > 0;
                  return Semantics(
                    slider: true,
                    label: 'Seek',
                    value: formatDuration(at),
                    child: GestureDetector(
                      key: const ValueKey('seek'),
                      behavior: HitTestBehavior.opaque,
                      onTapUp: !canSeek
                          ? null
                          : (details) => playback.seek(
                              total * shareAt(details.localPosition.dx),
                            ),
                      onHorizontalDragStart: !canSeek
                          ? null
                          : (details) => setState(
                              () => _dragShare = shareAt(
                                details.localPosition.dx,
                              ),
                            ),
                      onHorizontalDragUpdate: !canSeek
                          ? null
                          : (details) => setState(
                              () => _dragShare = shareAt(
                                details.localPosition.dx,
                              ),
                            ),
                      onHorizontalDragEnd: !canSeek
                          ? null
                          : (_) async {
                              final to = _dragShare;
                              if (to != null) await playback.seek(total * to);
                              if (mounted) setState(() => _dragShare = null);
                            },
                      child: SizedBox(
                        height: 32,
                        width: width,
                        child: AnimatedBuilder(
                          animation: _wave,
                          builder: (context, _) => CustomPaint(
                            painter: _WavePainter(
                              share: share,
                              saved: saved,
                              phase: _wave.value,
                              wavy: playing && !still,
                              played: scheme.primary,
                              rest: scheme.surfaceContainerHighest,
                              savedColor: scheme.outline,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(formatDuration(at), style: style),
                  InkWell(
                    key: const ValueKey('time'),
                    onTap: playback.toggleRemaining,
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(end, style: style),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The PC seek slider's track while a song plays (plan 17 D8): the rest and
/// the saved band as the usual rounded track, the played part as the phone's
/// moving wave. [phase] is how far the wave has moved, 0 to 1 of a wave
/// length; the caller rebuilds the slider with a new shape each frame.
class WavySliderTrackShape extends RoundedRectSliderTrackShape {
  const WavySliderTrackShape({required this.phase});

  final double phase;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final played = sliderTheme.activeTrackColor;
    // A right-to-left bar or a theme without a colour: the plain track.
    final plain = textDirection == TextDirection.rtl || played == null;
    // The usual track with its played part left clear for the wave.
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: plain
          ? sliderTheme
          : sliderTheme.copyWith(activeTrackColor: Colors.transparent),
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
    if (plain) return;
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final stroke = sliderTheme.trackHeight ?? 4;
    final mid = track.center.dy;
    // Round ends stick out by half the stroke: start and stop inside.
    final start = track.left + stroke / 2;
    final end = thumbCenter.dx;
    if (end <= start) return;
    final path = Path()..moveTo(start, _waveY(start - track.left, mid));
    for (var x = start + 1; x < end; x += 1) {
      path.lineTo(x, _waveY(x - track.left, mid));
    }
    path.lineTo(end, _waveY(end - track.left, mid));
    context.canvas.drawPath(
      path,
      Paint()
        ..color = played
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke,
    );
  }

  /// The wave's height at [along] dp from the bar's start, as on the phone.
  double _waveY(double along, double mid) =>
      mid +
      _waveAmplitude * math.sin(2 * math.pi * (along / _waveLength - phase));
}

/// Draws the bar: the played part (a wave or a line) up to the handle, the
/// saved band and the rest of the line after it.
class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.share,
    required this.saved,
    required this.phase,
    required this.wavy,
    required this.played,
    required this.rest,
    required this.savedColor,
  });

  final double share;
  final double saved;

  /// How far the wave has moved, 0 to 1 of a wave length.
  final double phase;
  final bool wavy;
  final Color played;
  final Color rest;
  final Color savedColor;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final x = share * size.width;
    // A gap of 6 dp on each side of the handle, as Material 3's slider.
    const gap = 6.0;
    final line = Paint()
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    if (x + gap < size.width - 2) {
      canvas.drawLine(
        Offset(x + gap, mid),
        Offset(size.width - 2, mid),
        line..color = rest,
      );
      final savedX = saved * size.width;
      if (savedX > x + gap) {
        canvas.drawLine(
          Offset(x + gap, mid),
          Offset(math.min(savedX, size.width - 2), mid),
          line..color = savedColor,
        );
      }
    }
    final playedEnd = x - gap;
    if (playedEnd > 2) {
      line.color = played;
      if (wavy) {
        final path = Path();
        for (var px = 2.0; px <= playedEnd; px += 1) {
          final y =
              mid +
              _waveAmplitude *
                  math.sin(2 * math.pi * (px / _waveLength - phase));
          if (px == 2.0) {
            path.moveTo(px, y);
          } else {
            path.lineTo(px, y);
          }
        }
        canvas.drawPath(path, line);
      } else {
        canvas.drawLine(Offset(2, mid), Offset(playedEnd, mid), line);
      }
    }
    // The handle: a short upright bar.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(x.clamp(2, size.width - 2), mid),
          width: 4,
          height: 24,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = played,
    );
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.share != share ||
      old.saved != saved ||
      old.phase != phase ||
      old.wavy != wavy ||
      old.played != played ||
      old.rest != rest ||
      old.savedColor != savedColor;
}
