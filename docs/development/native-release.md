# Releasing the native Mac app

The native app (`mac/`, #715) is to replace the Electron app under the same name and bundle ID. This page has what a release build is, how it is signed and packaged, the workflow that is proposed for it, and what the owner has to do and to check. Until the decisions under [Before the first release](#before-the-first-release) are made, releases are those of the Electron app ([Releasing ImageFlow for Mac](../releasing.md)).

```sh
npm ci && npm run build
bash mac/build.sh --release          # .build/mac-release/ImageFlow.app, not signed
node mac/sign.mjs                    # signs, verifies and prints a report; ad hoc without APPLE_SIGNING_IDENTITY
node mac/release.mjs                 # notarizes, and writes the ZIP and the DMG into out/
node mac/release.mjs --rehearsal     # a ZIP and a DMG of what is there, not notarized, into .build/mac-release/rehearsal/out/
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
| Chromium's framework and its libraries | none | libraries have none |

An **ad-hoc** signature has no team, so library validation would refuse Chromium's framework. Only there, `mac/sign.mjs` adds `cs.disable-library-validation` to the app and its five helpers. A Developer ID signature never gets it, and the verification fails if one has it.

`node mac/credentials.mjs sign` and `… notarize` do the same with the secrets of the release environment, in a temporary keychain.

## What a release publishes

The names and the layout are those of the Electron releases, so the feed and the website need no change:

| File | Used by |
|---|---|
| `ImageFlow-<version>-mac-arm64.zip` | `updates/{stable,beta}/darwin-arm64/RELEASES.json` and `updates/releases/<version>/darwin-arm64/update.json` |
| `ImageFlow-<version>-arm64.dmg` | `updates/downloads.json`, the download button of the website |

## Before the first release

A published native release would be offered **by the update feed to every Electron app**. These have to be solved first. Until then only `-test.N` tags work, which stay drafts: `mac/credentials.mjs` refuses to sign or notarize for a tag that would be published (`refusePublished`). The milestone of the updater removes that line, once 1 to 3 are solved.

1. **macOS.** The native app needs macOS 15. The feed names no system version and Electron's app does not compare one, so an older Mac would be offered an app that cannot open there. What Squirrel does with it is not tested.
2. **No updater.** The native app has none yet, so whoever gets it stays on that version. Its **Check for Updates** says so and names the website.
3. **Electron → native upgrade test** (open; it takes the place of today's signed upgrade test). It must prove that
   - Squirrel.Mac in the last Electron release accepts the native app, which has the same bundle ID and team, installs it and starts it,
   - the book, settings and sync of the user are there afterwards,
   - a Mac with macOS 13 or 14 is not offered it.
4. **Both apps on one Mac.** A release build does not start while another app with its bundle ID runs from another place, such as the Electron app: it says so and quits. If it runs itself, that window comes to the front. This remains:
   - The Electron app **started second** knows nothing of the native one, and can open the same book. Both would then save it.
   - **Going back** to the Electron app: it continues from the sync record it had when the native app took the book over, not from what was synced since (`mac/README.md`, *State of this Mac*).

## Proposed workflow

In `.github/workflows/release.yml`, this job replaces `mac`. `version`, `draft`, `publish` and `refresh-feeds` stay as they are. `upgrade-test` tests updates from one Electron version to another. It stays, also in the `needs` of `draft`, until the Electron → native upgrade test (above) replaces it. The secrets are those of today, in the `release` environment.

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
        run: node mac/credentials.mjs notarize
      - uses: actions/upload-artifact@v7
        with:
          name: ImageFlow-release-mac-arm64
          path: |
            out/*.zip
            out/*.dmg
          if-no-files-found: error
          compression-level: 0
          retention-days: 7
          overwrite: true
```

`packaged.yml`, which has to have passed on the tagged commit, then runs `npm run build`, `bash mac/build.sh` and `node mac/checks/release.mjs` instead of Electron's packaged tests.

## Steps for the owner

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
   # or APPLE_API_KEY="<path>/AuthKey_<key ID>.p8" APPLE_API_KEY_ID="<key ID>" APPLE_API_ISSUER="<issuer ID>"
   node mac/release.mjs
   spctl --assess --verbose=4 --type execute .build/mac-release/ImageFlow.app
   xcrun stapler validate out/ImageFlow-<version>-arm64.dmg
   ```

   Check: `accepted`, `source=Notarized Developer ID`, and both files in `out/`.

3. In the other account: `node mac/checks/release.mjs --signed .build/mac-release/ImageFlow.app` from a checkout with `npm ci && npm run build`. Check: two lines begin with `ok`. This is the first proof that Chromium loads **with** library validation.

4. There, download the DMG through a browser, so that it is quarantined, and drag the app to Applications. Check: it opens without a warning but the usual question; a new book draws, and exports a proof; Assets → Import from Photos asks for Photos and shows them; Settings → Sync offers iCloud, and a book syncs; a double click on a book opens it.

5. There, install the last Electron release first, use it (move panels, sort photos, hide a cover, link an original), quit it, and replace it with the native app. Check: settings, recent books, panels, photo order, the hidden cover and access to the originals are there.

6. Decide on [Before the first release](#before-the-first-release), change the workflows as proposed, and rehearse with a `v<version>-test.1` tag. Check: the draft has both files, and nothing was published.
