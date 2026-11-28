"""Tests for the pure helpers of python/dolphin_bridge.py: download progress, thumbnails, and
subtitles (choosing them, reading them, writing them as SubRip).

Run with `just test` (scripts/test-python.sh), which puts python/ and the pinned yt-dlp on the
path. None of these need the app: the bridge only reaches Swift through `emit`, which the tests
that could call it replace.
"""

from __future__ import annotations

import json
import unittest
from unittest import mock

import dolphin_bridge as bridge


class EmitTestCase(unittest.TestCase):
    """Catches what the bridge emits, which would otherwise go to the app's C callback."""

    def setUp(self):
        self.events = []
        patcher = mock.patch.object(bridge, '_emit', lambda data: self.events.append(json.loads(data)))
        patcher.start()
        self.addCleanup(patcher.stop)


class OverallProgressTests(unittest.TestCase):
    def test_known_sizes_weigh_streams_by_bytes(self):
        # A 900-byte video, then a 100-byte audio stream: halfway through the video is 45%.
        progress = bridge._overall_progress([900, 100], 0, 450, 900, {'speed': 100, 'eta': 4})
        self.assertEqual(progress['downloaded'], 450)
        self.assertEqual(progress['total'], 1000)
        self.assertAlmostEqual(progress['fraction'], 0.45)
        # The time left is for both streams, not the hook's for the current one.
        self.assertAlmostEqual(progress['eta'], 5.5)
        self.assertEqual(progress['speed'], 100)

    def test_second_stream_counts_the_first_one_as_done(self):
        progress = bridge._overall_progress([900, 100], 1, 50, 100, {})
        self.assertEqual(progress['downloaded'], 950)
        self.assertAlmostEqual(progress['fraction'], 0.95)
        self.assertIsNone(progress['eta'])

    def test_downloaded_beyond_the_size_is_capped(self):
        # Sizes from the format list are estimates; the download can run over.
        progress = bridge._overall_progress([900, 100], 0, 1200, 900, {})
        self.assertEqual(progress['downloaded'], 900)
        self.assertAlmostEqual(progress['fraction'], 0.9)

    def test_unknown_sizes_count_each_stream_the_same(self):
        progress = bridge._overall_progress([None, None], 1, 30, 60, {'speed': 10, 'eta': 3})
        self.assertAlmostEqual(progress['fraction'], 0.75)
        self.assertEqual(progress['downloaded'], 30)
        self.assertEqual(progress['total'], 60)
        self.assertEqual(progress['eta'], 3)

    def test_nothing_known_has_no_fraction(self):
        progress = bridge._overall_progress([None], 0, 1234, None, {})
        self.assertIsNone(progress['fraction'])
        self.assertEqual(progress['downloaded'], 1234)
        self.assertIsNone(progress['total'])

    def test_fraction_stays_between_0_and_1(self):
        progress = bridge._overall_progress([None], 0, 200, 100, {})
        self.assertEqual(progress['fraction'], 1.0)


class ThumbnailURLsTests(unittest.TestCase):
    def test_best_first_after_the_main_thumbnail(self):
        info = {
            'thumbnail': 'https://i.ytimg.com/vi/x/maxresdefault.jpg',
            # Worst to best, as yt-dlp sorts them.
            'thumbnails': [
                {'url': 'https://i.ytimg.com/vi/x/default.jpg'},
                {'url': 'https://i.ytimg.com/vi/x/mqdefault.jpg'},
                {'url': 'https://i.ytimg.com/vi/x/hqdefault.jpg'},
                {'url': 'https://i.ytimg.com/vi/x/maxresdefault.jpg'},
            ],
        }
        self.assertEqual(bridge._thumbnail_urls(info), [
            'https://i.ytimg.com/vi/x/maxresdefault.jpg',
            'https://i.ytimg.com/vi/x/hqdefault.jpg',
            'https://i.ytimg.com/vi/x/mqdefault.jpg',
            'https://i.ytimg.com/vi/x/default.jpg',
        ])

    def test_limit(self):
        info = {'thumbnails': [{'url': f'https://example.com/{n}.jpg'} for n in range(10)]}
        self.assertEqual(bridge._thumbnail_urls(info, limit=2),
                         ['https://example.com/9.jpg', 'https://example.com/8.jpg'])

    def test_skips_missing_and_non_http_urls(self):
        info = {'thumbnails': [{'url': 'data:image/png;base64,AAAA'}, {'id': 'no-url'},
                               {'url': 'https://example.com/a.jpg'}]}
        self.assertEqual(bridge._thumbnail_urls(info), ['https://example.com/a.jpg'])

    def test_no_thumbnails(self):
        self.assertEqual(bridge._thumbnail_urls({}), [])
        self.assertEqual(bridge._thumbnail_urls({'thumbnails': None}), [])


def _subtitle(ext, url=None):
    return {'ext': ext, 'url': url or f'https://example.com/subtitles.{ext}'}


class OriginalLanguageTests(unittest.TestCase):
    def test_from_the_audio_format(self):
        formats = [{'vcodec': 'avc1', 'acodec': 'none', 'language': 'en'},
                   {'vcodec': 'none', 'acodec': 'mp4a.40.2', 'language': 'fr'}]
        self.assertEqual(bridge._original_language({'language': 'de'}, formats), 'fr')

    def test_ignores_video_only_formats(self):
        formats = [{'vcodec': 'avc1', 'acodec': 'none', 'language': 'en'}]
        self.assertIsNone(bridge._original_language({}, formats))

    def test_from_youtubes_original_captions(self):
        info = {'automatic_captions': {'de': [_subtitle('json3')], 'ja-orig': [_subtitle('json3')],
                                       'ja': [_subtitle('json3')]}}
        formats = [{'vcodec': 'none', 'acodec': 'opus'}]
        self.assertEqual(bridge._original_language(info, formats), 'ja')

    def test_from_the_video_info(self):
        self.assertEqual(bridge._original_language({'language': 'es'}, [{}]), 'es')

    def test_unknown(self):
        self.assertIsNone(bridge._original_language({}, [{}]))


class ChooseSubtitlesTests(unittest.TestCase):
    def test_own_subtitles_first(self):
        info = {'subtitles': {'en': [_subtitle('vtt')]},
                'automatic_captions': {'en-orig': [_subtitle('json3')]}}
        self.assertEqual(bridge._choose_subtitles(info, 'en'), ('en', _subtitle('vtt'), False))

    def test_best_format(self):
        info = {'subtitles': {'en': [_subtitle('vtt'), _subtitle('ttml'), _subtitle('srt'), _subtitle('json3')]}}
        self.assertEqual(bridge._choose_subtitles(info, 'en')[1]['ext'], 'json3')

    def test_unreadable_formats_only(self):
        info = {'subtitles': {'en': [_subtitle('ttml'), _subtitle('srv3')]}}
        self.assertIsNone(bridge._choose_subtitles(info, 'en'))

    def test_subtitles_with_data_instead_of_a_url(self):
        subtitle = {'ext': 'vtt', 'data': 'WEBVTT\n'}
        self.assertEqual(bridge._choose_subtitles({'subtitles': {'en': [subtitle]}}, 'en'), ('en', subtitle, False))
        self.assertIsNone(bridge._choose_subtitles({'subtitles': {'en': [{'ext': 'vtt'}]}}, 'en'))

    def test_regional_variants(self):
        info = {'subtitles': {'en-GB': [_subtitle('vtt', 'gb')], 'en-US': [_subtitle('vtt', 'us')],
                              'fr': [_subtitle('vtt', 'fr')]}}
        language, subtitle, automatic = bridge._choose_subtitles(info, 'en')
        self.assertEqual(language, 'en')
        self.assertIn(subtitle['url'], ('gb', 'us'))
        self.assertFalse(automatic)

    def test_the_bare_language_before_its_variants(self):
        info = {'subtitles': {'pt-BR': [_subtitle('vtt', 'br')], 'pt': [_subtitle('vtt', 'pt')]}}
        self.assertEqual(bridge._choose_subtitles(info, 'pt')[1]['url'], 'pt')

    def test_a_regional_language_matches_its_base(self):
        info = {'subtitles': {'en': [_subtitle('vtt')]}}
        self.assertEqual(bridge._choose_subtitles(info, 'en-US'), ('en', _subtitle('vtt'), False))

    def test_automatic_captions_in_the_spoken_language(self):
        info = {'subtitles': {'fr': [_subtitle('vtt')]},
                'automatic_captions': {'en': [_subtitle('json3', 'en')], 'en-orig': [_subtitle('json3', 'orig')],
                                       'de': [_subtitle('json3', 'de')]}}
        self.assertEqual(bridge._choose_subtitles(info, 'en'), ('en', _subtitle('json3', 'orig'), True))

    def test_never_a_translation(self):
        # YouTube translates its automatic captions into every language: they aren't the video's.
        info = {'automatic_captions': {'en': [_subtitle('json3')], 'en-orig': [_subtitle('json3')]}}
        self.assertIsNone(bridge._choose_subtitles(info, 'fr'))

    def test_live_chat_isnt_subtitles(self):
        info = {'subtitles': {'live_chat': [_subtitle('json')]}}
        self.assertIsNone(bridge._choose_subtitles(info, None))
        self.assertIsNone(bridge._choose_subtitles(info, 'en'))

    def test_unknown_language_with_a_single_language(self):
        info = {'subtitles': {'it': [_subtitle('srt')], 'live_chat': [_subtitle('json')]}}
        self.assertEqual(bridge._choose_subtitles(info, None), ('it', _subtitle('srt'), False))

    def test_unknown_language_with_several_languages(self):
        info = {'subtitles': {'it': [_subtitle('srt')], 'en': [_subtitle('srt')]}}
        self.assertIsNone(bridge._choose_subtitles(info, None))

    def test_undetermined_language_has_no_automatic_captions(self):
        info = {'automatic_captions': {'und': [_subtitle('json3')], 'und-orig': [_subtitle('json3')]}}
        self.assertIsNone(bridge._choose_subtitles(info, 'und'))

    def test_nothing(self):
        self.assertIsNone(bridge._choose_subtitles({}, 'en'))
        self.assertIsNone(bridge._choose_subtitles({'subtitles': None, 'automatic_captions': None}, 'en'))


class JSON3CuesTests(unittest.TestCase):
    def test_events_with_segments(self):
        text = json.dumps({'events': [
            # The first event sets the window up and has no text.
            {'tStartMs': 0, 'dDurationMs': 60000, 'id': 1, 'wpWinPosId': 1},
            {'tStartMs': 1000, 'dDurationMs': 2500, 'segs': [{'utf8': 'Hello'}, {'utf8': ' there', 'tOffsetMs': 400}]},
            {'tStartMs': 4000, 'dDurationMs': 1000, 'aAppend': 1, 'segs': [{'utf8': '\n'}]},
            {'tStartMs': 5000, 'dDurationMs': 0, 'segs': [{'utf8': 'No duration'}]},
            {'tStartMs': 6000, 'dDurationMs': 1500, 'segs': [{'utf8': ' Café & co '}]},
        ]})
        self.assertEqual(bridge._subtitle_cues('json3', text),
                         [(1.0, 3.5, 'Hello there'), (6.0, 7.5, 'Café & co')])

    def test_overlapping_lines_end_when_the_next_one_starts(self):
        # Automatic captions keep each line up until the one after next.
        text = json.dumps({'events': [
            {'tStartMs': 0, 'dDurationMs': 4000, 'segs': [{'utf8': 'one'}]},
            {'tStartMs': 2000, 'dDurationMs': 4000, 'segs': [{'utf8': 'two'}]},
            {'tStartMs': 7000, 'dDurationMs': 1000, 'segs': [{'utf8': 'three'}]},
        ]})
        self.assertEqual(bridge._subtitle_cues('json3', text),
                         [(0.0, 2.0, 'one'), (2.0, 6.0, 'two'), (7.0, 8.0, 'three')])

    def test_no_events(self):
        self.assertEqual(bridge._subtitle_cues('json3', '{}'), [])
        self.assertEqual(bridge._subtitle_cues('json3', '{"events": null}'), [])


class SubRipCuesTests(unittest.TestCase):
    def test_blocks(self):
        text = ('1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Hello</i>\r\nworld\r\n\r\n'
                '2\r\n00:01:02,250 --> 00:01:04,000\r\nTom &amp; Jerry\r\n\r\n'
                '3\r\n01:00:00,000 --> 01:00:01,000\r\n<font color="#ffffff">  Late  </font>\r\n')
        self.assertEqual(bridge._subtitle_cues('srt', text), [
            (1.0, 2.5, 'Hello\nworld'),
            (62.25, 64.0, 'Tom & Jerry'),
            (3600.0, 3601.0, 'Late'),
        ])

    def test_skips_empty_and_backwards_cues(self):
        text = ('1\n00:00:01,000 --> 00:00:02,000\n\n\n'
                '2\n00:00:05,000 --> 00:00:04,000\nBackwards\n\n'
                '3\n00:00:06,000 --> 00:00:07,000\n<b></b>\n\n'
                '4\nnot a time --> either\nText\n\n'
                '5\n00:00:08,000 --> 00:00:09,000\nKept\n')
        self.assertEqual(bridge._subtitle_cues('srt', text), [(8.0, 9.0, 'Kept')])

    def test_blank_lines_with_spaces_separate_blocks(self):
        text = '00:00:01,000 --> 00:00:02,000\nOne\n  \n00:00:03,000 --> 00:00:04,000\nTwo\n'
        self.assertEqual(bridge._subtitle_cues('srt', text), [(1.0, 2.0, 'One'), (3.0, 4.0, 'Two')])


class WebVTTCuesTests(unittest.TestCase):
    def test_cues(self):
        text = '\n'.join([
            'WEBVTT',
            'Kind: captions',
            'Language: en',
            '',
            'NOTE This is a comment',
            '',
            'STYLE',
            '::cue { color: white; }',
            '',
            'intro',
            '00:00:00.500 --> 00:00:02.000 align:start position:0%',
            '<v Speaker>Hi, <c.yellow>there</c>.</v>',
            '',
            # Minutes and seconds only, as WebVTT allows.
            '00:03.000 --> 00:04.250',
            'Short &lt;form&gt;',
            '',
            '01:02:03.004 --> 01:02:04.000',
            '<00:00:00.100><c> word</c><00:00:00.200><c> by word</c>',
            '',
        ])
        self.assertEqual(bridge._subtitle_cues('vtt', text), [
            (0.5, 2.0, 'Hi, there.'),
            (3.0, 4.25, 'Short <form>'),
            (3723.004, 3724.0, 'word by word'),
        ])

    def test_header_only(self):
        self.assertEqual(bridge._subtitle_cues('vtt', 'WEBVTT\n\n'), [])


class SubRipTests(unittest.TestCase):
    def test_writes_numbered_cues(self):
        cues = [(0.5, 2.0, 'Hi'), (61.25, 3661.9995, 'Two\nlines')]
        self.assertEqual(bridge._subrip(cues),
                         '1\n00:00:00,500 --> 00:00:02,000\nHi\n\n'
                         '2\n00:01:01,250 --> 01:01:02,000\nTwo\nlines\n')

    def test_no_cues(self):
        self.assertEqual(bridge._subrip([]), '')

    def test_round_trip(self):
        cues = [(1.0, 2.5, 'Hello\nworld'), (3723.004, 3724.0, 'Tom & Jerry')]
        self.assertEqual(bridge._subtitle_cues('srt', bridge._subrip(cues)), cues)

    def test_from_youtube_json3(self):
        text = json.dumps({'events': [
            {'tStartMs': 0, 'dDurationMs': 4000, 'segs': [{'utf8': 'one'}]},
            {'tStartMs': 2000, 'dDurationMs': 2000, 'segs': [{'utf8': 'two'}]},
        ]})
        self.assertEqual(bridge._subrip(bridge._subtitle_cues('json3', text)),
                         '1\n00:00:00,000 --> 00:00:02,000\none\n\n'
                         '2\n00:00:02,000 --> 00:00:04,000\ntwo\n')


class WithYtDlpTests(EmitTestCase):
    """The helpers on an info dict as the pinned yt-dlp processes it (no network): what they
    assume of yt-dlp's output still holds."""

    def process(self, info):
        from yt_dlp import YoutubeDL

        # The bridge's logger, as in the app: anything yt-dlp logs goes through emit.
        with YoutubeDL({'format': 'bv*+ba/b', 'logger': bridge._Logger('test')}) as ydl:
            return ydl.process_ie_result(info, download=False)

    def video_info(self):
        return {
            'id': 'abc123',
            'title': 'A video',
            'extractor': 'youtube',
            'extractor_key': 'Youtube',
            'webpage_url': 'https://www.youtube.com/watch?v=abc123',
            'thumbnail': 'https://i.ytimg.com/vi/abc123/maxresdefault.jpg',
            # In no particular order: yt-dlp sorts them.
            'thumbnails': [
                {'url': 'https://i.ytimg.com/vi/abc123/hqdefault.jpg', 'width': 480, 'height': 360},
                {'url': 'https://i.ytimg.com/vi/abc123/maxresdefault.jpg', 'width': 1280, 'height': 720},
                {'url': 'https://i.ytimg.com/vi/abc123/default.jpg', 'width': 120, 'height': 90},
            ],
            'formats': [
                {'format_id': '140', 'url': 'https://example.com/140', 'ext': 'm4a', 'protocol': 'https',
                 'vcodec': 'none', 'acodec': 'mp4a.40.2', 'abr': 128, 'language': 'de', 'filesize': 1000},
                {'format_id': '137', 'url': 'https://example.com/137', 'ext': 'mp4', 'protocol': 'https',
                 'vcodec': 'avc1.640028', 'acodec': 'none', 'height': 1080, 'width': 1920, 'filesize': 9000},
            ],
            'automatic_captions': {
                'de-orig': [{'ext': 'json3', 'url': 'https://example.com/de-orig.json3'},
                            {'ext': 'vtt', 'url': 'https://example.com/de-orig.vtt'}],
                'en': [{'ext': 'json3', 'url': 'https://example.com/en.json3'}],
            },
        }

    def test_thumbnails_best_first(self):
        info = self.process(self.video_info())
        self.assertEqual(bridge._thumbnail_urls(info), [
            'https://i.ytimg.com/vi/abc123/maxresdefault.jpg',
            'https://i.ytimg.com/vi/abc123/hqdefault.jpg',
            'https://i.ytimg.com/vi/abc123/default.jpg',
        ])

    def test_subtitles_in_the_audio_language(self):
        info = self.process(self.video_info())
        formats = info['requested_formats']
        self.assertEqual([selected['format_id'] for selected in formats], ['137', '140'])
        language = bridge._original_language(info, formats)
        self.assertEqual(language, 'de')
        self.assertEqual(bridge._choose_subtitles(info, language),
                         ('de', {'ext': 'json3', 'url': 'https://example.com/de-orig.json3'}, True))

    def test_progress_from_the_selected_sizes(self):
        info = self.process(self.video_info())
        sizes = [selected.get('filesize') for selected in info['requested_formats']]
        progress = bridge._overall_progress(sizes, 1, 500, 1000, {})
        self.assertAlmostEqual(progress['fraction'], 0.95)

    def test_logs_go_to_the_app(self):
        from yt_dlp import YoutubeDL

        with YoutubeDL({'logger': bridge._Logger('test')}) as ydl:
            ydl.report_warning('Something is off')
        self.assertIn({'job': 'test', 'type': 'log', 'level': 'warning', 'message': 'Something is off'},
                      self.events)

    def test_describe_error(self):
        from yt_dlp.utils import DownloadError

        error = DownloadError('ERROR: \x1b[0;31m[youtube] abc123: Video unavailable\x1b[0m')
        self.assertEqual(bridge._describe_error(error), '[youtube] abc123: Video unavailable')


if __name__ == '__main__':
    unittest.main()
