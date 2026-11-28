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
device can play; on devices that decode AV1 in hardware, it takes AV1 in MP4 instead when that's
a higher resolution (YouTube's 1440p and 4K).
"""

from __future__ import annotations

import base64
import ctypes
import html
import json
import os
import re
import time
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


# Format selection: the best video. `[protocol^=http]` keeps to plain HTTPS downloads: without
# ffmpeg, HLS and DASH-manifest downloads are saved as raw segment dumps that AVFoundation may not
# open.
_AAC_AUDIO = 'ba[acodec^=mp4a][ext=m4a][protocol^=http]'

_AUDIO_FORMAT = 'ba[acodec^=mp4a][ext=m4a][protocol^=http]/ba[ext=m4a]/ba[ext=mp4]/ba/b'


def _video_format(formats, allow_av1, max_height=None):
    """The format selection for a video, given its formats, at most `max_height` pixels high if
    the user chose a resolution.

    YouTube serves resolutions above 1080p only in VP9 and AV1. AV1 in MP4 merges with AAC audio
    the same way H.264 does, but only plays on devices that decode it (Apple M3 or A17 Pro and
    later), so the app allows it only on those, and only if the user didn't ask for H.264. It's
    taken only when it's a higher resolution than the best H.264 stream: at the same resolution,
    H.264 is the file that plays everywhere it's copied to.
    """
    height = f'[height<={max_height}]' if max_height else ''
    h264 = '/'.join([
        f'bv{height}[vcodec^=avc1][ext=mp4][protocol^=http]+{_AAC_AUDIO}',
        f'b{height}[vcodec^=avc1][acodec^=mp4a][ext=mp4][protocol^=http]',
        # Anything else in an MP4 container, then anything at all, within the resolution if
        # possible.
        f'b{height}[ext=mp4][protocol^=http]',
        f'bv{height}[ext=mp4][protocol^=http]+ba[ext=m4a][protocol^=http]',
        *([f'b{height}'] if height else []),
        'b',
    ])
    if not allow_av1:
        return h264
    h264_height = max((f.get('height') or 0 for f in formats
                       if _is_h264(f) and (not max_height or (f.get('height') or 0) <= max_height)),
                      default=0)
    av1 = f'bv{height}[vcodec^=av01][ext=mp4][protocol^=http][height>{h264_height}]+{_AAC_AUDIO}'
    return f'{av1}/{h264}'


def _is_h264(selected):
    return ((selected.get('vcodec') or '').startswith('avc1') and selected.get('ext') == 'mp4'
            and (selected.get('protocol') or '').startswith('http'))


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

    audio_only = bool(job.get('audio_only'))
    allow_av1 = bool(job.get('av1'))
    max_height = job.get('max_height')
    # The streams being downloaded (video and audio, or just one) and their sizes in bytes, where
    # known, to report progress across all of them.
    stream = {'index': 0, 'sizes': [None], 'last_emit': 0.0}

    def progress_hook(status):
        if job_id in _cancelled:
            raise JobCancelled()
        index = stream['index']
        sizes = stream['sizes']
        if status['status'] == 'finished':
            sizes[index] = status.get('total_bytes') or status.get('downloaded_bytes') or sizes[index]
            return
        if status['status'] != 'downloading':
            return
        downloaded = status.get('downloaded_bytes') or 0
        total = status.get('total_bytes') or status.get('total_bytes_estimate')
        if total:
            sizes[index] = total
        # yt-dlp calls this for every chunk: a few updates a second are plenty for the app.
        now = time.monotonic()
        if now - stream['last_emit'] < 0.15:
            return
        stream['last_emit'] = now
        emit(job_id, 'progress', **_overall_progress(sizes, index, downloaded, total, status))

    options = {
        # The video's selection depends on its formats, which yt-dlp passes to a function (`ydl`
        # is set below, before yt-dlp calls it).
        'format': _AUDIO_FORMAT if audio_only else (
            lambda ctx: ydl.build_format_selector(_video_format(ctx['formats'], allow_av1, max_height))(ctx)),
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
        stream['sizes'] = [selected.get('filesize') or selected.get('filesize_approx') for selected in formats]
        heights = [selected.get('height') for selected in formats if selected.get('height')]
        # What the app shows while the download runs: the title, the thumbnail, how big it is.
        emit(job_id, 'info',
             title=info.get('title'),
             uploader=info.get('uploader') or info.get('channel') or info.get('creator'),
             duration=info.get('duration'),
             thumbnails=_thumbnail_urls(info),
             height=None if audio_only or not heights else max(heights),
             size=sum(stream['sizes']) if all(stream['sizes']) else None)
        base_name = _safe_file_name(info.get('id') or 'video')
        files = []
        for index, selected in enumerate(formats):
            stream['index'] = index
            stream['last_emit'] = 0.0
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

        subtitles = []
        if job.get('subtitles') and not audio_only:
            subtitles = _download_subtitles(ydl, job_id, info, formats, output_dir, base_name)

    return {
        'id': info.get('id'),
        'title': info.get('title') or info.get('id') or 'Video',
        'uploader': info.get('uploader') or info.get('channel'),
        'duration': info.get('duration'),
        'thumbnail': info.get('thumbnail'),
        'webpage_url': info.get('webpage_url'),
        'files': files,
        'subtitles': subtitles,
    }


def _overall_progress(sizes, index, downloaded, total, status):
    """Progress across all the streams of a download, from the hook's figures for the current one.

    When the size of every stream is known, the fraction is in bytes, so that a large video
    stream counts for more than the small audio stream after it; otherwise each stream counts
    the same.
    """
    speed = status.get('speed')
    eta = status.get('eta')
    fraction = None
    overall_downloaded = downloaded
    overall_total = total
    if all(sizes):
        overall_total = sum(sizes)
        overall_downloaded = sum(sizes[:index]) + min(downloaded, sizes[index])
        fraction = overall_downloaded / overall_total
        if speed:
            eta = (overall_total - overall_downloaded) / speed
    elif total:
        fraction = (index + min(downloaded / total, 1)) / len(sizes)
    return {
        'fraction': None if fraction is None else max(0.0, min(fraction, 1.0)),
        'downloaded': overall_downloaded,
        'total': overall_total,
        'speed': speed,
        'eta': eta,
    }


def _thumbnail_urls(info, limit=4):
    """The best few thumbnails, best first: the app tries them in turn, as the largest ones
    (YouTube's maxresdefault, for one) don't exist for every video."""
    urls = []
    if info.get('thumbnail'):
        urls.append(info['thumbnail'])
    # yt-dlp sorts thumbnails from worst to best.
    for thumbnail in reversed(info.get('thumbnails') or []):
        url = thumbnail.get('url')
        if url and url.startswith('http') and url not in urls:
            urls.append(url)
        if len(urls) >= limit:
            break
    return urls


# Subtitle formats the app turns into SubRip, best first. YouTube's JSON has its automatic captions
# one line at a time, where its WebVTT repeats each line as the next one rolls in.
_SUBTITLE_FORMATS = ('json3', 'srt', 'vtt')


def _download_subtitles(ydl, job_id, info, formats, output_dir, base_name):
    """Downloads the subtitles in the language spoken in the video, never a translation, as a
    SubRip file that most players and video editors read: the video's own subtitles if it has
    some, automatic ones (YouTube's speech recognition) otherwise. Subtitles that fail or don't
    exist aren't errors: the video is what matters."""
    language = _original_language(info, formats)
    chosen = _choose_subtitles(info, language)
    if not chosen:
        emit(job_id, 'log', level='info', message=f'No subtitles in the video\'s language ({language or "unknown"})')
        return []
    language, subtitle, automatic = chosen
    if job_id in _cancelled:
        raise JobCancelled()
    emit(job_id, 'status', message='Downloading subtitles')
    try:
        cues = _subtitle_cues(subtitle['ext'], _fetch_subtitle(ydl, subtitle))
    except Exception as e:
        emit(job_id, 'log', level='warning', message=f'The subtitles failed to download: {_describe_error(e)}')
        return []
    if not cues:
        return []
    path = os.path.join(output_dir, f'{base_name}.{_safe_file_name(language)}.srt')
    with open(path, 'w', encoding='utf-8') as file:
        file.write(_subrip(cues))
    return [{'path': path, 'language': language, 'automatic': automatic}]


def _original_language(info, formats):
    """The language spoken in the video ("en"), or None if there's no telling."""
    # yt-dlp sets it on audio formats, on YouTube from the original audio track or captions.
    for selected in formats:
        if selected.get('acodec') not in (None, 'none') and selected.get('language'):
            return selected['language']
    # YouTube's automatic captions in the spoken language, as opposed to their translations.
    for key in info.get('automatic_captions') or {}:
        if key.endswith('-orig'):
            return key.removesuffix('-orig')
    return info.get('language')


def _choose_subtitles(info, language):
    """The best subtitles in the language, as (language, subtitle, automatic), or None."""
    own = {key: value for key, value in (info.get('subtitles') or {}).items() if key != 'live_chat'}
    automatic = info.get('automatic_captions') or {}
    if language is None:
        # Subtitles in a single language are most likely in the video's.
        if len(own) != 1:
            return None
        key = next(iter(own))
        subtitle = _best_subtitle(own, [key])
        return (key, subtitle, False) if subtitle else None
    language = language.split('-')[0]
    subtitle = _best_subtitle(own, _subtitle_keys(own, language))
    if subtitle:
        return (language, subtitle, False)
    # YouTube's speech recognition: "<language>-orig", the same captions as "<language>" in the
    # video's own language, which is all that sites without translations have.
    subtitle = _best_subtitle(automatic, [f'{language}-orig', language] if language != 'und' else [])
    if subtitle:
        return (language, subtitle, True)
    return None


def _subtitle_keys(subtitles, language):
    """The keys of the subtitles in a language: "en" first, then "en-US", "en-GB"…"""
    keys = [key for key in subtitles
            if key == language or (key.startswith(f'{language}-') and not key.endswith('-orig'))]
    return sorted(keys, key=lambda key: key != language)


def _best_subtitle(subtitles, keys):
    for key in keys:
        for ext in _SUBTITLE_FORMATS:
            for subtitle in subtitles.get(key) or []:
                if subtitle.get('ext') == ext and (subtitle.get('url') or subtitle.get('data')):
                    return subtitle
    return None


def _fetch_subtitle(ydl, subtitle):
    if subtitle.get('data'):
        return subtitle['data']
    from yt_dlp.networking import Request

    response = ydl.urlopen(Request(subtitle['url'], headers=subtitle.get('http_headers') or {}))
    try:
        return response.read().decode('utf-8', 'replace')
    finally:
        response.close()


def _subtitle_cues(ext, text):
    """(start, end, text) for each subtitle, times in seconds."""
    if ext == 'json3':
        return _json3_cues(text)
    return _timed_text_cues(text)


def _json3_cues(text):
    """YouTube's JSON timed text: an event per line, with the line's text in segments."""
    cues = []
    for event in json.loads(text).get('events') or []:
        line = ''.join(segment.get('utf8', '') for segment in event.get('segs') or []).strip()
        start, duration = event.get('tStartMs'), event.get('dDurationMs')
        if line and start is not None and duration:
            cues.append((start / 1000, (start + duration) / 1000, line))
    # Automatic captions show a line until the one after next: one line at a time is easier to
    # read, and players stack overlapping subtitles in different orders.
    for index in range(len(cues) - 1):
        start, end, line = cues[index]
        next_start = cues[index + 1][0]
        if start < next_start < end:
            cues[index] = (start, next_start, line)
    return cues


_TIMESTAMP = re.compile(r'(?:(\d+):)?(\d+):(\d+)[.,](\d+)')


def _timed_text_cues(text):
    """SubRip or WebVTT: blocks separated by blank lines, each with a "start --> end" line, then
    the text."""
    cues = []
    text = text.replace('\r\n', '\n').replace('\r', '\n')
    for block in re.split(r'\n[ \t]*\n', text):
        lines = block.split('\n')
        for index, line in enumerate(lines):
            if '-->' not in line:
                continue
            start_text, end_text = line.split('-->', 1)
            start, end = _seconds(start_text), _seconds(end_text)
            body = _cue_text('\n'.join(lines[index + 1:]))
            if start is not None and end is not None and end > start and body:
                cues.append((start, end, body))
            break
    return cues


def _seconds(timestamp):
    match = _TIMESTAMP.search(timestamp)
    if not match:
        return None
    hours, minutes, seconds, fraction = match.groups()
    return int(hours or 0) * 3600 + int(minutes) * 60 + int(seconds) + int(fraction) / 10 ** len(fraction)


def _cue_text(text):
    # Tags: WebVTT's voices, classes and word timings, SubRip's styles.
    text = html.unescape(re.sub(r'<[^>]*>', '', text))
    return '\n'.join(line.strip() for line in text.split('\n') if line.strip())


def _subrip(cues):
    def timestamp(seconds):
        milliseconds = round(seconds * 1000)
        hours, milliseconds = divmod(milliseconds, 3_600_000)
        minutes, milliseconds = divmod(milliseconds, 60_000)
        seconds, milliseconds = divmod(milliseconds, 1000)
        return f'{hours:02}:{minutes:02}:{seconds:02},{milliseconds:03}'

    return '\n'.join(f'{index}\n{timestamp(start)} --> {timestamp(end)}\n{text}\n'
                     for index, (start, end, text) in enumerate(cues, 1))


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
