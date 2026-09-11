import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../models/queue_item.dart';
import '../../services/core/app_services.dart';
import '../theme/app_theme.dart';
import 'sleep_timer_sheet.dart';

/// The player. Sits beside the queue on a wide screen, above it on a
/// narrow one, and fills the window in fullscreen.
///
/// Subscribes to the player itself rather than relying on the caller to
/// wrap it: as a const widget it can be handed an unchanged identity,
/// and a parent's rebuild would then skip it entirely.
class PlayerPane extends StatelessWidget {
  const PlayerPane({
    super.key,
    required this.expand,
    required this.fullscreen,
    required this.onToggleFullscreen,
    required this.onToggleLock,
  });

  /// Let the video grow to fill the space it is given, rather than
  /// holding a 16:9 box. True beside a queue or in fullscreen; false
  /// stacked above a queue, where unbounded growth would push the queue
  /// off the screen.
  final bool expand;

  final bool fullscreen;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onToggleLock;

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);
    return ListenableBuilder(
      listenable: services.player,
      builder: (context, _) => _build(context, services),
    );
  }

  Widget _build(BuildContext context, AppServices services) {
    final player = services.player;
    final item = player.current;
    if (item == null) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;

    final surface = player.videoVisible
        ? _VideoSurface(
            services: services,
            expand: expand,
            onTap: onToggleFullscreen,
          )
        : _AudioHeader(item: item, expand: expand);

    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Scrubber(services: services),
        _Transport(
          services: services,
          fullscreen: fullscreen,
          onToggleFullscreen: onToggleFullscreen,
          onToggleLock: onToggleLock,
        ),
      ],
    );

    // The lock is applied by the screen, not here: it has to cover the
    // queue as well as the transport, and its unlock button must sit
    // outside whatever is being ignored.
    return Container(
      color: fullscreen ? Colors.black : scheme.surfaceContainerLow,
      child: Column(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (expand) Expanded(child: surface) else surface,
          controls,
        ],
      ),
    );
  }
}

class _VideoSurface extends StatelessWidget {
  const _VideoSurface({
    required this.services,
    required this.expand,
    required this.onTap,
  });

  final AppServices services;
  final bool expand;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final video = Video(
      controller: services.player.videoController,
      controls: NoVideoControls,
    );
    return GestureDetector(
      onTap: onTap,
      child: Container(
        color: Colors.black,
        width: double.infinity,
        child: expand
            ? video
            // Stacked above a queue: a fixed 16:9 box, capped so a tall
            // window cannot push the queue out of sight.
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: AspectRatio(aspectRatio: 16 / 9, child: video),
              ),
      ),
    );
  }
}

/// The stand-in for the video surface while listening.
class _AudioHeader extends StatelessWidget {
  const _AudioHeader({required this.item, required this.expand});

  final QueueItem item;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    // Given room, show it large; stacked above a queue, stay compact —
    // that space belongs to the queue.
    if (expand) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.music, size: 48, color: scheme.primary),
              const SizedBox(height: 16),
              Text(
                item.title,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'Audio only',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(AppTheme.gutter, 12, AppTheme.gutter, 2),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
            ),
            child: Icon(LucideIcons.music, size: 18, color: scheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  'Audio only',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Scrubber extends StatelessWidget {
  const _Scrubber({required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final player = services.player;
    final max = player.duration.inMilliseconds.toDouble();
    final value =
        player.position.inMilliseconds.clamp(0, player.duration.inMilliseconds);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
          ),
          child: Slider(
            // A zero-length media has nothing to drag, and Slider
            // rejects max == min.
            value: max <= 0 ? 0 : value.toDouble(),
            max: max <= 0 ? 1 : max,
            onChanged: max <= 0
                ? null
                : (v) => player.seek(Duration(milliseconds: v.round())),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppTheme.gutter + 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(formatRemaining(player.position),
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
              Text(formatRemaining(player.duration),
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
      ],
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport({
    required this.services,
    required this.fullscreen,
    required this.onToggleFullscreen,
    required this.onToggleLock,
  });

  final AppServices services;
  final bool fullscreen;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onToggleLock;

  static const _rates = [0.75, 1.0, 1.25, 1.5, 2.0];

  @override
  Widget build(BuildContext context) {
    final player = services.player;
    final item = player.current;
    final scheme = Theme.of(context).colorScheme;
    final canShowVideo = item != null && !item.audioOnlyFile;

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
      child: Row(
        children: [
          // Parking the app for listening with the screen off is a
          // transport-level action, so it sits with the transport.
          if (canShowVideo)
            IconButton(
              tooltip: player.videoVisible ? 'Listen only' : 'Show video',
              visualDensity: VisualDensity.compact,
              onPressed: () => player.setVideoVisible(!player.videoVisible),
              icon: Icon(
                player.videoVisible ? LucideIcons.music : LucideIcons.video,
                size: 17,
              ),
            )
          else
            const SizedBox(width: 40),
          const Spacer(),
          IconButton(
            tooltip: 'Previous',
            visualDensity: VisualDensity.compact,
            onPressed: player.hasPrevious ? player.skipToPrevious : null,
            icon: const Icon(LucideIcons.skipBack, size: 18),
          ),
          IconButton(
            tooltip: 'Back 10s',
            visualDensity: VisualDensity.compact,
            onPressed: () => player.skip(const Duration(seconds: -10)),
            icon: const Icon(Icons.replay_10, size: 22),
          ),
          IconButton.filled(
            tooltip: player.playing ? 'Pause' : 'Play',
            iconSize: 22,
            onPressed: player.togglePlayPause,
            icon: Icon(player.playing ? LucideIcons.pause : LucideIcons.play),
          ),
          IconButton(
            tooltip: 'Forward 30s',
            visualDensity: VisualDensity.compact,
            onPressed: () => player.skip(const Duration(seconds: 30)),
            icon: const Icon(Icons.forward_30, size: 22),
          ),
          IconButton(
            tooltip: 'Next',
            visualDensity: VisualDensity.compact,
            onPressed: player.hasNext ? player.skipToNext : null,
            icon: const Icon(LucideIcons.skipForward, size: 18),
          ),
          const Spacer(),
          // Normally the lock lives in the app bar beside Sleep. There
          // is no app bar in fullscreen, so it falls back to here
          // rather than becoming unreachable exactly where it is most
          // wanted.
          if (fullscreen)
            IconButton(
              tooltip: 'Lock the controls',
              visualDensity: VisualDensity.compact,
              onPressed: onToggleLock,
              icon: const Icon(LucideIcons.lock, size: 16),
            ),
          IconButton(
            tooltip: fullscreen ? 'Leave fullscreen' : 'Fullscreen',
            visualDensity: VisualDensity.compact,
            onPressed: onToggleFullscreen,
            icon: Icon(
              fullscreen ? LucideIcons.minimize : LucideIcons.maximize,
              size: 16,
            ),
          ),
          PopupMenuButton<double>(
            tooltip: 'Playback speed',
            initialValue: player.rate,
            onSelected: player.setRate,
            itemBuilder: (context) => [
              for (final rate in _rates)
                PopupMenuItem(value: rate, child: Text('${rate}x')),
            ],
            child: SizedBox(
              width: 38,
              child: Text(
                '${player.rate}x',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

