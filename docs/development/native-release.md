# Releasing the native Mac app

The native app (`mac/`, #715) replaces the Electron app under the same name and bundle ID. This page has what a release build is, how it is signed and packaged, the workflow that makes it, and what the owner has to do and to check. The version decides which app a release is: below 1.2.0 it is the Electron app, 1.2.0-beta.1 and everything later is the native one (`scripts/release-app.mjs`). The native app is tagged on `main`, a 1.1.x on the maintenance branch `maintenance/1.1` ([Two release lines](#two-release-lines)). How to tag and what is published is in [Releasing ImageFlow for Mac](../releasing.md).

```sh
npm ci && npm run build
bash mac/build.sh --release          # .build/mac-release/ImageFlow.app, not signed; needs the key of the updates (below)
node mac/sign.mjs                    # signs, verifies and prints a report; ad hoc without APPLE_SIGNING_IDENTITY
node mac/release.mjs                 # notarizes, and writes the ZIP and the DMG into out/
node mac/sign-update.mjs             # signs that ZIP for updates and writes its JSON and its two appcasts; mac/release.mjs does this itself if it has the key
node mac/release.mjs --rehearsal     # a ZIP and a DMG of what is there, not notarized, into .build/mac-release/rehearsal/out/
node mac/checks/upgrade.mjs          # updates one throwaway app to the next with the real Sparkle; also in mac/checks/run.mjs
node mac/checks/release.mjs          # launches copies with an ID of their own under the hardened runtime; also in mac/checks/run.mjs
node mac/checks/archive.mjs          # whether an archive of Xcode is the same app
```

## What a release build is

| | Development (`mac/build.sh`) | Release (`mac/build.sh --release`) |
|---|---|---|
| Bundle ID | `ch.wirhabenzeit.imageflow.native` | `ch.wirhabenzeit.imageflow`, that of the Electron app; the helpers are `….helper`, `….helperGPU`, `….helperRenderer`, `….helperPlugin`, `….helperAlerts`, and the Quick Look extensions are `….thumbnail` and `….preview` |
| Version | that of `package.json` | the same |
| Build number (`CFBundleVersion`) | 1 | from the version: `major.minor.(patch × 1000 + n)`, n being N of `-beta.N`, and 999 for a final version. 1.1.0-beta.7 is 1.1.7, 1.1.0 is 1.1.999, 1.1.1-beta.1 is 1.1.1001. Other prereleases, which are never published, have 0 |
| `.imageflow` books and templates | imported types, `Alternate` | exported types, `Owner`, with the document icons of the Electron app |
| Commands of checks, the stand-in for Photos, `IMAGEFLOW_…` variables, `--work`, `--settings`, `--state`, `--copies`, Chromium's switches | yes | not compiled in, or without effect (`AppRun.swift`, `AppServices+Checks.swift`). `--user-data` and `--book` remain |

All of it is in the Xcode project: the property lists (`mac/Info.plist` and those of the helpers and the extension) and the build settings of each configuration (`mac/Config`, with `Version.xcconfig` generated from `package.json` by `scripts/generate-version.mjs`). `mac/identity.mjs` has the same once more, as what an app has to say: the signing refuses a release that says something else, and a unit test (`tests/mac-project.test.ts`) compares the project with it. In Xcode, **Release** is the release build and **Profile** an optimized development build.

**Do not launch a release build on a Mac where ImageFlow is used.** It would be taken for the installed app, and macOS may from then on open books with it; unpacking the ZIP does that too. Building is no danger: Xcode registers what it builds with Launch Services, and the scheme takes that back for the Release configuration, in Xcode, in `mac/build.sh --release` and for an archive.

### An archive is the same app

Product → Archive in Xcode and `mac/build.sh --release` give the same bundle. `node mac/checks/archive.mjs` makes both, the archive from an empty folder, and compares every file, folder, link and mode; the nightly run does it on a hosted Mac. Then `node mac/checks/release.mjs --built .build/mac-archive/ImageFlow.app` runs the checks of a release on the archive. What differs, and why:

| | |
|---|---|
| The UUID of each program | the linker makes it from the paths of the object files too. The debug information of a build has the same ones, so a crash report is read with that of its own build |
| The bytes of the ad-hoc signatures of the helpers and the extension | they sign the program with its UUID. Identifier, flags and entitlements are the same |
| The debug information | an archive has one for each of the five helpers in `dSYMs/`; `mac/build.sh` keeps one, `ImageFlow Helper.dSYM`. The five are one program with one UUID, so it is that of each |

In neither is the app itself signed, and both are stripped by Xcode of what points at the files of the build (`strip -S`), with the names of functions left. Releases are still made by the scripts: the archive is not exported or notarized from Xcode, as `mac/sign.mjs` gives each program its own entitlements, and the secrets stay in a job that builds nothing.

### What it reads and writes of the user

The same places as the Electron app, as it is the same app:

- `~/Library/Application Support/ImageFlow` (or `--user-data`): `settings.json` (read once), `preferences.json` (agent access and the storage of sync; the other choices are in the preferences below), `books/`, `Templates/`, `persistence/`, `source-access/`, `source-cache/`, `Cache/proxies` (the previews; `Cache/renditions` and `Cache/originals` of the Electron app are moved to the caches below once), `recents.json`, `recent-documents.json` (read once), `lightroom-bridge.json`, `mcp-connection.json`, and `Local Storage/` (read once, for the panels, the arrangement of the photos and hidden covers)
- `~/Library/Application Support/ch.wirhabenzeit.imageflow/inline-drafts`, `~/Library/Caches/ch.wirhabenzeit.imageflow` (with `pictures/renditions` and `pictures/originals`, which can be made again; with `--user-data` they stay in that folder) and the preferences `ch.wirhabenzeit.imageflow`, with the choices that are single values ([0021](../decisions/0021-what-is-kept-where.md))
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
| `ImageFlowPreview.appex` | `app-sandbox`, and read-only the `previews` folders of a release and of a development build in `~/Library/Caches` (`temporary-exception.files.home-relative-path.read-only`) | shows the pages of a book in Quick Look. It can draw none, so it reads the pictures that the app kept |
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

This release takes over what the Electron app left on the Mac (`mac/Sources/LegacyImport`), and from 1.3.0 on none will ([ADR 0018](../decisions/0018-native-app-swift-session.md#what-was-there-for-the-electron-app-and-when-it-goes)). So `AppUpdater` holds updates back:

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
| `ImageFlow-<version>-native-mac-arm64.dSYM.zip` | nobody's download: the debug information of that build (`mac/build.sh` writes `ImageFlow.app.dSYM`, `ImageFlow Helper.dSYM`, and `ImageFlowThumbnail.appex.dSYM`, which has the files of both extensions, beside the app), with which a crash report of the release gets its files and lines (`atos -o …dSYM/Contents/Resources/DWARF/ImageFlow -l <load address> <addresses>`) |

The website is published without the key. So each release brings its appcasts signed, and the website has those of the newest one, byte for byte.

### The feeds

`scripts/generate-update-feeds.mjs` makes all of them anew with every publication of the website. It stops, and what is live stays, if a file is missing, is not the one GitHub lists, or is not signed.

| File below `https://imageflow.uk/updates/` | Has | Who reads it, and needs what |
|---|---|---|
| `{stable,beta}/<platform>/RELEASES.json` | the newest Electron release of the channel | Every Electron app. Must never name a native release |
| `releases/<version>/<platform>/update.json` | one Electron release | the same apps, and Squirrel. Has to equal the entry in `RELEASES.json` |
| `downloads.json` | the disk images of the Electron app | the link of the website for macOS 13 and 14 |
| `native/{stable,beta}/darwin-arm64/HANDOVER.json` | the [pinned](#the-pinned-release) release, or `null` | the bridge (Electron 1.1) on Apple silicon with macOS 15 or later |
| `native/{stable,beta}/darwin-arm64/RELEASES.json` | the same, byte for byte | `1.2.0-beta.1` alone. It knows no signed appcast |
| `native/releases/<pinned>/darwin-arm64/update.json` | the pinned release | the bridge and Squirrel, and `1.2.0-beta.1`. Has to equal the entry in the two files above |
| `native/releases/<pinned>/darwin-arm64/appcast.xml` | the pinned release, not signed | `1.2.0-beta.1`, whose Sparkle takes it only if it says what `update.json` says |
| `native/{stable,beta}/darwin-arm64/appcast.xml` | the newest native release of the channel, signed | every native app after `1.2.0-beta.1`. Not there until the first such release |
| `native/downloads.json` | the disk images of the newest native releases | the download button of the website |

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

In the code, `checkUpdateFeed` in `desktop/update-feed.ts` (of the maintenance branch, as all of `desktop/`) is what each check of the Electron app runs, and `selectHandover` in `scripts/update-feed.ts` decides whether a native release is one to hand over to:

1. It reads the old feed, `native/<channel>/darwin-arm64/HANDOVER.json`, and the `update.json` of the release in it, which has to agree with it. A native release has to be later than the running app, and to run on this macOS. The stable channel takes no beta.
2. If the old feed has an Electron release between the running app and the native one, that comes first. So **a bridge that cannot hand over is repaired by another Electron release**, such as `1.1.1`. Squirrel's failures arrive long after the check, and the app keeps no record of them.
3. Otherwise Squirrel gets the address of the native `update.json`. It has what Squirrel's server mode reads (`url`, `name`, `notes`, `pub_date`), and Squirrel ignores the rest.
4. With no native release to take, or any trouble with its feed, only the old feed counts, as before the bridge. Trouble with the old feed does not stop a hand-over. What is read before a hand-over may take 10 seconds in all. macOS 13 and 14 and Intel do not ask for the native feed.

A Mac that stays on the bridge meets books that the native app has saved, once it writes a later book format and a later sync format (#804, #805). The bridge opens and syncs none of them, and writes nothing (`unsupportedBookMessage`, `NewerSyncFormatError`). What it says follows the same rule as the hand-over, `runsNativeApp`: where the native app runs, to update ImageFlow; on macOS 13 and 14 and on Intel, that the book was saved by ImageFlow 1.2 or later, which needs macOS 15 on Apple silicon, and that this Mac can no longer open or sync it. The texts are in `src/newer-format.ts` of the maintenance branch. The main process tells that module once at its start, and each window in a start-up argument. In sync such a book has a state of its own (`newer`), which stops its automatic sync and leaves the other books syncing. `scripts/smoke-newer-book.mjs` of the maintenance branch runs both kinds of Mac with `IMAGEFLOW_TEST_NATIVE_APP`. **This has to be in 1.1.0: a bridge that is already installed on such a Mac gets no later wording.**

If the download fails or Squirrel refuses the native app, Settings says that the new version could not be installed, with a button to the releases on GitHub, and the next check tries again. `tests/handover.test.ts` has the cases, and `mac/checks/handover.mjs` does the whole hand-over with a Developer ID.

`HANDOVER.json` has the shape of `RELEASES.json`, and names [the pinned release](#the-pinned-release).

**No Electron release may be numbered like the first native one or above: only 1.1.x.** As long as the native feed answers, the app does not take such a release. But if that feed fails for one check, it does, and then no native release below it is an update: that Mac stays with the Electron app.

### What the bridge asks of a release

The bridge installs one native release, the [pinned](#the-pinned-release) one. A later one can take its place as long as it still imports what 1.1 left, which is planned to end with 1.3.0. Until then these hold for every release, whether the bridge ever gets it or not:

- **The ZIP has `ImageFlow.app` and nothing beside it**, made with `ditto --keepParent` (`createMacZip`). Sparkle and `ArchiveCheck` want the same, so this stays.
- **Every file of the app can be written by its owner.** Squirrel takes the quarantine off each file, and gives the whole update up at one that it cannot write. Licences that come from SwiftPM's checkouts are read-only, so `mac/bundle.sh` changes that; `mac/checks/release.mjs` looks at all files.
- **The bundle ID, the team and the name `ImageFlow.app`** are those of 1.1.
- **An `update.json`** in the shape that Squirrel reads, for the pinned release alone.

The disk image is for people and no updater reads it, so nothing of this is about it. It is APFS, as the app needs macOS 15 anyway.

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
| The Electron app, which is the bridge and its repairs | `maintenance/1.1` | 1.1.x | `desktop/`, `src/` of that branch |

`scripts/release-app.mjs` has both rules: which app a version is, and which branch releases it. `scripts/release-branch.mjs` applies them. In the Release workflow it runs before the approval, and again before the first step with a credential, and refuses a tag whose commit is not in the history of its branch on `origin`: a 1.1.x on `main`, a native version on the maintenance branch, and either on a branch that was not merged. What both branches have, the commits from before the maintenance branch was made, is accepted for both; the tag still has to match `package.json` there.

The name is not below `release/`. The branches there (`release/1.1.0-beta.7`, `release/native-pipeline`) are the finished pull requests of single versions, `release/1.1` beside `release/1.1.0-beta.1` reads as one more of them, and a protection rule for `release/*` would cover them all.

**A workflow run takes its files from its own commit.** A tag on the maintenance branch runs that branch's `release.yml` with that branch's scripts, and a push to it that branch's `packaged.yml` and `ci.yml`. The two sets of files differ since the Electron app went from `main`: the workflows of `main` know the native app alone and end at their start for a version of the other. A repair of a script that both have and that matters to 1.1.x, such as `scripts/release-publish.mjs`, goes into both branches. The branch keeps its copy of `mac/`, which nothing there builds: its version commits and releases run no Swift tests, and neither does its `npm run test:pr`.

**Its protection** is in the settings of the repository; nothing in the repository can set it:

- No force push and no deletion. A tag is accepted because its commit is in the branch, so a branch that could be rewritten would accept anything.
- Changes through pull requests, with the status check `check` required, as on `main`.
- Only the owner may push to it or merge into it, and only the owner may create a branch of this name. Without the rule about creation, whoever may push branches could make `maintenance/1.1` again after it was deleted.
- The **release** environment stays as it is: it accepts `v*` tags, requires the owner's approval and has no administrator bypass. Tags of both branches match.

**Packaged app** runs on a push to either branch that changes the version, and first compares it with the branch (`node scripts/release-branch.mjs --pushed`): an Electron version on `main`, or a native one on the maintenance branch, turns the run red before it takes a Mac. A tag of such a version is refused by the Release workflow itself. The nightly suite runs on `main` only, as a schedule does; before a 1.1.x start that of the branch with `gh workflow run desktop-full.yml --ref maintenance/1.1`. GitHub starts a workflow by hand only if `main` has a file of that name too, so `upgrade-test.yml` of the branch runs as part of its releases alone.

### The feeds with two release lines

**The website and all update feeds are published from `main`, never from the maintenance branch.** `scripts/generate-update-feeds.mjs` reads the list of the published releases from GitHub and sorts each by its version into the feed of its app, so it does not matter which branch a release was tagged on:

1. The Release workflow publishes the release and starts **Pages** on `main` (`gh workflow run pages.yml --ref main`, in `refresh-feeds`). In a run for a 1.1.x tag this is the maintenance branch's copy of the step, with the same command.
2. **Pages** builds the site from `main`, writes the old feed (`updates/{stable,beta}/…`, Electron releases only) and the native feed with `HANDOVER.json` (`updates/native/…`, native releases only), deploys, and compares what is live with what it built, for both feeds and the hand-over.
3. A release that is published, edited or deleted by hand starts the same on `main` (`release-refresh`).

What follows from it:

- `main` keeps what makes the old feed for as long as a 1.1.x may be published: `scripts/generate-update-feeds.mjs`, `buildUpdateFeeds` in `scripts/update-feed.ts`, and the rule of `scripts/release-app.mjs` about versions. They did not go with the Electron app.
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
2. Run the hand-over test with your Developer ID on that commit ([below](#what-only-a-signed-build-proves)). Do not go on if it fails.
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
9. The Electron app went from `main` after `1.1.0` ([below](#the-electron-app-is-gone-from-main)).

A rehearsal is tagged on the branch of its app as well: `1.2.0-test.N` on `main`, `1.1.0-test.N` on the maintenance branch, each with that version in `package.json` of its branch. Both stay drafts.

### A repair release from the maintenance branch

For the final bridge, for a repair of it, and for macOS 13 and 14, which stay on 1.1. Every published 1.1 is for Apple silicon alone, as 1.0 was: the bridge has rules for `darwin-x64`, but no Intel build of it was released. Replace `1.1.1` by the version.

1. Bring the fix to the branch in a pull request against `maintenance/1.1`. If `main` has the code too, as with a module of `src/`, merge it there first and cherry-pick it (`git cherry-pick -x <commit>`); a fix of the Electron app exists on the maintenance branch alone. **CI** runs for the pull request on Linux, and `npm run test:pr` runs the desktop smoke tests on your Mac ([Before a pull request](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/development/testing.md#before-a-pull-request-the-tests-on-a-mac), on the branch), without the Swift tests.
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

The download button of the website (`site/.vitepress/theme/Download.vue`) offers the native app, by `updates/native/downloads.json`. The link below it, for macOS 13 and 14, is the newest 1.1, by `updates/downloads.json`, so a repair release appears there by itself.

### The Electron app is gone from `main`

`desktop/`, `portable/`, the parts of `src/` that only its windows used, its smoke tests, its packages and its build, signing and release are on `maintenance/1.1` alone (#794, #801). Comments and older notes that name a file in `desktop/` or a smoke test mean the one on [that branch](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/desktop). What `main` had read of it:

| What | Now |
|---|---|
| `mac/web` and `viewer/` | the modules of `src/` that they import stay where they are, as the app, the viewer or both draw with them. The pages of the app start in `mac/web` (`editor.html`, `presentation.html`, `render.html`), those of the viewer in `viewer`. The policy of the viewer's frames is in `viewer/csp.ts` |
| `mac/checks/handover.mjs` | builds the bridge from the maintenance branch, with that branch's scripts (`mac/checks/bridge.mjs`, [below](#what-only-a-signed-build-proves)) |
| `mac/release.mjs`, `sign.mjs`, `identity.mjs`, `credentials.mjs` and `mac/checks/*` | what they import of `scripts/` stays there, without what only the Electron app needed (#811). The entitlements are compared with a list in `mac/sign.mjs`, no longer with those of 1.1 |
| The golden cases of the document core and of the pages | frozen: the specification of the native app, without the generators that wrote them ([The golden cases](native/document-core.md#the-golden-cases)) |
| The template bundles that the Swift compiler has to match | fixtures in `mac/Tests/TemplateCompilerTests/Fixtures`, as `desktop/project.ts` of 1.1 made them |
| `scripts/released-templates.mjs` | hashes with `scripts/template-hash.mjs` beside it |
| `scripts/generate-update-feeds.mjs`, `scripts/update-feed.ts`, `scripts/release-app.mjs` | whole: the feeds of both apps and the refusal of a 1.1.x on `main` go by them |
| The images of the template screenshots | [of 1.1](docs-site.md#template-screenshots), until the native app draws them |

Still open:

- [ ] **Fixtures of an interrupted save and an interrupted pull** (#803): one folder for each write that matters, of each step of `applyStagedPull` (`desktop/sync-pull.ts`) and of the save journal, with what a correct recovery leaves. Written once by a generator on the maintenance branch, which has the code that leaves such folders, and committed to `main` below `mac/Tests/BookTests/Fixtures/`, where the tests of `mac/Sources/LegacyImport/ElectronPull.swift` and of the saving read them.
- [ ] **A rehearsal of the real upgrade** (#810): 1.1 → the pinned release → the newest native release, on both channels. `mac/checks/handover.mjs --channel stable|beta` does it with a bridge built from the maintenance branch and native apps of the checkout; the published ones cannot stand in, as they have the real ID and key. It needs a Developer ID, so it is a step for the owner, and not one of `mac/checks/run.mjs`.
- [ ] **The web viewer reads what the native app wrote** (#805): books and sync data, with commit headers of version 3, as fixtures written by the native app and read by `tests/viewer-*.test.ts`.

## What only a signed build proves

`mac/checks/upgrade.mjs` tests everything of an update that works with ad-hoc signatures: the signed appcasts, the refusals, the EdDSA signature, the installation and the restart. An ad-hoc signature has no team, so these need a Developer ID:

- An update of another team is refused. `ArchiveCheck` compares the team only if the running app has one.
- Sparkle's helpers run with the hardened runtime, a team and library validation, and replace a notarized app that Gatekeeper then accepts.
- **Squirrel.Mac in the Electron app accepts the native app** (the same bundle ID and team) and installs it, and the bridge's watcher then opens it. `mac/checks/handover.mjs` tests this with your Developer ID, in `.build/upgrade-test` and with the ID `ch.wirhabenzeit.imageflow.upgrade-test`. It builds the Electron app in a temporary worktree of `origin/maintenance/1.1` (`.build/bridge`), with `npm ci` and the scripts of that branch, and removes it afterwards: no signed bridge is kept anywhere. `--bridge-ref REF` takes another commit, and `--bridge PATH` a checkout that has run `npm ci` and `npm run build`. The test goes on to a second native release by the signed appcast, and takes `--channel stable` or `beta`. Its `--rehearsal` needs none: there the test puts the native app into place, the watcher opens it, and all but Squirrel is tried. If the test fails, it prints what Squirrel's installer said.

## Before the first release

Until `1.2.0-beta.1`, `mac/credentials.mjs` refused to sign or notarize the native app for a tag that would be published. That is gone. Of what was open then:

1. **The key of the updates** ([above](#the-key-of-the-updates)) is set.
2. **The bridge** ([above](#the-macos-cut-off)) is released as `1.1.0-beta.8`, which does not open the native app. `1.1.0-beta.9`, which [does](#what-squirrel-does-not-do), and `1.1.0` are to follow.
3. **The hand-over test** has to pass with a Developer ID.
4. **Both apps on one Mac.** A release build does not start while another app with its bundle ID runs from another place, such as the Electron app: it says so and quits. If it runs itself, that window comes to the front. This remains:
   - **One writer per book**, whichever app opens it first: from `1.1.0-beta.9` on the bridge holds a lock of the kernel while it has a book open for editing, and the native app takes the same one (`desktop/shared-lock.ts`, `mac/Sources/Book/BridgeLock.swift`; [One writer across both apps](native/book-store.md#one-writer-across-both-apps)). It asks for nothing else since #803: `1.1.0-beta.9` and `1.1.0` have that lock, and no older bridge hands over.
   - A copy older than the bridge (1.0.x, and the betas of 1.1 before this lock) takes no such lock and knows nothing of the native app. It can open a book that is open there, and both would then save it. That is accepted.
   - **Going back** to the Electron app: it continues from the sync record it had when the native app took the book over, not from what was synced since ([State of this Mac](native/book-store.md#state-of-this-mac)).

## The workflow

`.github/workflows/release.yml` releases the native app: `version`, `build-native`, `sign-and-notarize-native`, `draft`, `publish` and `refresh-feeds`, one after the other. The maintenance branch has a workflow of its own by this name for a 1.1.x. `version` fails for a version of the Electron app (`scripts/release-app.mjs`); the workflow has no rule of its own.

- `draft`, `publish` and `refresh-feeds` have conditions that name the jobs which must have succeeded: a build that failed, was cancelled, or was skipped by mistake makes no draft.
- **A tag alone is enough.** No other run has to have passed on the commit: every test of **Packaged app** is in the build jobs, before anything is signed. That run is an early warning, and this one is the gate. There is no shortcut for a commit that has a green run already, as that run tested another build than the one that is released. If a test fails, nothing was signed or published ([Test tags and retries](../releasing.md#test-tags-and-retries)).
- **Hosted Macs are scarce**, and each job waits for one of its own: a release takes two. A job that none took is started again by itself (`.github/workflows/rerun-unacquired.yml`, [Continuous integration](testing.md#continuous-integration)).
- `build-native` runs `npm ci`, `npm run build` and `bash mac/build.sh --release`, packs that app, and then runs the Swift tests and builds the development app (`node scripts/mac-suites.mjs swift`), `mac/checks/release.mjs --built` on copies of the packed app, and `mac/checks/upgrade.mjs` on the development build. It uploads the app only if all of it passes. It has no secret and is not in the `release` environment. It passes the unsigned app and its debug information on as one archive, since an artifact by itself keeps neither links nor which files are programs.
- `sign-and-notarize-native` is in the `release` environment, so the approval comes after the build. It checks out the tagged commit again, and installs no package and takes no cache: install scripts and build tools ran on another runner, and cannot reach the secrets. All its scripts use Node and the tools of macOS and Xcode alone (`tests/sign-update.test.ts`).
  1. It validates the credentials and the private key of the updates (`node mac/update-key.mjs check-private`).
  2. It unpacks the app, signs it and notarizes it, each with the credentials of Apple in a temporary keychain.
  3. It signs the ZIP for updates (`node mac/sign-update.mjs`) and writes the signed appcasts, in a step that has this key and no Apple credentials, and uploads the files.
  4. It launches the signed app (`mac/checks/release.mjs --signed`). This comes last because the app has programs from npm packages in it (esbuild, tsc), which must not run before a step with a secret. If it fails, the job fails and there is no draft; the two submissions to Apple were then for nothing.
- The secrets are those of [Mac signing](../signing.md#github-actions-credentials) and `SPARKLE_ED_PRIVATE_KEY`, in the `release` environment, each only in the steps that need it.
- **What remains open:** a malicious package can still change the app while it is built, and the signature then covers that. `mac/sign.mjs` refuses programs it does not know, but not a changed one.
- `version` first requires the tagged commit on the branch of its app (`scripts/release-branch.mjs`, [Two release lines](#two-release-lines)), and `sign-and-notarize-native` requires it again before its first credential. `tests/release-workflow.test.ts` holds every job of the `release` environment to that.
- `tests/release-workflow.test.ts` tries the conditions of the later jobs with every combination of results.
- `scripts/release-draft.mjs` takes exactly the files of the app that the version is, and `scripts/release-publish.mjs` publishes only a release that has all of them and none of the other app.
- `draft` and `publish` run without `npm ci`, so their scripts must import no package. `tests/release-app.test.ts` holds them to it.
- An update of the app is tested in `build-native` (`mac/checks/upgrade.mjs`), with ad-hoc signatures; [what only a signed build proves](#what-only-a-signed-build-proves) is not in the workflow.

**Packaged app** (`packaged.yml`) runs on a push to `main` that changes the version in `package.json` (`scripts/version-changed.mjs`, on Linux), and when it is started by hand, as one job on one hosted Mac. No release needs it. It compares the version with the branch first, then runs `node scripts/mac-suites.mjs swift`, `node mac/checks/release.mjs` and `node mac/checks/upgrade.mjs`.

The **verify** job of `pages.yml` compares the heads of both feeds and of the hand-over, and the signed appcasts, in both channels, with what is live, at both addresses.

### What a rehearsal has to show

After a `1.2.0-test.N` tag:

- `build-native`, `sign-and-notarize-native`, `draft` and `publish` run. `refresh-feeds` is skipped.
- The signed app launches on the runner with library validation, and Apple accepts the app and the disk image within the time limit.
- The draft has the files under [What a release publishes](#what-a-release-publishes) and no other, and stays a draft.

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

   It fetches and builds the Electron app of `origin/maintenance/1.1` first, which takes some minutes.

   Check: the second line that begins with `ok` says that Squirrel installed the native app and the watcher opened it.

7. In the other account, one update with the real key: install the notarized `-test.1`, and look for updates. It must say that it is up to date, or that it could not check as long as no signed appcast is published, and not hang.

8. Go through [The order of the releases](#the-order-of-the-releases).
