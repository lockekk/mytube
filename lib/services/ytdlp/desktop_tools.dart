import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/debug_logger.dart';

/// Finds the `yt-dlp` and `ffmpeg` executables the desktop backend spawns.
///
/// Three sources, in priority order: a copy this app downloaded into its own
/// support directory, then whatever is on `PATH`, then the standard install
/// locations. The managed copy wins so an in-app update never has to write
/// to a system location the user installed themselves.
///
/// On Windows the app also fetches whichever of the two is missing, on its
/// own, the first time it looks — see [resolve] and [_fetchMissing].
class DesktopTools {
  static const _tag = 'DesktopTools';

  DesktopTools._();
  static final instance = DesktopTools._();

  static bool get supported =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  String? _ytdlp;
  String? _ffmpeg;
  String? _jsRuntime;
  bool _resolved = false;

  String? get ytdlpPath => _ytdlp;
  String? get ffmpegPath => _ffmpeg;

  /// The JavaScript engine yt-dlp should use, as `name:path`, or null if
  /// the machine has none.
  String? get jsRuntimePath => _jsRuntime;

  /// Passed to every yt-dlp invocation.
  ///
  /// YouTube hides a challenge (the `n` parameter) in its player
  /// JavaScript, and a URL extracted without solving it is *throttled*:
  /// it answers 206 to a small read and 403 to a real one. Downloads
  /// survive that because yt-dlp retries and re-extracts; a URL handed
  /// to the player does not, and fails silently — it opens, buffers,
  /// and produces nothing. yt-dlp only enables deno by default, so a
  /// machine with node installed still needs telling.
  List<String> get jsRuntimeArgs =>
      _jsRuntime == null ? const [] : ['--js-runtimes', _jsRuntime!];

  /// Directory holding app-installed tool copies.
  ///
  /// On Windows the local, not the roaming, profile: yt-dlp and ffmpeg
  /// come to well over 100 MB there, which a roaming profile would copy
  /// to and from a server at every sign-in and sign-out.
  Future<Directory> managedDir() async {
    final base = Platform.isWindows
        ? await getApplicationCacheDirectory()
        : await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'tools'));
  }

  /// Windows first-start installs, once begun. See [_fetchMissing].
  Future<void>? _ytdlpFetch;
  Future<void>? _ffmpegFetch;

  /// Finds the tools, and on Windows fetches whichever is missing.
  ///
  /// Waits for a missing yt-dlp, which nothing works without. Waits for a
  /// missing ffmpeg only when [withFfmpeg] says the caller needs it — a
  /// download does, to merge; playback and a playlist lookup do not, and
  /// should not sit behind an 86 MB download.
  Future<void> resolve({bool force = false, bool withFfmpeg = false}) async {
    if (!supported) {
      _resolved = true;
      return;
    }
    if (!_resolved || force) await _locateAll();
    if (!Platform.isWindows) return;
    if (_ffmpeg == null) {
      _ffmpegFetch ??= _fetchMissing('ffmpeg', _installFfmpegWindows);
    }
    if (_ytdlp == null) {
      await (_ytdlpFetch ??= _fetchMissing('yt-dlp', () async {
        DebugLogger.log(_tag, await installOrUpdateYtdlp());
      }));
    }
    if (withFfmpeg && _ffmpegFetch != null) await _ffmpegFetch;
  }

  /// Serialises [_locateAll]: two lookups racing would let one that read
  /// the disk before an install landed overwrite the other's newer answer.
  Future<void> _locating = Future.value();

  Future<void> _locateAll() {
    final next = _locating
        .then((_) {}, onError: (_) {})
        .then((_) => _locateNow());
    _locating = next;
    return next;
  }

  Future<void> _locateNow() async {
    final managed = await managedDir();
    _ytdlp = await _locate('yt-dlp', managed);
    _ffmpeg = await _locate('ffmpeg', managed);
    _jsRuntime = await _locateJsRuntime(managed);
    _resolved = true;
    DebugLogger.log(_tag,
        'resolved yt-dlp=$_ytdlp ffmpeg=$_ffmpeg js=$_jsRuntime');
  }

  /// Runs a first-start install of [what], logging rather than throwing.
  ///
  /// Windows only. Linux and macOS have a package manager and standard
  /// install paths to find a user's own copy in; Windows has neither, so
  /// rather than leave a new user to install two command-line tools before
  /// the first download, the app gets them itself — from the same places,
  /// into the same directory, as the Settings install of yt-dlp.
  ///
  /// Once per launch. A failure — no connection, say — is logged and
  /// tried again on the next launch; every network step has a timeout,
  /// so a stalled connection fails rather than holding up the callers
  /// waiting in [resolve].
  Future<void> _fetchMissing(
      String what, Future<void> Function() install) async {
    try {
      DebugLogger.log(_tag, '$what missing; installing');
      await install();
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
    }
  }

  /// Engines yt-dlp can drive, best-supported first.
  static const _jsRuntimes = ['deno', 'node', 'bun'];

  /// Finds a JavaScript engine and returns it as yt-dlp spells it,
  /// `name:path`. Null is a normal answer — everything still works,
  /// just without a stream URL worth offering.
  Future<String?> _locateJsRuntime(Directory managed) async {
    for (final name in _jsRuntimes) {
      final exe = Platform.isWindows ? '$name.exe' : name;
      final found = await _locate(name, managed) ??
          (name == 'node' ? await _nodeFromVersionManager(exe) : null);
      if (found != null) {
        DebugLogger.log(_tag, 'javascript runtime: $name at $found');
        return '$name:$found';
      }
    }
    DebugLogger.log(_tag,
        'no javascript runtime; stream URLs will be throttled');
    return null;
  }

  /// nvm, fnm and friends keep node under a per-version directory that
  /// only a shell profile puts on `PATH` — which a windowed app never
  /// reads. Newest version wins.
  Future<String?> _nodeFromVersionManager(String exe) async {
    final home = Platform.environment['HOME'];
    if (home == null) return null;
    final roots = [
      p.join(home, '.nvm', 'versions', 'node'),
      p.join(home, '.local', 'share', 'fnm', 'node-versions'),
      p.join(home, '.volta', 'tools', 'image', 'node'),
    ];
    for (final root in roots) {
      final dir = Directory(root);
      if (!await dir.exists()) continue;
      final versions = (await dir.list().toList())
          .whereType<Directory>()
          .map((d) => d.path)
          .toList()
        ..sort();
      for (final version in versions.reversed) {
        // fnm nests one deeper, under `installation`.
        for (final candidate in [
          p.join(version, 'bin', exe),
          p.join(version, 'installation', 'bin', exe),
        ]) {
          if (await File(candidate).exists()) return candidate;
        }
      }
    }
    return null;
  }

  Future<String?> _locate(String name, Directory managed) async {
    final exe = Platform.isWindows ? '$name.exe' : name;
    final managedPath = p.join(managed.path, exe);
    if (await File(managedPath).exists()) return managedPath;
    // A copy shipped beside the app executable — the Linux AppImage and
    // .deb bundle ffmpeg there. It beats PATH because it is the one the
    // package was tested with, and it is there on a machine with none.
    final bundledPath =
        p.join(File(Platform.resolvedExecutable).parent.path, exe);
    if (await File(bundledPath).exists()) return bundledPath;
    return await _onPath(exe) ?? await _wellKnown(exe);
  }

  /// Where package managers put binaries, checked when `PATH` comes up
  /// empty. A GUI app launched from Finder or a desktop launcher inherits
  /// none of the shell profile that puts these on `PATH`, so `which` finds
  /// nothing even though the tool is installed and the same build started
  /// from a terminal resolves it. Without this, ffmpeg reads as missing and
  /// downloads fall back to a pre-merged stream YouTube often no longer
  /// serves at all - which surfaces as "Requested format is not available",
  /// not as anything pointing at ffmpeg.
  static List<String> get _wellKnownDirs {
    if (Platform.isMacOS) {
      // Apple silicon Homebrew, Intel Homebrew, then MacPorts.
      return const ['/opt/homebrew/bin', '/usr/local/bin', '/opt/local/bin'];
    }
    if (Platform.isLinux) {
      return const ['/usr/local/bin', '/usr/bin', '/bin', '/snap/bin'];
    }
    return const [];
  }

  Future<String?> _wellKnown(String exe) async {
    for (final dir in _wellKnownDirs) {
      final candidate = p.join(dir, exe);
      if (await File(candidate).exists()) {
        DebugLogger.log(_tag, 'found $exe off PATH at $candidate');
        return candidate;
      }
    }
    return null;
  }

  /// Asks the shell where [exe] lives. `which` exits non-zero when the
  /// name is unknown, which is the "not installed" answer.
  Future<String?> _onPath(String exe) async {
    try {
      final result = await Process.run(
        Platform.isWindows ? 'where' : 'which',
        [exe],
      );
      if (result.exitCode != 0) return null;
      final first = (result.stdout as String)
          .split(RegExp(r'[\r\n]+'))
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => '');
      return first.isEmpty ? null : first;
    } catch (e) {
      DebugLogger.log(_tag, 'PATH lookup for $exe failed: $e');
      return null;
    }
  }

  /// Downloads the current yt-dlp release into the managed directory,
  /// replacing any copy already there. Returns a short status line.
  ///
  /// yt-dlp is the piece kept current: it goes stale weekly as YouTube
  /// changes. ffmpeg is stable, so it ships inside the Linux packages,
  /// comes from the system on macOS, and is fetched once on Windows
  /// ([_installFfmpegWindows]) and never updated.
  ///
  /// One install at a time: the first-start fetch, the startup update and
  /// the Settings button can all ask at once, and are queued.
  Future<String> installOrUpdateYtdlp() {
    final run = _ytdlpInstalls
        .then((_) {}, onError: (_) {})
        .then((_) => _installYtdlpNow());
    _ytdlpInstalls = run;
    return run;
  }

  Future<void> _ytdlpInstalls = Future.value();

  Future<String> _installYtdlpNow() async {
    if (!supported) return 'Not a desktop platform.';
    final asset = _releaseAsset();
    if (asset == null) {
      return 'No yt-dlp release build for this platform.';
    }
    final managed = await managedDir();
    await managed.create(recursive: true);
    await sweepLeftovers(managed);
    final target = File(p.join(managed.path, Platform.isWindows ? 'yt-dlp.exe' : 'yt-dlp'));

    final url = Uri.parse(
        'https://github.com/yt-dlp/yt-dlp/releases/latest/download/$asset');
    DebugLogger.log(_tag, 'downloading $url');
    // Write to a sibling first so a failed download can't leave a
    // truncated binary where the next resolve() would find and run it.
    // Named for this process, so a second copy of the app installing at
    // the same moment writes a file of its own.
    final staging = File('${target.path}.$pid.new');
    try {
      await download(url, staging);
      if (!Platform.isWindows) {
        await Process.run('chmod', ['+x', staging.path]);
      }
      await replaceFile(staging, target.path);
    } finally {
      try {
        if (await staging.exists()) await staging.delete();
      } catch (_) {}
      // Whatever happened, what is on disk now is what counts. Not
      // resolve(): this runs inside the first-start fetch, which
      // resolve() would wait on — for ever.
      await _locateAll();
    }
    final version = await _version(target.path);
    return version == null
        ? 'Installed yt-dlp.'
        : 'Installed yt-dlp $version.';
  }

  /// yt-dlp's own Windows ffmpeg builds — the ones its documentation
  /// recommends, carrying its patches. The shared build: small exes over
  /// one set of DLLs, an 86 MB download where the static one is twice that
  /// for ffmpeg and ffprobe each linking everything in.
  static const _ffmpegRelease =
      'https://github.com/yt-dlp/FFmpeg-Builds/releases/latest/download';
  static const _ffmpegAsset = 'ffmpeg-master-latest-win64-gpl-shared.zip';

  /// Downloads ffmpeg and ffprobe, with the DLLs they load, into the
  /// managed directory beside yt-dlp, where [_locate] looks first and
  /// where yt-dlp finds ffprobe next to the ffmpeg it is pointed at.
  ///
  /// Checked against the release's published SHA-256 before anything is
  /// unpacked. The `latest` release is rebuilt daily, so a download that
  /// straddles a rebuild fails the check; the next launch tries again.
  Future<void> _installFfmpegWindows() async {
    final managed = await managedDir();
    await managed.create(recursive: true);
    await sweepLeftovers(managed);
    // Named for this process, like the yt-dlp staging file.
    final staging = Directory(p.join(managed.path, '$_ffmpegStaging$pid'));
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create();
    try {
      final sums = await http
          .get(Uri.parse('$_ffmpegRelease/checksums.sha256'))
          .timeout(_connectTimeout);
      if (sums.statusCode != 200) {
        throw Exception('ffmpeg checksums: HTTP ${sums.statusCode}');
      }
      final expected = checksumFor(sums.body, _ffmpegAsset);
      if (expected == null) {
        throw Exception('No published checksum for $_ffmpegAsset');
      }

      final zip = File(p.join(staging.path, _ffmpegAsset));
      final url = Uri.parse('$_ffmpegRelease/$_ffmpegAsset');
      DebugLogger.log(_tag, 'downloading $url');
      final actual = await download(url, zip);
      if (actual != expected) {
        throw Exception('$_ffmpegAsset does not match its published '
            'checksum (got $actual, expected $expected)');
      }

      // Windows' own bsdtar reads zips; dart:io has no unzip, and the
      // archive is too big to inflate in memory. Run inside the staging
      // directory with a bare file name: bsdtar reads its arguments in
      // the ANSI code page, which mangles a profile path in, say, Chinese
      // on an English system, while the working directory is passed as
      // Unicode.
      final tar = p.join(
          Platform.environment['SystemRoot'] ?? r'C:\Windows',
          'System32',
          'tar.exe');
      final unpacked = await Process.run(tar, ['-xf', _ffmpegAsset],
          workingDirectory: staging.path);
      if (unpacked.exitCode != 0) {
        throw Exception('Unpacking ffmpeg failed: ${unpacked.stderr}');
      }

      final bin = Directory(p.join(
          staging.path, p.basenameWithoutExtension(_ffmpegAsset), 'bin'));
      final ffmpeg = File(p.join(bin.path, 'ffmpeg.exe'));
      if (!await ffmpeg.exists()) {
        throw Exception('No bin/ffmpeg.exe in $_ffmpegAsset');
      }
      final companions = await bin
          .list()
          .where((e) => e is File)
          .cast<File>()
          .where((f) {
        final name = p.basename(f.path).toLowerCase();
        return name.endsWith('.dll') || name == 'ffprobe.exe';
      }).toList();
      // ffmpeg.exe last: it is what _locate looks for, so it must not
      // appear before the DLLs it cannot start without.
      for (final file in companions) {
        await replaceFile(file, p.join(managed.path, p.basename(file.path)));
      }
      await replaceFile(ffmpeg, p.join(managed.path, 'ffmpeg.exe'));
    } finally {
      try {
        await staging.delete(recursive: true);
      } catch (_) {}
      await _locateAll();
    }
    DebugLogger.log(_tag, 'installed ffmpeg at $_ffmpeg');
  }

  /// The SHA-256 a `sha256sum`-style [listing] gives for [asset], in
  /// lower case, or null when it lists none.
  @visibleForTesting
  static String? checksumFor(String listing, String asset) {
    for (final line in const LineSplitter().convert(listing)) {
      final fields = line.trim().split(RegExp(r'\s+'));
      if (fields.length != 2) continue;
      // `*name` is sha256sum's mark for a file hashed in binary mode.
      final name =
          fields[1].startsWith('*') ? fields[1].substring(1) : fields[1];
      if (name == asset) return fields[0].toLowerCase();
    }
    return null;
  }

  static const _ffmpegStaging = 'ffmpeg-download-';

  /// How long to wait for a server to answer at all.
  static const _connectTimeout = Duration(seconds: 30);

  /// How long a download may go without receiving a byte. Not a limit
  /// on the whole download, which on a slow line can rightly take long.
  static const _idleTimeout = Duration(seconds: 60);

  /// Streams [url] into [to] and returns the SHA-256 of what was written.
  ///
  /// Fails with a `TimeoutException` when the server does not answer, or
  /// the connection goes quiet partway — a dropped Wi-Fi or a captive
  /// portal would otherwise leave it waiting for ever.
  ///
  /// The timeouts are parameters for the tests' sake only.
  @visibleForTesting
  static Future<String> download(
    Uri url,
    File to, {
    Duration connectTimeout = _connectTimeout,
    Duration idleTimeout = _idleTimeout,
  }) async {
    final client = http.Client();
    try {
      final response =
          await client.send(http.Request('GET', url)).timeout(connectTimeout);
      if (response.statusCode != 200) {
        throw Exception('Download failed: HTTP ${response.statusCode}');
      }
      final digest = _DigestSink();
      final hasher = sha256.startChunkedConversion(digest);
      final file = await to.open(mode: FileMode.write);
      try {
        await for (final chunk in response.stream.timeout(idleTimeout)) {
          hasher.add(chunk);
          await file.writeFrom(chunk);
        }
      } finally {
        await file.close();
      }
      hasher.close();
      return digest.value.toString();
    } finally {
      client.close();
    }
  }

  /// Moves [from] to [to], replacing whatever is there.
  ///
  /// Windows will not overwrite or delete an .exe that is running —
  /// and yt-dlp runs for as long as any download does — but it will
  /// rename one. So the old copy is moved aside, the new one moved in,
  /// and only then the old one deleted; if the new one cannot be moved
  /// in (a virus scanner still holding the freshly written file, often),
  /// the old one goes back, so a failed update never leaves no copy at
  /// all. An old copy still running is left for [sweepLeftovers]. Other
  /// platforms rename over it, which is atomic there.
  ///
  /// [retryDelay] is a parameter for the tests' sake only.
  @visibleForTesting
  static Future<void> replaceFile(
    File from,
    String to, {
    Duration retryDelay = const Duration(milliseconds: 400),
  }) async {
    final existing = File(to);
    if (!Platform.isWindows || !await existing.exists()) {
      await _renameWithRetry(from, to, retryDelay);
      return;
    }
    final aside = '$to.${DateTime.now().microsecondsSinceEpoch}.old';
    await existing.rename(aside);
    try {
      await _renameWithRetry(from, to, retryDelay);
    } catch (_) {
      await File(aside).rename(to);
      rethrow;
    }
    try {
      await File(aside).delete();
    } catch (_) {}
  }

  /// A file just written on Windows is often held for a moment by a virus
  /// scanner, which fails a rename with a sharing violation. A few short
  /// retries ride that out.
  static Future<void> _renameWithRetry(
      File from, String to, Duration delay) async {
    for (var attempt = 1;; attempt++) {
      try {
        await from.rename(to);
        return;
      } on FileSystemException {
        if (!Platform.isWindows || attempt == 5) rethrow;
        await Future<void>.delayed(delay * attempt);
      }
    }
  }

  /// Clears what interrupted installs left behind: copies [replaceFile]
  /// moved aside while they were running (one still running is left for
  /// next time), and staging files and folders from a run that crashed or
  /// was closed mid-download. Staging is only touched once it is an hour
  /// old, so another copy of the app installing right now is left alone.
  @visibleForTesting
  static Future<void> sweepLeftovers(Directory managed) async {
    final stale = DateTime.now().subtract(const Duration(hours: 1));
    await for (final entry in managed.list()) {
      final name = p.basename(entry.path);
      try {
        if (entry is File && name.endsWith('.old')) {
          await entry.delete();
        } else if ((name.endsWith('.new') ||
                name.startsWith(_ffmpegStaging)) &&
            (await entry.stat()).modified.isBefore(stale)) {
          await entry.delete(recursive: true);
        }
      } catch (_) {}
    }
  }

  Future<String?> _version(String bin) async {
    try {
      final result = await Process.run(bin, ['--version']);
      if (result.exitCode != 0) return null;
      return (result.stdout as String).trim();
    } catch (_) {
      return null;
    }
  }

  /// Current yt-dlp version string, or null when none is resolvable.
  Future<String?> ytdlpVersion() async {
    await resolve();
    final bin = _ytdlp;
    return bin == null ? null : _version(bin);
  }

  static String? _releaseAsset() {
    if (Platform.isWindows) return 'yt-dlp.exe';
    if (Platform.isMacOS) return 'yt-dlp_macos';
    if (Platform.isLinux) return 'yt-dlp_linux';
    return null;
  }
}

/// Holds the one [Digest] a chunked hash conversion emits on close.
class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
