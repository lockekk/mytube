"""MyTube's yt-dlp, running inside the app on iOS.

iOS lets an app run no other program, so yt-dlp cannot be spawned the way
the desktop builds spawn it, nor exec'd from a native-library directory the
way youtubedl-android does it. It runs here instead, on the Python that
serious_python embeds, and Dart talks to it over a dart_bridge port.

The protocol is one JSON object per message. Dart sends a request:

    {"op": "download", "id": "dl-3", ...arguments}

and gets back events carrying the same id:

    {"id": "dl-3", "event": "progress", "progress": 41.5, "line": "..."}
    {"id": "dl-3", "event": "result", ...}
    {"id": "dl-3", "event": "error", "code": "failed", "message": "..."}

Every request ends in exactly one `result` or `error`. The ops and their
arguments mirror the method channel android/.../YtdlpPlugin.kt answers, so
the two mobile platforms ask yt-dlp the same questions; the Dart half is
lib/services/ytdlp/ytdlp_python_backend.dart.

Each request runs on a thread of its own. That is what lets a preview probe
resolve while a download is running, as it does on Android; the GIL is let
go during network reads, which is where yt-dlp spends its time.
"""

from __future__ import annotations

import glob
import importlib
import json
import os
import platform
import sys
import threading
import time
import traceback
import urllib.request

import dart_bridge

import jsc

PORT = int(os.environ['MYTUBE_BRIDGE_PORT'])

# Writable, and kept across launches. serious_python starts us in it.
DATA = os.environ.get('MYTUBE_DATA_DIR') or os.getcwd()
CACHE = os.path.join(DATA, 'ytdlp-cache')

# Newer yt-dlp releases are fetched here at run time, so a copy of the app
# built months ago can still download from today's YouTube. Each is kept
# under its own version, because zipimport caches an archive by path and a
# file replaced in place would go on being read from the old index.
UPDATES = os.path.join(DATA, 'ytdlp')

LATEST_URL = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp'

# Failures a newer yt-dlp usually fixes. Identical to YtdlpPlugin.kt's list,
# so a failure reads the same on both platforms.
UPGRADE_HINTS = (
    'no such option',
    'ambiguous option',
    'unable to extract',
    'requested format is not available',
    'sign in to confirm',
    'not a bot',
    'nsig',
    'signature extraction failed',
    'http error 403',
)

META_PREFIX = 'MYTUBE_META:'


# --- transport ---------------------------------------------------------------

def send(event: dict) -> None:
    dart_bridge.send_bytes(PORT, json.dumps(event).encode('utf-8'))


def log(message: str) -> None:
    send({'event': 'log', 'message': message})


class Failure(Exception):
    def __init__(self, message, code='failed'):
        super().__init__(message)
        self.code = code


class Cancelled(Exception):
    pass


def failure_code(message: str) -> str:
    lower = message.lower()
    return 'upgrade_suggested' if any(h in lower for h in UPGRADE_HINTS) else 'failed'


# --- loading yt-dlp ----------------------------------------------------------
#
# Downloads and probes hold `_ytdlp_users` while they run. An update that
# lands mid-download waits for the count to fall to zero before swapping
# the module out, rather than pulling it from under a running extractor.

_ytdlp_lock = threading.Condition()
_ytdlp_users = 0
_ytdlp = None
_pending_path = None


def _newest_update():
    found = sorted(glob.glob(os.path.join(UPDATES, 'yt-dlp-*.zip')), key=os.path.getmtime)
    return found[-1] if found else None


def _purge():
    for name in list(sys.modules):
        if name == 'yt_dlp' or name.startswith(('yt_dlp.', 'yt_dlp_plugins')):
            del sys.modules[name]
    sys.path[:] = [p for p in sys.path if not p.startswith(UPDATES)]


def _load(path):
    """Imports yt-dlp, from [path] when given, else from the app bundle."""
    global _ytdlp
    _purge()
    if path:
        sys.path.insert(0, path)
    importlib.invalidate_caches()
    try:
        import yt_dlp
    except Exception:
        # A broken download must not cost the bundled copy.
        if not path:
            raise
        log(f'could not load {path}; falling back to the bundled yt-dlp:\n{traceback.format_exc()}')
        return _load(None)
    jsc.register()
    _ytdlp = yt_dlp
    log(f'yt-dlp {yt_dlp.version.__version__} from {path or "the app bundle"}')
    return yt_dlp


class using_ytdlp:
    def __enter__(self):
        global _ytdlp_users
        with _ytdlp_lock:
            _ytdlp_users += 1
            return _ytdlp

    def __exit__(self, *exc):
        global _ytdlp_users, _pending_path
        with _ytdlp_lock:
            _ytdlp_users -= 1
            if _ytdlp_users == 0 and _pending_path:
                path, _pending_path = _pending_path, None
                _load(path)
            _ytdlp_lock.notify_all()


# --- running yt-dlp ----------------------------------------------------------

class Job:
    def __init__(self, request_id):
        self.id = request_id
        self.cancelled = False

    def check(self):
        if self.cancelled:
            raise Cancelled()


_jobs: dict[str, Job] = {}


class _Logger:
    """Where yt-dlp's chatter goes: Dart's debug log, never the UI."""

    def __init__(self, job, lines=None):
        self.job = job
        self.lines = lines
        self.errors = []

    def debug(self, msg):
        # yt-dlp routes screen output through debug() once a logger is set;
        # the real debug lines say so.
        if self.lines is not None and not msg.startswith('[debug] '):
            self.lines.append(msg)

    def info(self, msg):
        self.debug(msg)

    def warning(self, msg):
        log(f'{self.job.id}: {msg}')

    def error(self, msg):
        self.errors.append(msg)
        log(f'{self.job.id}: {msg}')


def _strip_ansi(text):
    import re
    return re.sub(r'\x1b\[[0-9;]*m', '', text)


class _Captured:
    """Stands in for stdout so `--print` output can be handed back as text."""

    def __init__(self):
        self.parts = []

    def write(self, s):
        self.parts.append(s)

    def flush(self):
        pass

    def text(self):
        return ''.join(self.parts)


def _base_args():
    # --ignore-config: there is no user config on iOS, and a stray one
    # must never change what the app asked for.
    # --no-js-runtimes: deno, node and the rest are child processes, which
    # iOS forbids; JavaScriptCore (jsc.py) is registered as a provider of
    # its own and needs no entry here.
    # ejs:github lets yt-dlp fetch the solver script matching its own
    # version when a runtime update has moved past the bundled one.
    return ['--ignore-config', '--no-js-runtimes', '--cache-dir', CACHE,
            '--remote-components', 'ejs:github']


def _ydl_opts(yt_dlp, argv, job):
    parsed = yt_dlp.parse_options(argv)
    opts = dict(parsed.ydl_opts)
    opts['logger'] = _Logger(job)
    # yt-dlp's default only logs a failure that happens mid-download and
    # carries on, which here would read as "finished, no file". Raising is
    # what youtubedl-android's non-zero exit amounts to on Android.
    if '--ignore-errors' not in argv:
        opts['ignoreerrors'] = False
    return parsed.urls, opts


def _failure(e, opts):
    errors = opts['logger'].errors
    message = errors[-1] if errors else str(e)
    return Failure(message, failure_code(message))


def run_printing(job, argv):
    """Runs yt-dlp for its `--print` output, which is returned as text."""
    with using_ytdlp() as yt_dlp:
        urls, opts = _ydl_opts(yt_dlp, _base_args() + argv, job)
        out = _Captured()
        try:
            with yt_dlp.YoutubeDL(opts) as ydl:
                # Per instance, so concurrent jobs keep their output apart.
                ydl._out_files.out = out
                ydl.download(urls)
        except yt_dlp.utils.DownloadError as e:
            raise _failure(e, opts) from e
        job.check()
        text = out.text()
        if not text.strip() and opts['logger'].errors:
            raise _failure(None, opts)
        return text


def download(job, url, directory, audio_only, sort, fmt=None):
    """Fetches [url] into [directory], as YtdlpPlugin.runDownload does.

    The difference is ffmpeg, which iOS has no way to run. yt-dlp merges
    the separate picture and sound YouTube serves only through ffmpeg, and
    without it refuses a `bestvideo+bestaudio` request outright. So the
    formats are chosen first, with exactly the selector and sort the other
    platforms use, and then fetched one by one into two files. The player
    plays them together — it already does that for streamed previews.
    """
    os.makedirs(directory, exist_ok=True)
    stem = os.path.join(directory, '%(title).200B [%(id)s]')
    argv = _base_args() + [
        '--no-playlist', '--no-mtime',
        '-o', f'{stem}.%(ext)s',
        # fmt is a size the player asked for by name; None for the queue.
        '-f', 'bestaudio/best' if audio_only else (fmt or 'bestvideo+bestaudio/best'),
        # Same fallbacks as YtdlpPlugin.kt for a missing sort.
        '-S', sort or ('lang,ext:m4a:mp4,acodec:m4a' if audio_only else 'lang,ext:mp4:m4a,acodec:m4a'),
        url,
    ]

    with using_ytdlp() as yt_dlp:
        urls, opts = _ydl_opts(yt_dlp, argv, job)

        last_sent = 0.0

        def on_progress(d):
            nonlocal last_sent
            # The hook is also the only place a running fetch can be
            # stopped: Python has no way to interrupt a thread, so the
            # cancel is raised from inside yt-dlp's own loop.
            job.check()
            finished = d.get('status') == 'finished'
            now = time.monotonic()
            # yt-dlp calls this for every chunk; four a second is plenty
            # for a progress bar and spares the bridge.
            if not finished and now - last_sent < 0.25:
                return
            last_sent = now
            total = d.get('total_bytes') or d.get('total_bytes_estimate')
            done = d.get('downloaded_bytes')
            pct = 100.0 if finished else (100.0 * done / total) if (total and done is not None) else -1
            line = _strip_ansi(d.get('_default_template') or '').strip()
            if not line and pct >= 0:
                line = f'{pct:.1f}%'
            send({'id': job.id, 'event': 'progress', 'progress': pct,
                  'line': f'[download] {line}' if line else None})

        try:
            with yt_dlp.YoutubeDL(opts) as ydl:
                info = ydl.extract_info(urls[0], download=False)
                job.check()
                if info is None:
                    raise Failure('yt-dlp found nothing to download')
                parts = info.get('requested_formats') or [info]
                info = ydl.sanitize_info(info, remove_private_keys=True)

            pair = len(parts) > 1
            paths = []
            fetch = dict(opts)
            fetch['format'] = ','.join(p['format_id'] for p in parts)
            fetch['progress_hooks'] = [on_progress]
            if pair:
                # Two files from one video need two names.
                fetch['outtmpl'] = {'default': f'{stem}.f%(format_id)s.%(ext)s'}
            with yt_dlp.YoutubeDL(fetch) as ydl:
                ydl.add_post_hook(paths.append)
                ydl.process_ie_result(info, download=True)
        except yt_dlp.utils.DownloadError as e:
            if job.cancelled:
                raise Cancelled() from e
            raise _failure(e, opts) from e

    job.check()
    existing = [p for p in paths if p and os.path.exists(p)]
    if len(existing) != len(parts):
        raise Failure('yt-dlp finished but produced no file.', 'no_output')

    # yt-dlp fetches in selector order, picture first.
    video = existing[0]
    audio = existing[1] if pair else None
    size = sum(os.path.getsize(p) for p in existing)
    duration = info.get('duration')
    return {
        'filePath': video,
        'audioPath': audio,
        'title': info.get('title') or os.path.splitext(os.path.basename(video))[0],
        'videoId': info.get('id'),
        'durationSeconds': int(duration) if duration else None,
        'fileSizeBytes': size,
        'webpageUrl': info.get('webpage_url'),
    }


def update(job):
    """Fetches the newest yt-dlp. It is used from the next request on."""
    global _pending_path
    os.makedirs(UPDATES, exist_ok=True)
    tmp = os.path.join(UPDATES, 'download.tmp')
    with urllib.request.urlopen(LATEST_URL, timeout=60) as r, open(tmp, 'wb') as f:
        while chunk := r.read(1 << 16):
            job.check()
            f.write(chunk)

    # Read the version out of the archive without importing it.
    import zipfile
    with zipfile.ZipFile(tmp) as z:
        source = z.read('yt_dlp/version.py').decode()
    version = next(line.split("'")[1] for line in source.splitlines()
                   if line.startswith('__version__'))
    if _ytdlp and version == _ytdlp.version.__version__:
        os.remove(tmp)
        return f'yt-dlp is already up to date ({version}).'

    path = os.path.join(UPDATES, f'yt-dlp-{version}.zip')
    os.replace(tmp, path)
    with _ytdlp_lock:
        if _ytdlp_users == 0:
            _load(path)
        else:
            _pending_path = path
    # Older copies are no use now.
    for old in glob.glob(os.path.join(UPDATES, 'yt-dlp-*.zip')):
        if old != path:
            os.remove(old)
    return f'Updated yt-dlp to {version}.'


# --- dispatch ----------------------------------------------------------------

def handle(job, req):
    op = req['op']
    if op == 'hello':
        return {'python': platform.python_version(),
                'version': _ytdlp.version.__version__,
                'javascript': jsc.available()}
    if op == 'version':
        return {'version': _ytdlp.version.__version__}
    if op == 'update':
        return {'message': update(job)}
    if op == 'download':
        return download(job, req['url'], req['directory'],
                        bool(req.get('audioOnly')), req.get('sort'),
                        req.get('format'))
    if op == 'streamUrl':
        argv = ['--no-playlist', '--no-warnings', '-f', req['format']]
        for template in req['prints']:
            argv += ['--print', template]
        return {'out': run_printing(job, argv + [req['url']])}
    if op == 'expand':
        # One past the cap, so Dart can tell a full list from a cut one.
        argv = ['--flat-playlist', '--no-warnings', '--ignore-errors',
                '--playlist-end', str(req['limit'] + 1),
                '--print', req['template'], req['url']]
        return {'out': run_printing(job, argv)}
    raise Failure(f'unknown op {op!r}', 'bad_args')


def run(req):
    job = _jobs[req['id']]
    try:
        result = handle(job, req) or {}
        send({'id': job.id, 'event': 'result', **result})
    except Cancelled:
        send({'id': job.id, 'event': 'error', 'code': 'cancelled', 'message': 'Download cancelled'})
    except Failure as e:
        send({'id': job.id, 'event': 'error', 'code': e.code, 'message': str(e)[-1000:]})
    except BaseException as e:  # noqa: BLE001 — a dead thread would hang Dart's future
        detail = f'{e}\n{traceback.format_exc()}'
        log(f'{job.id} crashed: {detail}')
        send({'id': job.id, 'event': 'error', 'code': failure_code(str(e)), 'message': str(e)[-1000:] or repr(e)})
    finally:
        _jobs.pop(job.id, None)


def on_message(payload: bytes) -> None:
    # Called on Dart's side of the bridge; anything slow belongs on a thread.
    try:
        req = json.loads(payload.decode('utf-8'))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return
    if isinstance(req, dict) and req.get('op') == 'cancel':
        job = _jobs.get(req.get('target'))
        if job:
            job.cancelled = True
        return
    if not isinstance(req, dict) or not isinstance(req.get('id'), str):
        log(f'dropped a malformed request: {payload[:200]!r}')
        return
    _jobs[req['id']] = Job(req['id'])
    threading.Thread(target=run, args=(req,), name=req['id'], daemon=True).start()


def main():
    os.makedirs(CACHE, exist_ok=True)
    _load(_newest_update())
    dart_bridge.set_enqueue_handler_func(PORT, on_message)
    send({'event': 'ready', 'python': platform.python_version(),
          'version': _ytdlp.version.__version__})
    # Keep the interpreter alive; Dart drives everything from here.
    threading.Event().wait()


try:
    main()
except BaseException:
    # Otherwise this lands on a stderr nobody on a phone can read, and
    # Dart is left waiting for a `ready` that is never coming.
    send({'event': 'fatal', 'message': traceback.format_exc()})
    raise
