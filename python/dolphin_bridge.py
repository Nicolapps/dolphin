"""The glue between the Swift app and yt-dlp.

The app embeds CPython and talks to this module in both directions:

- Swift -> Python: the app calls `setup` once, then `run` for each job, passing data as base64
  JSON (so that no quoting is needed in the Python source it runs), and `cancel` from another
  thread to stop a running job.
- Python -> Swift: the app passes the addresses of three C functions to `setup`:
  - emit(json): reports an event (progress, a log line, the result of a job) to the app.
  - eval_js(script) -> json: runs a script with JavaScriptCore and returns
    {"output": "..."} with everything it logged, or {"error": "..."}; the string is allocated by
    the app and released with free_string.
  - free_string(pointer).

Jobs run one at a time, on a thread the app owns.

yt-dlp can't merge the separate video and audio streams that sites like YouTube serve without
ffmpeg, which the app doesn't ship. So the download job only downloads the selected streams, each
to its own file, and the app merges them with AVFoundation. The format selection prefers H.264
and AAC in MP4 containers, which AVFoundation can merge without re-encoding and every Apple
device can play.
"""

from __future__ import annotations

import base64
import ctypes
import json
import os
import re
import traceback

_EMIT_TYPE = ctypes.CFUNCTYPE(None, ctypes.c_char_p)
_EVAL_JS_TYPE = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_char_p)
_FREE_TYPE = ctypes.CFUNCTYPE(None, ctypes.c_void_p)

_emit = None
_eval_js = None
_free_string = None
_cache_dir = None


class JobCancelled(Exception):
    pass


# Job IDs the app asked to cancel; checked from the progress hook.
_cancelled = set()


def setup(emit_address: int, eval_js_address: int, free_string_address: int, config_base64: str):
    global _emit, _eval_js, _free_string, _cache_dir
    _emit = _EMIT_TYPE(emit_address)
    _eval_js = _EVAL_JS_TYPE(eval_js_address)
    _free_string = _FREE_TYPE(free_string_address)
    _cache_dir = json.loads(base64.b64decode(config_base64))['cache_dir']

    import dolphin_jsc
    dolphin_jsc.set_evaluator(evaluate_javascript)

    import yt_dlp.version
    emit(None, 'ready', version=yt_dlp.version.__version__)


def evaluate_javascript(script: str) -> str:
    """Run a script in JavaScriptCore and return what it printed with console.log."""
    pointer = _eval_js(script.encode())
    if not pointer:
        raise RuntimeError('the app returned no result')
    try:
        result = json.loads(ctypes.string_at(pointer).decode())
    finally:
        _free_string(pointer)
    if 'error' in result:
        raise RuntimeError(result['error'])
    return result['output']


def emit(job_id, event_type, **fields):
    _emit(json.dumps({'job': job_id, 'type': event_type, **fields}).encode())


def cancel(job_id: str):
    _cancelled.add(job_id)


def run(job_base64: str):
    job = json.loads(base64.b64decode(job_base64))
    job_id = job['id']
    try:
        if job['action'] == 'download':
            result = _download(job)
        else:
            raise ValueError(f'unknown action {job["action"]!r}')
        emit(job_id, 'done', **result)
    except JobCancelled:
        emit(job_id, 'cancelled')
    except Exception as e:
        emit(job_id, 'error', message=_describe_error(e), details=traceback.format_exc())
    finally:
        _cancelled.discard(job_id)


def _describe_error(error: Exception) -> str:
    from yt_dlp.utils import DownloadError, ExtractorError, remove_terminal_sequences

    message = str(getattr(error, 'msg', None) or error) if isinstance(error, (DownloadError, ExtractorError)) else str(error)
    message = remove_terminal_sequences(message)
    return re.sub(r'^ERROR: ', '', message).strip() or type(error).__name__


# Format selection. `[protocol^=http]` keeps to plain HTTPS downloads: without ffmpeg, HLS and
# DASH-manifest downloads are saved as raw segment dumps that AVFoundation may not open.
def _video_format(max_height: int | None) -> str:
    height = f'[height<={max_height}]' if max_height else ''
    video = f'bv{height}[vcodec^=avc1][ext=mp4][protocol^=http]'
    audio = 'ba[acodec^=mp4a][ext=m4a][protocol^=http]'
    combined = f'b{height}[vcodec^=avc1][acodec^=mp4a][ext=mp4][protocol^=http]'
    return '/'.join([
        f'{video}+{audio}',
        combined,
        # Anything else in an MP4 container, then anything at all.
        f'b{height}[ext=mp4][protocol^=http]',
        f'bv{height}[ext=mp4][protocol^=http]+ba[ext=m4a][protocol^=http]',
        f'b{height}',
        'b',
    ])


_AUDIO_FORMAT = 'ba[acodec^=mp4a][ext=m4a][protocol^=http]/ba[ext=m4a]/ba[ext=mp4]/ba/b'


class _Logger:
    def __init__(self, job_id):
        self.job_id = job_id

    def debug(self, message):
        # yt-dlp sends regular output through debug too, prefixed with "[debug] " only when it is
        # actual debug output.
        if not message.startswith('[debug] '):
            emit(self.job_id, 'log', level='info', message=message)

    def info(self, message):
        emit(self.job_id, 'log', level='info', message=message)

    def warning(self, message):
        emit(self.job_id, 'log', level='warning', message=message)

    def error(self, message):
        emit(self.job_id, 'log', level='error', message=message)


def _download(job):
    from yt_dlp import YoutubeDL

    job_id = job['id']
    output_dir = job['output_dir']
    os.makedirs(output_dir, exist_ok=True)

    audio_only = job.get('kind') == 'audio'
    stream = {'index': 0, 'count': 1}

    def progress_hook(status):
        if job_id in _cancelled:
            raise JobCancelled()
        if status['status'] != 'downloading':
            return
        emit(job_id, 'progress',
             stream=stream['index'],
             streams=stream['count'],
             downloaded=status.get('downloaded_bytes'),
             total=status.get('total_bytes') or status.get('total_bytes_estimate'),
             speed=status.get('speed'),
             eta=status.get('eta'))

    options = {
        'format': _AUDIO_FORMAT if audio_only else _video_format(job.get('max_height')),
        'noplaylist': True,
        'logger': _Logger(job_id),
        'progress_hooks': [progress_hook],
        'noprogress': True,
        'cachedir': _cache_dir,
        # No subprocesses on iOS: don't look for Deno or ffmpeg, use dolphin_jsc instead.
        'js_runtimes': {},
        'remote_components': [],
        'retries': 3,
    }

    with YoutubeDL(options) as ydl:
        emit(job_id, 'status', message='Getting video info')
        info = ydl.extract_info(job['url'], download=False)
        if info.get('_type') in ('playlist', 'multi_video'):
            entries = [entry for entry in info.get('entries') or [] if entry]
            if not entries:
                raise ValueError('This playlist has no videos')
            info = entries[0]

        formats = info.get('requested_formats') or [info]
        stream['count'] = len(formats)
        base_name = _safe_file_name(info.get('id') or 'video')
        files = []
        for index, selected in enumerate(formats):
            stream['index'] = index
            kind = _stream_kind(selected)
            emit(job_id, 'status', message=f'Downloading {kind}' if len(formats) > 1 else 'Downloading')
            stream_info = ydl._copy_infodict(info)
            stream_info.update(selected)
            path = os.path.join(output_dir, f'{base_name}.f{_safe_file_name(selected["format_id"])}.{selected["ext"]}')
            success, _ = ydl.dl(path, stream_info)
            if job_id in _cancelled:
                raise JobCancelled()
            if not success:
                raise RuntimeError(f'Downloading the {kind} failed')
            files.append({
                'path': path,
                'kind': kind,
                'format_id': selected.get('format_id'),
                'ext': selected.get('ext'),
                'vcodec': selected.get('vcodec'),
                'acodec': selected.get('acodec'),
            })

    return {
        'id': info.get('id'),
        'title': info.get('title') or info.get('id') or 'Video',
        'uploader': info.get('uploader') or info.get('channel'),
        'duration': info.get('duration'),
        'thumbnail': info.get('thumbnail'),
        'webpage_url': info.get('webpage_url'),
        'audio_only': audio_only,
        'files': files,
    }


def _stream_kind(selected):
    has_video = selected.get('vcodec') not in (None, 'none')
    has_audio = selected.get('acodec') not in (None, 'none')
    if has_video and not has_audio:
        return 'video'
    if has_audio and not has_video:
        return 'audio'
    return 'video and audio'


def _safe_file_name(name: str) -> str:
    return re.sub(r'[^A-Za-z0-9._-]', '_', name)[:100]
