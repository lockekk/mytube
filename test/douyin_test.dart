import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/douyin/douyin_media.dart';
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
}

extension on DouyinVariant? {
  String? get gear => this?.gearName;
}
