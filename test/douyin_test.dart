import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/douyin/douyin_media.dart';
import 'package:mytube/services/douyin/douyin_probe.dart';
import 'package:mytube/services/douyin/douyin_url.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// The encodings Douyin's player listed for one real video (7699337025958300970,
/// 2026-11-30), addresses shortened.
Map<String, dynamic> _gear(String name, int w, int h, int h265, int size) => {
      'gearName': name,
      'width': w,
      'height': h,
      'isH265': h265,
      'format': 'mp4',
      'dataSize': size,
      'playApi': 'https://www.douyin.com/aweme/v1/play/?gear=$name',
      'playAddr': [
        {'src': 'https://v3-web-prime.douyinvod.com/$name.mp4'},
        {'src': '//v3-dy-o.zjcdn.com/$name.mp4'},
      ],
    };

final _json = <String, dynamic>{
  'awemeId': '7699337025958300970',
  'desc': '「附谱➕伴奏」Vinai Rock Ballad Lick2 #电吉他基本功练习 #吉他',
  'authorInfo': {'nickname': 'Guitar兰昕晨'},
  'video': {
    'duration': 44349,
    'bitRateList': [
      _gear('adapt_lowest_4_1', 3840, 2160, 1, 4699063),
      _gear('normal_720_0', 1280, 720, 0, 4539012),
      _gear('low_720_0', 1280, 720, 0, 4179771),
      _gear('low_540_0', 1024, 576, 0, 3908109),
      _gear('adapt_lowest_1440_1', 2560, 1440, 1, 3148257),
      _gear('adapt_low_540_0', 1024, 576, 0, 2755838),
      _gear('adapt_lowest_720_1', 1280, 720, 1, 1929522),
      _gear('adapt_540_1', 1024, 576, 1, 1717088),
      _gear('adapt_lower_540_1', 1024, 576, 1, 1537093),
      {'gearName': 'dash_1080', 'format': 'dash', 'width': 1920, 'height': 1080, 'playApi': 'x'},
    ],
  },
};

void main() {
  group('DouyinUrl', () {
    test('recognises the app share link and page shapes', () {
      expect(DouyinUrl.matches('https://v.douyin.com/k27Qy_oxhrg/'), isTrue);
      expect(DouyinUrl.matches('https://www.douyin.com/video/7699337025958300970'), isTrue);
      expect(DouyinUrl.matches('https://www.youtube.com/watch?v=dQw4w9WgXcQ'), isFalse);
    });

    test('reads the id from a page link, not from a short one', () {
      expect(DouyinUrl.idOf('https://www.douyin.com/video/7699337025958300970'),
          '7699337025958300970');
      expect(
          DouyinUrl.idOf('https://www.iesdouyin.com/share/video/7699337025958300970/?region=NZ&mid=1'),
          '7699337025958300970');
      expect(DouyinUrl.idOf('https://www.douyin.com/jingxuan?modal_id=7699337025958300970'),
          '7699337025958300970');
      expect(DouyinUrl.idOf('https://v.douyin.com/k27Qy_oxhrg/'), isNull);
    });
  });

  group('DouyinMedia', () {
    final media = DouyinMedia.fromJson(_json);

    test('reads the player data, dropping DASH', () {
      expect(media.id, '7699337025958300970');
      expect(media.durationSeconds, 44);
      expect(media.author, 'Guitar兰昕晨');
      expect(media.variants, hasLength(9));
      expect(media.variants.first.urls.last, 'https://v3-dy-o.zjcdn.com/adapt_lowest_4_1.mp4');
    });

    test('Best takes the largest picture', () {
      expect(media.pick(PlaybackMode.video, DownloadQuality.best).gear, 'adapt_lowest_4_1');
    });

    test('Best with H.264 preferred stops at its largest', () {
      expect(media.pick(PlaybackMode.video, DownloadQuality.best, preferH264: true).gear,
          'normal_720_0');
    });

    test('a cap keeps under it, the bigger file first', () {
      expect(media.pick(PlaybackMode.video, DownloadQuality.small).gear, 'normal_720_0');
    });

    test('a cap below everything takes the smallest picture there is', () {
      expect(media.pick(PlaybackMode.video, DownloadQuality.smallest).gear, 'low_540_0');
    });

    test('sound takes the smallest file', () {
      expect(media.pick(PlaybackMode.audio, DownloadQuality.best).gear, 'adapt_lower_540_1');
    });

    test('offers each band once, by gear name', () {
      expect(media.resolutions(), {
        Resolution.uhd: 'adapt_lowest_4_1',
        Resolution.qhd: 'adapt_lowest_1440_1',
      });
      expect(media.resolutions(preferH264: true), isEmpty);
    });
  });

  group('DouyinMedia from the share page', () {
    // What the phone share page gave for 7662968410262736166 (2026-11-30):
    // no list, one watermarked address, the id on Douyin's servers.
    Map<String, dynamic> share(int w, int h) => {
          'awemeId': '7662968410262736166',
          'desc': '古特雷斯抵达上海',
          'authorInfo': {'nickname': '新华社'},
          'video': {
            'duration': 8615,
            'width': w,
            'height': h,
            'playUri': 'v0200fg10000d9c57nnog65ohseq72n0',
            'playAddr': [
              {'src': 'https://aweme.snssdk.com/aweme/v1/playwm/?video_id=v0200fg10000d9c57nnog65ohseq72n0&ratio=720p&line=0'},
            ],
            'bitRateList': <Object>[],
          },
        };

    test('asks for each size by the id, none watermarked', () {
      final media = DouyinMedia.fromJson(share(1440, 1920));
      expect(media.variants.map((v) => v.gearName), ['1080p', '720p', '540p']);
      expect(media.variants.map((v) => v.lines), [0, 0, 0]);
      expect(media.variants.first.urls.first,
          'https://www.iesdouyin.com/aweme/v1/play/?video_id=v0200fg10000d9c57nnog65ohseq72n0&ratio=1080p&line=0');
      expect(media.variants.expand((v) => v.urls).any((u) => u.contains('playwm')), isFalse);
    });

    // What the three gave for the guitar video (7699337025958300970,
    // 2026-11-30): "1080p" is really 576p, and the same file as "540p".
    Future<DouyinMedia> measured() => DouyinProbe.measure(
          DouyinMedia.fromJson(share(1920, 1080)),
          head: (url) async {
            if (url.contains('ratio=720p')) {
              return ((width: 1280, height: 720, h265: false), 4539012);
            }
            if (url.contains('aweme.snssdk.com')) return null;
            return ((width: 1024, height: 576, h265: false), 3908109);
          },
        );

    test('measures each, keeping one of a file given twice', () async {
      final media = await measured();
      expect(media.variants.map((v) => '${v.gearName} ${v.width}x${v.height} ${v.bytes}'),
          ['1080p 1024x576 3908109', '720p 1280x720 4539012']);
    });

    test('picks by what was measured, not by the name asked with', () async {
      final media = await measured();
      expect(media.pick(PlaybackMode.video, DownloadQuality.best).gear, '720p');
      expect(media.pick(PlaybackMode.audio, DownloadQuality.best).gear, '1080p');
      // The menu's bands start above 720p.
      expect(media.resolutions(), isEmpty);
    });

    test('nothing measured leaves the sizes asked for', () async {
      final media = await DouyinProbe.measure(DouyinMedia.fromJson(share(0, 0)),
          head: (_) async => null);
      expect(media.variants, hasLength(3));
    });
  });

  group('readMp4Head', () {
    Uint8List box(String type, List<int> body) {
      final n = body.length + 8;
      return Uint8List.fromList(
          [n >> 24, (n >> 16) & 255, (n >> 8) & 255, n & 255, ...type.codeUnits, ...body]);
    }

    // tkhd: version/flags and the rest, ending in width and height 16.16.
    Uint8List tkhd(int w, int h) =>
        box('tkhd', [...List.filled(76, 0), w >> 8, w & 255, 0, 0, h >> 8, h & 255, 0, 0]);

    Uint8List file(String codec) => Uint8List.fromList([
          ...box('ftyp', 'isom'.codeUnits),
          ...box('moov', [
            ...box('trak', [...tkhd(0, 0), ...box('mdia', 'mp4a'.codeUnits)]),
            ...box('trak', [...tkhd(1080, 1440), ...box('mdia', codec.codeUnits)]),
          ]),
          ...box('mdat', List.filled(64, 0)),
        ]);

    test('reads the picture track, past the sound', () {
      expect(readMp4Head(file('avc1')), (width: 1080, height: 1440, h265: false));
      expect(readMp4Head(file('hvc1')), (width: 1080, height: 1440, h265: true));
    });

    test('waits for more when the header is cut short', () {
      final whole = file('avc1');
      expect(readMp4Head(Uint8List.sublistView(whole, 0, 60)), isNull);
    });
  });
}

extension on DouyinVariant? {
  String? get gear => this?.gearName;
}
