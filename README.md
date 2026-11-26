# dolphin

A SwiftUI app for iPhone, iPad and Mac (iOS, iPadOS and macOS 26 or later), built from a single multiplatform target.

## Development

Open `dolphin.xcodeproj` in Xcode and run the *dolphin* scheme on a Mac or an iOS destination. With [just](https://github.com/casey/just):

```sh
just build       # Mac app
just build-ios   # iOS app, for the simulator
just run         # build and launch the Mac app
```

Every push to `main` is built in CI and uploaded to TestFlight for iOS and macOS. See [docs/ci-cd.md](docs/ci-cd.md) to set up the App Store Connect key (`just setup-testflight`).
