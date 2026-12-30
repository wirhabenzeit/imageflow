# Releasing the native Mac app

The native app (`mac/`, #715) is to replace the Electron app under the same name and bundle ID. This page has what a release build is, how it is signed and packaged, the workflow that makes it, and what the owner has to do and to check. One workflow releases both apps, and the version decides which: below 1.2.0 it is the Electron app, 1.2.0-beta.1 and everything later is the native one (`scripts/release-app.mjs`). The native app is tagged on `main`, a 1.1.x on the maintenance branch `maintenance/1.1` ([Two release lines](#two-release-lines)). How to tag and what is published is in [Releasing ImageFlow for Mac](../releasing.md).

```sh
npm ci && npm run build
bash mac/build.sh --release          # .build/mac-release/ImageFlow.app, not signed; needs the key of the updates (below)
node mac/sign.mjs                    # signs, verifies and prints a report; ad hoc without APPLE_SIGNING_IDENTITY
node mac/release.mjs                 # notarizes, and writes the ZIP and the DMG into out/
node mac/sign-update.mjs             # signs that ZIP for updates and writes its JSON and its two appcasts; mac/release.mjs does this itself if it has the key
node mac/release.mjs --rehearsal     # a ZIP and a DMG of what is there, not notarized, into .build/mac-release/rehearsal/out/
node mac/checks/upgrade.mjs          # updates one throwaway app to the next with the real Sparkle; also in mac/checks/run.mjs
node mac/checks/release.mjs          # launches copies with an ID of their own under the hardened runtime; also in mac/checks/run.mjs
```

## What a release build is

| | Development (`mac/build.sh`) | Release (`mac/build.sh --release`) |
|---|---|---|
| Bundle ID | `ch.wirhabenzeit.imageflow.native` | `ch.wirhabenzeit.imageflow`, that of the Electron app; the helpers are `….helper`, `….helperGPU`, `….helperRenderer`, `….helperPlugin`, `….helperAlerts`, and the Quick Look thumbnail extension is `….thumbnail` |
| Version | that of `package.json` | the same |
| Build number (`CFBundleVersion`) | 1 | from the version: `major.minor.(patch × 1000 + n)`, n being N of `-beta.N`, and 999 for a final version. 1.1.0-beta.7 is 1.1.7, 1.1.0 is 1.1.999, 1.1.1-beta.1 is 1.1.1001. Other prereleases, which are never published, have 0 |
| `.imageflow` books and templates | imported types, `Alternate` | exported types, `Owner`, with the document icons of the Electron app |
| Commands of checks, the stand-in for Photos, `IMAGEFLOW_…` variables, `--work`, `--settings`, `--state`, `--copies`, Chromium's switches | yes | not compiled in, or without effect (`CheckMode.swift`). `--user-data` and `--book` remain |

`mac/identity.mjs` writes this; what both apps share is in `scripts/mac-identity.mjs`. In Xcode, **Release** is the release build and **Profile** an optimized development build.

**Do not build Release in Xcode on a Mac where ImageFlow is used.** Xcode registers what it builds with Launch Services, so macOS may open books with it. `mac/build.sh --release` builds with `xcodebuild` too, in `.build/xcode`, and takes the registration back, so it leaves nothing registered. Launching its app does, as does unpacking the ZIP.

### What it reads and writes of the user

The same places as the Electron app, as it is the same app:

- `~/Library/Application Support/ImageFlow` (or `--user-data`): `settings.json` (read once), `preferences.json`, `books/`, `Templates/`, `persistence/`, `source-access/`, `source-cache/`, `Cache/proxies` (the previews; `Cache/renditions` and `Cache/originals` of the Electron app are moved to the caches below once), `recents.json`, `recent-documents.json` (read once), `lightroom-bridge.json`, `mcp-connection.json`, and `Local Storage/` (read once, for the panels, the arrangement of the photos and hidden covers)
- `~/Library/Application Support/ch.wirhabenzeit.imageflow/inline-drafts`, `~/Library/Caches/ch.wirhabenzeit.imageflow` (with `pictures/renditions` and `pictures/originals`, which can be made again; with `--user-data` they stay in that folder) and the preferences `ch.wirhabenzeit.imageflow`
- `~/Library/Logs/ImageFlow`

A development build differs in the second line only, where it has its own ID. An app that is started with `IMAGEFLOW_TEST_CONTROL=1` ends at once if any folder it is given is the user's own `Application Support/ImageFlow` or in it.

## Signing

`mac/sign.mjs` signs from the inside out, with the hardened runtime everywhere. It refuses a bundle with a program it does not know, so an addition needs a decision about its entitlements, and one that lacks esbuild, tsc, the agents' helper or the editor page.

| Program | Entitlements | Why |
|---|---|---|
| `ImageFlow` | `personal-information.photos-library` | Photos. Without it, the hardened runtime refuses access without asking |
| … with the provisioning profile | also application and team ID, CloudKit in Production, push | sync over iCloud, as in the Electron app |
| `ImageFlow Helper (Renderer)`, `(GPU)` | `cs.allow-jit` | they compile JavaScript and shaders |
| `ImageFlow Helper`, `(Plugin)`, `(Alerts)` | none | they compile nothing |
| `ImageFlowThumbnail.appex` | `app-sandbox` | Quick Look thumbnail extension that draws `.imageflow` book covers in Finder |
| `esbuild`, `tsc`, `imageflow-mcp` | none | Go and Swift programs that compile nothing at run time |
| Chromium's framework and its libraries, Sparkle's framework | none | libraries have none |
| Sparkle's `Autoupdate` and `Updater.app` | none | they verify an update, put it in the place of the app and open it |

An **ad-hoc** signature has no team, so library validation would refuse Chromium's framework. Only there, `mac/sign.mjs` adds `cs.disable-library-validation` to the app and its five helpers. A Developer ID signature never gets it, and the verification fails if one has it.

**An Apple Development signature**, for trying iCloud before a release: `node mac/sign.mjs --development`, with an `Apple Development: …` identity in `APPLE_SIGNING_IDENTITY` and the Mac Development profile in `APPLE_PROVISIONING_PROFILE`. It signs the release build too, as the profile is for its bundle ID. The entitlements are those of a release, but with iCloud's Development environment and its push service. The app and Chromium have the same team, so library validation stays on, and `get-task-allow` is not needed. It declares no documents, so Finder opens no book in it, and does not start without a `--user-data` folder of its own (`DocumentLaunch.refuseFoldersOfUser`). It opens only on the Macs that the profile lists, never looks for updates, and may have a throwaway key for them. Without `--development`, `verifyApp` refuses such an app, so `mac/release.mjs` neither notarizes nor packages it. See [Testing iCloud sync with two Macs](icloud-sync-test.md).

`node mac/credentials.mjs sign` and `… notarize` do the same with the secrets of the release environment, in a temporary keychain.

## Updates

[Sparkle](https://sparkle-project.org) 2.11.1 verifies and installs updates. `mac/bundle.sh` downloads its release from `https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz`, checks it against the SHA-256 written there, and puts the framework into the bundle, for Apple silicon only and without its XPC services, which only a sandboxed app needs.

Each channel has one appcast, which the key of the updates has signed. Sparkle reads it, chooses from it and installs; the app says when, and has the last word about the archive:

1. **The feed.** `updates/native/<channel>/darwin-arm64/appcast.xml` has the newest release of the channel (`mac/appcast.mjs`, `mac/Sources/Updates/Appcast.swift`). The app takes only a file that is signed (`SURequireSignedFeed`), at any age (`SUSignedFeedFailureExpirationInterval` 0: Sparkle would otherwise accept an unsigned one after 20 days of failures), and that names its bundle ID (`SURequireFeedBundleIdentifier`). So nobody who can only change the website, or a release on GitHub, can offer an app anything, or tell it that it needs an old release.
2. **The channel.** A beta is marked as one (`sparkle:channel`), and the app allows the mark only in its beta channel (`allowedChannels(for:)`). So a beta in the wrong file is offered to nobody on Stable. The stable file has no release until there is a final one.
3. **The macOS version.** If the newest release needs a later macOS (`sparkle:minimumSystemVersion`), the app names it, says what it needs and stays what it is. The feed has one release, so it does not offer the last one that would still run; if a release raises the minimum, consider an appcast with both.
4. **The archive.** Sparkle checks its EdDSA signature before it unpacks it. It would be content with either this or the Developer ID; `SUVerifyUpdateBeforeExtraction`, and `SUAllowsKeyRotationBeforeExtraction` off, make this one mandatory. The app then unpacks the ZIP itself and checks the Developer ID, the team, the bundle ID, the version, the build number and the macOS version (`ArchiveCheck.swift`, which says why this is kept: Sparkle compares none of them once the EdDSA signature is right). Only then does it offer **Restart to Update**. If it refuses, it calls off what Sparkle has prepared. One gap remains: if the app is killed in the seconds between, Sparkle installs an archive that has the owner's EdDSA signature, but whose team and version were not checked. Even then its installer refuses a lower `CFBundleVersion` than the installed one.

An update that is ready is also installed when the user quits, as in the Electron app. Sparkle has the schedule: it looks every four hours (`SUScheduledCheckInterval`) while **Settings → General → Updates** has it on, and at the start if the last look is longer ago than that. A look by hand, or a change of the channel, counts as one. All windows are the app's own (`SparkleUpdater.swift` is Sparkle's user driver). A development build, a check, and an app on a disk image or in a folder that cannot be written looks for nothing; only a release build can reach `imageflow.uk` at all (`Appcast.mayRequest`).

### The import comes before an update

This release takes over what the Electron app left on the Mac (`mac/Sources/LegacyImport`), and a later one will not. So `AppUpdater` holds updates back:

- **While the import runs**, nothing is looked for. Settings says so.
- **If something failed that could be done now**, only a release that still has the import is taken. Another one is named, with the reason. `ImageFlowLegacyImport` in `mac/Info.plist` says whether a release has it, and `mac/sign-update.mjs` writes that into the appcast (`imageflow:legacyImport`), so a repair or a security fix still arrives. Each start tries again what failed. A record of the Electron app that cannot be read is not tried again and holds nothing back, and an import of the books that has not ended after ten minutes counts as failed until it ends, so the look for updates is never held for good. Where a step fails at every start, the notice names imageflow.uk for the download. **Remove the key in the commit that removes the call of the import (`atLaunch`), and not before**; `tests/handover-pin.test.ts` holds the two together.
- **What waits for a book** on a disk that is away holds nothing back. A later release finds the record of it in `legacy-import`.

`LegacyImport.leftOver` compares what the Electron app left with that record, and imports nothing. The app writes the names to its log. A release without the import has to keep this one function: it is how it recognizes a Mac that never had the pinned release, or on which the import failed. What it does then is open (#810). Its own key is gone, so it must not keep the hold either: a release without the import that refused every release without the import would never update again.

### The key of the updates

It is made once. **Whoever has the private half and a Developer ID of the team can update every installed app. If it is lost, no installed app can be updated any more**, so keep a copy where you keep the certificate.

```sh
bash mac/build.sh                                            # puts Sparkle's tools into .build/sparkle/bin
.build/sparkle/bin/generate_keys --account imageflow         # makes the key in your login keychain and prints the public half
.build/sparkle/bin/generate_keys --account imageflow -x <private folder>/imageflow-update-key
gh secret set SPARKLE_ED_PRIVATE_KEY --env release < <private folder>/imageflow-update-key
```

Then put the public half into `releasePublicKey` in `mac/update-key.mjs` and commit it, store the exported file in your password manager and delete it from the disk. Until then `mac/build.sh --release` fails at once, and a Developer ID build with another key is refused by `mac/sign.mjs`.

`mac/sign-update.mjs` signs the ZIP with `SPARKLE_ED_PRIVATE_KEY`, and writes the JSON file and the signed appcast of each channel beside it. It loads no npm package, so none runs in a process that has the key; nor do `mac/sign.mjs` and `mac/release.mjs`, which notarizes with `xcrun notarytool` and `stapler` (`mac/notarize.mjs`). With the key in its environment, `mac/release.mjs` stops before it sends anything to Apple if it does not belong to the key in the app, and starts `mac/sign-update.mjs` at the end; without it, run that yourself. To try a release build without the key: `eval "$(node mac/update-key.mjs throwaway)"`, which sets both halves of a new one for this shell.

## What a release publishes

| File in the GitHub release | Used by |
|---|---|
| `ImageFlow-<version>-native-mac-arm64.zip` | updates |
| `ImageFlow-<version>-appcast-stable.xml`, `ImageFlow-<version>-appcast-beta.xml` | the feed: the signed appcast of each channel while this release is the newest. That of a beta for the stable channel has no release in it, and both of a rehearsal have none |
| `ImageFlow-<version>-native-mac-arm64.json` | the feed, if this release is [pinned](#the-pinned-release): the EdDSA signature, the build number and the oldest macOS of that ZIP, and whether it has the import |
| `ImageFlow-<version>-native-arm64.dmg` | the first installation |
| `ImageFlow-<version>-native-mac-arm64.dSYM.zip` | nobody's download: the debug information of that build (`mac/build.sh` writes `ImageFlow.app.dSYM`, `ImageFlow Helper.dSYM`, and `ImageFlowThumbnail.appex.dSYM` beside the app), with which a crash report of the release gets its files and lines (`atos -o …dSYM/Contents/Resources/DWARF/ImageFlow -l <load address> <addresses>`) |

The website is published without the key. So each release brings its appcasts signed, and the website has those of the newest one, byte for byte.

### The feeds

`scripts/generate-update-feeds.mjs` makes all of them anew with every publication of the website. It stops, and what is live stays, if a file is missing, is not the one GitHub lists, or is not signed.

| File below `https://imageflow.uk/updates/` | Has | Who reads it, and needs what |
|---|---|---|
| `{stable,beta}/<platform>/RELEASES.json` | the newest Electron release of the channel | Every Electron app. Must never name a native release |
| `releases/<version>/<platform>/update.json` | one Electron release | the same apps, and Squirrel. Has to equal the entry in `RELEASES.json` |
| `downloads.json` | the disk images of the Electron app | the download button of the website |
| `native/{stable,beta}/darwin-arm64/HANDOVER.json` | the [pinned](#the-pinned-release) release, or `null` | the bridge (Electron 1.1) on Apple silicon with macOS 15 or later |
| `native/{stable,beta}/darwin-arm64/RELEASES.json` | the same, byte for byte | `1.2.0-beta.1` alone. It knows no signed appcast |
| `native/releases/<pinned>/darwin-arm64/update.json` | the pinned release | the bridge and Squirrel, and `1.2.0-beta.1`. Has to equal the entry in the two files above |
| `native/releases/<pinned>/darwin-arm64/appcast.xml` | the pinned release, not signed | `1.2.0-beta.1`, whose Sparkle takes it only if it says what `update.json` says |
| `native/{stable,beta}/darwin-arm64/appcast.xml` | the newest native release of the channel, signed | every native app after `1.2.0-beta.1`. Not there until the first such release |
| `native/downloads.json` | the disk images of the newest native releases | nobody yet; the website once the native app is final |

`tests/handover-pin.test.ts` reads these files with the rules of the apps that are in the field, before and after later releases.

### The pinned release

**The bridge hands over to one fixed release, not to the newest.** Only that one, and the few after it, has the import. `scripts/handover-pin.mjs` names it for each channel, `tests/handover-pin.test.ts` holds that file to its rules, and publishing a release changes nothing in it. From the pinned release the native app goes on by the signed appcast.

A pinned release has to be published, run on macOS 15.0, and have the import, or the website is not published. In the stable channel it has to be a final one.

To replace it by a later 1.2.x that still has the import, for example because the import had a fault:

1. Release it, as any other. Macs that have the native app get it by the appcast; the bridge does not yet.
2. Try the way to it: `mac/checks/handover.mjs`, for both channels, with your Developer ID ([below](#what-only-a-signed-build-proves)), and the published release on a Mac with the bridge if you can.
3. Change the version in `scripts/handover-pin.mjs` in a pull request. The merge publishes the website, and from then on the bridge hands over to it.

To stop handing over, set the channel to `null` in the same way: the bridge then stays what it is, and native apps go on updating.

**`1.2.0-beta.1` gets nothing but the pinned release**, as it is from before the signed appcasts. So the beta pin has to move to a later beta soon after that is published, or whoever has `1.2.0-beta.1` stays on it.

## The macOS cut-off

The native app needs macOS 15. **Released Electron apps cannot be kept from it by anything in their feed:** they compare versions only (`selectUpdate`), and drop fields they do not know (`parseUpdateRelease`). So native builds have names and a feed of their own, which those apps do not read. `updates/{stable,beta}/…` never names one.

The last Electron releases are the bridge. They look in the native feed first, on Apple silicon with macOS 15 or later:

- There they find the native app, and Squirrel installs it. The bridge has to open it [itself](#what-squirrel-does-not-do).
- On macOS 13 and 14 they stay what they are, and are the last ones there.
- A 1.x that is older finds the bridge in the old feed, as any update, and then does the same. So **the bridge has to stay the newest release of the old feed**, in both channels.

The native app itself compares `minimumSystemVersion` too, so a later one may need a later macOS: it then says which version there is and what it needs.

In the code, `checkUpdateFeed` in `desktop/update-feed.ts` is what each check of the Electron app runs, and `selectHandover` in `src/update-feed.ts` decides whether a native release is one to hand over to:

1. It reads the old feed, `native/<channel>/darwin-arm64/HANDOVER.json`, and the `update.json` of the release in it, which has to agree with it. A native release has to be later than the running app, and to run on this macOS. The stable channel takes no beta.
2. If the old feed has an Electron release between the running app and the native one, that comes first. So **a bridge that cannot hand over is repaired by another Electron release**, such as `1.1.1`. Squirrel's failures arrive long after the check, and the app keeps no record of them.
3. Otherwise Squirrel gets the address of the native `update.json`. It has what Squirrel's server mode reads (`url`, `name`, `notes`, `pub_date`), and Squirrel ignores the rest.
4. With no native release to take, or any trouble with its feed, only the old feed counts, as before the bridge. Trouble with the old feed does not stop a hand-over. What is read before a hand-over may take 10 seconds in all. macOS 13 and 14 and Intel do not ask for the native feed.

A Mac that stays on the bridge meets books that the native app has saved, once it writes a later book format and a later sync format (#804, #805). The bridge opens and syncs none of them, and writes nothing (`unsupportedBookMessage`, `NewerSyncFormatError`). What it says follows the same rule as the hand-over, `runsNativeApp`: where the native app runs, to update ImageFlow; on macOS 13 and 14 and on Intel, that the book was saved by ImageFlow 1.2 or later, which needs macOS 15 on Apple silicon, and that this Mac can no longer open or sync it. The texts are in `src/newer-format.ts`. The main process tells that module once at its start, and each window in a start-up argument. In sync such a book has a state of its own (`newer`), which stops its automatic sync and leaves the other books syncing. `scripts/smoke-newer-book.mjs` runs both kinds of Mac with `IMAGEFLOW_TEST_NATIVE_APP`. **This has to be in 1.1.0: a bridge that is already installed on such a Mac gets no later wording.**

If the download fails or Squirrel refuses the native app, Settings says that the new version could not be installed, with a button to the releases on GitHub, and the next check tries again. `tests/handover.test.ts` has the cases, and `mac/checks/handover.mjs` does the whole hand-over with a Developer ID.

`HANDOVER.json` has the shape of `RELEASES.json`, and names [the pinned release](#the-pinned-release).

**No Electron release may be numbered like the first native one or above: only 1.1.x.** As long as the native feed answers, the app does not take such a release. But if that feed fails for one check, it does, and then no native release below it is an update: that Mac stays with the Electron app.

### What Squirrel does not do

**Squirrel installs the native app, but does not open it.** To open what it has installed, its ShipIt starts the ShipIt at the same path in the new bundle (`Squirrel/ShipIt-main.m`, in the version of Electron 45.2.3). The native app has no `Squirrel.framework`, so that ends with `posix_spawn: No such file or directory`, and after **Restart to Update** the user sees nothing. An Electron release has it, so updates between those are not affected.

So the bridge opens the native app (`desktop/open-after-handover.ts`). If the user restarts into a hand-over, it leaves a small `bash` process behind, which

1. waits until the Electron app and ShipIt have ended, `Squirrel.framework` is gone from the app's path, the version there is that of the native release, and `codesign` finds the whole bundle valid;
2. then opens that app with `/usr/bin/open`, and ends;
3. ends without opening anything if an app runs from that path again, as after a hand-over that failed, or after five minutes.

It is not started for an update to an Electron release, nor if the update is installed when the user quits without a restart.

**`1.1.0-beta.8` does not have this:** it installs the native app but does not open it. `1.1.0-beta.9` repairs that. An Electron release that is between the installed and the native one is always taken first, so a Mac with `1.1.0-beta.8` gets `1.1.0-beta.9` before it hands over, provided that is published before `1.2.0-beta.1`.

### Two release lines

Since #794 each app is released from a branch of its own, and `main` never has a version of the Electron app again:

| | Tagged on | Versions | Built |
|---|---|---|---|
| The native app | `main` | 1.2.0-beta.1 and later | `mac/` |
| The Electron app, which is the bridge and its repairs | `maintenance/1.1` | 1.1.x | `desktop/`, `src/` |

`scripts/release-app.mjs` has both rules: which app a version is, and which branch releases it. `scripts/release-branch.mjs` applies them. In the Release workflow it runs before the approval, and there and in the signed upgrade test again before the first step with a credential, and refuses a tag whose commit is not in the history of its branch on `origin`: a 1.1.x on `main`, a native version on the maintenance branch, and either on a branch that was not merged. What both branches have, the commits from before the maintenance branch was made, is accepted for both; the tag still has to match `package.json` there.

The name is not below `release/`. The branches there (`release/1.1.0-beta.7`, `release/native-pipeline`) are the finished pull requests of single versions, `release/1.1` beside `release/1.1.0-beta.1` reads as one more of them, and a protection rule for `release/*` would cover them all.

**A workflow run takes its files from its own commit.** A tag on the maintenance branch runs that branch's `release.yml` with that branch's scripts, and a push to it that branch's `packaged.yml` and `ci.yml`. So the maintenance branch needs, as they are on `main` when it is made:

- `.github/workflows/release.yml`, `upgrade-test.yml`, `packaged.yml` and `ci.yml`, and `pages.yml` for its job `release-refresh`, which only starts **Pages** on `main`;
- `scripts/release-app.mjs`, `release-branch.mjs`, `version-changed.mjs`, `release-metadata.mjs`, `release-draft.mjs`, `release-publish.mjs`, `release-secrets.mjs`, `ci-changes.mjs`, `mac-suites.mjs`, `local-mac-tests.mjs` and `local-status-notice.mjs`.

Make the branch from a commit of `main` that has all of this and they are there. A later change to one of them that matters to 1.1.x is merged into both branches. The branch keeps its copy of `mac/`, which nothing there builds: its version commits and releases run no Swift tests, and neither does `npm run test:pr` (`nativeTested` in `scripts/ci-changes.mjs`).

**Its protection**, which has to be set once in the settings of the repository before the first tag; nothing in the repository can set it:

- No force push and no deletion. A tag is accepted because its commit is in the branch, so a branch that could be rewritten would accept anything.
- Changes through pull requests, with the status check `check` required, as on `main`.
- Only the owner may push to it or merge into it, and only the owner may create a branch of this name. Without the rule about creation, whoever may push branches could make `maintenance/1.1` while it does not exist, or again after it was deleted.
- The **release** environment stays as it is: it accepts `v*` tags, requires the owner's approval and has no administrator bypass. Tags of both branches match.

**Packaged app** runs on a push to either branch that changes the version, and first compares it with the branch (`node scripts/release-branch.mjs --pushed`): an Electron version on `main`, or a native one on the maintenance branch, turns the run red before it takes a Mac. A tag of such a version is refused by the Release workflow itself. The nightly suite runs on `main` only, as a schedule does; before a 1.1.x start it on the branch with `gh workflow run desktop-full.yml --ref maintenance/1.1`, where it leaves out the native app.

### The feeds with two release lines

**The website and all update feeds are published from `main`, never from the maintenance branch.** `scripts/generate-update-feeds.mjs` reads the list of the published releases from GitHub and sorts each by its version into the feed of its app, so it does not matter which branch a release was tagged on:

1. The Release workflow publishes the release and starts **Pages** on `main` (`gh workflow run pages.yml --ref main`, in `refresh-feeds`). In a run for a 1.1.x tag this is the maintenance branch's copy of the step, with the same command.
2. **Pages** builds the site from `main`, writes the old feed (`updates/{stable,beta}/…`, Electron releases only) and the native feed with `HANDOVER.json` (`updates/native/…`, native releases only), deploys, and compares what is live with what it built, for both feeds and the hand-over.
3. A release that is published, edited or deleted by hand starts the same on `main` (`release-refresh`).

What follows from it:

- `main` keeps what makes the old feed for as long as a 1.1.x may be published: `scripts/generate-update-feeds.mjs`, `buildUpdateFeeds` in `src/update-feed.ts`, and the rule of `scripts/release-app.mjs` about versions. They are not part of the Electron app that is deleted.
- The bridge stays the newest release of the old feed without a rule to remember: every 1.1.x is tagged on a branch that was made from the bridge, so each of them has it.
- The native feeds and `HANDOVER.json` never name a 1.1.x, and the old feed never a native release.
- A 1.1.x does not become GitHub's *Latest* release while a later final version is published (`scripts/release-publish.mjs`).
- The generated notes of a release start at the release before it of the same app (`previousTag` in `scripts/release-draft.mjs`). Without that GitHub chooses where they start, and the notes of 1.1.1, which the updater shows, could list what went into the native app.

### The order of the releases

| | Beta | Final | Branch |
|---|---|---|---|
| The bridge (Electron) | `1.1.0-beta.9` | `1.1.0`, then `1.1.x` | `maintenance/1.1` |
| The native app | `1.2.0-beta.1` | `1.2.0` | `main` |

The betas of the bridge up to `1.1.0-beta.9`, which repairs `1.1.0-beta.8` ([above](#what-squirrel-does-not-do)), were released from `main`, before there were two lines: `main` had their version for the time of the release. `1.1.0-beta.9` is the last tag of the Electron app on `main`. From here on:

1. Once `1.1.0-beta.9` is published, set the version on `main` forward to that of the native app again, and only then merge the workflows and scripts above: with them **Packaged app** fails a version of the Electron app on `main`. What the final bridge needs beyond the beta (#802, #821 and the repair of the hand-over are in it) is merged into `main` before the next step.
2. Run the hand-over test with your Developer ID on that commit, which still builds both apps ([below](#what-only-a-signed-build-proves)). Do not go on if it fails.
3. Make the maintenance branch from that commit and push it, then set its [protection](#two-release-lines). If this first push starts **Packaged app**, the run fails, as the branch still has the native version of `main`. That is the check working.

   ```sh
   git switch main && git pull --ff-only
   git switch -c maintenance/1.1 && git push -u origin maintenance/1.1
   ```

4. Release the bridge from it: [a 1.1.x](#a-repair-release-from-the-maintenance-branch) with the version `1.1.0`. Macs on the stable channel only take a final one.
5. On `main`, publish `1.2.0-beta.1`, or the next beta if `package.json` has moved on, and not before `1.1.0-beta.9` is in the beta feed: a Mac with `1.1.0-beta.8` has to take that first. Whoever has the bridge and the beta channel gets it on macOS 15.
6. Publish the next beta, the first with signed appcasts, try the way from the bridge and from `1.2.0-beta.1` to it, and [move the beta pin](#the-pinned-release) to it. Until then neither `1.2.0-beta.1` nor the bridge gets it.
7. Publish `1.2.0` from `main`. It has the import. Run the hand-over test for the stable channel, and set the stable pin to it, which starts the hand-over for everybody. The beta pin can go there too.
8. A release without the import comes only after that. The pins stay on `1.2.0`, or a later 1.2.x that has it.
9. Delete the Electron app from `main` once [what it waits for](#before-the-electron-app-is-deleted-from-main) is there.

A rehearsal is tagged on the branch of its app as well: `1.2.0-test.N` on `main`, `1.1.0-test.N` on the maintenance branch, each with that version in `package.json` of its branch. Both stay drafts.

### A repair release from the maintenance branch

For the final bridge, for a repair of it, and for macOS 13 and 14 and Intel, which stay on 1.1. Replace `1.1.1` by the version.

1. Bring the fix to the branch in a pull request against `maintenance/1.1`. If `main` still has the code, merge it there first and cherry-pick it (`git cherry-pick -x <commit>`); after the Electron app is gone from `main`, the fix exists on the maintenance branch alone. **CI** runs for the pull request on Linux, and `npm run test:pr` runs the desktop smoke tests on your Mac ([Before a pull request](testing.md#before-a-pull-request-the-tests-on-a-mac)), without the Swift tests.
2. In the same or a next pull request against the branch, set the version and record the templates, as for any release ([Prepare and tag](../releasing.md#prepare-and-tag)):

   ```sh
   git switch -c release/1.1.1 origin/maintenance/1.1
   npm version 1.1.1 --no-git-tag-version
   node scripts/released-templates.mjs
   ```

   `main` is not touched: its version stays what it is.
3. The merge starts **Packaged app** on the branch, which tests the Electron app, as the version says, with the packaged tests and the desktop smoke tests. The release repeats both before it signs, so waiting for it is optional. Start the nightly suite on the branch if the change is more than small.
4. Tag that commit and push the tag:

   ```sh
   git fetch origin && git switch --detach origin/maintenance/1.1
   git tag -a v1.1.1 -m "ImageFlow 1.1.1"
   git push origin v1.1.1
   ```

5. Approve the **release** environment in **Actions → Release**. The run builds, tests and signs the Electron app and runs the signed upgrade test, all on one Mac, then publishes, and starts **Pages** on `main`.
6. Wait for **Pages**. Then `https://imageflow.uk/updates/stable/darwin-arm64/RELEASES.json` names `1.1.1` (for a beta, the file below `beta/`), and the files below `updates/native/` name what they named before.

A tag of this version on a commit of `main` that the branch does not have is refused in the first step of the run, which names the branch it belongs on. Nothing was built or signed by then ([Test tags and retries](../releasing.md#test-tags-and-retries)).

Once the native app is final, point the download button of the website at `updates/native/downloads.json`, and offer the bridge's DMG for macOS 13 and 14.

### Before the Electron app is deleted from `main`

The removal (#794, #801) waits for the following. None of it is built yet; this says where each would live, so that it runs on `main` without `desktop/`.

- [ ] **The maintenance branch exists, is protected, and 1.1.0 final was released from it.** After that nothing on `main` builds a release from `desktop/`.
- [ ] **A reproducible, signed 1.1 bridge that the checks can start** (#805, #821). `mac/checks/handover.mjs` builds its Electron side from the checkout today (`scripts/upgrade-fixtures.mjs`, `scripts/package-mac.mjs --upgrade-fixture`, `scripts/sign-upgrade-fixtures.mjs`), with the ID `ch.wirhabenzeit.imageflow.upgrade-test` and a feed on this Mac, so the published ZIP of 1.1.0 cannot stand in for it. It would be built and signed by a job of the maintenance branch in the **release** environment, from a tagged commit, and kept as a file of a GitHub release whose tag is no version (the feeds skip such a release, and no workflow starts for it), since the artifacts of a run expire. `main` would have its address and SHA-256 beside the check, which downloads and verifies it instead of building.
- [ ] **Fixtures of an interrupted save and an interrupted pull** (#803): one folder for each write that matters, of each step of `applyStagedPull` (`desktop/sync-pull.ts`) and of the save journal, with what a correct recovery leaves. Written once by a generator on the maintenance branch, which has the code that leaves such folders, and committed to `main` below `mac/Tests/BookTests/Fixtures/`, where the tests of `mac/Sources/Book/ElectronPull.swift` and of the saving read them.
- [ ] **A rehearsal of the real upgrade** (#810): 1.1 → the pinned release → the newest native release, on both channels. `mac/checks/handover.mjs --channel stable|beta` does it with builds of the checkout; it is to start the kept bridge above, and the published pinned release cannot stand in for the native one either, as it has the real ID and key. It needs a Developer ID, so it is a step for the owner or a job in the **release** environment, and not one of `mac/checks/run.mjs`.
- [ ] **The web viewer reads what the native app wrote** (#805): books and sync data, with commit headers of version 3, as fixtures written by the native app and read by `tests/viewer-*.test.ts`.

What on `main` reads the Electron tree today, and has to move, be frozen or go before it is deleted:

| What | Reads | Then |
|---|---|---|
| `mac/web` | about 46 modules of `src/` | they move first (#809, #792) |
| `viewer/` | 16 modules of `src/` and `desktop/csp` | they stay, or move with those of `mac/web` |
| `mac/checks/handover.mjs` | `scripts/upgrade-fixtures.mjs`, `package-mac.mjs`, `sign-upgrade-fixtures.mjs`, `ui-actions.mjs`; `desktop/update-feed.ts` is what it tests | the kept bridge above |
| `mac/checks/upgrade.mjs`, `release.mjs`, `icloud.mjs`, and `mac/release.mjs`, `sign.mjs`, `identity.mjs`, `credentials.mjs` | `scripts/mac-identity.mjs`, `mac-release-artifacts.mjs`, `verify-mac-signing.mjs`, `mac-signing-identity.mjs`, `mac-build-options.mjs`, `mac-dmg.mjs`, `mac-paths.mjs`, `mac-credentials.mjs`, `release-secrets.mjs`; `resources/entitlements.icloud.mac.plist`, with which `mac/checks/release.mjs` compares the native entitlements | these modules stay or move into `mac/` (#811); the comparison is frozen |
| `mac/Tests/BookCoreTests/Generator/` and `mac/Tests/BookPagesTests/Generator/` (`generate.mjs`) | the rules in `src/` and the sample books | not run again: the golden fixtures are frozen as the specification (#801), and the generators go with `src/` |
| The Swift tests (`scripts/mac-suites.mjs`) | `desktop/project.ts` and `desktop/template-library.ts`, whose template bundles the Swift compiler has to match | frozen bundles as fixtures |
| `scripts/released-templates.mjs`, also run by `mac/bundle.sh` and the Release workflow | `desktop/template-hash.mjs` | the hashing moves beside it; `sample/released-templates.json` stays, as books trust by it |
| `scripts/generate-update-feeds.mjs` | `src/update-feed.ts` | stays ([above](#the-feeds-with-two-release-lines)) |
| `scripts/release-app.mjs` | nothing; it is the rule about versions and branches | stays whole: the feeds and the refusal of a 1.1.x on `main` go by it, though `main` then builds one app |
| `template-screenshots.yml` (`npm run screenshots:templates`) | `desktop/sample-book.mjs` and the staged Electron app | drawn by the native app, or stopped |
| `release.yml` (`mac`), `upgrade-test.yml`, the Electron half of `packaged.yml`, the desktop suite of `scripts/mac-suites.mjs`, the `smokes` job of `desktop-full.yml` | the Electron app | deleted on `main`, kept on the maintenance branch |
| `tests/*.test.ts` | about 90 of 220 files name `desktop/` | those of the Electron app go with it; `tests/release-*.test.ts`, `tests/update-feed.test.ts` and `tests/handover.test.ts` hold the release rules and are sorted one by one |

## What only a signed build proves

`mac/checks/upgrade.mjs` tests everything of an update that works with ad-hoc signatures: the signed appcasts, the refusals, the EdDSA signature, the installation and the restart. An ad-hoc signature has no team, so these need a Developer ID:

- An update of another team is refused. `ArchiveCheck` compares the team only if the running app has one.
- Sparkle's helpers run with the hardened runtime, a team and library validation, and replace a notarized app that Gatekeeper then accepts.
- **Squirrel.Mac in the Electron app accepts the native app** (the same bundle ID and team) and installs it, and the bridge's watcher then opens it. `mac/checks/handover.mjs` tests this with your Developer ID, in `.build/upgrade-test` and with the ID `ch.wirhabenzeit.imageflow.upgrade-test`. It goes on to a second native release by the signed appcast, and takes `--channel stable` or `beta`. Its `--rehearsal` needs none: there the test puts the native app into place, the watcher opens it, and all but Squirrel is tried. If the test fails, it prints what Squirrel's installer said.

## Before the first release

Until `1.2.0-beta.1`, `mac/credentials.mjs` refused to sign or notarize the native app for a tag that would be published. That is gone. Of what was open then:

1. **The key of the updates** ([above](#the-key-of-the-updates)) is set.
2. **The bridge** ([above](#the-macos-cut-off)) is released as `1.1.0-beta.8`, which does not open the native app. `1.1.0-beta.9`, which [does](#what-squirrel-does-not-do), and `1.1.0` are to follow.
3. **The hand-over test** has to pass with a Developer ID.
4. **Both apps on one Mac.** A release build does not start while another app with its bundle ID runs from another place, such as the Electron app: it says so and quits. If it runs itself, that window comes to the front. This remains:
   - **One writer per book**, whichever app opens it first: from `1.1.0` on the bridge holds a lock of the kernel while it has a book open for editing, and the native app takes the same one (`desktop/shared-lock.ts`, `mac/Sources/Book/BridgeLock.swift`; `mac/README.md`, *One writer across both apps*). The bridge that has it must be released before the native app stops asking for Electron's own lock (#803).
   - A copy older than the bridge (1.0.x, and the betas of 1.1 before this lock) takes no such lock and knows nothing of the native app. It can open a book that is open there, and both would then save it. That is accepted.
   - **Going back** to the Electron app: it continues from the sync record it had when the native app took the book over, not from what was synced since (`mac/README.md`, *State of this Mac*).

## The workflow

`.github/workflows/release.yml` has a build job for each app, and `version` says which one runs. Its output `app` is `electron` or `native`, from `scripts/release-app.mjs`; the workflow has no rule of its own.

| Job | Electron, below 1.2 | Native, from 1.2 on |
|---|---|---|
| `version` | runs | runs |
| `mac` | runs | skipped |
| `build-native`, `sign-and-notarize-native` | skipped | run |
| `draft`, `publish`, `refresh-feeds` | run | run |

- GitHub skips a job if one above it was skipped. So `draft` has a condition that names the jobs which must have succeeded for this app: a build that failed, was cancelled, or was skipped by mistake makes no draft. `publish` and `refresh-feeds` have conditions for the same reason.
- **A tag alone is enough.** No other run has to have passed on the commit: every test of **Packaged app** is in the build jobs, before anything is signed. That run is an early warning, and this one is the gate. There is no shortcut for a commit that has a green run already, as that run tested another build than the one that is released. If a test fails, nothing was signed or published ([Test tags and retries](../releasing.md#test-tags-and-retries)).
- **Hosted Macs are scarce**, and each job waits for one of its own: an Electron release takes one, a native one two. A job that none took is started again by itself (`.github/workflows/rerun-unacquired.yml`, [Continuous integration](testing.md#continuous-integration)).
- `mac` does all of an Electron release: it builds, runs the packaged tests and the desktop smoke tests, signs, repeats the packaged tests on the signed app, runs the signed upgrade test and notarizes. It installs packages in a job of the `release` environment, unlike the native jobs, as it always has: its signing (`@electron/osx-sign`) and the upgrade test, which needs signed apps, are npm packages themselves.
- `build-native` runs `npm ci`, `npm run build` and `bash mac/build.sh --release`, packs that app, and then runs the Swift tests and builds the development app (`node scripts/mac-suites.mjs swift`), `mac/checks/release.mjs --built` on copies of the packed app, and `mac/checks/upgrade.mjs` on the development build. It uploads the app only if all of it passes. It has no secret and is not in the `release` environment. It passes the unsigned app and its debug information on as one archive, since an artifact by itself keeps neither links nor which files are programs.
- `sign-and-notarize-native` is in the `release` environment, so the approval comes after the build. It checks out the tagged commit again, and installs no package and takes no cache: install scripts and build tools ran on another runner, and cannot reach the secrets. All its scripts use Node and the tools of macOS and Xcode alone (`tests/sign-update.test.ts`).
  1. It validates the credentials and the private key of the updates (`node mac/update-key.mjs check-private`).
  2. It unpacks the app, signs it and notarizes it, each with the credentials of Apple in a temporary keychain.
  3. It signs the ZIP for updates (`node mac/sign-update.mjs`) and writes the signed appcasts, in a step that has this key and no Apple credentials, and uploads the files.
  4. It launches the signed app (`mac/checks/release.mjs --signed`). This comes last because the app has programs from npm packages in it (esbuild, tsc), which must not run before a step with a secret. If it fails, the job fails and there is no draft; the two submissions to Apple were then for nothing.
- The secrets are those of the Electron release and `SPARKLE_ED_PRIVATE_KEY`, in the `release` environment, each only in the steps that need it.
- **What remains open:** a malicious package can still change the app while it is built, and the signature then covers that. `mac/sign.mjs` refuses programs it does not know, but not a changed one.
- `version` first requires the tagged commit on the branch of its app (`scripts/release-branch.mjs`, [Two release lines](#two-release-lines)), and `mac`, `sign-and-notarize-native` and the upgrade test that is started by hand require it again before their first credential. `tests/release-workflow.test.ts` holds every job of the `release` environment to that.
- `version` fails unless its output `app` is one of the two, or both builds would be skipped and the run would end green without a release. `tests/release-workflow.test.ts` tries the conditions of the later jobs with every combination of results.
- `scripts/release-draft.mjs` takes exactly the files of the app that the version is, and `scripts/release-publish.mjs` publishes only a release that has all of them and none of the other app.
- `draft` and `publish` run without `npm ci`, so their scripts must import no package. `tests/release-app.test.ts` holds them to it.
- The signed upgrade test in `mac` updates one Electron version to another. The native app has `mac/checks/upgrade.mjs` in `build-native` instead, with ad-hoc signatures; [what only a signed build proves](#what-only-a-signed-build-proves) is not in the workflow.

**Packaged app** (`packaged.yml`) runs on a push to `main` or to the maintenance branch that changes the version in `package.json` (`scripts/version-changed.mjs`, on Linux), and when it is started by hand, as one job on one hosted Mac. No release needs it. It asks the same script about `package.json`, after it has compared that version with the branch. For a native version it runs `node scripts/mac-suites.mjs swift`, `node mac/checks/release.mjs` and `node mac/checks/upgrade.mjs`, and for an Electron one the packaged tests and `node scripts/mac-suites.mjs desktop`.

The **verify** job of `pages.yml` compares the heads of both feeds and of the hand-over, and the signed appcasts, in both channels, with what is live, at both addresses.

### What a rehearsal has to show

After a `1.2.0-test.N` tag:

- `mac` is skipped, `build-native` and `sign-and-notarize-native` run, and `draft` and `publish` run although a job above them was skipped. `refresh-feeds` is skipped.
- The signed app launches on the runner with library validation, and Apple accepts the app and the disk image within the time limit.
- The draft has the files under [What a release publishes](#what-a-release-publishes) and no other, and stays a draft.

After a `1.1.0-test.N` tag, `build-native` and `sign-and-notarize-native` are skipped and the draft has the ZIP and the DMG of the Electron app.

## Steps for the owner

First make [the key of the updates](#the-key-of-the-updates): without it there is no release build.

Use a **separate user account or a spare Mac** for steps 3 to 5: the app has ImageFlow's bundle ID, so in your own account it opens your books, settings and sync. Replace what is in `<…>`.

1. Build and sign.

   ```sh
   npm ci && npm run build && bash mac/build.sh --release
   export APPLE_SIGNING_IDENTITY="Developer ID Application: <name> (<team ID>)"
   export APPLE_PROVISIONING_PROFILE="<path>/ImageFlow.provisionprofile"
   node mac/sign.mjs
   ```

   The certificate is looked up by this name (`security find-identity`), and `codesign` gets its SHA-1 hash, as it does not match names with letters such as “ö”. No match, or two, is an error.

   Check: the first line says `Developer ID of team <team ID>, with a provisioning profile`, and no program has `cs.disable-library-validation`. Gatekeeper still rejects the app, as it is not notarized.

2. Notarize and package.

   ```sh
   export APPLE_NOTARY_PROFILE="<saved notarytool profile>"
   export SPARKLE_ED_PRIVATE_KEY="$(cat <private folder>/imageflow-update-key)"
   # or, instead of the profile, APPLE_API_KEY="<path>/AuthKey_<key ID>.p8" APPLE_API_KEY_ID="<key ID>" APPLE_API_ISSUER="<issuer ID>"
   node mac/release.mjs
   spctl --assess --verbose=4 --type execute .build/mac-release/ImageFlow.app
   xcrun stapler validate out/ImageFlow-<version>-native-arm64.dmg
   ```

   Check: `accepted`, `source=Notarized Developer ID`, and the files under [What a release publishes](#what-a-release-publishes) in `out/`.

3. In the other account: `node mac/checks/release.mjs --signed .build/mac-release/ImageFlow.app` from a checkout with `npm ci && npm run build`. Check: two lines begin with `ok`. This is the first proof that Chromium loads **with** library validation.

4. There, download the DMG through a browser, so that it is quarantined, and drag the app to Applications. Check: it opens without a warning but the usual question; a new book draws, and exports a proof; Assets → Import from Photos asks for Photos and shows them; Settings → Sync offers iCloud, and a book syncs; a double click on a book opens it.

5. There, install the last Electron release first, use it (move panels, sort photos, hide a cover, link an original), quit it, and replace it with the native app. Check: settings, recent books, panels, photo order, the hidden cover and access to the originals are there.

6. In your own account, the hand-over from Electron. macOS asks once whether to trust a certificate for `127.0.0.1`, which the test removes again.

   ```sh
   npm run build && bash mac/build.sh
   APPLE_SIGNING_IDENTITY="Developer ID Application: <name> (<team ID>)" node mac/checks/handover.mjs
   ```

   Check: the second line that begins with `ok` says that Squirrel installed the native app and the watcher opened it.

7. In the other account, one update with the real key: install the notarized `-test.1`, and look for updates. It must say that it is up to date, or that it could not check as long as no signed appcast is published, and not hang.

8. Go through [The order of the releases](#the-order-of-the-releases).
