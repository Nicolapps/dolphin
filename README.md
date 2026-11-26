# dolphin

A SwiftUI app for iPhone, iPad and Mac (iOS, iPadOS and macOS 26 or later), built from a single multiplatform target, that downloads videos with an embedded copy of [yt-dlp](https://github.com/yt-dlp/yt-dlp).

Not for the App Store: Apple doesn't allow apps like this one. Install it from Xcode or TestFlight.

## How it works

- **Python**: the app embeds CPython 3.14 from BeeWare's [Python-Apple-support](https://github.com/beeware/Python-Apple-support) (`PythonRuntime.swift`) and runs yt-dlp as ordinary Python code, on a thread of its own. `python/dolphin_bridge.py` is the glue: Swift sends it jobs, and it reports progress and results back through C callbacks.
- **JavaScript**: yt-dlp needs a JavaScript runtime to solve YouTube's signature challenges, and normally starts Deno or Node for it, which iOS doesn't allow. `python/dolphin_jsc.py` is a yt-dlp challenge provider that hands the same solver script (from the `yt-dlp-ejs` package) to JavaScriptCore instead (`JavaScriptEngine.swift`).
- **No ffmpeg**: yt-dlp picks H.264 video and AAC audio in MP4 containers, and `MediaMerger.swift` combines the two streams with AVFoundation, without re-encoding. That caps YouTube at 1080p (higher resolutions are VP9 or AV1 only), in exchange for files that play everywhere on Apple devices.
- **Files** go to Downloads on the Mac, and to the app's folder in the Files app on iOS.

## Development

Python and the Python packages aren't in the repository: `just bootstrap` downloads pinned versions into `Support/` (see `scripts/bootstrap-python.sh`, where the versions and checksums are). To update yt-dlp, change its version and hash there, along with the matching `yt-dlp-ejs`.

Then open `dolphin.xcodeproj` in Xcode and run the *dolphin* scheme on a Mac or an iOS destination. The *Embed Python* build phase (`scripts/embed-python.sh`) copies the standard library, the packages and `python/` into the app. With [just](https://github.com/casey/just):

```sh
just bootstrap   # download Python and yt-dlp (the build recipes do it too)
just build       # Mac app
just build-ios   # iOS app, for the simulator
just run         # build and launch the Mac app
```

Every push to `main` is built in CI and uploaded to TestFlight for iOS and macOS. See [docs/ci-cd.md](docs/ci-cd.md) to set up the App Store Connect key (`just setup-testflight`).
