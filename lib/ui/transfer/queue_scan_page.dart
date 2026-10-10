import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../services/queue/download_manager.dart';
import '../../services/share/queue_code.dart';
import '../theme/app_theme.dart';

/// Whether to offer scanning a queue in.
///
/// Phones only — the camera is the whole feature, and it is the phone
/// that is short of a keyboard to paste links into.
bool get queueScanSupported => Platform.isAndroid || Platform.isIOS;

/// A queue read off another device's screen, and what to do with it.
class ScannedQueue {
  const ScannedQueue({required this.urls, required this.placement});

  final List<String> urls;
  final QueuePlacement placement;
}

/// Opens the camera to read a queue from another device's QR codes.
///
/// Resolves to null if the user backs out, and otherwise to the links
/// they scanned together with where they want them.
Future<ScannedQueue?> scanQueue(BuildContext context) {
  return Navigator.of(context).push<ScannedQueue>(
    MaterialPageRoute(builder: (_) => const QueueScanPage()),
  );
}

class QueueScanPage extends StatefulWidget {
  const QueueScanPage({super.key});

  @override
  State<QueueScanPage> createState() => _QueueScanPageState();
}

class _QueueScanPageState extends State<QueueScanPage> {
  final _controller = MobileScannerController(
    // Only QR. Left to itself the scanner reads every barcode format it
    // knows, which is work done on every frame for formats this will
    // never accept.
    formats: const [BarcodeFormat.qrCode],
    // Android defaults to 640×480, which is not enough for these. A code
    // holding eighty videos is 117 modules across, so at that resolution
    // a module lands on four pixels only when the code fills the frame
    // edge to edge — and it never quite does. 1080p is what makes
    // scanning from arm's length work.
    cameraResolution: const Size(1920, 1080),
    // The codes are being read off a screen a foot or two away, which is
    // near the close limit of a phone's fixed wide lens.
    autoZoom: true,
  );

  final _scan = QueueCodeScan();

  /// Set once every part is in, so the camera can stop and the choice of
  /// what to do with the queue can take over the screen.
  bool _done = false;

  /// Shown briefly when a code is read that is not one of ours, so
  /// pointing the camera at the wrong thing says something rather than
  /// appearing to hang.
  bool _sawForeignCode = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;

    var progressed = false;
    var foreign = false;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      final part = QueueCode.decode(raw);
      if (part == null) {
        foreign = true;
        continue;
      }
      if (_scan.add(part)) progressed = true;
    }

    // A code already scanned is the normal case — the camera reads
    // whatever is in front of it several times a second — and rebuilding
    // for every one of those would be a lot of frames for no change.
    if (!progressed && foreign == _sawForeignCode) return;

    setState(() {
      _sawForeignCode = foreign;
      _done = _scan.isComplete;
    });

    // Nothing left to read, and the choice below wants the screen.
    if (_done) unawaited(_finish());
  }

  Future<void> _finish() async {
    // Awaited, so that restarting the camera on a cancelled choice
    // cannot race the stop and be refused as an already-running one.
    await _controller.stop();
    if (mounted) await _askWhereItGoes();
  }

  Future<void> _askWhereItGoes() async {
    final placement = await showModalBottomSheet<QueuePlacement>(
      context: context,
      showDragHandle: true,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => _PlacementSheet(count: _scan.urls.length),
    );
    if (!mounted) return;

    if (placement == null) {
      // Backed out of the choice rather than out of the scan. The parts
      // are still held, so restarting the camera puts them right back
      // where they were.
      setState(() => _done = false);
      await _controller.start();
      return;
    }
    Navigator.of(context).pop(
      ScannedQueue(urls: _scan.urls, placement: placement),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Scan a queue'),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => _ScannerError(
              error: error,
              onRetry: () => _controller.start(),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _Progress(
              scan: _scan,
              sawForeignCode: _sawForeignCode,
            ),
          ),
        ],
      ),
    );
  }
}

/// What has been scanned and what is still wanted, over the picture.
class _Progress extends StatelessWidget {
  const _Progress({required this.scan, required this.sawForeignCode});

  final QueueCodeScan scan;
  final bool sawForeignCode;

  String get _message {
    if (scan.isEmpty) {
      return sawForeignCode
          ? 'That is not a MyTube code. Show the queue on your computer first.'
          : 'Point the camera at the code on your computer.';
    }
    if (scan.isComplete) return 'All ${scan.total} codes scanned.';

    // Which one to ask for by name, rather than "one of the others":
    // the desktop side numbers them, so the user can go straight to it.
    final missing = scan.missing;
    final next = missing.length == 1
        ? 'code ${missing.single}'
        : 'codes ${missing.join(', ')}';
    return 'Scanned ${scan.scanned} of ${scan.total}. '
        'Now show $next — use the arrows.';
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(AppTheme.gutter),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(AppTheme.radius),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
            if (scan.total > 1) ...[
              const SizedBox(height: 12),
              // One pip per code, filled as it arrives. The count is in
              // the sentence above; this is so a glance is enough.
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 1; i <= scan.total; i++)
                    Container(
                      width: 9,
                      height: 9,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: scan.missing.contains(i)
                            ? Colors.white24
                            : Theme.of(context).colorScheme.primary,
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Where a scanned queue should land.
class _PlacementSheet extends StatelessWidget {
  const _PlacementSheet({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(AppTheme.gutter, 0, AppTheme.gutter, 4),
            child: Text(
              '$count ${count == 1 ? 'video' : 'videos'} scanned',
              style: theme.textTheme.titleMedium,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(AppTheme.gutter, 0, AppTheme.gutter, 12),
            child: Text(
              'Where should they go?',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          _PlacementTile(
            icon: LucideIcons.arrowUpToLine,
            title: 'Play these first',
            subtitle: 'Goes to the top, ahead of what is queued now',
            placement: QueuePlacement.head,
          ),
          _PlacementTile(
            icon: LucideIcons.arrowDownToLine,
            title: 'Add to the end',
            subtitle: 'Keeps the queue as it is and follows on',
            placement: QueuePlacement.end,
          ),
          _PlacementTile(
            icon: LucideIcons.replace,
            title: 'Replace the queue',
            subtitle: 'Clears what is queued now. Downloaded files are kept',
            placement: QueuePlacement.replace,
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlacementTile extends StatelessWidget {
  const _PlacementTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.placement,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final QueuePlacement placement;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, size: 20),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: () => Navigator.of(context).pop(placement),
    );
  }
}

/// Shown in place of the picture when the camera will not start.
class _ScannerError extends StatelessWidget {
  const _ScannerError({required this.error, required this.onRetry});

  final MobileScannerException error;
  final VoidCallback onRetry;

  /// What the user can actually do about it, rather than the plugin's
  /// own wording, which is written for whoever is holding the code.
  String get _message => switch (error.errorCode) {
        MobileScannerErrorCode.permissionDenied =>
          'MyTube needs the camera to read a code. Allow it in Android '
              'Settings → Apps → MyTube → Permissions.',
        MobileScannerErrorCode.unsupported =>
          'This device has no camera to scan with.',
        _ => 'The camera could not be started.',
      };

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.cameraOff, size: 40, color: Colors.white54),
            const SizedBox(height: 14),
            Text(
              _message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
            const SizedBox(height: 16),
            if (error.errorCode != MobileScannerErrorCode.unsupported)
              OutlinedButton(
                onPressed: onRetry,
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                child: const Text('Try again'),
              ),
          ],
        ),
      ),
    );
  }
}
