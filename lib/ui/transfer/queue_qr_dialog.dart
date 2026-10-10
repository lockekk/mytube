import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../services/core/app_services.dart';
import '../../services/share/queue_code.dart';
import '../theme/app_theme.dart';

/// Whether to offer showing the queue as a QR code.
///
/// Desktop only, and not for want of a way to draw one: the point is a
/// screen big enough to hold a dense code steady while a phone reads it.
/// Two phones would be doing this the hard way when either of them could
/// just share the link.
bool get queueCodeSupported => !Platform.isAndroid && !Platform.isIOS;

/// Shows the queue as one or more QR codes for a phone to scan.
Future<void> showQueueQrDialog(BuildContext context) {
  final services = ServicesScope.of(context);
  return showDialog<void>(
    context: context,
    builder: (_) => QueueQrDialog(
      urls: [for (final item in services.queue.items) item.url],
    ),
  );
}

/// The dialog itself, taking the queue as a plain list of links.
///
/// Public, and given its links rather than reaching for the queue, so it
/// can be built in a test without a services scope behind it.
class QueueQrDialog extends StatefulWidget {
  const QueueQrDialog({super.key, required this.urls});

  final List<String> urls;

  @override
  State<QueueQrDialog> createState() => _QueueQrDialogState();
}

class _QueueQrDialogState extends State<QueueQrDialog> {
  /// The codes, built once. Encoding searches for how much fits in each
  /// one, so it is not something to redo on every rebuild.
  late final List<String> _codes = QueueCode.encode(widget.urls);

  /// How many videos each code carries, so the dialog can say which part
  /// of the queue is on screen.
  late final List<int> _counts = [
    for (final code in _codes) QueueCode.decode(code)?.urls.length ?? 0,
  ];

  int _index = 0;

  /// The keyboard is the natural way to page through these: the other
  /// hand is holding a phone up to the screen.
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // The buttons would otherwise take the focus and swallow the arrows.
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _step(int by) {
    final next = _index + by;
    if (next < 0 || next >= _codes.length) return;
    setState(() => _index = next);
  }

  /// The 1-based range of the queue on the current code, e.g. "1–82".
  String get _range {
    var first = 1;
    for (var i = 0; i < _index; i++) {
      first += _counts[i];
    }
    final last = first + _counts[_index] - 1;
    return first == last ? '$first' : '$first–$last';
  }

  /// Videos that could not be carried at all — a link so long that no
  /// code will hold it. Vanishingly rare, but silently dropping part of
  /// a queue is not something to do without saying so.
  int get _dropped =>
      widget.urls.length - _counts.fold<int>(0, (sum, n) => sum + n);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AlertDialog(
      title: const Text('Send the queue to your phone'),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      content: _codes.isEmpty
          ? const Text('There is nothing in the queue to send.')
          : CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                    _step(-1),
                const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                    _step(1),
              },
              child: Focus(
                focusNode: _focus,
                autofocus: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Open MyTube on your phone, tap the scan button, and '
                      'point it at this.',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 16),
                    _CodeCard(data: _codes[_index]),
                    const SizedBox(height: 12),
                    if (_codes.length > 1)
                      _Pager(
                        index: _index,
                        total: _codes.length,
                        onStep: _step,
                      ),
                    Text(
                      _codes.length > 1
                          ? 'Videos $_range of ${widget.urls.length} — show '
                              'every code, in any order.'
                          : '${widget.urls.length} '
                              '${widget.urls.length == 1 ? 'video' : 'videos'}',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    if (_dropped > 0) ...[
                      const SizedBox(height: 8),
                      Text(
                        '$_dropped could not be sent: the link is too long to '
                        'fit in a code.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.error),
                      ),
                    ],
                  ],
                ),
              ),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// The code itself, on white whatever the app's theme is.
///
/// A QR code is read as dark-on-light; inverting it for the dark theme
/// would look right and scan badly, because plenty of readers will not
/// try the inverse. The white card is the quiet zone as well — the
/// margin a reader needs to find the code's edges at all.
class _CodeCard extends StatelessWidget {
  const _CodeCard({required this.data});

  /// Big enough that even the densest code the encoder will produce —
  /// 117 modules across — keeps close to three pixels a module.
  static const _codeSize = 340.0;

  final String data;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      // The quiet zone, and it is part of the code rather than styling:
      // a reader needs four clear modules around the pattern to find its
      // edges. The densest code this will draw puts a module at under
      // three pixels, so 16 keeps a margin over that minimum.
      padding: const EdgeInsets.all(16),
      // Sized from the outside, and not for tidiness: QrImageView builds
      // a LayoutBuilder, which cannot answer an intrinsic measurement,
      // and AlertDialog measures its content that way. Without a tight
      // box here the dialog throws in debug and lays the code out at
      // nothing in release.
      child: SizedBox.square(
        dimension: _codeSize,
        child: QrImageView(
          data: data,
          // Must match what the codec sized the payload against, or a
          // code it packed to fit would be drawn denser than intended.
          errorCorrectionLevel: QrErrorCorrectLevel.M,
          size: _codeSize,
          padding: EdgeInsets.zero,
          backgroundColor: Colors.white,
        ),
      ),
    );
  }
}

/// Arrows and a count, for stepping through a queue split across codes.
class _Pager extends StatelessWidget {
  const _Pager({
    required this.index,
    required this.total,
    required this.onStep,
  });

  final int index;
  final int total;
  final ValueChanged<int> onStep;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: 'Previous code',
          // Deliberately not wrapping round: the phone is being shown
          // these in order, and jumping from the last back to the first
          // reads as a glitch rather than a step.
          onPressed: index == 0 ? null : () => onStep(-1),
          icon: const Icon(LucideIcons.chevronLeft, size: 20),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            'Code ${index + 1} of $total',
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
        IconButton(
          tooltip: 'Next code',
          onPressed: index == total - 1 ? null : () => onStep(1),
          icon: const Icon(LucideIcons.chevronRight, size: 20),
        ),
      ],
    );
  }
}
