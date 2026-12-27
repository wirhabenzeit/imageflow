# Releasing the native Mac app

The native app (`mac/`, #715) is to replace the Electron app under the same name and bundle ID. This page has what a release build is, how it is signed and packaged, the workflow that is proposed for it, and what the owner has to do and to check. Until the decisions under [Before the first release](#before-the-first-release) are made, releases are those of the Electron app ([Releasing ImageFlow for Mac](../releasing.md)).

```sh
npm ci && npm run build
bash mac/build.sh --release          # .build/mac-release/ImageFlow.app, not signed; needs the key of the updates (below)
node mac/sign.mjs                    # signs, verifies and prints a report; ad hoc without APPLE_SIGNING_IDENTITY
node mac/release.mjs                 # notarizes, and writes the ZIP and the DMG into out/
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

`mac/release.mjs` signs the ZIP with `SPARKLE_ED_PRIVATE_KEY`, and stops before it sends anything to Apple if that is missing or does not belong to the key in the app. To try a release build without the key: `eval "$(node mac/update-key.mjs throwaway)"`, which sets both halves of a new one for this shell.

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
| `{stable,beta}/darwin-arm64/HANDOVER.json` | the release that the Electron app hands over to ([below](#the-macos-cut-off)) |
| `releases/<version>/darwin-arm64/update.json` and `appcast.xml` | one release |
| `downloads.json` | the disk images. The download button of the website still reads `updates/downloads.json`, that of the Electron app |

## The macOS cut-off

The native app needs macOS 15. **Released Electron apps cannot be kept from it by anything in their feed:** they compare versions only (`selectUpdate`), and drop fields they do not know (`parseUpdateRelease`). So native builds have names and a feed of their own, which those apps do not read. `updates/{stable,beta}/…` never names one.

The last Electron releases are the bridge. They look in the native feed first, on Apple silicon with macOS 15 or later:

- There they find the native app, and Squirrel installs it.
- On macOS 13 and 14 they stay what they are, and are the last ones there.
- A 1.x that is older finds the bridge in the old feed, as any update, and then does the same. So **the bridge has to stay the newest release of the old feed**, in both channels.

The native app itself compares `minimumSystemVersion` too, so a later one may need a later macOS: it then says which version there is and what it needs.

In the code, `checkUpdateFeed` in `desktop/update-feed.ts` is what each check of the Electron app runs, and `selectHandover` in `src/update-feed.ts` decides whether a native release is one to hand over to:

1. It reads the old feed, `native/<channel>/darwin-arm64/HANDOVER.json`, and the `update.json` of the release in it, which has to agree with it. A native release has to be later than the running app, and to run on this macOS. The stable channel takes no beta.
2. If the old feed has an Electron release between the running app and the native one, that comes first. So **a bridge that cannot hand over is repaired by another Electron release**, such as `1.1.1`. Squirrel's failures arrive long after the check, and the app keeps no record of them.
3. Otherwise Squirrel gets the address of the native `update.json`. It has what Squirrel's server mode reads (`url`, `name`, `notes`, `pub_date`), and Squirrel ignores the rest.
4. With no native release to take, or any trouble with its feed, only the old feed counts, as before the bridge. Trouble with the old feed does not stop a hand-over. What is read before a hand-over may take 10 seconds in all. macOS 13 and 14 and Intel do not ask for the native feed.

If the download fails or Squirrel refuses the native app, Settings says that the new version could not be installed, with a button to the releases on GitHub, and the next check tries again. `tests/handover.test.ts` has the cases, and `mac/checks/handover.mjs` does the whole hand-over with a Developer ID.

`HANDOVER.json` has the shape of `RELEASES.json`, but names the newest native release of the channel that macOS 15.0 runs (`buildHandoverFeed`). A later one for a later macOS therefore does not hide it from a Mac that kept the bridge. Only the bridge reads it: **with `release: null` in it, no Electron app hands over any more, while native apps go on updating.** The file is made anew with every publication of the website, so to empty it, let `buildHandoverFeed` return no release and publish the website.

**No Electron release may be numbered like the first native one or above: only 1.1.x.** As long as the native feed answers, the app does not take such a release. But if that feed fails for one check, it does, and then no native release below it is an update: that Mac stays with the Electron app.

### The order of the releases

| | Beta | Final |
|---|---|---|
| The bridge (Electron) | `1.1.0-beta.8` | `1.1.0` |
| The native app | `1.2.0-beta.1` | `1.2.0` |

1. Set the key of the updates, change the workflows as proposed below, and rehearse with a `-test.N` tag.
2. Run the hand-over test with your Developer ID (below). Do not go on if it fails.
3. Release the bridge from a commit whose workflow still builds Electron. Publish it as a beta first (`1.1.0-beta.8`), then as a final version (`1.1.0`): Macs on the stable channel only take a final one.
4. Remove `refusePublished` from `mac/credentials.mjs`, and publish the first native beta, `1.2.0-beta.1`. Whoever has the bridge and the beta channel gets it on macOS 15.
5. Publish the final native version, `1.2.0`. From now on publish no Electron release above the bridge except to repair it or for macOS 13 and 14, and only as 1.1.x.

Once the native app is final, point the download button of the website at `updates/native/downloads.json`, and offer the bridge's DMG for macOS 13 and 14.

## What only a signed build proves

`mac/checks/upgrade.mjs` tests everything of an update that works with ad-hoc signatures: the feeds, the refusals, the EdDSA signature, the installation and the restart. An ad-hoc signature has no team, so these need a Developer ID:

- An update of another team is refused. `ArchiveCheck` compares the team only if the running app has one.
- Sparkle's helpers run with the hardened runtime, a team and library validation, and replace a notarized app that Gatekeeper then accepts.
- **Squirrel.Mac in the Electron app accepts the native app** (the same bundle ID and team), installs it and opens it. `mac/checks/handover.mjs` tests this with your Developer ID, in `.build/upgrade-test` and with the ID `ch.wirhabenzeit.imageflow.upgrade-test`. Its `--rehearsal` needs none: there the test puts the native app into place, and all but Squirrel is tried.

## Before the first release

Only `-test.N` tags work now, which stay drafts: `mac/credentials.mjs` refuses to sign or notarize for a tag that would be published (`refusePublished`). These are open:

1. **The key of the updates** ([above](#the-key-of-the-updates)).
2. **The bridge** ([above](#the-macos-cut-off)) is in the code, and has to be released.
3. **The hand-over test** has to pass with a Developer ID.
4. **Both apps on one Mac.** A release build does not start while another app with its bundle ID runs from another place, such as the Electron app: it says so and quits. If it runs itself, that window comes to the front. This remains:
   - The Electron app **started second** knows nothing of the native one, and can open the same book. Both would then save it.
   - **Going back** to the Electron app: it continues from the sync record it had when the native app took the book over, not from what was synced since (`mac/README.md`, *State of this Mac*).

## Proposed workflow

In `.github/workflows/release.yml`, this job replaces `mac`. `version`, `draft`, `publish` and `refresh-feeds` stay as they are. `upgrade-test` tests updates from one Electron version to another. It stays, also in the `needs` of `draft`, as long as there are Electron releases; after that `mac/checks/handover.mjs` can take its place. The secrets are those of today and `SPARKLE_ED_PRIVATE_KEY`, in the `release` environment.

The job that makes the draft has to upload `*.json` beside the ZIP and the DMG. `scripts/release-publish.mjs` publishes a release only with all three, or with both files of the Electron app, or with all five.

```yaml
  mac:
    needs: version
    runs-on: macos-latest
    environment: release
    timeout-minutes: 60
    steps:
      - uses: actions/checkout@v6
        with:
          persist-credentials: false
          fetch-depth: 0
      - uses: actions/setup-node@v6
        with:
          node-version: '22.x'
          cache: npm
      - name: Require Apple silicon
        run: node -e "if (process.arch !== 'arm64') throw new Error('Releases are built on Apple silicon')"
      - name: Recheck main before credential access
        run: node scripts/release-main.mjs
      - name: Validate release credentials before building
        env:
          APPLE_CERTIFICATE_P12_BASE64: ${{ secrets.APPLE_CERTIFICATE_P12_BASE64 }}
          APPLE_CERTIFICATE_PASSWORD: ${{ secrets.APPLE_CERTIFICATE_PASSWORD }}
          APPLE_SIGNING_IDENTITY: ${{ secrets.APPLE_SIGNING_IDENTITY }}
          APPLE_API_KEY_BASE64: ${{ secrets.APPLE_API_KEY_BASE64 }}
          APPLE_API_KEY_ID: ${{ secrets.APPLE_API_KEY_ID }}
          APPLE_API_ISSUER: ${{ secrets.APPLE_API_ISSUER }}
          APPLE_PROVISIONING_PROFILE_BASE64: ${{ secrets.APPLE_PROVISIONING_PROFILE_BASE64 }}
        run: node scripts/release-secrets.mjs
      - run: npm ci
      - name: Build without release credentials
        run: npm run build && bash mac/build.sh --release
      - name: Sign with temporary credentials
        env:
          APPLE_CERTIFICATE_P12_BASE64: ${{ secrets.APPLE_CERTIFICATE_P12_BASE64 }}
          APPLE_CERTIFICATE_PASSWORD: ${{ secrets.APPLE_CERTIFICATE_PASSWORD }}
          APPLE_SIGNING_IDENTITY: ${{ secrets.APPLE_SIGNING_IDENTITY }}
          APPLE_PROVISIONING_PROFILE_BASE64: ${{ secrets.APPLE_PROVISIONING_PROFILE_BASE64 }}
        run: node mac/credentials.mjs sign
      - name: Launch the signed app after signing credentials are removed
        run: node mac/checks/release.mjs --signed .build/mac-release/ImageFlow.app
      - name: Notarize the tested app with temporary credentials
        env:
          APPLE_CERTIFICATE_P12_BASE64: ${{ secrets.APPLE_CERTIFICATE_P12_BASE64 }}
          APPLE_CERTIFICATE_PASSWORD: ${{ secrets.APPLE_CERTIFICATE_PASSWORD }}
          APPLE_SIGNING_IDENTITY: ${{ secrets.APPLE_SIGNING_IDENTITY }}
          APPLE_API_KEY_BASE64: ${{ secrets.APPLE_API_KEY_BASE64 }}
          APPLE_API_KEY_ID: ${{ secrets.APPLE_API_KEY_ID }}
          APPLE_API_ISSUER: ${{ secrets.APPLE_API_ISSUER }}
          SPARKLE_ED_PRIVATE_KEY: ${{ secrets.SPARKLE_ED_PRIVATE_KEY }}
        run: node mac/credentials.mjs notarize
      - uses: actions/upload-artifact@v7
        with:
          name: ImageFlow-release-mac-arm64
          path: |
            out/*.zip
            out/*.dmg
            out/*.json
          if-no-files-found: error
          compression-level: 0
          retention-days: 7
          overwrite: true
```

`packaged.yml`, which has to have passed on the tagged commit, then runs `npm run build`, `bash mac/build.sh`, `node mac/checks/release.mjs` and `node mac/checks/upgrade.mjs` instead of Electron's packaged tests.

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
