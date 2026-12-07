# AltStore

Dolphin can't be on the App Store, but it can be installed with [AltStore](https://altstore.io), in two ways:

- **AltStore Classic**, anywhere. AltStore signs the app on each device with the user's own Apple ID, so Apple reviews nothing. A free Apple ID's apps stop opening after 7 days unless AltStore refreshes them, which needs AltServer running on a computer on the same network. A free Apple ID can also have only 3 such apps at once, and register 10 App IDs a week: Dolphin takes 2, the app and its share extension.
- **AltStore PAL**, in the EU only. Apple notarizes each version (a lighter review than the App Store's) and signs it; it installs like an App Store app and doesn't expire.

Each has its own *source*: a JSON file listing the app's versions, whose URL users add in AltStore. Both are published on GitHub Releases, in the release tagged `altstore`:

| | Source URL |
| --- | --- |
| AltStore Classic | `https://github.com/nicolapps/dolphin/releases/download/altstore/altstore.json` |
| AltStore PAL | `https://github.com/nicolapps/dolphin/releases/download/altstore/altstore-pal.json` |

AltStore downloads them, and the builds they point to, without signing in to GitHub, so **the repository has to be public** for either to work. (A private repository's releases can't be downloaded anonymously. To keep the code private, publish to a second, public repository instead: change `GH_REPO` in the workflows, and give them a token for that repository.)

The sources' text, such as the description and the tint color, is in `altstore/source.json`. `scripts/altstore.py` writes each source from it, with the versions, the icon's URL and the app's permissions (the keys of the entitlements files and the usage descriptions of the Info.plists), which AltStore checks: it refuses to install an app that asks for more than its source lists. Each source keeps the last 10 versions, newest first.

## What the app does differently under AltStore Classic

AltStore registers the app and its app group under identifiers of its own, with the user's team ID added (`dev.ettlin.nicolas.dolphin.ABCDE12345`, `group.dev.ettlin.nicolas.dolphin.ABCDE12345`), because identifiers are unique across all teams. So:

- **The app group** isn't hard-coded: `Shared/AppGroup.swift` takes the one AltStore lists in the Info.plist (`ALTAppGroups`), or else the one in the bundle's provisioning profile, or else the original. Without it, the share extension would have nowhere to leave links, and the share sheet and the app wouldn't share the download options.
- **Background downloads**: the system only runs a continued processing task whose identifier starts with the app's bundle ID and is allowed by the Info.plist. Xcode writes the bundle ID into the Info.plist at build time, and AltStore doesn't update it, so besides `dev.ettlin.nicolas.dolphin.downloads.*`, it allows `dev.ettlin.nicolas.dolphin.*`, which also covers `dev.ettlin.nicolas.dolphin.ABCDE12345.downloads.<UUID>`.

AltStore PAL installs the build Apple signed, with the original identifiers.

A TestFlight build and an AltStore Classic build can be installed side by side, as two apps. They both answer `dolphin://` links, so a link shared from one's share extension can open the other app; it then waits in the first app's inbox until you open that one.

## AltStore Classic

On every push to `main`, the `altstore` job of `ci.yml` archives the app without signing it, then `scripts/package-ipa.sh` signs it ad hoc (no certificate) with the entitlements files, which AltStore reads to know the app needs an app group, and zips it as `Dolphin.ipa`. The IPA is kept as an artifact of the run for 30 days.

To publish, set the repository variable `ALTSTORE_RELEASES` to `true` (once the repository is public):

```sh
gh variable set ALTSTORE_RELEASES --body true
```

From then on, the job also creates a release per build (`build-<build number>`) with the IPA, and adds the build to `altstore.json` (`scripts/publish-altstore.sh classic`). The version's notes in AltStore are the commit's subject. The build number is the same as TestFlight's for the same commit.

`just ipa` builds the same IPA on your Mac, at `build/Dolphin.ipa`, to install with AltStore's *My Apps › +*, or with AltServer.

## AltStore PAL

### Once

1. **Accept Apple's terms for alternative distribution** in App Store Connect (the Account Holder): *Business*, the *Alternative Terms Addendum for Apps in the EU*.
2. **Set up alternative distribution for AltStore PAL** in App Store Connect, as [AltStore's guide for developers](https://faq.altstore.io/developers) describes. This is how Apple lets AltStore fetch the packages it makes for Dolphin.
3. **Set the `ALTSTORE_PAL_MARKETPLACE_ID` variable** to the app's Apple ID, from App Store Connect › dolphin › *App Information* › *Apple ID*:

   ```sh
   gh variable set ALTSTORE_PAL_MARKETPLACE_ID --body 1234567890
   ```

The workflow uses the App Store Connect API key the TestFlight jobs already use (`just setup-testflight`).

### For each version

1. The TestFlight job uploads every build to App Store Connect, so there's nothing to build. In App Store Connect, on the app's iOS page, create the version for alternative distribution, choose the build, and **submit it for notarization**.
2. Once Apple's email says it accepted it, run the workflow with the version:

   ```sh
   gh workflow run altstore-pal.yml -f version=1.0
   ```

   It finds the alternative distribution package (ADP) Apple made for the version with the App Store Connect API, asks AltStore to fetch it from Apple, downloads it from AltStore, and publishes its files unchanged (the manifest, Apple's signature and an encrypted IPA per kind of device) in a release `altstore-pal-<version>-<build>`, then adds the version to `altstore-pal.json` (`scripts/publish-altstore.sh pal`). If App Store Connect's API doesn't give the package's ID, pass it yourself with `-f adp_id=…`, and the notes to show in AltStore with `-f description=…`.

### Notarization

Notarization checks a part of the App Review Guidelines, on security, privacy and the device's integrity, not what an app is for. That part includes guideline 2.5.1, *only public APIs*, and the share extension opens Dolphin through a private API (`openURL:options:completionHandler:` on the extension's application object, see `ShareExtension/ShareViewController.swift`). If Apple refuses a version for that, take out the workaround: the shared link then waits in the inbox until you open Dolphin, as it already does when the workaround fails. The PAL build is the TestFlight build, so the change applies to both.
