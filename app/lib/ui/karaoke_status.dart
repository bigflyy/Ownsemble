/// The karaoke row of the status bar (plan 11 D3): "Karaoke: SONG,
/// STEP NN%" with Stop while an export runs or waits; then what it came
/// to, with Show in folder, until closed.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../karaoke/karaoke_exporter.dart';
import '../karaoke/karaoke_exports.dart';
import 'theme.dart';

/// The share done of [stage], null when it is not known.
double? karaokeStageShare(KaraokeStage stage) => switch (stage) {
  KaraokeDownloading(:final bytes, :final total) =>
    total == 0 ? null : bytes / total,
  KaraokeSaving(:final share) => share == 0 ? null : share,
  KaraokeFitting(:final share) => share == 0 ? null : share,
  KaraokeHearing(:final share) => share,
  KaraokeDecoding() => null,
  KaraokeSeparating(:final share) => share,
  KaraokeRendering(:final share) => share,
  KaraokeStopping() => null,
};

class KaraokeStatusRow extends StatelessWidget {
  const KaraokeStatusRow({super.key, required this.exports});

  final KaraokeExports exports;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: exports,
    builder: (context, _) {
      final job = exports.job;
      final waiting = exports.waiting;
      final last = exports.last;
      if (job == null && waiting.isEmpty && last == null) {
        return const SizedBox.shrink();
      }
      final own = OwnColors.of(context);
      final style = Theme.of(context).textTheme.bodySmall;
      // A song of a playlist or an album says which of how many it is.
      String song(KaraokeRequest request) {
        final batch = request.batch;
        if (batch == null || batch.songs < 2) return request.track.title;
        final at = math.min(batch.ended + 1, batch.songs);
        return '${request.track.title} ($at of ${batch.songs}, ${batch.name})';
      }

      String text;
      String? tooltip;
      double? share;
      var failed = false;
      final actions = <Widget>[];
      Widget button(String key, String label, VoidCallback? onPressed) =>
          TextButton(
            key: ValueKey(key),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              textStyle: const TextStyle(
                fontFamily: appFontFamily,
                fontSize: 13,
              ),
            ),
            onPressed: onPressed,
            child: Text(label),
          );
      if (job != null || waiting.isNotEmpty) {
        final more = job == null ? waiting.length - 1 : waiting.length;
        final after = more == 0 ? '' : ' · $more more waiting';
        if (job != null) {
          share = karaokeStageShare(job.stage);
          text =
              'Karaoke: ${song(job.request)}, '
              '${karaokeStageText(job.stage)}$after';
        } else {
          final reason = exports.waitingFor;
          text =
              'Karaoke: ${song(waiting.first)} waits'
              '${reason == null ? '' : ' until this ends: $reason'}$after';
        }
        final stopping = job?.stage is KaraokeStopping;
        actions.add(
          button(
            'karaoke-stop',
            stopping ? 'Stopping...' : 'Stop',
            stopping ? null : exports.stop,
          ),
        );
      } else if (last!.request.batch case final batch? when batch.finished) {
        failed = batch.made.isEmpty && batch.failed.isNotEmpty;
        text = batch.summary();
        final details = batch.details();
        if (details.isNotEmpty) tooltip = '$text\n$details';
        final open = exports.openFolder;
        if (batch.made.isNotEmpty && open != null) {
          actions.add(
            button(
              'karaoke-show',
              'Show in folder',
              () => open(batch.made.last),
            ),
          );
        }
        actions.add(
          IconButton(
            key: const ValueKey('karaoke-close'),
            tooltip: 'Close',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close, color: own.dim),
            onPressed: exports.dismiss,
          ),
        );
      } else {
        final ended = last;
        final files = switch (ended.outcome) {
          KaraokeDone(:final files) => files,
          KaraokeStoppedOutcome(:final files) => files,
          KaraokeFailed(:final files) => files,
        };
        final name = song(ended.request);
        String made(int count) =>
            count == 1 ? '1 video made' : '$count videos made';
        switch (ended.outcome) {
          case KaraokeDone(:final note):
            text =
                '${files.length == 1 ? 'Karaoke video of $name is ready' : '${files.length} karaoke videos of $name are ready'}'
                '${note == null ? '.' : '; words not fitted. $note'}';
          case KaraokeStoppedOutcome():
            text = files.isEmpty
                ? 'Karaoke of $name stopped.'
                : 'Karaoke of $name stopped; ${made(files.length)} before '
                      'the stop ${files.length == 1 ? 'stays' : 'stay'}.';
          case KaraokeFailed(:final message, :final retry):
            failed = true;
            text =
                'Karaoke of $name did not finish: $message'
                '${files.isEmpty ? '' : ' (${made(files.length)})'}';
            if (retry) {
              actions.add(
                button(
                  'karaoke-retry',
                  'Try again',
                  () => exports.add(ended.request),
                ),
              );
            }
        }
        final open = exports.openFolder;
        if (files.isNotEmpty && open != null) {
          actions.add(
            button('karaoke-show', 'Show in folder', () => open(files.last)),
          );
        }
        actions.add(
          IconButton(
            key: const ValueKey('karaoke-close'),
            tooltip: 'Close',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close, color: own.dim),
            onPressed: exports.dismiss,
          ),
        );
      }
      final colors = Theme.of(context).colorScheme;
      return Stack(
        children: [
          Container(
            key: const ValueKey('karaoke-status'),
            decoration: BoxDecoration(
              color: own.surface,
              border: Border(top: BorderSide(color: own.line)),
            ),
            padding: const EdgeInsets.fromLTRB(20, 2, 12, 2),
            child: Row(
              children: [
                Icon(
                  Icons.movie_outlined,
                  size: 16,
                  color: failed ? colors.error : own.dim,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: tooltip ?? text,
                    child: Text(
                      text,
                      key: const ValueKey('karaoke-status-text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          (failed
                                  ? style?.copyWith(color: colors.error)
                                  : style)
                              ?.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ...actions,
              ],
            ),
          ),
          if (job != null)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: LinearProgressIndicator(
                key: const ValueKey('karaoke-progress'),
                value: share,
                minHeight: 2,
              ),
            ),
        ],
      );
    },
  );
}
