import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/l10n/l10n.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/queue/download_keep_alive.dart';

QueueItem _item(String id, ItemState state, {double progress = 0}) => QueueItem(
      id: id,
      url: 'https://www.youtube.com/watch?v=$id',
      title: 'Video $id',
      addedAt: DateTime(2026),
      state: state,
      progress: progress,
    );

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  test('nothing to fetch lets the service go', () {
    final items = [_item('a', ItemState.ready), _item('b', ItemState.failed)];
    expect(DownloadNotice.of(items, null, l10n), isNull);
  });

  test('a queued link keeps the service, before any download starts', () {
    // The share is the moment the app is on screen, which is the only
    // moment Android lets the service start. It cannot wait for the
    // download to report in.
    final notice = DownloadNotice.of([_item('a', ItemState.queued)], null, l10n);
    expect(notice, isNotNull);
    expect(notice!.title, 'Video a');
    expect(notice.text, 'Queued');
    expect(notice.progress, isNull);
  });

  test('names the download in flight and counts the rest', () {
    final items = [
      _item('a', ItemState.queued),
      _item('b', ItemState.downloading, progress: 0.426),
      _item('c', ItemState.queued),
      _item('d', ItemState.ready),
    ];
    final notice = DownloadNotice.of(items, 'b', l10n)!;
    expect(notice.title, 'Video b');
    expect(notice.text, 'Downloading 43% · 2 more queued');
    expect(notice.progress, 0.43);
  });

  test('a retry waiting its turn still holds the service', () {
    // Let go here, and the retry would fire with the screen off into an
    // app Android has frozen.
    final notice =
        DownloadNotice.of([_item('a', ItemState.retrying)], null, l10n)!;
    expect(notice.text, 'Retrying…');
  });

  test('small progress steps do not change what is shown', () {
    // Whole percents, so a tick that moves nothing on screen is not sent.
    final a = DownloadNotice.of(
        [_item('a', ItemState.downloading, progress: 0.4201)], 'a', l10n);
    final b = DownloadNotice.of(
        [_item('a', ItemState.downloading, progress: 0.4203)], 'a', l10n);
    expect(a, b);
  });
}
