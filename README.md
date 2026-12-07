# dolphin

A SwiftUI app for iPhone, iPad and Mac (iOS, iPadOS and macOS 26 or later), built from a single multiplatform target, that downloads videos with an embedded copy of [yt-dlp](https://github.com/yt-dlp/yt-dlp).

Not for the App Store: Apple doesn't allow apps like this one. Install it from Xcode, TestFlight or [AltStore](docs/altstore.md) (AltStore Classic anywhere, AltStore PAL in the EU).

## Using it

Paste a link into the bar at the top of the window (at the bottom of the screen on iPhone) and press Return. On the Mac and iPad, you can also drop links from a browser anywhere on the window. ⌘L puts the cursor in the link field.

From other apps, share a page or a link to **Dolphin** in the share sheet (Safari, YouTube, …) or, on the Mac, in the Share menu. The share sheet shows a preview of the link and the same options as the link field (on iPhone and iPad, they're the same settings: changing one changes the other), and **Download** opens Dolphin, which starts the download. On iPhone and iPad, an extension isn't meant to open its app, so Dolphin uses a workaround App Review wouldn't allow; if it ever stops working, the link waits and starts downloading as soon as you open Dolphin. Links of the form `dolphin://download?url=<link>` start a download too, from Shortcuts for example, with the link field's options unless the link gives its own (`&audio=1`, `&subtitles=1`, `&resolution=1080`, `&h264=1`).

Dolphin downloads the best video there is in H.264 (see *No ffmpeg* below), or in AV1 when that's a higher resolution and the device decodes AV1 in hardware: Macs with an M3 or later, and iPhones and iPads with an A17 Pro, M4 or later. That's how YouTube's 1440p and 4K come through. AV1 files only play on devices that decode AV1, so a 4K file from a recent Mac won't play on an older iPhone or an Intel Mac; everything up to 1080p stays H.264, which plays everywhere. Next to the link field (or under it, on an iPhone), options that Dolphin remembers. They show up with the download button once there's a link in the field, or, on iPhone and iPad, as soon as you tap the field:

- **Quality** (the button that reads *Best*) caps the resolution: 4K and 1440p (on devices that decode AV1), 1080p, 720p or 480p. If a video has nothing that small, Dolphin downloads the best there is. On devices that decode AV1, it also chooses the format: *Highest Resolution* takes AV1 above 1080p, *Most Compatible* keeps to H.264, up to 1080p, for files to send to other devices.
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
- **No ffmpeg**: yt-dlp picks H.264 video and AAC audio in MP4 containers, and `MediaMerger.swift` combines the two streams with AVFoundation, without re-encoding. YouTube serves resolutions above 1080p only in VP9 and AV1, so on devices that decode AV1 in hardware (`VideoDecoding.swift` asks VideoToolbox, and the app passes the answer in each job), `dolphin_bridge.py` takes AV1 in MP4 instead when it's a higher resolution than the best H.264 stream; it merges the same way. Elsewhere, YouTube stops at 1080p, in exchange for files that play on every Apple device.
- **Files** go to Downloads on the Mac, and to the app's folder in the Files app on iOS.
- **Subtitles**: `dolphin_bridge.py` tells the video's language from its audio track (or YouTube's original-language captions), picks the subtitles in it from what yt-dlp found, downloads them with yt-dlp's networking, and turns them into SubRip (from SubRip, WebVTT or YouTube's JSON, whose automatic captions it shows a line at a time).
- **Thumbnails** are the site's own, which `dolphin_bridge.py` reports as soon as yt-dlp has read the video's details (`Thumbnails.swift` fetches the best one that exists), or else a frame from the downloaded video.
- **The share extension** (`ShareExtension/`, one target for iOS and macOS) only finds the link in what's shared: downloads need the embedded Python, far more memory than an extension may use, and must outlive the share sheet. On the Mac, an extension can open its app, so it opens a `dolphin://download?url=…` link with Dolphin. On iOS it isn't meant to, so it leaves the link and its options in a folder of the app group that it shares with the app (`group.dev.ettlin.nicolas.dolphin`), and Dolphin downloads what's there whenever it becomes active, or right away when the extension signals it with a Darwin notification. Then it opens Dolphin anyway, by calling `openURL:options:completionHandler:` on the extension process's application object through the Objective-C runtime. The download options live in the app group's defaults on iOS, so the share sheet and the link field share them. See `Shared/SharedLinks.swift`, which both targets compile.
- **The interface** is SwiftUI with Liquid Glass: `ContentView.swift` lays out the library grid under the composer bar (`Views/ComposerBar.swift`), and `Views/DownloadCard.swift` is a download, which drags out as its file once finished.

## Development

Python and the Python packages aren't in the repository: `just bootstrap` downloads pinned versions into `Support/` (see `scripts/bootstrap-python.sh`, where the versions and checksums are). yt-dlp keeps up with sites that change, so it needs updating often: a scheduled workflow opens a pull request when there's a new release (see [docs/ci-cd.md](docs/ci-cd.md)), and `just update-yt-dlp` does the same locally, pinning the latest yt-dlp, the `yt-dlp-ejs` it requires and the latest certifi.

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

Every push to `main` is built in CI and uploaded to TestFlight for iOS and macOS. See [docs/ci-cd.md](docs/ci-cd.md) to set up the App Store Connect key (`just setup-testflight`). It's also packaged for AltStore Classic, and versions Apple notarizes can be published to AltStore PAL: see [docs/altstore.md](docs/altstore.md) (`just ipa` builds the IPA locally).
