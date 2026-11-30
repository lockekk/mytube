import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/video_source.dart';

void main() {
  test('names the site a link is from', () {
    expect(VideoSource.of('https://youtu.be/dQw4w9WgXcQ'), VideoSource.youtube);
    expect(VideoSource.of('https://m.youtube.com/watch?v=dQw4w9WgXcQ'), VideoSource.youtube);
    expect(VideoSource.of('https://v.douyin.com/k27Qy_oxhrg/'), VideoSource.douyin);
    expect(VideoSource.of('https://www.douyin.com/video/7699337025958300970'), VideoSource.douyin);
    expect(VideoSource.of('https://b23.tv/abc'), VideoSource.bilibili);
    expect(VideoSource.of('https://www.bilibili.com/video/BV1xx'), VideoSource.bilibili);
    expect(VideoSource.of('https://vm.tiktok.com/abc/'), VideoSource.tiktok);
    expect(VideoSource.of('https://vimeo.com/1'), VideoSource.other);
  });

  test('an unknown site is shown by its address', () {
    expect(VideoSource.hostOf('https://www.vimeo.com/1'), 'vimeo.com');
    expect(VideoSource.hostOf('not a link'), isNull);
  });
}
