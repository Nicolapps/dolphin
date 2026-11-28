"""Tests for the video format selection in dolphin_bridge, run against the pinned yt-dlp:

    python -m unittest discover tests

with yt-dlp installed at the version in scripts/bootstrap-python.sh. The format lists are made up,
modeled on what YouTube serves.
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'python'))

import dolphin_bridge  # noqa: E402
from yt_dlp import YoutubeDL  # noqa: E402


def video(format_id, height, vcodec, ext='mp4', protocol='https', tbr=None, fps=30):
    width = height * 16 // 9
    return {
        'format_id': format_id, 'url': f'https://example.com/{format_id}', 'ext': ext,
        'protocol': protocol, 'vcodec': vcodec, 'acodec': 'none', 'height': height, 'width': width,
        'fps': fps, 'tbr': tbr or height * 2,
    }


def audio(format_id, acodec, ext, tbr):
    return {
        'format_id': format_id, 'url': f'https://example.com/{format_id}', 'ext': ext,
        'protocol': 'https', 'vcodec': 'none', 'acodec': acodec, 'tbr': tbr, 'abr': tbr,
    }


AUDIO = [
    audio('139', 'mp4a.40.5', 'm4a', 48),
    audio('140', 'mp4a.40.2', 'm4a', 129),
    audio('251', 'opus', 'webm', 135),
]

# Up to 1080p in every codec, as YouTube serves them.
UP_TO_1080 = [
    video('160', 144, 'avc1.4d400c'), video('278', 144, 'vp9', 'webm'), video('394', 144, 'av01.0.00M.08'),
    video('134', 360, 'avc1.4d401e'), video('243', 360, 'vp9', 'webm'), video('396', 360, 'av01.0.01M.08'),
    video('136', 720, 'avc1.4d401f'), video('247', 720, 'vp9', 'webm'), video('398', 720, 'av01.0.05M.08'),
    video('137', 1080, 'avc1.640028'), video('248', 1080, 'vp9', 'webm'), video('399', 1080, 'av01.0.08M.08'),
    # The progressive 360p stream, with both video and audio.
    {**video('18', 360, 'avc1.42001E'), 'acodec': 'mp4a.40.2'},
    # HLS, which the app can't download without ffmpeg.
    video('96', 1080, 'avc1.640028', protocol='m3u8_native', tbr=5000),
]

# 1440p and 4K, which YouTube serves only in VP9 and AV1.
ABOVE_1080 = [
    video('271', 1440, 'vp9', 'webm'), video('400', 1440, 'av01.0.12M.08'),
    video('313', 2160, 'vp9', 'webm'), video('401', 2160, 'av01.0.12M.08'),
]


class FormatSelectionTests(unittest.TestCase):
    def setUp(self):
        self.ydl = YoutubeDL({'quiet': True, 'no_warnings': True})

    def select(self, formats, allow_av1, max_height=None):
        info = {'id': 'test', 'formats': [dict(f) for f in formats]}
        self.ydl.sort_formats(info)
        formats = info['formats']
        spec = dolphin_bridge._video_format(formats, allow_av1, max_height)
        selected = self.ydl._select_formats(formats, self.ydl.build_format_selector(spec))
        self.assertTrue(selected, 'nothing selected')
        chosen = selected[0]
        return [f['format_id'] for f in chosen.get('requested_formats') or [chosen]]

    def test_h264_without_av1(self):
        self.assertEqual(self.select(UP_TO_1080 + ABOVE_1080 + AUDIO, allow_av1=False), ['137', '140'])

    def test_av1_above_1080p_when_allowed(self):
        self.assertEqual(self.select(UP_TO_1080 + ABOVE_1080 + AUDIO, allow_av1=True), ['401', '140'])

    def test_av1_at_1440p_when_that_is_the_best(self):
        formats = UP_TO_1080 + [f for f in ABOVE_1080 if f['height'] <= 1440] + AUDIO
        self.assertEqual(self.select(formats, allow_av1=True), ['400', '140'])

    def test_h264_when_av1_is_no_higher(self):
        # AV1 at the same 1080p as H.264: H.264, which plays everywhere.
        self.assertEqual(self.select(UP_TO_1080 + AUDIO, allow_av1=True), ['137', '140'])
        self.assertEqual(self.select(UP_TO_1080 + AUDIO, allow_av1=False), ['137', '140'])

    def test_h264_when_above_1080p_is_vp9_only(self):
        formats = UP_TO_1080 + [f for f in ABOVE_1080 if f['vcodec'] == 'vp9'] + AUDIO
        self.assertEqual(self.select(formats, allow_av1=True), ['137', '140'])

    def test_av1_needs_aac_audio(self):
        # Without AAC, AV1 can't be merged into MP4: fall back to what the H.264 selection does.
        formats = UP_TO_1080 + ABOVE_1080 + [f for f in AUDIO if f['acodec'] == 'opus']
        self.assertNotIn('401', self.select(formats, allow_av1=True))

    def test_av1_over_http_only(self):
        formats = UP_TO_1080 + [{**f, 'protocol': 'm3u8_native'} for f in ABOVE_1080] + AUDIO
        self.assertEqual(self.select(formats, allow_av1=True), ['137', '140'])

    def test_av1_above_a_lower_h264(self):
        # A video whose H.264 stops at 720p, with AV1 up to 1080p.
        formats = [f for f in UP_TO_1080 if f['height'] <= 720 or not f['vcodec'].startswith('avc1')] + AUDIO
        self.assertEqual(self.select(formats, allow_av1=True), ['399', '140'])
        self.assertEqual(self.select(formats, allow_av1=False), ['136', '140'])

    def test_progressive_only(self):
        # Sites with a single MP4 file, video and audio together.
        formats = [{**video('hd', 720, 'avc1.64001F'), 'acodec': 'mp4a.40.2'},
                   {**video('sd', 360, 'avc1.42001E'), 'acodec': 'mp4a.40.2'}]
        self.assertEqual(self.select(formats, allow_av1=True), ['hd'])
        self.assertEqual(self.select(formats, allow_av1=False), ['hd'])

    def test_max_height(self):
        formats = UP_TO_1080 + ABOVE_1080 + AUDIO
        # Within H.264's resolutions: H.264, whether AV1 is allowed or not.
        for allow_av1 in (True, False):
            self.assertEqual(self.select(formats, allow_av1, max_height=1080), ['137', '140'])
            self.assertEqual(self.select(formats, allow_av1, max_height=720), ['136', '140'])
        # Above them: AV1 up to the limit, H.264's best without AV1.
        self.assertEqual(self.select(formats, True, max_height=1440), ['400', '140'])
        self.assertEqual(self.select(formats, False, max_height=1440), ['137', '140'])
        self.assertEqual(self.select(formats, True, max_height=2160), ['401', '140'])

    def test_max_height_with_av1_above_a_lower_h264(self):
        # H.264 up to 720p, AV1 up to 1080p: a 1080p limit takes AV1's 1080p, 720p takes H.264.
        formats = [f for f in UP_TO_1080 if f['height'] <= 720 or not f['vcodec'].startswith('avc1')] + AUDIO
        self.assertEqual(self.select(formats, True, max_height=1080), ['399', '140'])
        self.assertEqual(self.select(formats, True, max_height=720), ['136', '140'])

    def test_max_height_below_everything(self):
        # Nothing that small: the best there is, rather than no download.
        formats = [{**video('hd', 720, 'avc1.64001F'), 'acodec': 'mp4a.40.2'}]
        self.assertEqual(self.select(formats, True, max_height=480), ['hd'])

    def test_format_option_as_a_function(self):
        # What _download passes yt-dlp: a function of the formats, through yt-dlp's own processing.
        for allow_av1, expected in ((True, ['401', '140']), (False, ['137', '140'])):
            ydl = YoutubeDL({
                'quiet': True, 'no_warnings': True, 'simulate': True,
                'format': lambda ctx: ydl.build_format_selector(
                    dolphin_bridge._video_format(ctx['formats'], allow_av1))(ctx),
            })
            info = ydl.process_ie_result({
                'id': 'test', 'title': 'Test', 'extractor': 'test', 'extractor_key': 'Test',
                'webpage_url': 'https://example.com/test',
                'formats': [dict(f) for f in UP_TO_1080 + ABOVE_1080 + AUDIO],
            }, download=False)
            self.assertEqual([f['format_id'] for f in info['requested_formats']], expected)


if __name__ == '__main__':
    unittest.main()
