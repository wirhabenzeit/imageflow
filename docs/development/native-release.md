# Releasing the native Mac app

The native app (`mac/`, #715) is to replace the Electron app under the same name and bundle ID. This page has what a release build is, how it is signed and packaged, the workflow that makes it, and what the owner has to do and to check. One workflow releases both apps, and the version decides which: below 1.2.0 it is the Electron app, 1.2.0-beta.1 and everything later is the native one (`scripts/release-app.mjs`). How to tag and what is published is in [Releasing ImageFlow for Mac](../releasing.md).

```sh
npm ci && npm run build
bash mac/build.sh --release          # .build/mac-release/ImageFlow.app, not signed; needs the key of the updates (below)
node mac/sign.mjs                    # signs, verifies and prints a report; ad hoc without APPLE_SIGNING_IDENTITY
node mac/release.mjs                 # notarizes, and writes the ZIP and the DMG into out/
node mac/sign-update.mjs             # signs that ZIP for updates and writes its JSON; mac/release.mjs does this itself if it has the key
node mac/release.mjs --rehearsal     # a ZIP and a DMG of what is there, not notarized, into .build/mac-release/rehearsal/out/
node mac/checks/upgrade.mjs          # updates one throwaway app to the next with the real Sparkle; also in mac/checks/run.mjs
node mac/checks/release.mjs          # launches copies with an ID of their own under the hardened runtime; also in mac/checks/run.mjs
```

## What a release build is

| | Development (`mac/build.sh`) | Release (`mac/build.sh --release`) |
|---|---|---|
| Bundle ID | `ch.wirhabenzeit.imageflow.native` | `ch.wirhabenzeit.imageflow`, that of the Electron app; the helpers are `….helper`, `….helperGPU`, `….helperRenderer`, `….helperPlugin`, `….helperAlerts` |
| Version | that of `package.json` | the same |
| Build number (`CFBundleVersion`) | 1 | from the version: `major.minor.(patch × 1000 + n)`, n being N of `-beta.N`, and 999 for a final version. 1.1.0-beta.7 is 1.1.7, 1.1.0 is 1.1.999, 1.1.1-beta.1 is 1.1.1001. Other prereleases, which are never published, have 0 |
| `.imageflow` books and templates | imported types, `Alternate` | exported types, `Owner`, with the document icons of the Electron app |
| Commands of checks, the stand-in for Photos, `IMAGEFLOW_…` variables, `--work`, `--settings`, `--state`, `--copies`, Chromium's switches | yes | not compiled in, or without effect (`CheckMode.swift`). `--user-data` and `--book` remain |

`mac/identity.mjs` writes this; what both apps share is in `scripts/mac-identity.mjs`. In Xcode, **Release** is the release build and **Profile** an optimized development build.

**Do not build Release in Xcode on a Mac where ImageFlow is used.** Xcode registers what it builds with Launch Services, so macOS may open books with it. `mac/build.sh --release` registers nothing. Launching its app does, as does unpacking the ZIP.

### What it reads and writes of the user

The same places as the Electron app, as it is the same app:

- `~/Library/Application Support/ImageFlow` (or `--user-data`): `settings.json` (read once), `native-settings.json`, `books/`, `Templates/`, `persistence/`, `source-access/`, `source-cache/`, `Cache/`, `recent-documents.json`, `lightroom-bridge.json`, `mcp-connection.json`, and `Local Storage/` (read once, for the panels, the arrangement of the photos and hidden covers)
- `~/Library/Application Support/ch.wirhabenzeit.imageflow/inline-drafts`, `~/Library/Caches/ch.wirhabenzeit.imageflow` and the preferences `ch.wirhabenzeit.imageflow`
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
| `esbuild`, `tsc`, `imageflow-mcp` | none | Go and Swift programs that compile nothing at run time |
| Chromium's framework and its libraries, Sparkle's framework | none | libraries have none |
| Sparkle's `Autoupdate` and `Updater.app` | none | they verify an update, put it in the place of the app and open it |

An **ad-hoc** signature has no team, so library validation would refuse Chromium's framework. Only there, `mac/sign.mjs` adds `cs.disable-library-validation` to the app and its five helpers. A Developer ID signature never gets it, and the verification fails if one has it.

`node mac/credentials.mjs sign` and `… notarize` do the same with the secrets of the release environment, in a temporary keychain.

## Updates

[Sparkle](https://sparkle-project.org) 2.11.1 verifies and installs updates. `mac/bundle.sh` downloads its release from `https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz`, checks it against the SHA-256 written there, and puts the framework into the bundle, for Apple silicon only and without its XPC services, which only a sandboxed app needs.

ImageFlow decides, Sparkle installs:

1. The app reads `RELEASES.json` of its channel and the release's `update.json`, which have to agree (`mac/Sources/Updates`, the rules of `src/update-feed.ts`; `mac/Tests/UpdatesTests/Fixtures/update-feed.json` holds both to the same answers).
2. Sparkle takes a release only as an appcast, and only over HTTP. So `appcast.xml` lies beside `update.json`, made from the same data, with this one release. If any field differs from what the app chose, nothing is downloaded.
3. Sparkle checks the EdDSA signature of the ZIP before it unpacks it. It would be content with either this or the Developer ID; two settings in `mac/Info.plist` make this one mandatory (`SUVerifyUpdateBeforeExtraction`, and `SUAllowsKeyRotationBeforeExtraction` off).
4. The app then unpacks the ZIP itself and checks the Developer ID, the team, the bundle ID, the version, the build number and the macOS version (`ArchiveCheck.swift`), as Sparkle does not compare the team. Only then does it offer **Restart to Update**. If it refuses, it calls off what Sparkle has prepared. One gap remains: if the app is killed in the seconds between, Sparkle installs an archive that has the owner's EdDSA signature, but whose team and version were not checked. Even then its installer refuses a lower `CFBundleVersion` than the installed one. Possible later, and not done: a signed appcast (`SURequireSignedFeed`, with `SUSignedFeedFailureExpirationInterval` 0, and the appcast signed in the release job) and `SURequireFeedBundleIdentifier`.

An update that is ready is also installed when the user quits, as in the Electron app. The first check is after the start, then every four hours, while **Settings → General → Updates** has it on. A development build, a check, and an app on a disk image or in a folder that cannot be written looks for nothing; only a release build can reach `imageflow.uk` at all (`FeedReader.mayRequest`).

### The key of the updates

It is made once. **Whoever has the private half and a Developer ID of the team can update every installed app. If it is lost, no installed app can be updated any more**, so keep a copy where you keep the certificate.

```sh
bash mac/build.sh                                            # puts Sparkle's tools into .build/sparkle/bin
.build/sparkle/bin/generate_keys --account imageflow         # makes the key in your login keychain and prints the public half
.build/sparkle/bin/generate_keys --account imageflow -x <private folder>/imageflow-update-key
gh secret set SPARKLE_ED_PRIVATE_KEY --env release < <private folder>/imageflow-update-key
```

Then put the public half into `releasePublicKey` in `mac/update-key.mjs` and commit it, store the exported file in your password manager and delete it from the disk. Until then `mac/build.sh --release` fails at once, and a Developer ID build with another key is refused by `mac/sign.mjs`.

`mac/sign-update.mjs` signs the ZIP with `SPARKLE_ED_PRIVATE_KEY` and writes the JSON file beside it. It loads no npm package, so none runs in a process that has the key. With the key in its environment, `mac/release.mjs` stops before it sends anything to Apple if it does not belong to the key in the app, and starts `mac/sign-update.mjs` at the end; without it, run that yourself. To try a release build without the key: `eval "$(node mac/update-key.mjs throwaway)"`, which sets both halves of a new one for this shell.

## What a release publishes

| File in the GitHub release | Used by |
|---|---|
| `ImageFlow-<version>-native-mac-arm64.zip` | updates |
| `ImageFlow-<version>-native-mac-arm64.json` | the feed: the EdDSA signature, the build number and the oldest macOS of that ZIP |
| `ImageFlow-<version>-native-arm64.dmg` | the first installation |

`scripts/generate-update-feeds.mjs` makes these from them, and those of the Electron app as before:

| File below `https://imageflow.uk/updates/native/` | |
|---|---|
| `{stable,beta}/darwin-arm64/RELEASES.json` | the newest release of a channel |
| `releases/<version>/darwin-arm64/update.json` and `appcast.xml` | one release |
| `downloads.json` | the disk images. The download button of the website still reads `updates/downloads.json`, that of the Electron app |

## The macOS cut-off

The native app needs macOS 15. **Released Electron apps cannot be kept from it by anything in their feed:** they compare versions only (`selectUpdate`), and drop fields they do not know (`parseUpdateRelease`). So native builds have names and a feed of their own, which those apps do not read. `updates/{stable,beta}/…` never names one.

One more Electron release makes the bridge. It looks in the native feed first, if the Mac has macOS 15:

- On macOS 15 and later it finds the native app there, and Squirrel installs it.
- On macOS 13 and 14 it stays what it is, and is the last one there.
- A 1.x that is older finds the bridge in the old feed, as any update, and then does the same. So **the bridge has to stay the newest release of the old feed**, in both channels.

The native app itself compares `minimumSystemVersion` too, so a later one may need a later macOS: it then says which version there is and what it needs.

The change for the bridging release, which is **not made yet** as it changes the Electron app. In `desktop/main.ts`, `checkFeed` begins with:

```ts
const checkFeed = async () => {
  // The native app takes over where it runs. Any trouble with its feed leaves the Electron app its own.
  if (process.arch === 'arm64' && systemIsAtLeast(process.getSystemVersion(), '15.0')) {
    const base = updateTestConfiguration ? updateTestConfiguration.baseURL + '/native' : nativeAppUpdateBaseURL, channel = settings.value.updateChannel;
    const read = (url: string) => readUpdateJSON(url, ((input, init) => systemNetwork!.fetch(input as string, init)) as typeof fetch);
    const choice = await read(`${base}/${channel}/darwin-arm64/RELEASES.json`)
      .then((feed) => selectNativeUpdate(feed, channel, 'darwin-arm64', app.getVersion(), process.getSystemVersion())).catch(() => undefined);
    if (choice?.kind === 'update') {
      autoUpdater.setFeedURL({ url: nativeUpdateURL(base, 'darwin-arm64', choice.release.version), serverType: 'default' });
      autoUpdater.checkForUpdates();
      return;
    }
  }
  return checkUpdateFeed({ … as today … });
};
```

It needs a test that macOS 14 and a broken native feed lead to the old one.

### The order of the releases

1. Set the key of the updates, push the change of the workflows ([below](#the-workflow)), and rehearse the native release with a `1.2.0-test.N` tag, which stays a draft. The version alone makes it native; a `1.1.0-test.N` tag rehearses the Electron release. `package.json` on `main` has to have the version of each tag, so it goes back to 1.1 for the next step.
2. Run the hand-over test with your Developer ID (below). Do not go on if it fails.
3. Release the bridge: `1.1.0-beta.8`, then `1.1.0`. Macs on the stable channel only take the final one. Its version makes the workflow build the Electron app.
4. Remove `refusePublished` from `mac/credentials.mjs` and its test from `tests/native-release.test.ts`, and publish `1.2.0-beta.1`. Whoever has the bridge and the beta channel gets it on macOS 15.
5. Publish `1.2.0`. From now on an Electron release is only for macOS 13 and 14.

### A later 1.1.x for macOS 13 and 14

The version in `package.json` on `main` decides, and a tag has to be on `main`. So set it back to `1.1.1` in a pull request, wait for **Packaged app**, which then tests the Electron app, tag that commit, and set it forward again in the next pull request. Nothing else has to change:

- The old feed names it, and never a native release; the native feed names no Electron release. `scripts/generate-update-feeds.mjs` goes by the version as well as by the names of the files.
- A Mac with macOS 15 that still has the Electron app looks in the native feed first only if the fix has the bridge too, and the fix is now the newest release of the old feed. So release it from a commit that has the bridge.
- It does not become GitHub's *Latest* release while a later final version is published.

Once the native app is final, point the download button of the website at `updates/native/downloads.json`, and offer the bridge's DMG for macOS 13 and 14.

## What only a signed build proves

`mac/checks/upgrade.mjs` tests everything of an update that works with ad-hoc signatures: the feeds, the refusals, the EdDSA signature, the installation and the restart. An ad-hoc signature has no team, so these need a Developer ID:

- An update of another team is refused. `ArchiveCheck` compares the team only if the running app has one.
- Sparkle's helpers run with the hardened runtime, a team and library validation, and replace a notarized app that Gatekeeper then accepts.
- **Squirrel.Mac in the Electron app accepts the native app** (the same bundle ID and team), installs it and opens it. `mac/checks/handover.mjs` tests this with your Developer ID, in `.build/upgrade-test` and with the ID `ch.wirhabenzeit.imageflow.upgrade-test`. Its `--rehearsal` needs none: there the test puts the native app into place, and all but Squirrel is tried.

## Before the first release

For the native app only `-test.N` tags work now, which stay drafts: `mac/credentials.mjs` refuses to sign or notarize for a tag that would be published (`refusePublished`). Besides it, only the missing key of the updates stops such a tag. These are open:

1. **The key of the updates** ([above](#the-key-of-the-updates)).
2. **The bridging Electron release** ([above](#the-macos-cut-off)).
3. **The hand-over test** has to pass with a Developer ID.
4. **Both apps on one Mac.** A release build does not start while another app with its bundle ID runs from another place, such as the Electron app: it says so and quits. If it runs itself, that window comes to the front. This remains:
   - The Electron app **started second** knows nothing of the native one, and can open the same book. Both would then save it.
   - **Going back** to the Electron app: it continues from the sync record it had when the native app took the book over, not from what was synced since (`mac/README.md`, *State of this Mac*).

## The workflow

`.github/workflows/release.yml` has a build job for each app, and `version` says which one runs. Its output `app` is `electron` or `native`, from `scripts/release-app.mjs`; the workflow has no rule of its own.

| Job | Electron, below 1.2 | Native, from 1.2 on |
|---|---|---|
| `version` | runs | runs |
| `mac`, `upgrade-test` | run | skipped |
| `mac-native` | skipped | runs |
| `draft`, `publish`, `refresh-feeds` | run | run |

- GitHub skips a job if one above it was skipped. So `draft` has a condition that names the jobs which must have succeeded for this app: a build that failed, was cancelled, or was skipped by mistake makes no draft. `publish` and `refresh-feeds` have conditions for the same reason.
- `mac-native` validates the credentials and the private key of the updates (`node mac/update-key.mjs check-private`) before it builds, builds without any, signs, launches the signed app without credentials (`mac/checks/release.mjs --signed`), notarizes, and only then signs the ZIP for updates (`node mac/sign-update.mjs`), in a step that has this key and no Apple credentials. The secrets are those of the Electron release and `SPARKLE_ED_PRIVATE_KEY`, in the `release` environment, each only in the steps that need it.
- **What remains open:** the install scripts of `npm ci` and the build run earlier on the same runner, so a malicious package could change what later steps run, and so get at their secrets. Only a signing job of its own, without `npm ci`, that takes the ZIP as an artifact would close that for the key of the updates. It would need a second approval of the `release` environment, and is not built.
- `version` fails unless its output `app` is one of the two, or both builds would be skipped and the run would end green without a release. `tests/release-workflow.test.ts` tries the conditions of the later jobs with every combination of results.
- `scripts/release-draft.mjs` takes exactly the files of the app that the version is, and `scripts/release-publish.mjs` publishes only a release that has all of them and none of the other app.
- `draft` and `publish` run without `npm ci`, so their scripts must import no package. `tests/release-app.test.ts` holds them to it.
- `upgrade-test` updates one Electron version to another. The native app has `mac/checks/upgrade.mjs` in **Packaged app** instead, with ad-hoc signatures; [what only a signed build proves](#what-only-a-signed-build-proves) is not in the workflow.

**Packaged app** (`packaged.yml`), which has to have passed on the tagged commit, asks the same script about `package.json`. For a native version it runs `npm run build`, `bash mac/build.sh`, `node mac/checks/release.mjs` and `node mac/checks/upgrade.mjs` instead of the packaged tests of the Electron app. As the tag has to match `package.json`, the run that `scripts/release-packaged.mjs` asks for has always tested the app that is released.

The **verify** job of `pages.yml` compares only the feeds of the Electron app with what is live. After a native release, look at `https://imageflow.uk/updates/native/beta/darwin-arm64/RELEASES.json` yourself.

### What a rehearsal has to show

After a `1.2.0-test.N` tag:

- **Packaged app** passed on the commit with the native checks. They open windows, which no hosted Mac had done for this app before.
- `mac` and `upgrade-test` are skipped, `mac-native` runs, and `draft` and `publish` run although two jobs above them were skipped. `refresh-feeds` is skipped.
- The signed app launches on the runner with library validation, and Apple accepts the app and the disk image within the time limit.
- The draft has the three files under [What a release publishes](#what-a-release-publishes) and no other, and stays a draft.

After a `1.1.0-test.N` tag, `mac-native` is skipped and the draft has the ZIP and the DMG of the Electron app.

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

   Check: `accepted`, `source=Notarized Developer ID`, and the three files in `out/`.

3. In the other account: `node mac/checks/release.mjs --signed .build/mac-release/ImageFlow.app` from a checkout with `npm ci && npm run build`. Check: two lines begin with `ok`. This is the first proof that Chromium loads **with** library validation.

4. There, download the DMG through a browser, so that it is quarantined, and drag the app to Applications. Check: it opens without a warning but the usual question; a new book draws, and exports a proof; Assets → Import from Photos asks for Photos and shows them; Settings → Sync offers iCloud, and a book syncs; a double click on a book opens it.

5. There, install the last Electron release first, use it (move panels, sort photos, hide a cover, link an original), quit it, and replace it with the native app. Check: settings, recent books, panels, photo order, the hidden cover and access to the originals are there.

6. In your own account, the hand-over from Electron. macOS asks once whether to trust a certificate for `127.0.0.1`, which the test removes again.

   ```sh
   npm run build && bash mac/build.sh
   APPLE_SIGNING_IDENTITY="Developer ID Application: <name> (<team ID>)" node mac/checks/handover.mjs
   ```

   Check: the second line that begins with `ok` says that Squirrel installed and opened it.

7. In the other account, one update with the real key: install the notarized `-test.1`, and look for updates. It must say that it is up to date, or that it could not check as long as no native feed is published, and not hang.

8. Go through [The order of the releases](#the-order-of-the-releases).
