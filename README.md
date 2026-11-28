# dolphin

A SwiftUI app for iPhone, iPad and Mac (iOS, iPadOS and macOS 26 or later), built from a single multiplatform target, that downloads videos with an embedded copy of [yt-dlp](https://github.com/yt-dlp/yt-dlp).

Not for the App Store: Apple doesn't allow apps like this one. Install it from Xcode or TestFlight.

## Using it

Paste a link into the bar at the top of the window (at the bottom of the screen on iPhone) and press Return. On the Mac and iPad, you can also drop links from a browser anywhere on the window. ⌘L puts the cursor in the link field.

Dolphin downloads the best video there is in H.264 (see *No ffmpeg* below). Next to the link field, two toggles, which Dolphin remembers:

- **Audio only** (♪) downloads just the sound, as an M4A file.
- **Subtitles** (the speech bubble) also downloads subtitles in the language spoken in the video, never a translation: the video's own subtitles if it has some, automatic ones otherwise, such as YouTube's captions. They're saved as a SubRip file next to the video (`Title.mp4`, `Title.en.srt`), which players such as IINA and VLC, and video editors, pick up.

Each download is a card in the library, with the video's thumbnail and, while it downloads, its progress over the thumbnail: click the ring to cancel. Once a download is done, its thumbnail stands for the file:

- **Drag it** into Finder, Mail, Messages, Slack, a browser's upload field or an editor's timeline to use the file there.
- **Click it** to preview the file with Quick Look.
- **Right-click it** (long-press on iOS) to open it, show it in Finder or Files, share it, copy the file or its link, remove it from the list, or move it to the Trash (with its subtitles).

Finished downloads stay in the library between launches, with their thumbnails (in Application Support), until you remove them or move or delete their files.

## How it works

- **Python**: the app embeds CPython 3.14 from BeeWare's [Python-Apple-support](https://github.com/beeware/Python-Apple-support) (`PythonRuntime.swift`) and runs yt-dlp as ordinary Python code, on a thread of its own. `python/dolphin_bridge.py` is the glue: Swift sends it jobs, and it reports progress and results back through C callbacks.
- **JavaScript**: yt-dlp needs a JavaScript runtime to solve YouTube's signature challenges, and normally starts Deno or Node for it, which iOS doesn't allow. `python/dolphin_jsc.py` is a yt-dlp challenge provider that hands the same solver script (from the `yt-dlp-ejs` package) to JavaScriptCore instead (`JavaScriptEngine.swift`).
- **No ffmpeg**: yt-dlp picks H.264 video and AAC audio in MP4 containers, and `MediaMerger.swift` combines the two streams with AVFoundation, without re-encoding. That caps YouTube at 1080p (higher resolutions are VP9 or AV1 only), in exchange for files that play everywhere on Apple devices.
- **Files** go to Downloads on the Mac, and to the app's folder in the Files app on iOS.
- **Subtitles**: `dolphin_bridge.py` tells the video's language from its audio track (or YouTube's original-language captions), picks the subtitles in it from what yt-dlp found, downloads them with yt-dlp's networking, and turns them into SubRip (from SubRip, WebVTT or YouTube's JSON, whose automatic captions it shows a line at a time).
- **Thumbnails** are the site's own, which `dolphin_bridge.py` reports as soon as yt-dlp has read the video's details (`Thumbnails.swift` fetches the best one that exists), or else a frame from the downloaded video.
- **The interface** is SwiftUI with Liquid Glass: `ContentView.swift` lays out the library grid under the composer bar (`Views/ComposerBar.swift`), and `Views/DownloadCard.swift` is a download, which drags out as its file once finished.

## Development

Python and the Python packages aren't in the repository: `just bootstrap` downloads pinned versions into `Support/` (see `scripts/bootstrap-python.sh`, where the versions and checksums are). yt-dlp keeps up with sites that change, so it needs updating often: a scheduled workflow opens a pull request when there's a new release (see [docs/ci-cd.md](docs/ci-cd.md)), and `just update-yt-dlp` does the same locally, pinning the latest yt-dlp, the `yt-dlp-ejs` it requires and the latest certifi.

Then open `dolphin.xcodeproj` in Xcode and run the *dolphin* scheme on a Mac or an iOS destination. The *Embed Python* build phase (`scripts/embed-python.sh`) copies the standard library, the packages and `python/` into the app. With [just](https://github.com/casey/just):

```sh
just bootstrap   # download Python and yt-dlp (the build recipes do it too)
just build       # Mac app
just build-ios   # iOS app, for the simulator
just run         # build and launch the Mac app
just test        # test the Python bridge
```

`just test` runs the tests in `tests/` (with `unittest`) for `python/dolphin_bridge.py`'s helpers: download progress, thumbnails, and choosing, reading and writing subtitles. It needs only `python3` (the app embeds 3.14, which CI tests with) and downloads the pinned yt-dlp, yt-dlp-ejs and certifi wheels into `build/python-packages/`, without Xcode, so it runs on Linux too. Arguments go to unittest: `just test -k SubRip`.

Every push to `main` is built in CI and uploaded to TestFlight for iOS and macOS. See [docs/ci-cd.md](docs/ci-cd.md) to set up the App Store Connect key (`just setup-testflight`).
