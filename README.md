# Dolphin

Download videos from the web on iPhone, iPad and Mac, powered by [yt-dlp](https://github.com/yt-dlp/yt-dlp).

<p align="center">
  <img src="docs/images/ipad.png" width="560" alt="Dolphin on iPad, with a row of downloaded videos and one still downloading">
  <img src="docs/images/iphone.png" width="193" alt="Dolphin on iPhone, with a library of downloaded videos and one still downloading">
</p>

## Features

- **Paste a link**, or share a page to Dolphin from Safari, YouTube or any other app.
- **Up to 4K** on recent devices, or choose a lower resolution.
- **Audio only**, as M4A.
- **Subtitles** in the video's language, as SRT.
- **Background downloads**, with progress in a Live Activity.
- **A library** of your downloads: preview them, share them, or drag them into other apps.

Requires iOS, iPadOS or macOS 26.

## Install

- **AltStore Classic:** add the source `https://github.com/nicolapps/dolphin/releases/download/altstore/altstore.json`.
- **AltStore PAL** (EU): add the source `https://github.com/nicolapps/dolphin/releases/download/altstore/altstore-pal.json`.

## Development

```sh
just bootstrap   # download Python and yt-dlp
just run         # build and launch the Mac app
just test        # run the Python tests
```

Then open `dolphin.xcodeproj` in Xcode to run it on iOS. See [docs/development.md](docs/development.md) for more on building, and [docs/ci-cd.md](docs/ci-cd.md) and [docs/altstore.md](docs/altstore.md) for CI, TestFlight and AltStore.
