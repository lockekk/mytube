import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/desktop_tools.dart';
import 'package:path/path.dart' as p;

void main() {
  // Shaped like yt-dlp/FFmpeg-Builds' checksums.sha256.
  const listing = '''
23B2455482D391FAC6F0C6C2E02DDEF70CC767CE4E6F6D66F0A9EA5ED08B406B  ffmpeg-master-latest-win64-gpl-shared.zip
15003f165f7bbbe2eebbeb1721ff273ea729c9c6a30f6061619f22082d3b6650  ffmpeg-master-latest-win64-gpl.zip
aaaa *ffmpeg-binary-mode.zip
''';

  group('DesktopTools.checksumFor', () {
    test('finds the asset by its exact name, in lower case', () {
      expect(
        DesktopTools.checksumFor(
            listing, 'ffmpeg-master-latest-win64-gpl-shared.zip'),
        '23b2455482d391fac6f0c6c2e02ddef70cc767ce4e6f6d66f0a9ea5ed08b406b',
      );
      // A name that is a prefix of another must not match the longer one.
      expect(
        DesktopTools.checksumFor(listing, 'ffmpeg-master-latest-win64-gpl.zip'),
        '15003f165f7bbbe2eebbeb1721ff273ea729c9c6a30f6061619f22082d3b6650',
      );
    });

    test("reads sha256sum's binary-mode mark", () {
      expect(DesktopTools.checksumFor(listing, 'ffmpeg-binary-mode.zip'),
          'aaaa');
    });

    test('is null for an asset it does not list', () {
      expect(DesktopTools.checksumFor(listing, 'ffmpeg-n7.1-win64.zip'),
          isNull);
      expect(DesktopTools.checksumFor('', 'anything.zip'), isNull);
    });
  });

  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('mytube_tools_test');
  });
  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  group('DesktopTools.download', () {
    late HttpServer server;
    // What each request gets; set per test.
    late Future<void> Function(HttpResponse) respond;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) => respond(request.response));
    });
    tearDown(() => server.close(force: true));

    Uri url() => Uri.parse('http://127.0.0.1:${server.port}/file');

    test('writes the body and returns its SHA-256', () async {
      final body = List<int>.generate(300000, (i) => i % 251);
      respond = (r) async {
        r.add(body);
        await r.close();
      };
      final out = File(p.join(tmp.path, 'out.bin'));
      final hash = await DesktopTools.download(url(), out);
      expect(await out.readAsBytes(), body);
      expect(hash, sha256.convert(body).toString());
    });

    test('fails on an HTTP error rather than saving the error page',
        () async {
      respond = (r) async {
        r.statusCode = 404;
        r.write('not here');
        await r.close();
      };
      await expectLater(
        DesktopTools.download(url(), File(p.join(tmp.path, 'out.bin'))),
        throwsA(isA<Exception>()
            .having((e) => '$e', 'message', contains('404'))),
      );
    });

    test('gives up on a server that never answers', () async {
      final never = Completer<void>();
      respond = (r) => never.future; // holds the request open
      final watch = Stopwatch()..start();
      await expectLater(
        DesktopTools.download(url(), File(p.join(tmp.path, 'out.bin')),
            connectTimeout: const Duration(milliseconds: 300)),
        throwsA(isA<TimeoutException>()),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('gives up on a connection that goes quiet partway', () async {
      final never = Completer<void>();
      respond = (r) async {
        r.contentLength = 1000000;
        r.add(List<int>.filled(1000, 1));
        await r.flush();
        await never.future; // the rest never comes
      };
      final out = File(p.join(tmp.path, 'out.bin'));
      await expectLater(
        DesktopTools.download(url(), out,
            idleTimeout: const Duration(milliseconds: 300)),
        throwsA(isA<TimeoutException>()),
      );
      // Closed, so the caller can delete it — Windows refuses to delete
      // a file still held open.
      await out.delete();
    });
  });

  group('DesktopTools.replaceFile', () {
    const fast = Duration(milliseconds: 1);

    test('puts the new file in place of the old one', () async {
      final target = File(p.join(tmp.path, 'tool.exe'))
        ..writeAsStringSync('old');
      final incoming = File(p.join(tmp.path, 'tool.exe.new'))
        ..writeAsStringSync('new');
      await DesktopTools.replaceFile(incoming, target.path, retryDelay: fast);
      expect(target.readAsStringSync(), 'new');
      expect(incoming.existsSync(), isFalse);
      expect(_names(tmp), ['tool.exe']); // nothing left aside
    });

    test('works when there is nothing to replace', () async {
      final incoming = File(p.join(tmp.path, 'tool.exe.new'))
        ..writeAsStringSync('new');
      final target = p.join(tmp.path, 'tool.exe');
      await DesktopTools.replaceFile(incoming, target, retryDelay: fast);
      expect(File(target).readAsStringSync(), 'new');
    });

    test('keeps the old copy when the new one cannot be moved in',
        () async {
      final target = File(p.join(tmp.path, 'tool.exe'))
        ..writeAsStringSync('old');
      final missing = File(p.join(tmp.path, 'never-written.new'));
      await expectLater(
        DesktopTools.replaceFile(missing, target.path, retryDelay: fast),
        throwsA(isA<FileSystemException>()),
      );
      expect(target.readAsStringSync(), 'old');
      expect(_names(tmp), ['tool.exe']);
    });

    test('replaces an exe that is running, as yt-dlp is mid-download',
        () async {
      // A real Windows program, copied so it runs from the folder under
      // test. ping with a count keeps it alive without a console.
      final target = p.join(tmp.path, 'tool.exe');
      File(p.join(Platform.environment['SystemRoot']!, 'System32',
              'PING.EXE'))
          .copySync(target);
      final running =
          await Process.start(target, ['-n', '30', '127.0.0.1']);
      try {
        final incoming = File(p.join(tmp.path, 'tool.exe.new'))
          ..writeAsStringSync('new');
        await DesktopTools.replaceFile(incoming, target, retryDelay: fast);
        expect(File(target).readAsStringSync(), 'new');
        // The running copy could only be moved aside, not deleted.
        expect(_names(tmp).where((n) => n.endsWith('.old')), hasLength(1));
      } finally {
        running.kill();
        await running.exitCode;
      }
      // Once it has stopped, the next install clears it away.
      await DesktopTools.sweepLeftovers(tmp);
      expect(_names(tmp), ['tool.exe']);
    }, skip: !Platform.isWindows);
  });

  group('DesktopTools.sweepLeftovers', () {
    test('clears old copies and stale staging, not fresh staging',
        () async {
      File(p.join(tmp.path, 'yt-dlp.exe')).writeAsStringSync('keep');
      File(p.join(tmp.path, 'yt-dlp.exe.123.old')).writeAsStringSync('');
      File(p.join(tmp.path, 'yt-dlp.exe.111.new'))
        ..writeAsStringSync('')
        ..setLastModifiedSync(
            DateTime.now().subtract(const Duration(hours: 2)));
      // Another copy of the app may be writing this one right now.
      File(p.join(tmp.path, 'yt-dlp.exe.222.new')).writeAsStringSync('');
      Directory(p.join(tmp.path, 'ffmpeg-download-333')).createSync();

      await DesktopTools.sweepLeftovers(tmp);

      expect(_names(tmp),
          ['ffmpeg-download-333', 'yt-dlp.exe', 'yt-dlp.exe.222.new']);
    });
  });
}

List<String> _names(Directory dir) =>
    dir.listSync().map((e) => p.basename(e.path)).toList()..sort();
