# CI and TestFlight

All automation lives in `.github/workflows`.

| Workflow | Runs on | What it does |
| --- | --- | --- |
| `ci.yml` | pull requests, pushes to `main`, manual dispatch | Downloads Python and yt-dlp (`scripts/bootstrap-python.sh`), then Debug builds of the app for macOS and for the iOS simulator (unsigned). On `main` and manual runs, once the build passes, the `testflight` and `testflight-macos` jobs upload Release builds of the iOS and Mac apps to App Store Connect for TestFlight, and the `altstore` job builds an IPA for AltStore Classic (see [AltStore](altstore.md)). |
| `altstore-pal.yml` | manual dispatch, with a version | Publishes a version Apple has notarized to the AltStore PAL source (see [AltStore](altstore.md)). |
| `python.yml` | pull requests, pushes to `main`, manual dispatch | Tests the Python bridge and `scripts/altstore.py` (`scripts/test-python.sh`, `just test`) on Linux with Python 3.14, against the pinned yt-dlp. |
| `update-yt-dlp.yml` | the 1st and 15th of each month, manual dispatch | Checks PyPI for a new yt-dlp and, if there is one, opens a pull request that pins it (see [Updating yt-dlp](#updating-yt-dlp)). |
| `workflow-lint.yml` | pull requests, pushes to `main` | Runs [actionlint](https://github.com/rhysd/actionlint) and [zizmor](https://docs.zizmor.sh) against the workflows themselves. |

The macOS jobs run on the `xcode-27` image, which is still a GitHub preview. The project itself is in the Xcode 26 format, so `macos-26` works too; move to `macos-27` once that image is generally available, and drop the label from `.github/actionlint.yaml`.

Dependabot (`.github/dependabot.yml`) keeps the SHA-pinned actions current with a weekly grouped PR.

## Updating yt-dlp

yt-dlp breaks as sites change, YouTube first, and the app embeds the version pinned in `scripts/bootstrap-python.sh`. On the 1st and 15th of each month (or when you run it: `gh workflow run update-yt-dlp.yml`), `update-yt-dlp.yml` runs `scripts/update-yt-dlp.py`, which compares the pin with the latest release on PyPI. When there's a newer one, it pins it, with the `yt-dlp-ejs` version that release requires (the challenge solver `dolphin_jsc.py` runs) and the latest certifi, each with its wheel's URL and SHA-256, and pushes that to the `update-yt-dlp` branch, with a pull request against `main`. A newer release while the pull request is open updates the same branch and pull request. The pull request runs `ci.yml` and `python.yml` like any other, and the workflow turns on auto-merge, so GitHub merges it once the checks that `main` requires have passed; the push to `main` then uploads the update to TestFlight. To hold an update, turn auto-merge off on its pull request. The workflow itself never pushes to `main`.

Auto-merge needs two things in the repository's settings, or the pull request just waits for you (the workflow warns):

- *Settings › General › Pull Requests*: tick **Allow auto-merge**.
- *Settings › Rules › Rulesets*: a branch ruleset on the default branch with **Require a pull request before merging** (0 approvals, or the update waits for yours) and **Require status checks to pass** with `Build`, `Test`, `actionlint` and `zizmor`. Without required checks, GitHub would have nothing to wait for, so the workflow doesn't turn auto-merge on. Leave the bypass list empty: that also keeps the app from pushing to `main` directly.

`just update-yt-dlp` does the same in your checkout, without the pull request (`just update-yt-dlp --yt-dlp 2026.11.23` pins a given version).

### The GitHub App

GitHub doesn't start workflows for pushes and pull requests made with a workflow's own `GITHUB_TOKEN` (so that workflows can't trigger each other in a loop), so a pull request opened with it wouldn't be built or tested. The workflow opens it with a GitHub App's token instead, which does start them. To set it up, once:

1. [Create a GitHub App](https://github.com/settings/apps/new) (under the account that owns the repository): any name, such as *dolphin-updater*, any homepage URL, **Webhook** unticked, and under *Repository permissions*, **Contents: Read and write** and **Pull requests: Read and write** (Metadata: Read-only comes with them). *Only on this account*.
2. On the app's page, note the **Client ID**, and under *Private keys*, generate a private key (a `.pem` file).
3. *Install App* › install it on this repository only.
4. In the repository's *Settings › Secrets and variables › Actions*, add the variable `UPDATE_APP_CLIENT_ID` with the client ID, and the secret `UPDATE_APP_PRIVATE_KEY` with the whole `.pem` file. With the GitHub CLI: `gh variable set UPDATE_APP_CLIENT_ID --body Iv23…` and `gh secret set UPDATE_APP_PRIVATE_KEY < dolphin-updater.private-key.pem`.
5. Set up auto-merge as above, then run the workflow once: `gh workflow run update-yt-dlp.yml`.

Until then, the workflow fails with *GitHub App not set up* whenever there's a new yt-dlp. The token it creates only lasts the job, and only has the two permissions above, on this repository. Those would include pushing to `main`, which the workflow doesn't do, and which the ruleset above rules out. Merging with the app's token rather than `GITHUB_TOKEN` matters too: the push to `main` it makes starts `ci.yml`, and so the TestFlight upload.

The other ways around `GITHUB_TOKEN`: a fine-grained personal access token works the same way with less setup (one secret), but it acts as you (the pull requests and commits are yours), expires and has to be renewed, and has your access. Dispatching `ci.yml` on the branch from the workflow would work with `GITHUB_TOKEN`, but `ci.yml`'s manual runs upload to TestFlight.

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
just test
```
