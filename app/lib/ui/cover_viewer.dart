import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../library/track.dart';
import 'cover_tile.dart';

/// Shows a song's cover as big as the window allows (at most [maxSide]),
/// over everything else. Esc or a click anywhere closes it; the song goes on
/// playing behind it. Two fingers (or the mouse wheel) zoom in up to
/// [coverViewerMaxZoom] times and a drag moves the zoomed cover, as in a
/// phone's photo viewer (user, session 115: "on mobile zoom doesnt work").
/// On a keyboard Ctrl+plus and Ctrl+minus zoom around the window's middle and
/// Ctrl+0 shows the whole cover again (user, session 108: "ctrl + ctrl-").
Future<void> showCoverViewer(
  BuildContext context,
  Track track, {
  double maxSide = double.infinity,
}) => showGeneralDialog<void>(
  context: context,
  barrierDismissible: true,
  barrierLabel: 'Close the cover',
  barrierColor: Colors.black87,
  transitionDuration: const Duration(milliseconds: 120),
  pageBuilder: (context, _, _) => GestureDetector(
    key: const ValueKey('cover-viewer'),
    behavior: HitTestBehavior.opaque,
    onTap: () => Navigator.of(context).pop(),
    child: _ZoomableCover(track: track, maxSide: maxSide),
  ),
);

/// How many times the cover viewer zooms in at most.
const coverViewerMaxZoom = 5.0;

/// How much one press of Ctrl+plus zooms in (Ctrl+minus zooms out as much).
const coverViewerKeyStep = 1.25;

/// The cover in the viewer, zoomed by fingers, the mouse wheel or the keys.
class _ZoomableCover extends StatefulWidget {
  const _ZoomableCover({required this.track, required this.maxSide});

  final Track track;
  final double maxSide;

  @override
  State<_ZoomableCover> createState() => _ZoomableCoverState();
}

class _ZoomableCoverState extends State<_ZoomableCover> {
  final _zoom = TransformationController();

  /// The viewer's size at the last layout: the keys zoom around its middle.
  Size _viewport = Size.zero;

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  /// Zooms by [factor] around the viewer's middle, between the whole cover
  /// and [coverViewerMaxZoom], and keeps the zoomed cover filling the viewer
  /// (no empty band at an edge after zooming out of a dragged cover).
  void _zoomBy(double factor) {
    final now = _zoom.value;
    final scale = now.getMaxScaleOnAxis();
    final next = (scale * factor).clamp(1.0, coverViewerMaxZoom);
    if (next == 1.0) {
      _zoom.value = Matrix4.identity();
      return;
    }
    final grow = next / scale;
    final middle = _viewport.center(Offset.zero);
    final shift = Offset(now.storage[12], now.storage[13]);
    // The point under the middle stays under it: shift' = middle + grow *
    // (shift - middle). Then clamp so the cover's edges stay outside the view.
    final moved = middle + (shift - middle) * grow;
    final x = moved.dx.clamp(_viewport.width * (1 - next), 0.0);
    final y = moved.dy.clamp(_viewport.height * (1 - next), 0.0);
    _zoom.value = Matrix4.diagonal3Values(next, next, 1)
      ..setTranslationRaw(x, y, 0);
  }

  void _zoomIn() => _zoomBy(coverViewerKeyStep);
  void _zoomOut() => _zoomBy(1 / coverViewerKeyStep);
  void _whole() => _zoom.value = Matrix4.identity();

  @override
  Widget build(BuildContext context) {
    // Ctrl+= is the plus key without Shift; with Shift it is "+" itself.
    final keys = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.equal, control: true): _zoomIn,
      const SingleActivator(
        LogicalKeyboardKey.equal,
        control: true,
        shift: true,
      ): _zoomIn,
      const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true):
          _zoomIn,
      const SingleActivator(LogicalKeyboardKey.minus, control: true): _zoomOut,
      const SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true):
          _zoomOut,
      const SingleActivator(LogicalKeyboardKey.digit0, control: true): _whole,
      const SingleActivator(LogicalKeyboardKey.numpad0, control: true): _whole,
    };
    return CallbackShortcuts(
      bindings: keys,
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, outer) {
            _viewport = outer.biggest;
            return InteractiveViewer(
              key: const ValueKey('cover-zoom'),
              transformationController: _zoom,
              maxScale: coverViewerMaxZoom,
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: LayoutBuilder(
                  builder: (context, constraints) => Center(
                    child: TrackTile(
                      track: widget.track,
                      size: constraints.biggest.shortestSide.clamp(
                        0,
                        widget.maxSide,
                      ),
                      radius: 12,
                      biggest: true,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A player's tile: a click opens the song's cover. A song without a cover
/// has only a stand-in, so there is nothing to open.
class OpensCover extends StatelessWidget {
  const OpensCover({super.key, required this.track, required this.child});

  final Track track;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!track.hasCover) return child;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: const ValueKey('open-cover'),
        onTap: () => showCoverViewer(context, track),
        child: child,
      ),
    );
  }
}
