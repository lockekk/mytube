import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import 'desktop_tools.dart';
import 'growing_picture.dart';
import 'merged_progress.dart';
import 'playlist_probe.dart';
import 'resolution_probe.dart';
import 'stream_probe.dart';
import 'ytdlp_backend.dart';

/// Desktop yt-dlp: spawns the real binary as a child process and reads its
/// `--newline` output.
///
/// The output parsing, cancel sweep and upgrade-hint heuristics follow the
/// approach proven in the ScoreCut desktop downloader.
class YtdlpProcessBackend implements YtdlpBackend {
  static const _tag = 'YtdlpProcess';

  /// Delimiter-prefixed marker so the metadata `--print` line can be told
  /// apart from the filepath `--print` line and from ordinary progress
  /// output, without depending on field order.
  static const _metaPrefix = 'MYTUBE_META:';

  static final _destinationRe = RegExp(r'^\[download\]\s+Destination:\s+(.+)$');
  static final _mergerRe = RegExp(r'^\[Merger\]\s+Merging formats into\s+"(.+)"$');
  static final _alreadyRe =
      RegExp(r'^\[download\]\s+(.+)\s+has already been downloaded');
  static final _percentRe = RegExp(r'^\[download\]\s+(\d+(?:\.\d+)?)%');

  /// POSIX root, a Windows drive letter, or a UNC share.
  static final _absolutePathRe = RegExp(r'^(/|[A-Za-z]:[\\/]|\\\\)');

  @override
  Future<bool> isAvailable() async {
    await DesktopTools.instance.resolve();
    return DesktopTools.instance.ytdlpPath != null;
  }

  @override
  Future<String?> unavailableReason() async {
    if (await isAvailable()) return null;
    return L10n.current.ytdlpNotFound;
  }

  @override
  Future<String?> installedVersion() => DesktopTools.instance.ytdlpVersion();

  @override
  Future<String> update() => DesktopTools.instance.installOrUpdateYtdlp();

  @override
  YtdlpDownload start({
    required String url,
    required String directory,
    required PlaybackMode mode,
    required DownloadQuality quality,
    bool preferH264 = false,
    String? format,
    void Function(YtdlpProgress)? onProgress,
  }) {
    final completer = Completer<YtdlpResult>();
    Process? process;
    var cancelled = false;

    Future<void> run() async {
      final tools = DesktopTools.instance;
      // A download merges with ffmpeg, so it waits for one still being
      // fetched rather than settle for the pre-merged stream.
      await tools.resolve(withFfmpeg: true);
      final bin = tools.ytdlpPath;
      if (bin == null) {
        throw const YtdlpException('yt-dlp not found on this system');
      }
      await Directory(directory).create(recursive: true);

      final args = _buildArgs(
        url: url,
        directory: directory,
        mode: mode,
        quality: quality,
        preferH264: preferH264,
        format: format,
        ffmpeg: tools.ffmpegPath,
      );
      // Whether this run fetches one file or two is decided by the same
      // things that built the args above, so the fold is set up here.
      final merged = MergedProgress(
        passes: mode == PlaybackMode.audio || tools.ffmpegPath == null ? 1 : 2,
      );
      final picture = PictureWatch();

      final argv = [...tools.jsRuntimeArgs, ...args];
      DebugLogger.log(_tag, 'start: $bin ${argv.join(' ')}');
      final proc = await Process.start(bin, argv);
      process = proc;
      // Cancel may have landed while the process was still starting; the
      // kill below would otherwise be lost and the download run on.
      if (cancelled) {
        proc.kill();
      }

      // Final-path candidates, weakest to strongest. The
      // `--print after_move:filepath` line (a bare absolute path) is
      // authoritative; the rest are fallbacks in case a yt-dlp version
      // changes what it prints.
      String? printedPath;
      String? mergerPath;
      String? destinationPath;
      String? alreadyPath;
      String? metaLine;
      final stderrTail = <String>[];

      // Every file yt-dlp announced it was writing. Cancelling kills the
      // process outright, so nothing gets the chance to clean these up.
      final written = <String>{};

      final stdoutDone = proc.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((line) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) return;
        if (trimmed.startsWith(_metaPrefix)) {
          metaLine = trimmed.substring(_metaPrefix.length);
          return;
        }
        final pm = _percentRe.firstMatch(trimmed);
        if (pm != null) {
          final pct = double.tryParse(pm.group(1)!);
          final fraction = pct == null ? null : pct / 100;
          picture.progress(fraction);
          onProgress?.call(YtdlpProgress(
            fraction: merged.add(fraction),
            line: trimmed,
            picture: picture.current,
          ));
          return;
        }
        final dm = _destinationRe.firstMatch(trimmed);
        if (dm != null) {
          picture.line(trimmed);
          destinationPath = dm.group(1)!.trim();
          written.add(destinationPath!);
          return;
        }
        final mm = _mergerRe.firstMatch(trimmed);
        if (mm != null) {
          mergerPath = mm.group(1)!.trim();
          written.add(mergerPath!);
          onProgress?.call(const YtdlpProgress(line: 'Merging streams…'));
          return;
        }
        final am = _alreadyRe.firstMatch(trimmed);
        if (am != null) {
          alreadyPath = am.group(1)!.trim();
          return;
        }
        if (_absolutePathRe.hasMatch(trimmed)) {
          // The after_move:filepath print, a bare absolute path. Matching
          // on that shape rather than "no leading bracket" keeps yt-dlp's
          // unbracketed chatter — "Deleting original file /… (pass -k to
          // keep)" — from being taken for the result.
          printedPath = trimmed;
        }
      }).asFuture<void>();

      final stderrDone = proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((line) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) return;
        stderrTail.add(trimmed);
        if (stderrTail.length > 10) stderrTail.removeAt(0);
      }).asFuture<void>();

      final code = await proc.exitCode;
      // Exiting and having its output decoded are separate events, and
      // everything below reads what those lines set. Both pipes are
      // closed by the exit that got us here, so this only waits for
      // lines already in flight.
      try {
        await stdoutDone;
        await stderrDone;
      } catch (_) {
        // A broken pipe during teardown says nothing the exit code does
        // not already say.
      }

      if (cancelled) {
        await _sweepPartials(written, {
          if (mergerPath != null) mergerPath!,
          if (printedPath != null) printedPath!,
          // With no `[Merger]` line yt-dlp fetched a single file, so the
          // path it announced is the media itself, not an intermediate a
          // merge would have consumed.
          if (mergerPath == null && destinationPath != null) destinationPath!,
        });
        throw const YtdlpCancelled();
      }

      final path = printedPath ?? mergerPath ?? alreadyPath ?? destinationPath;
      if (code == 0 && path != null && await File(path).exists()) {
        final size = await File(path).length();
        final result = _buildResult(path, metaLine, size);
        DebugLogger.log(_tag, 'done: $path (${result.videoId})');
        return completer.complete(result);
      }

      final detail = stderrTail.isEmpty
          ? 'yt-dlp exited with code $code'
          : stderrTail.join('\n');
      throw YtdlpException(detail,
          upgradeSuggested: _looksUpgradeFixable(stderrTail));
    }

    // Errors thrown anywhere in run() land on the completer, so callers
    // only ever have to await `done`.
    unawaited(run().catchError((Object e, StackTrace s) {
      if (!completer.isCompleted) completer.completeError(e, s);
    }));

    return YtdlpDownload(
      done: completer.future,
      cancel: () async {
        cancelled = true;
        process?.kill();
      },
    );
  }

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async {
    final tools = DesktopTools.instance;
    await tools.resolve();
    final bin = tools.ytdlpPath;
    if (bin == null) {
      throw const YtdlpException('yt-dlp not found on this system');
    }

    final args = [
      ...tools.jsRuntimeArgs,
      ...StreamProbe.args(url: url, mode: mode),
    ];
    DebugLogger.log(_tag, 'resolveStream: ${mode.name} $url');

    // Process.run, not start: this prints two short lines at the end and
    // has no progress to stream.
    final proc = await Process.run(bin, args,
        stdoutEncoding: utf8, stderrEncoding: utf8);
    final source = StreamProbe.parse(proc.stdout as String? ?? '');
    if (source != null) return source;

    final stderr = (proc.stderr as String? ?? '').trim();
    final tail = stderr.isEmpty
        ? <String>[]
        : stderr.split('\n').map((l) => l.trim()).toList();
    throw YtdlpException(
      tail.isEmpty ? 'Nothing to stream for that link.' : tail.last,
      upgradeSuggested: _looksUpgradeFixable(tail),
    );
  }

  @override
  Future<Map<Resolution, String>> resolutions(String url) async {
    final tools = DesktopTools.instance;
    await tools.resolve();
    final bin = tools.ytdlpPath;
    if (bin == null) {
      throw const YtdlpException('yt-dlp not found on this system');
    }
    final proc = await Process.run(
        bin, [...tools.jsRuntimeArgs, ...ResolutionProbe.args(url)],
        stdoutEncoding: utf8, stderrEncoding: utf8);
    // A computer decodes whatever YouTube serves, in software if need be.
    final formats = ResolutionProbe.parse(proc.stdout as String? ?? '');
    if (formats != null) return ResolutionProbe.best(formats);
    final stderr = (proc.stderr as String? ?? '').trim();
    throw YtdlpException(stderr.isEmpty
        ? 'Could not read the qualities on offer.'
        : stderr.split('\n').last.trim());
  }

  @override
  Future<PlaylistInfo> expand(String url) async {
    final tools = DesktopTools.instance;
    await tools.resolve();
    final bin = tools.ytdlpPath;
    if (bin == null) {
      throw const YtdlpException('yt-dlp not found on this system');
    }

    const limit = YtdlpBackend.maxPlaylistEntries;
    final args = [
      ...tools.jsRuntimeArgs,
      ...PlaylistProbe.args(url: url, limit: limit),
    ];
    DebugLogger.log(_tag, 'expand: $bin ${args.join(' ')}');

    // Not Process.start: a flat listing is a few hundred short lines and
    // arrives as a burst at the end, so there is no progress to stream
    // and nothing to gain from parsing it incrementally.
    final proc = await Process.run(bin, args, stdoutEncoding: utf8,
        stderrEncoding: utf8);
    final info = PlaylistProbe.parse(
      proc.stdout as String? ?? '',
      fallbackTitle: url,
      limit: limit,
    );

    // `--ignore-errors` makes a non-zero exit routine: a playlist with
    // one private video in it still listed the other forty. The exit code
    // only decides anything when nothing came back at all.
    if (info.isEmpty) {
      final stderr = (proc.stderr as String? ?? '').trim();
      final tail = stderr.isEmpty
          ? <String>[]
          : stderr.split('\n').map((l) => l.trim()).toList();
      throw YtdlpException(
        tail.isEmpty ? 'Nothing in that playlist.' : tail.last,
        upgradeSuggested: _looksUpgradeFixable(tail),
      );
    }

    DebugLogger.log(_tag,
        'expand: ${info.entries.length} entries, truncated=${info.truncated}');
    return info;
  }

  static List<String> _buildArgs({
    required String url,
    required String directory,
    required PlaybackMode mode,
    required DownloadQuality quality,
    required bool preferH264,
    required String? format,
    required String? ffmpeg,
  }) {
    final sep = Platform.pathSeparator;
    return <String>[
      '--newline',
      '--no-playlist',
      '--no-simulate',
      // `--print` implies both --simulate and --quiet. The line above
      // cancels the first; without this one cancelling the second,
      // yt-dlp prints no Destination/Merger line and the cancel sweep
      // has nothing to sweep.
      '--no-quiet',
      '--no-warnings',
      '--print', 'after_move:filepath',
      '--print',
      // Title last, and everything before it positional. A tab is the
      // separator and a video title is the one field that can plausibly
      // contain one, so anything after it would be shifted by a title
      // that did. Must match the Kotlin side's template exactly.
      'before_dl:$_metaPrefix%(id)s\t%(duration)s\t%(webpage_url)s\t%(title)s',
      '-o', '$directory$sep%(title).200B [%(id)s].%(ext)s',
      ..._formatArgs(mode, quality, ffmpeg,
          preferH264: preferH264, format: format),
      '--',
      url.trim(),
    ];
  }

  /// Stream selection. Audio mode asks for audio only — that is the point
  /// of the mode, and it is typically a tenth of the bytes.
  static List<String> _formatArgs(
    PlaybackMode mode,
    DownloadQuality quality,
    String? ffmpeg, {
    required bool preferH264,
    String? format,
  }) {
    if (mode == PlaybackMode.audio) {
      return <String>[
        if (ffmpeg != null) ...['--ffmpeg-location', ffmpeg],
        '-f', 'bestaudio/best',
        // Re-encoding costs quality and time; m4a is already what YouTube
        // serves for its best audio and every target platform plays it.
        '-S', quality.sortSpec(mode, preferH264: preferH264),
      ];
    }
    if (ffmpeg == null) {
      // Without ffmpeg to mux separate streams, the best pre-merged file
      // is the ceiling — well below the true best on most YouTube videos.
      // A size asked for by name is still asked for, and fails honestly.
      return <String>['-f', format ?? 'b'];
    }
    return <String>[
      '--ffmpeg-location', ffmpeg,
      '-f', format ?? 'bestvideo+bestaudio/best',
      '-S', quality.sortSpec(mode, preferH264: preferH264),
      '--merge-output-format', 'mp4',
    ];
  }


  /// Removes what a killed download left behind: the `.part` it was
  /// mid-write on, the `.temp.` file an interrupted merge was building,
  /// and the per-stream files a successful run would have consumed.
  ///
  /// Everything in [spare] is left alone — a complete file is not this
  /// function's to throw away.
  static Future<void> _sweepPartials(
    Set<String> written,
    Set<String> spare,
  ) async {
    for (final path in written) {
      await _deleteQuietly('$path.part');
      await _deleteQuietly(
          '${p.withoutExtension(path)}.temp${p.extension(path)}');
      if (!spare.contains(path)) await _deleteQuietly(path);
    }
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (e) {
      DebugLogger.log(_tag, 'could not remove $path: $e');
    }
  }

  /// Failure signatures that updating yt-dlp typically resolves. Kept
  /// narrow so an ordinary private/unavailable video is not mislabeled.
  static bool _looksUpgradeFixable(List<String> stderrTail) {
    const needles = [
      'no such option',
      'ambiguous option',
      'unable to extract',
      'requested format is not available',
      'sign in to confirm',
      'not a bot',
      'nsig',
      'signature extraction failed',
      'http error 403',
    ];
    final blob = stderrTail.join('\n').toLowerCase();
    return needles.any(blob.contains);
  }

  /// Parses the tab-delimited `--print` line
  /// (`id\tduration\twebpage_url\ttitle`). yt-dlp renders absent fields as
  /// the literal "NA", which maps to null.
  ///
  /// The title is whatever remains after the third tab, however many
  /// tabs it holds — see the template for why.
  static YtdlpResult _buildResult(String filePath, String? metaLine, int size) {
    final parts = metaLine?.split('\t') ?? const <String>[];
    String? field(int i) {
      if (i >= parts.length) return null;
      final v = parts[i].trim();
      return (v.isEmpty || v == 'NA') ? null : v;
    }

    final title = parts.length > 3 ? parts.sublist(3).join('\t').trim() : null;
    return YtdlpResult(
      filePath: filePath,
      videoId: field(0),
      durationSeconds: int.tryParse(field(1) ?? ''),
      webpageUrl: field(2),
      title: (title == null || title.isEmpty || title == 'NA')
          ? p.basenameWithoutExtension(filePath)
          : title,
      fileSizeBytes: size,
    );
  }
}
