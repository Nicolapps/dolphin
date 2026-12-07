# Development

How Dolphin is built, and how to work on it. For CI and TestFlight, see [ci-cd.md](ci-cd.md); for AltStore, [altstore.md](altstore.md).

## How it works

- **Python**: the app embeds CPython 3.14 from BeeWare's [Python-Apple-support](https://github.com/beeware/Python-Apple-support) (`PythonRuntime.swift`) and runs yt-dlp as ordinary Python code, on a thread of its own. `python/dolphin_bridge.py` is the glue: Swift sends it jobs, and it reports progress and results back through C callbacks.
- **JavaScript**: yt-dlp needs a JavaScript runtime to solve YouTube's signature challenges, and normally starts Deno or Node for it, which iOS doesn't allow. `python/dolphin_jsc.py` is a yt-dlp challenge provider that hands the same solver script (from the `yt-dlp-ejs` package) to JavaScriptCore instead (`JavaScriptEngine.swift`).
- **No ffmpeg**: yt-dlp picks H.264 video and AAC audio in MP4 containers, and `MediaMerger.swift` combines the two streams with AVFoundation, without re-encoding. YouTube serves resolutions above 1080p only in VP9 and AV1, so on devices that decode AV1 in hardware (`VideoDecoding.swift` asks VideoToolbox, and the app passes the answer in each job), `dolphin_bridge.py` takes AV1 in MP4 instead when it's a higher resolution than the best H.264 stream; it merges the same way. Elsewhere, YouTube stops at 1080p, in exchange for files that play on every Apple device.
- **Files** go to Downloads on the Mac, and to the app's folder in the Files app on iOS.
- **Subtitles**: `dolphin_bridge.py` tells the video's language from its audio track (or YouTube's original-language captions), picks the subtitles in it from what yt-dlp found, downloads them with yt-dlp's networking, and turns them into SubRip (from SubRip, WebVTT or YouTube's JSON, whose automatic captions it shows a line at a time).
- **Thumbnails** are the site's own, which `dolphin_bridge.py` reports as soon as yt-dlp has read the video's details (`Thumbnails.swift` fetches the best one that exists), or else a frame from the downloaded video.
- **The share extension** (`ShareExtension/`, one target for iOS and macOS) only finds the link in what's shared: downloads need the embedded Python, far more memory than an extension may use, and must outlive the share sheet. On the Mac, an extension can open its app, so it opens a `dolphin://download?url=…` link with Dolphin. On iOS it isn't meant to, so it leaves the link and its options in a folder of the app group that it shares with the app (`group.dev.ettlin.nicolas.dolphin`), and Dolphin downloads what's there whenever it becomes active, or right away when the extension signals it with a Darwin notification. Then it opens Dolphin anyway, by calling `openURL:options:completionHandler:` on the extension process's application object through the Objective-C runtime. The download options live in the app group's defaults on iOS, so the share sheet and the link field share them. See `Shared/SharedLinks.swift`, which both targets compile.
- **The interface** is SwiftUI with Liquid Glass: `ContentView.swift` lays out the library grid under the composer bar (`Views/ComposerBar.swift`), and `Views/DownloadCard.swift` is a download, which drags out as its file once finished.


## Building

Python and the Python packages aren't in the repository: `just bootstrap` downloads pinned versions into `Support/` (see `scripts/bootstrap-python.sh`, where the versions and checksums are). yt-dlp keeps up with sites that change, so it needs updating often: a scheduled workflow opens a pull request when there's a new release (see [ci-cd.md](ci-cd.md)), and `just update-yt-dlp` does the same locally, pinning the latest yt-dlp, the `yt-dlp-ejs` it requires and the latest certifi.

The format selection has tests, with made-up format lists, to run against the pinned yt-dlp (`pip install yt-dlp==<version>` in a virtual environment): `python -m unittest discover tests`.

Then open `dolphin.xcodeproj` in Xcode and run the *dolphin* scheme on a Mac or an iOS destination. The *Embed Python* build phase (`scripts/embed-python.sh`) copies the standard library, the packages and `python/` into the app. With [just](https://github.com/casey/just):

```sh
just bootstrap   # download Python and yt-dlp (the build recipes do it too)
just build       # Mac app
just build-ios   # iOS app, for the simulator
just run         # build and launch the Mac app
just test        # test the Python bridge
```

`just test` runs the tests in `tests/` (with `unittest`) for `python/dolphin_bridge.py`'s helpers: download progress, thumbnails, and choosing, reading and writing subtitles. It needs only `python3` (the app embeds 3.14, which CI tests with) and downloads the pinned yt-dlp, yt-dlp-ejs and certifi wheels into `build/python-packages/`, without Xcode, so it runs on Linux too. Arguments go to unittest: `just test -k SubRip`.

Every push to `main` is built in CI and uploaded to TestFlight for iOS and macOS. See [ci-cd.md](ci-cd.md) to set up the App Store Connect key (`just setup-testflight`). It's also packaged for AltStore Classic, and versions Apple notarizes can be published to AltStore PAL: see [altstore.md](altstore.md) (`just ipa` builds the IPA locally).
