# Development

How to build Dolphin and work on it. For CI and TestFlight, see [ci-cd.md](ci-cd.md); for AltStore, [altstore.md](altstore.md).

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
