"""A yt-dlp JS challenge provider that runs yt-dlp's solver in the host's JavaScript engine.

yt-dlp needs a JavaScript runtime to solve YouTube's signature and "n" challenges. Its built-in
providers start Deno, Node, Bun or QuickJS as a subprocess, which isn't possible on iOS. The
solver itself (the yt-dlp-ejs package) is plain ECMAScript, though, so this provider reuses all of
yt-dlp's EJS logic and only replaces the step that runs the script: instead of piping it into a
subprocess, it hands it to the app, which evaluates it with JavaScriptCore.

The app installs its evaluator with `set_evaluator` before any download starts.
"""

from __future__ import annotations

from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
from yt_dlp.extractor.youtube.jsc.provider import (
    JsChallengeProvider,
    JsChallengeProviderError,
    JsChallengeRequest,
    register_preference,
    register_provider,
)

# A function that takes a script and returns everything it printed with console.log, or raises.
_evaluator = None


def set_evaluator(evaluator):
    global _evaluator
    _evaluator = evaluator


@register_provider
class JavaScriptCoreJCP(EJSBaseJCP):
    PROVIDER_NAME = 'javascriptcore'
    PROVIDER_VERSION = '1.0.0'
    JS_RUNTIME_NAME = 'JavaScriptCore'
    BUG_REPORT_LOCATION = 'the dolphin app'

    def is_available(self, /) -> bool:
        # The base class checks for a runtime executable on the PATH; there is none here.
        return _evaluator is not None and self._available

    def _run_js_runtime(self, stdin: str, /) -> str:
        try:
            return _evaluator(stdin)
        except Exception as e:
            raise JsChallengeProviderError(f'JavaScriptCore failed to run the challenge solver: {e}') from e


@register_preference(JavaScriptCoreJCP)
def preference(provider: JsChallengeProvider, requests: list[JsChallengeRequest]) -> int:
    return 1000
