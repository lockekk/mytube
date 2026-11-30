import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../core/debug_logger.dart';
import 'douyin_media.dart';
import 'douyin_url.dart';

/// Opens a Douyin video page in a browser nobody sees and reads the
/// video's encodings from it.
///
/// This is how douyin-dl-user-js gets its downloads, moved out of the
/// user's browser and into the app. Douyin's API answers only requests
/// its own security script has signed, and yt-dlp is refused without
/// fresh cookies, so rather than imitate either the app lets the page
/// do the work: it loads, signs its own request for the video's
/// details, and the answer holds every encoding with addresses that
/// need no cookie to fetch.
///
/// Two places to read it from, as the userscript has: the details
/// response itself, caught as it arrives, and the player it is handed
/// to. The response is the sturdier, since the player may never be
/// built, or be built for some other video in a feed.
///
/// Android reads a different page. Douyin answers an Android WebView
/// on the desktop site with a CAPTCHA and empty details, so there it
/// opens the phone share page as the phone it is, whose scripts put the
/// video in `window._ROUTER_DATA` — one address to build every size
/// from, rather than the desktop list (as yinerx/douyin-downloader
/// does). The page also tries to jump into the Douyin app; that is
/// refused, or the page is lost to an error screen.
///
/// No login. A fresh browser profile is enough.
class DouyinPage {
  DouyinPage._();

  static const _tag = 'Douyin';

  /// How long one load of the page is given before it is loaded again.
  ///
  /// The security script needs a moment to start, and the page's first
  /// requests go out before it has: they come back "Sign Invalid", the
  /// page retries a few times and then may give up and show its feed.
  /// A second load starts with that script's cookies already set.
  static const _perLoad = Duration(seconds: 15);
  static const _loads = 3;

  /// One page at a time: each is a whole browser engine.
  static Future<void> _last = Future.value();

  /// Reads video [id]'s encodings. Throws [DouyinPageException] when the
  /// page never produced them.
  static Future<DouyinMedia> read(String id) {
    final run = _last.then((_) => _read(id));
    _last = run.then((_) {}, onError: (_) {});
    return run;
  }

  static Future<DouyinMedia> _read(String id) async {
    final clock = Stopwatch()..start();
    final page = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(_pageOf(id))),
      initialSettings: InAppWebViewSettings(
        // Elsewhere the desktop site, whose details list every encoding.
        // Android keeps its own browser's name and the phone site.
        userAgent: _phonePage ? null : _desktopUserAgent,
        preferredContentMode: _phonePage
            ? UserPreferredContentMode.RECOMMENDED
            : UserPreferredContentMode.DESKTOP,
        // Nobody can see this page, so nobody should hear it either.
        mediaPlaybackRequiresUserGesture: true,
        javaScriptEnabled: true,
        useShouldOverrideUrlLoading: true,
      ),
      // Only web pages: "open in the app" links go nowhere here.
      shouldOverrideUrlLoading: (controller, action) async {
        final url = action.request.url;
        if (url == null || url.scheme == 'http' || url.scheme == 'https') {
          return NavigationActionPolicy.ALLOW;
        }
        DebugLogger.log(_tag, 'refused a ${url.scheme}: link');
        return NavigationActionPolicy.CANCEL;
      },
      initialUserScripts: UnmodifiableListView([
        UserScript(
          source: _catchScript(id),
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
      ]),
    );
    try {
      await page.run();
      final controller = page.webViewController;
      if (controller == null) {
        throw const DouyinPageException('The browser did not start.');
      }
      for (var load = 1; load <= _loads; load++) {
        if (load > 1) {
          DebugLogger.log(_tag, 'nothing yet at ${clock.elapsedMilliseconds} ms; loading again');
          await controller
              .loadUrl(urlRequest: URLRequest(url: WebUri(_pageOf(id))))
              .timeout(_call);
        }
        final deadline = DateTime.now().add(_perLoad);
        while (DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          final raw = await _eval(controller, _readScript(id));
          if (raw is! String || raw.isEmpty) continue;
          final json = jsonDecode(raw);
          if (json is! Map<String, dynamic>) continue;
          final media = DouyinMedia.fromJson(json);
          DebugLogger.log(
              _tag,
              'details from the ${json['from']} in ${clock.elapsedMilliseconds} ms: '
              '${media.variants.length} encodings, ${media.title}');
          if (media.variants.isEmpty) {
            throw const DouyinPageException(
                'This post has no video. Photo posts are not supported yet.');
          }
          return media;
        }
      }
      final seen = await _eval(controller, _diagnoseScript);
      final at = await controller.getUrl().timeout(_call, onTimeout: () => null);
      DebugLogger.log(_tag, 'no details after ${clock.elapsedMilliseconds} ms at $at: $seen');
      throw const DouyinPageException('Douyin did not give the video in time.');
    } finally {
      await page.dispose().timeout(_call, onTimeout: () {});
    }
  }

  /// How long one call into the page may take. A page whose own scripts
  /// keep the engine busy never answers at all, and without a limit one
  /// such page would hold up every Douyin link after it.
  static const _call = Duration(seconds: 5);

  /// [source]'s answer, or null when the page did not give one in time.
  static Future<dynamic> _eval(InAppWebViewController controller, String source) =>
      controller.evaluateJavascript(source: source).timeout(_call, onTimeout: () {
        DebugLogger.log(_tag, 'the page did not answer in ${_call.inSeconds} s');
        return null;
      });

  /// Whether this platform reads the phone share page. See the class.
  static bool get _phonePage => Platform.isAndroid;

  static String _pageOf(String id) =>
      _phonePage ? DouyinUrl.sharePageOf(id) : DouyinUrl.pageOf(id);

  /// Safari on a Mac: the engine WKWebView really is, so the page sees
  /// a pairing it already knows.
  static const _desktopUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 '
      '(KHTML, like Gecko) Version/18.0 Safari/605.1.15';

  /// Runs before any of the page's own scripts. Silences every video,
  /// and keeps the first good answer to the details request for [id]
  /// in `window.__mytube`, in the shape [DouyinMedia.fromJson] reads —
  /// douyin-dl-user-js's XhrInterceptor, for one endpoint.
  static String _catchScript(String id) => '''
(() => {
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    this.muted = true;
    this.volume = 0;
    return play.apply(this, arguments);
  };

  const want = "$id";
  const isDetail = (url) => String(url || "").includes("/aweme/v1/web/aweme/detail/");
  // Douyin's own field names, as the API and the share page both use
  // them, into the player's, which DouyinMedia.fromJson reads.
  const shape = (d) => {
    const v = d.video || {};
    const srcs = (a) => ((a && a.url_list) || []).map((src) => ({ src }));
    return {
      awemeId: String(d.aweme_id),
      desc: d.desc,
      authorInfo: { nickname: d.author && d.author.nickname },
      video: {
        duration: v.duration, width: v.width, height: v.height,
        playAddr: srcs(v.play_addr),
        playUri: v.play_addr && v.play_addr.uri,
        bitRateList: (v.bit_rate || []).map((b) => ({
          gearName: b.gear_name, isH265: b.is_h265, format: b.format,
          width: b.play_addr && b.play_addr.width,
          height: b.play_addr && b.play_addr.height,
          dataSize: b.play_addr && b.play_addr.data_size,
          playAddr: srcs(b.play_addr),
        })),
      },
    };
  };
  window.__mytubeShape = shape;

  const keep = (text) => {
    if (window.__mytube) return;
    let d;
    try { d = JSON.parse(text).aweme_detail; } catch (e) { return; }
    if (!d || String(d.aweme_id) !== want) return;
    window.__mytube = shape(d);
  };

  const open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    if (isDetail(url)) {
      this.addEventListener("load", () => {
        try {
          if (this.status === 200 && (this.responseType === "" || this.responseType === "text")) keep(this.responseText);
        } catch (e) {}
      });
    }
    return open.apply(this, arguments);
  };

  const fetch0 = window.fetch;
  if (fetch0) {
    window.fetch = function (input) {
      const p = fetch0.apply(this, arguments);
      const url = typeof input === "string" ? input : input && input.url;
      if (isDetail(url)) {
        p.then((r) => { if (r.ok) r.clone().text().then(keep, () => {}); }, () => {});
      }
      return p;
    };
  }
})();
''';

  /// The caught details if there are any; else the share page's, from
  /// `_ROUTER_DATA`, found by id wherever the page put them; else the
  /// player's, which is the lookup from douyin-dl-user-js's
  /// PlayerAdapter.ts: the new player keeps them in its plugins' config,
  /// the older xgplayer in its own. Only ever for [id]. Answers JSON, or
  /// null while there is none.
  static String _readScript(String id) => '''
(() => {
  if (window.__mytube) return JSON.stringify(Object.assign({ from: "response" }, window.__mytube));
  const router = window._ROUTER_DATA;
  if (router && window.__mytubeShape) {
    let item = null;
    const seen = new Set();
    const find = (o, depth) => {
      if (item || !o || typeof o !== "object" || depth > 12 || seen.has(o)) return;
      seen.add(o);
      if (String(o.aweme_id) === "$id" && o.video && o.video.play_addr) { item = o; return; }
      for (const k in o) find(o[k], depth + 1);
    };
    find(router, 0);
    if (item) return JSON.stringify(Object.assign({ from: "share page" }, window.__mytubeShape(item)));
  }
  const ok = (m) => m && String(m.awemeId) === "$id" && (m.video || Array.isArray(m.images));
  const p = window.player;
  if (!p) return null;
  let m = null;
  try {
    const pc = p._config && p._config._config && p._config._config.pluginsConfig;
    if (pc) {
      for (const k of ["WatchLaterPlugin", "DanmakuPlugin", "PlayClaritySettingPlugin", "Pip"]) {
        if (pc[k] && ok(pc[k].awemeInfo)) { m = pc[k].awemeInfo; break; }
      }
    }
    if (!m && p.config && ok(p.config.awemeInfo)) m = p.config.awemeInfo;
    if (!m && p.controls && p.controls.playerConfig && ok(p.controls.playerConfig.awemeInfo)) m = p.controls.playerConfig.awemeInfo;
  } catch (e) { return null; }
  if (!m) return null;
  const v = m.video || {};
  const srcs = (list) => (list || []).map((a) => ({ src: a && a.src }));
  return JSON.stringify({
    from: "player",
    awemeId: String(m.awemeId),
    desc: m.desc,
    authorInfo: { nickname: m.authorInfo && m.authorInfo.nickname },
    video: {
      duration: v.duration, width: v.width, height: v.height,
      playApi: v.playApi, playAddr: srcs(v.playAddr),
      bitRateList: (v.bitRateList || []).map((b) => ({
        gearName: b.gearName, width: b.width, height: b.height, isH265: b.isH265,
        format: b.format, dataSize: b.dataSize, playApi: b.playApi, playAddr: srcs(b.playAddr),
      })),
    },
  });
})()
''';

  /// What the page holds instead, for the log when nothing was read.
  static const _diagnoseScript = '''
(() => JSON.stringify({
  title: document.title,
  videos: document.querySelectorAll("video").length,
  player: typeof window.player,
  html: document.documentElement.outerHTML.length,
}))()
''';
}

class DouyinPageException implements Exception {
  final String message;
  const DouyinPageException(this.message);

  @override
  String toString() => message;
}
