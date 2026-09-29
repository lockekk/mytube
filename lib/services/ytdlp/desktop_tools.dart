import 'dart:io';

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
  Future<Directory> managedDir() async {
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'tools'));
  }

  Future<void> resolve({bool force = false}) async {
    if (_resolved && !force) return;
    if (!supported) {
      _resolved = true;
      return;
    }
    final managed = await managedDir();
    _ytdlp = await _locate('yt-dlp', managed);
    _ffmpeg = await _locate('ffmpeg', managed);
    _jsRuntime = await _locateJsRuntime(managed);
    _resolved = true;
    DebugLogger.log(_tag,
        'resolved yt-dlp=$_ytdlp ffmpeg=$_ffmpeg js=$_jsRuntime');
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
  /// Only yt-dlp is managed: it is the piece that goes stale weekly as
  /// YouTube changes. ffmpeg is stable, so it ships inside the Linux
  /// packages and comes from the system elsewhere, rather than through a
  /// 70 MB binary downloader.
  Future<String> installOrUpdateYtdlp() async {
    if (!supported) return 'Not a desktop platform.';
    final asset = _releaseAsset();
    if (asset == null) {
      return 'No yt-dlp release build for this platform.';
    }
    final managed = await managedDir();
    await managed.create(recursive: true);
    final target = File(p.join(managed.path, Platform.isWindows ? 'yt-dlp.exe' : 'yt-dlp'));

    final url =
        'https://github.com/yt-dlp/yt-dlp/releases/latest/download/$asset';
    DebugLogger.log(_tag, 'downloading $url');
    final response = await http.get(Uri.parse(url));
    if (response.statusCode != 200) {
      throw Exception('Download failed: HTTP ${response.statusCode}');
    }
    // Write to a sibling first so a failed download can't leave a
    // truncated binary where the next resolve() would find and run it.
    final staging = File('${target.path}.new');
    await staging.writeAsBytes(response.bodyBytes);
    if (!Platform.isWindows) {
      await Process.run('chmod', ['+x', staging.path]);
    }
    await staging.rename(target.path);

    await resolve(force: true);
    final version = await _version(target.path);
    return version == null
        ? 'Installed yt-dlp.'
        : 'Installed yt-dlp $version.';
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
