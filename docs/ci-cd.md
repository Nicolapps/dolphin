# CI and TestFlight

All automation lives in `.github/workflows`.

| Workflow | Runs on | What it does |
| --- | --- | --- |
| `ci.yml` | pull requests, pushes to `main`, manual dispatch | Downloads Python and yt-dlp (`scripts/bootstrap-python.sh`), then Debug builds of the app for macOS and for the iOS simulator (unsigned). On `main` and manual runs, once the build passes, the `testflight` and `testflight-macos` jobs upload Release builds of the iOS and Mac apps to App Store Connect for TestFlight. |
| `workflow-lint.yml` | pull requests, pushes to `main` | Runs [actionlint](https://github.com/rhysd/actionlint) and [zizmor](https://docs.zizmor.sh) against the workflows themselves. |

The macOS jobs run on the `xcode-27` image, which is still a GitHub preview. The project itself is in the Xcode 26 format, so `macos-26` works too; move to `macos-27` once that image is generally available, and drop the label from `.github/actionlint.yaml`.

Dependabot (`.github/dependabot.yml`) keeps the SHA-pinned actions current with a weekly grouped PR.

## TestFlight

The app is a single multiplatform target (`dolphin`, bundle ID `dev.ettlin.nicolas.dolphin`) that builds for iPhone, iPad and Mac, and embeds a share extension, also multiplatform (`DolphinShare`, bundle ID `dev.ettlin.nicolas.dolphin.share`). The `testflight` job archives it for iOS and uploads it to App Store Connect, and the `testflight-macos` job does the same with a Mac App Store build. Once Apple has processed a build, usually within a few minutes to an hour, it is available to the app's internal testers in TestFlight. Both platforms are one app in App Store Connect, so they share the TestFlight testers and groups. The two jobs are independent: one failing doesn't stop the other.

- Version and build number: `MARKETING_VERSION` from the project (bump it in the project's build settings, not the target's, so that the app and the share extension keep the same version, as the App Store requires), and the commit count (`git rev-list --count HEAD`) as `CURRENT_PROJECT_VERSION`. It only goes up, as App Store Connect requires, and `just upload` and `just upload-ios` use it too. The short commit hash goes into the Info.plist as `GitCommit`. App Store Connect refuses a build number it has already seen, so re-running a job for a commit it has already uploaded fails at the upload; there's nothing to redo in that case.
- Export: `scripts/ExportOptions.plist`, the same file `just upload` and `just upload-ios` use.
- Signing: the archive is built unsigned, because xcodebuild can't use an API key to sign at archive time (Apple refuses it with *Authentication failed*). Each job then signs it locally, with no certificate, only to attach the entitlements, which an unsigned archive doesn't carry, in its *Add entitlements* step:
  - macOS: the App Sandbox entitlements, which the project sets with `ENABLE_APP_SANDBOX`, `ENABLE_USER_SELECTED_FILES`, `ENABLE_FILE_ACCESS_DOWNLOADS_FOLDER`, `ENABLE_OUTGOING_NETWORK_CONNECTIONS` and `RUNTIME_EXCEPTION_ALLOW_JIT`, and the App Sandbox alone for the share extension, which hands links to the app by opening a `dolphin://` link.
  - iOS: the app group `group.dev.ettlin.nicolas.dolphin`, which the app and the share extension share (the extension leaves shared links there for the app), from `dolphin/dolphin-iOS.entitlements` and `ShareExtension/ShareExtension-iOS.entitlements`. The export signs for real with the App Store Connect API key below: Xcode uses the team's cloud-managed distribution certificate and creates or updates the App Store provisioning profiles itself, so no certificate or profile is kept in the secrets.
- Export compliance: the app declares `ITSAppUsesNonExemptEncryption = NO`, so builds don't wait on the encryption question.

If you add capabilities (App Groups, iCloud, push notifications, …) or targets, the unsigned archive loses those entitlements too: add them to the *Add entitlements* steps of `testflight` and `testflight-macos`, and archive once from your Mac with your own Xcode account (`just upload-ios` and `just upload`) so the identifiers and app groups get registered, which the API key can't do.

### Setting it up

The jobs fail if any of their secrets is missing. `just setup-testflight` walks you through all of it on your Mac, with links, checks the key against Apple and uploads the secrets with the GitHub CLI. The steps, in short:

1. **Accept Apple's agreements.** App Store Connect refuses uploads with *A required agreement is missing or has expired* while an updated agreement is waiting. The team's Account Holder accepts it at [developer.apple.com/account](https://developer.apple.com/account) and, if anything is marked pending, under [Agreements, Tax, and Banking](https://appstoreconnect.apple.com/business).
2. **Create the app in App Store Connect, with iOS and macOS.** In [Apps](https://appstoreconnect.apple.com/apps), click + › *New App*, tick iOS and macOS, and pick the bundle ID `dev.ettlin.nicolas.dolphin`. If the bundle ID isn't offered, build the app once in Xcode with your team selected, which registers it, or [register it by hand](https://developer.apple.com/account/resources/identifiers/add/bundleId). The App Store page doesn't need to be filled in for TestFlight.
3. **Create an App Store Connect API key.** Under [Users and Access › Integrations › App Store Connect API](https://appstoreconnect.apple.com/access/integrations/api), choose *Team Keys*, then + with the **Admin** role. A lower role can upload but can't let Xcode create the distribution certificate and provisioning profiles. Download the `.p8` file right away: Apple only lets you download it once. The same key as let-it-go's works if you still have its `.p8`.
4. **Run `just setup-testflight`.**
5. **Register the share extension and the app group.** Run `just upload-ios` and `just upload` once from your Mac, signed in to Xcode with your team. Xcode registers the extension's bundle ID (`dev.ettlin.nicolas.dolphin.share`) and the app group `group.dev.ettlin.nicolas.dolphin`, and adds the App Groups capability to both bundle IDs, which the API key can't do. If it doesn't, do it by hand under [Identifiers](https://developer.apple.com/account/resources/identifiers/list): register the app group, then turn on App Groups for both bundle IDs with that group.

| Secret | Value |
| --- | --- |
| `APP_STORE_CONNECT_API_KEY_P8` | The API key's `.p8` file, base64-encoded (`base64 -i AuthKey_XXXXXXXXXX.p8 \| pbcopy`). |
| `APP_STORE_CONNECT_KEY_ID` | The key's ID, for example `2X9R4HXF34`. |
| `APP_STORE_CONNECT_ISSUER_ID` | The issuer ID shown above the list of team keys. |
| `APPLE_TEAM_ID` | Your Apple Developer team ID, used as `DEVELOPMENT_TEAM`. |

To start an upload without pushing, run `gh workflow run CI --ref main`. To upload a build from your Mac instead, with your own Xcode account, run `just upload` or `just upload-ios`.

### Installing a TestFlight build

App Store Connect emails you once a build has been processed. In dolphin › TestFlight › *Internal Testing*, create a group with + and add yourself and anyone else on the team. Testers install the build with the [TestFlight app](https://apps.apple.com/app/testflight/id899247664), signed in with the same Apple ID; on the Mac, TestFlight is in the Mac App Store.

### When the upload fails

- *A required agreement is missing or has expired*: an agreement is waiting to be accepted (step 1). Accept it, then re-run the failed job.
- *Authentication failed: Make sure a bearer token was provided* during the archive: something is signing at archive time with the API key, which Apple refuses. The archive step must keep `CODE_SIGNING_ALLOWED=NO`.
- A certificate or profile error during the export: the API key isn't Admin. Create a new Admin key and run `just setup-testflight` again.
- *No suitable application records were found*: the platform of the failing job (iOS or macOS) isn't on the app in App Store Connect yet (step 2).
- The Mac export fails on a *Mac Installer Distribution* certificate: create one once, in Xcode › Settings › Accounts › your team › Manage Certificates › + › *Mac Installer Distribution*, and re-run the job.
- The Mac upload is rejected because of the App Sandbox: the *Add entitlements* step no longer matches the targets' capabilities. Keep the two in sync.
- A provisioning profile error about App Groups or `dev.ettlin.nicolas.dolphin.share`: the share extension or the app group isn't registered yet (step 5).
- *The bundle version must be higher than the previously uploaded version*: this commit was already uploaded, usually by a re-run. There's nothing to redo.

## Running the checks locally

```sh
just build
just build-ios
```
