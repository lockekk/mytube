"""JavaScriptCore as yt-dlp's JavaScript runtime, for iOS.

YouTube scrambles the stream URLs it hands out with a function defined in
its player script, and yt-dlp unscrambles them by running that script.
Everywhere else it pipes the job to a `deno` or `node` child process.
iOS will not let an app start one, but every iOS app can already reach
JavaScriptCore, the engine behind Safari, so this runs the same script
there instead.

Two halves:

* `evaluate` drives JavaScriptCore through its plain C API with ctypes.
  No Swift and no Objective-C is involved, so nothing outside this file
  has to know it exists.
* `JavaScriptCoreJCP` plugs `evaluate` into yt-dlp's JS challenge
  provider framework, which is the documented way to add a runtime.
  It reuses yt-dlp's own EJS solver plumbing — the solver scripts, their
  version checks and their caching — and replaces only the step that
  would otherwise spawn a process.

The idea comes from FreeTube (MIT), which fakes a `deno` binary for the
same reason; this does it through the provider API rather than by
patching subprocess.
"""

from __future__ import annotations

import ctypes
import functools

_JSC_PATH = '/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore'

# The solver reports its answer with console.log, which JavaScriptCore does
# not provide outside a browser. This stands one up that collects the lines,
# and the script's last expression hands them back.
_PROLOGUE = '''
var __mytubeOut = [];
var console = (function () {
  function line(args) {
    return Array.prototype.map.call(args, function (a) {
      return typeof a === 'string' ? a : JSON.stringify(a);
    }).join(' ');
  }
  function log() { __mytubeOut.push(line(arguments)); }
  return { log: log, info: log, debug: log, warn: function () {}, error: function () {} };
})();
'''
_EPILOGUE = '\n;__mytubeOut.join("\\n")'


class JavaScriptError(Exception):
    pass


@functools.cache
def _lib():
    lib = ctypes.CDLL(_JSC_PATH)
    vp, sz = ctypes.c_void_p, ctypes.c_size_t
    signatures = {
        'JSGlobalContextCreate': (vp, [vp]),
        'JSGlobalContextRelease': (None, [vp]),
        'JSStringCreateWithUTF8CString': (vp, [ctypes.c_char_p]),
        'JSStringRelease': (None, [vp]),
        'JSStringGetMaximumUTF8CStringSize': (sz, [vp]),
        'JSStringGetUTF8CString': (sz, [vp, ctypes.c_char_p, sz]),
        'JSEvaluateScript': (vp, [vp, vp, vp, vp, ctypes.c_int, ctypes.POINTER(vp)]),
        'JSValueToStringCopy': (vp, [vp, vp, ctypes.POINTER(vp)]),
    }
    for name, (restype, argtypes) in signatures.items():
        fn = getattr(lib, name)
        fn.restype = restype
        fn.argtypes = argtypes
    return lib


def available() -> bool:
    try:
        _lib()
        return True
    except OSError:
        return False


def _to_python(lib, js_string) -> str:
    size = lib.JSStringGetMaximumUTF8CStringSize(js_string)
    buf = ctypes.create_string_buffer(size)
    lib.JSStringGetUTF8CString(js_string, buf, size)
    return buf.value.decode('utf-8', 'replace')


def _value_to_str(lib, ctx, value) -> str:
    exc = ctypes.c_void_p()
    js_string = lib.JSValueToStringCopy(ctx, value, ctypes.byref(exc))
    if not js_string:
        return '(unprintable value)'
    try:
        return _to_python(lib, js_string)
    finally:
        lib.JSStringRelease(js_string)


def evaluate(source: str) -> str:
    """Runs [source] as a script and returns what it console.logged.

    A fresh context per call, so nothing one challenge defines is left
    lying around for the next. Safe from any thread: contexts are not
    shared.
    """
    lib = _lib()
    ctx = lib.JSGlobalContextCreate(None)
    if not ctx:
        raise JavaScriptError('JavaScriptCore would not create a context')
    try:
        script = lib.JSStringCreateWithUTF8CString(
            (_PROLOGUE + source + _EPILOGUE).encode('utf-8'))
        try:
            exc = ctypes.c_void_p()
            result = lib.JSEvaluateScript(ctx, script, None, None, 1, ctypes.byref(exc))
        finally:
            lib.JSStringRelease(script)
        if exc.value:
            raise JavaScriptError(_value_to_str(lib, ctx, exc))
        if not result:
            return ''
        return _value_to_str(lib, ctx, result)
    finally:
        lib.JSGlobalContextRelease(ctx)


def register():
    """Registers the provider with yt-dlp.

    A function rather than module-level code because yt-dlp may be
    reloaded after an update, and the provider has to be defined against
    the classes of the yt-dlp that is loaded *now*.
    """
    from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
    from yt_dlp.extractor.youtube.jsc.provider import (
        JsChallengeProviderError,
        register_preference,
        register_provider,
    )
    from yt_dlp.utils._jsruntime import JsRuntimeInfo

    @register_provider
    class JavaScriptCoreJCP(EJSBaseJCP):
        PROVIDER_NAME = 'javascriptcore'
        PROVIDER_VERSION = '1.0.0'
        JS_RUNTIME_NAME = 'javascriptcore'
        BUG_REPORT_LOCATION = 'https://github.com/lockekk/mytube/issues'

        # yt-dlp normally learns a runtime's version by running it; the
        # one here is part of iOS and has no version worth reporting.
        _INFO = JsRuntimeInfo(
            name='javascriptcore', path=_JSC_PATH, version='1.0.0',
            version_tuple=(1, 0, 0), supported=True)

        @property
        def runtime_info(self):
            return self._INFO if available() else None

        def _run_js_runtime(self, stdin: str, /) -> str:
            try:
                return evaluate(stdin)
            except JavaScriptError as e:
                raise JsChallengeProviderError(f'JavaScriptCore: {e}') from e

    # Above every built-in runtime: none of them can run on iOS anyway,
    # and on the off chance one is reachable this is still the one meant.
    @register_preference(JavaScriptCoreJCP)
    def _preference(provider, requests):
        return 1100

    return JavaScriptCoreJCP
