# Releasing ImageFlow for Mac

**The version decides which app is released.** Below 1.2.0, with all prereleases of 1.1, it is the Electron app; from 1.2.0-beta.1 on it is the native app (`scripts/release-app.mjs` has the rule). Both are tagged in the same way and go through the same workflow, with a build job each. **Each is tagged on its own branch:** the native app on `main`, a 1.1.x on the maintenance branch `maintenance/1.1`, and where this page says `main`, a 1.1.x has that branch instead ([Two release lines](development/native-release.md#two-release-lines), with [the steps of a 1.1.x](development/native-release.md#a-repair-release-from-the-maintenance-branch)). This page describes what they share and what is particular to the Electron app; [Releasing the native Mac app](development/native-release.md) has the build, the signing, the updates and [the order of the first releases](development/native-release.md#the-order-of-the-releases).

The **Release** workflow builds Apple silicon downloads when a `v*.*.*` tag is pushed. It checks the tag against `package.json` and verifies that the tagged commit belongs to the branch that releases this app on `origin` (`scripts/release-branch.mjs`), then builds and tests the Developer ID signed app, notarizes and staples the app and DMG, then stages the ZIP and DMG (for the native app also what its update feeds are made of) in a draft with generated notes and automatically publishes beta and stable releases. A tag alone is enough: every check a release needs runs in that workflow, before it publishes. Approving the protected **release** environment is the only release approval. The workflow explicitly starts **Pages** on `main` to refresh and verify the update feeds. Rehearsal and other experimental prerelease tags remain drafts. Ordinary PR checks stay separate.

The seven release secrets in [Mac signing and notarization](signing.md) (six for signing and notarization, and the provisioning profile for iCloud) must be configured in the protected **release** environment first, with no repository-level copies. A native release also needs `SPARKLE_ED_PRIVATE_KEY`, [the key of its updates](development/native-release.md#the-key-of-the-updates). It accepts only `v*` tags, requires approval by `wirhabenzeit`, and disables administrator bypass. The repository is public, so release downloads and channel feeds are accessible without credentials; they would stop working for users if it were made private.

## Prepare and tag

1. On a release-preparation branch, choose the version and update both package files:

   ```sh
   npm version 1.0.0 --no-git-tag-version
   ```

   Then record the built-in templates this version ships, so books made from them stay trusted for their network sites after a later update changes them:

   ```sh
   node scripts/released-templates.mjs
   ```

   Commit `package.json`, `package-lock.json` and `sample/released-templates.json`, open a PR, and merge after checks pass. The release workflow stops before approval when a built-in template's hash is missing from that list. To withdraw trust from a released built-in, for example because a site it uses changed owner, remove its hash in a later release. **ImageFlow → About ImageFlow** shows this version; packaged checks verify it against the Mac bundle and running app.

   The third-party notices need no step: every build regenerates `THIRD-PARTY-NOTICES.txt` from what it ships and stops when a shipped package has no licence text (`npm run generate:notices` writes it into an already staged app; after changing the Photobook starter's packages, run `node scripts/generate-notices.mjs --refresh-vendored`, which also writes the licence files of the packages inside MapLibre's published bundles back into the starter's `template/vendor/LICENSES/`; a dependency rebuild of the starter leaves them out, and `node scripts/generate-notices.mjs --starter-licences` alone restores them).

   Merging this commit starts the **Packaged app** workflow, as it does for every push to `main` or the maintenance branch that changes the version in `package.json`. On one hosted Mac it builds the app that this version is and tests it: for the native app the Swift tests (`node scripts/mac-suites.mjs swift`), `mac/checks/release.mjs` and `mac/checks/upgrade.mjs`; for the Electron app `npm run test:packaged` and the desktop smoke tests (`node scripts/mac-suites.mjs desktop`). It is the first time that a hosted Mac, with its older Swift, sees what was merged since the last version, or the last nightly run. **It is an early warning, not a condition:** the release runs all of these steps again on the tagged commit before it signs anything. But a failure there costs the version, so wait for a green run unless you are in a hurry. For any other commit, start it from **Actions → Packaged app**, for example after a change to the build or the packaging: nothing else notices a break there before the next version.

   The signed app is tested again inside the release, and a failure there burns the version, because a tag can't be moved. To catch it first, for the Electron app, run the tests on your Mac from the merged commit on `main`, with the Developer ID identity installed ([Local credentials](signing.md#local-credentials)):

   ```sh
   git switch main && git pull --ff-only
   export APPLE_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)"
   npm run package:mac
   npm run test:packaged:existing
   ```

   This signs with the hardened runtime, as the release does, without notarizing, and runs the packaged smokes against that build. It needs Poppler (`brew install poppler`) and takes over the desktop for several minutes, so use a disposable account or VM if you work while it runs. A run on a fast Mac can pass where a slow CI runner fails; for a timing failure, see [Flaky tests](development/testing.md#flaky-tests).

2. From the merged commit on `main`, create and push the matching tag:

   ```sh
   git switch main
   git pull --ff-only
   git tag -a v1.0.0 -m "ImageFlow 1.0.0"
   git push origin v1.0.0
   ```

   `v1.0.0` must match `package.json` version `1.0.0` exactly. A mismatch, a commit outside the branch of its app (`origin/main`, or `origin/maintenance/1.1` for a 1.1.x) fails before release approval or credential access. Semver build metadata (`+...`) is rejected because the updater does not treat it as a distinct version; use a new version or a prerelease suffix instead.

3. In **Actions → Release**, review the tagged commit and approve the pending **release** environment deployment. For the Electron app, one Mac job does everything: it validates the signing and notarization secrets, builds and tests the app without Apple credentials, requires the provisioning profile and signs with a temporary keychain, removes it before it repeats the packaged tests and runs the signed upgrade test, then obtains temporary credentials again for notarization. The native app is built and tested before the approval, in a job without credentials; the approval is for the job that signs it ([The workflow](development/native-release.md#the-workflow)). Once all checks succeed, it publishes the release and starts the Pages feed refresh. Wait for both workflows to succeed. The published release contains:

   ```text
   ImageFlow-1.0.0-mac-arm64.zip
   ImageFlow-1.0.0-arm64.dmg
   ```

   The ZIP is for Squirrel.Mac updates and retains `ImageFlow.app` at its root. The DMG is for first installs. A native release has [other files](development/native-release.md#what-a-release-publishes). A release that lacks one of its app's files, or has one of the other app, is not published.

## Published downloads

After approval and successful automated checks, the release is public under **GitHub → Releases**. Review the generated notes and download the DMG for an installation spot check. On an Apple silicon Mac that has not run ImageFlow before, open it, drag ImageFlow to Applications, eject the disk image, then launch the installed app. Check that Gatekeeper accepts it, **About ImageFlow** shows the expected version, and a new book made from a built-in template opens, accepts a few imported photos and exports a proof PDF.

After a stable release, refresh the documentation's template screenshots. Nothing does it automatically: the release is published with the workflow's token, which starts no release-event workflow (see [Template screenshots](development/docs-site.md#template-screenshots)).

```sh
gh workflow run template-screenshots.yml --ref main
```

Review and merge the pull request it opens on `automation/template-screenshots`, if the images changed.

No separate **Publish release** click is needed for beta or stable tags. Keep all assets attached under their original names. The built-in updater uses the public ZIP. Publishing a release does not add update support to builds that predate the updater.

## Test tags and retries

For a full workflow rehearsal, use an unused prerelease version such as `0.1.0-test.1`, merge that version through a PR onto the branch of its app, then tag the merged commit `v0.1.0-test.1`. The version chooses the app and the branch here too: `1.1.0-test.1` and every version below 1.2 rehearses the Electron release, from the maintenance branch, and `1.2.0-test.1` the native one, from `main`. Such tags produce drafts also marked **prerelease**. Leave the test draft unpublished. Drafts and rehearsal prereleases (`-test.N`) are excluded from both update feeds. Published `-beta.N` releases enter only the beta feed. A tag on an unmerged feature/test branch is deliberately rejected before credential access; no bypass is provided for rehearsals.

**If a test fails before the signing**, nothing was signed or published, and there is no draft. If the code is wrong, fix it on the branch, and release a new version with a new tag. If the test is [known to fail now and then](development/testing.md#flaky-tests), rerun the failed jobs of the same tag: `build-native` of the native app starts without an approval, and `mac` of the Electron app, which signs too, asks for it again.

A job that no hosted Mac took ("The job was not acquired by Runner…") is started again by itself, up to four times (`rerun-unacquired.yml`). If it is a job that signs, approve the **release** environment again; what the other jobs built is kept.

If the failure is transient or external, such as an Apple service outage, a network error or misconfigured secrets, fix that cause and rerun the failed jobs for the same tag. A rerun uses the original tagged commit and its workflow/scripts. If a fix needs a code change, merge it onto `main`, bump to a new version (for example, the next prerelease), and push a new matching tag. Leave any failed draft unpublished or delete it; do not move an existing release tag.

Existing draft assets can be replaced on a rerun. Draft creation requires an explicit not-found response and a successful complete lookup of pending drafts; authentication, network, rate-limit and server errors stop the job. Multiple drafts for the same tag also stop the job for manual resolution. The workflow refuses to modify an already published release; release a new version for a published-build fix.

Signing and notarization child output streams directly to Actions, including before failure or cancellation. The notarization library still waits internally for Apple's final response; if a run is interrupted before it reports a submission ID, use `xcrun notarytool history` with the same API credentials to find it, then `xcrun notarytool log <id>` to inspect it.

Signing credentials are imported only for the separate signing and notarization operations and removed immediately afterward; the API key file exists only during notarization. Only the files of the release pass to the job that stages the draft; publication follows automatically after it validates them. Publication and feed refresh use separate jobs, so a failed feed dispatch can be retried without modifying the published release. Action artifacts are retained for seven days; the assets attached to the draft release remain there.

## Stable and beta updates

The native app has [feeds of its own](development/native-release.md#updates) below `updates/native/`: a signed appcast for each channel, and [one pinned release](development/native-release.md#the-pinned-release) that the Electron app hands over to, which a new release does not change. The Electron app reads small JSON feeds published with the documentation at imageflow.uk, which name only versions below 1.2:

- Stable: `https://imageflow.uk/updates/stable/darwin-arm64/RELEASES.json`
- Beta: `https://imageflow.uk/updates/beta/darwin-arm64/RELEASES.json`

Builds before 1.0.0 read the same files under `https://wirhabenzeit.github.io/imageflow/updates/` and refuse redirects, so the **Pages** workflow keeps publishing them there too (see [Documentation site](development/docs-site.md#checks-and-publishing)).

The signed ZIPs remain GitHub Release assets. **Settings → General → Updates → Channel** selects Stable or Beta. Until a channel is chosen there, the app follows the version it is running and stores nothing: a `-beta.N` build checks Beta, a final release checks Stable, so a tester who installs a beta and never opens Settings moves to Stable with the final release that beta leads to. A chosen channel is stored in `settings.json` and survives upgrades, with one exception: the betas up to beta.30 stored `"updateChannel": "beta"` with every settings write, chosen or not, so the first final release that runs on a profile drops a stored Beta, once, and records that as `updateChannelGraduated`. A channel chosen in beta.31 or later, or in any final release, is stored with that mark, so it stays through later betas and final releases; a stored Stable is never dropped. Beta receives both beta and final releases, choosing the greatest semantic version. Stable receives final releases only. Switching to Stable never downgrades a newer beta: stable updates resume once a newer final release exists. Channel changes are disabled while a check/download or staged update is in progress. Going back to beta.30 or earlier by hand resets all settings, sync included: those builds reject a `settings.json` holding a key they do not know, such as `updateChannelGraduated`.

The app compares semantic versions before starting Electron's native updater. It validates the channel head against a versioned per-release payload, then asks Squirrel.Mac to download, verify and install the ZIP using server mode. This handles `1.0.0-beta.10 → 1.0.0` correctly; Squirrel's static-JSON numeric comparison would consider that a downgrade. No separate updater framework or dynamic update server is needed. The SHA-256 digest and size in the payload are informational: Squirrel downloads the ZIP from its URL and accepts it only if the contained app satisfies the running app's code-signing requirement (same Developer ID team and bundle ID). That signature check, not the digest, protects installation.

**Pages** regenerates both channel heads after every push to `main` and after a release is published, edited, unpublished or deleted. It can also run manually. It reads all release pages, ignores drafts, rehearsal/alpha/RC versions and incomplete platform assets, validates the expected GitHub ZIP URL and GitHub's SHA-256 asset digest, and selects by SemVer rather than publication date. An API or metadata error stops deployment, preserving the existing site. With no published release, the feed explicitly reports no available version. The same step writes `updates/downloads.json`, the DMG of each channel head, for the **Download for Mac** button on the documentation home page: it offers the stable DMG once one exists, the beta DMG until then, and the releases page if neither loads. Apple silicon is shipped; the x64 feed remains empty until matching x64 assets exist.

Publishing, editing, unpublishing or deleting a release starts the **Pages** workflow on `main`; it doesn't deploy from the release's tag. (For `v1.0.0-beta.3`, deployments made in the tag context reported success but GitHub Pages kept serving the previous site, so the beta feed stayed empty until `main` deployed again.) Every deployment ends with a **verify** job that waits for the live stable and beta feeds to announce the versions just built, so a deployment that doesn't go live turns the run red. After publishing, check that this run succeeded.

GitHub Pages is configured to use Actions, with its protected `github-pages` environment allowing `main` and `v*` tags. To keep it working:

1. Keep the default site URL above stable (feed requests refuse redirects, so adding a Pages custom domain would make every check fail until the app's feed URL changes) and retain the environment's `main` and `v*` policies (published-release events run in their tag context).
2. Run **Actions → Pages** from `main`. Check that both URLs return JSON without credentials. Published beta assets must also be downloadable without credentials.
3. Keep `.github/workflows/pages.yml` as the only Pages deployment workflow. It builds the documentation, copies that output into `.build/pages/`, and generates `updates/` alongside it before uploading one artifact. Every main push and release refresh rebuilds both components. PR builds validate without deploying. Feed/API or documentation build failures stop the entire deployment, preserving the previously published site.

Publishing either beta or stable uses the same path: update package files, merge onto `main`, push the matching tag, and approve the protected release environment. Successful tests, signing and notarization automatically lead to publication and a Pages refresh. The workflow uses an explicit `workflow_dispatch`: publishing with `GITHUB_TOKEN` does not trigger another release-event workflow. Pages verifies the live feeds after deployment; if its run fails, retry that Pages run rather than publishing again.

Until the first stable release exists, betas are automatically marked as GitHub's latest full release so the repository shows the current download. After that, betas are marked as prereleases and leave the stable release as Latest, and a final version becomes Latest only if no later final version is published (a 1.1.x after 1.2.0 does not). The version decides the updater channel regardless of that GitHub flag: `-beta.N` enters only the beta feed, and final versions enter stable and beta. Rehearsal (`-test.N`) and other experimental prerelease tags stay unpublished drafts.

## Automatic checks and safe quit

Background signature/location checks run after the first usable window opens. Packaged Developer ID signed macOS apps then check at launch and every four hours; development and ad-hoc builds never contact the feed. Automatically checking is enabled by default and stored on this Mac. Disabling it stops future checks, while manual **ImageFlow → Check for Updates…** still works. General settings shows progress, up-to-date and offline/error states. Translocated/Downloads and unwritable copies have actionable location/permissions hints; writable external drives are allowed.

A downloaded update produces one non-modal **Restart to Update** notice in the focused or most recent app window. **Later** dismisses it throughout the app; the menu and settings restart actions remain. Restart enters ordinary Quit: Markdown windows flush with their existing conflict/cancel handling; ordinary fields commit on blur and pending writes drain. Active page editors and invalid/failed drafts keep the app open. Crashed/loading windows do not prevent quitting. A non-answering window offers Keep Open or explicit Quit Anyway, warning that unsaved input may be lost. Only after ordinary cleanup settles writers, releases locks and shuts down MCP does the app request install/relaunch.

Squirrel also applies a staged update on ordinary Quit, without requesting relaunch. Later dismisses the notice rather than cancelling staging. A cancelled restart clears only the relaunch request. [Electron documents that a downloaded update applies on the next start](https://www.electronjs.org/docs/latest/api/auto-updater#autoupdaterquitandinstall).

## Automated signed upgrade test

**Signed upgrade test** performs actual native installation on a fresh Apple silicon runner, without publishing a GitHub Release. It is part of the release of an Electron version, and runs by hand on an existing trusted version tag. Its isolated app has bundle ID `ch.wirhabenzeit.imageflow.upgrade-test`, a separate book/profile, a compiled loopback-only feed and a test-only debugging port. Production builds cannot redirect their feed using environment variables. Fixtures do not register the production document types.

The workflow builds four versions without Apple credentials, signs them using the existing temporary-keychain helper, removes signing credentials, creates a fresh one-day self-signed loopback certificate (a leaf, `CA:FALSE`, trusted for SSL only, so it cannot vouch for any other host), trusts it in the ephemeral runner's system trust settings (passwordless `sudo`; changing the user's trust settings would wait for a confirmation dialog nobody can answer), and runs three real transitions:

1. `9.9.9-beta.1 → 9.9.9-beta.2` on Beta.
2. `9.9.9-beta.2 → 9.9.9` on Beta (same-version final release).
3. `9.9.9 → 9.9.10` on Stable.

It checks stable/beta isolation, offline recovery, actual ZIP download, native installation/relaunch, saved book content, lock reacquisition, up-to-date/no-downgrade behavior and MCP SDK reconnection using the same configured bridge command. Native updater events and `quitAndInstall` are never mocked. It uploads `signed-upgrade-report.json`, then removes local TLS trust. That report must say `passed: true`; green mocked UI tests are separate evidence.

All three transitions passed locally on 2026-11-14 using the installed Developer ID identity, without exporting its private key. The [recorded report](validation/signed-upgrade-2026-11-14.json) includes artifact hashes and identifies the working-tree source used. The temporary local TLS trust was removed and independently checked afterwards. These fixtures were signed, not notarized.

For an Electron version, the job `mac` of the release workflow runs these steps on the Mac that it has anyway, before it notarizes the app, so without them there is no draft release (`tests/release-workflow.test.ts` keeps the commands of both the same). It reuses the existing tag-only protected `release` environment and its three signing secrets; no extra environment, key export or credential copy is required. Rehearsal tags (`-test.N`) stay drafts; normal beta and stable tags publish automatically after all required jobs succeed. The standalone signed-upgrade workflow never publishes a release.

After the workflow exists on a trusted version tag, it can also be rerun on that tag without creating or publishing another release:

```sh
gh workflow run upgrade-test.yml --ref v1.0.0-beta.1
```

Choose an actual existing tag containing the workflow and approve the existing release environment. The tag's commit must be on main. Main/feature-branch dispatches are skipped: moving a checkout to main does not change GitHub's tag-only environment authorization. For current untagged code, use the local one-command test below.

Both entry paths verify main ancestry before credential access and retain the existing environment's version-tag policy. Fixtures are signed but not notarized/quarantined; this test establishes native update behavior, not first-download Gatekeeper acceptance.

For a Mac with an installed Developer ID identity, one local command builds, signs and tests all fixtures and removes local test-server trust afterwards:

```sh
npm run test:upgrade:signed
```

It selects the sole installed Developer ID, or accepts `APPLE_SIGNING_IDENTITY` when multiple identities are available. Private keys stay in Keychain; nothing is exported. Use a disposable Mac account for routine runs. The staged developer commands used by CI are:

```sh
npm run build
npm run test:unit
npm run test:updates
node scripts/upgrade-fixtures.mjs prepare
node scripts/upgrade-fixtures.mjs build
node scripts/mac-credentials.mjs sign-fixtures
node scripts/upgrade-fixtures.mjs trust
node scripts/test-signed-upgrade.mjs
node scripts/upgrade-fixtures.mjs untrust
```

`untrust` removes the certificate from the keychain and deletes it with its key. `prepare` and `trust` first remove anything a killed earlier run left behind, so an interrupted local run is cleaned up by the next one; run `node scripts/upgrade-fixtures.mjs untrust` yourself if you won't run the test again. Prefer the workflow, which performs trust cleanup even after failure. Lightweight tests cover feed generation, semantic ordering, channel preferences, failures, notices, field save/cancel/recovery and crashed/unresponsive windows.

## 1.0 freeze

The freeze was carried out in the release-preparation PR of 1.0.0, in December 2026: the commit tagged `v1.0.0` is the commit the frozen files describe. Since then the contract-1 baseline is fixed ([ADR 0008](decisions/0008-baseline-freeze-at-release.md)), the compatibility books never change, and the book format, the template API and the MCP tools change only by addition (#77): CI fails a pull request that removes or changes an entry of the surface. The steps are kept as a record, and as the model for a later contract.

1. On the release-preparation branch, after `npm version 1.0.0 --no-git-tag-version` and `node scripts/released-templates.mjs`, with every change meant for 1.0.0 already on `main`.
2. Recreate the compatibility books from the built-in starters as they ship, and record what they are:

   ```sh
   node scripts/compat-books.mjs --write
   ```

   Then update `tests/compat/expected.json` (format, page count and trim size of each book, and the warnings a sample shows on purpose; a failed assertion of `scripts/smoke-compat-books.mjs` names the value it found) and check the books with `node scripts/test-unit.mjs` and `npm run build && node scripts/stage-desktop.mjs && node scripts/run-smokes.mjs smoke-compat-books`.
3. Record the compatibility surface, and check that the report is clean in strict mode:

   ```sh
   npm run compat:snapshot
   npm run compat:report -- --strict
   ```

4. Make CI strict. In `.github/workflows/ci.yml`, the step **Report compatibility surface changes** becomes `run: npm run compat:report -- --strict`, and its comment says that a removed or changed entry fails. Pushing a workflow file needs a credential with the `workflow` scope.
5. In `.github/workflows/release.yml`, add the provisioning profile to the `env` of **Validate release credentials before building**, so a missing profile stops the release before the build and not only at signing (`scripts/release-secrets.mjs` checks it as soon as the step passes it):

   ```yaml
   APPLE_PROVISIONING_PROFILE_BASE64: ${{ secrets.APPLE_PROVISIONING_PROFILE_BASE64 }}
   ```
6. Replace the "not frozen yet" wording with the rule that now holds (removed or changed entries fail; the books never change again) in:
   - `scripts/compat-api.mjs` (the header comment and the `advice` text),
   - `tests/compat/README.md` (the introduction, "Until the release, recreate the books…", "It never fails the build" and the last paragraph),
   - `scripts/compat-books.mjs` (its header: from now on it is not run),
   - `src/runtime-exports.ts` (the comments above `contract1Capabilities` and `capabilities`: the baseline is the list as of `v1.0.0`; later features are appended to `capabilities` only and declared in `requires`),
   - `docs/template-api/compatibility.md` ("Extensions after the first public release will use `requires`" becomes the present rule), followed by `npm run generate:docs`.
7. In [ADR 0007](decisions/0007-template-v1-baseline.md), [ADR 0008](decisions/0008-baseline-freeze-at-release.md) and [ADR 0009](decisions/0009-page-templates.md), state that "the first public release" is 1.0.0, tagged `v1.0.0`, not the public betas before it, and that `contract1Capabilities` at that tag is the frozen baseline. In this section, replace the first paragraph with the date of the freeze.
8. Commit, open the PR, merge after checks pass, and tag and publish `v1.0.0` as in [Prepare and tag](#prepare-and-tag).
9. Once `v1.0.0` is published and is GitHub's Latest release, mark the betas before it as pre-releases. They were published as full releases while no final release existed:

   ```sh
   gh release list --limit 100 --json tagName,isPrerelease --jq '.[] | select(.tagName | test("-beta\\.")) | select(.isPrerelease | not) | .tagName' |
     while read -r tag; do gh release edit "$tag" --prerelease; done
   gh release view v1.0.0 --json isLatest,isPrerelease
   ```

   Each edit starts a **Pages** run; the feeds do not change, since the version decides the channel, not this flag. Check that the last run succeeded and that the stable feed announces 1.0.0.
10. Close #77 with a link to the release commit.

After the freeze, a pull request that removes or changes an entry of the surface fails `check`. Extending the surface (a new optional field, a new capability in `capabilities`, a new tool) is reported, and the pull request updates the snapshot with `npm run compat:snapshot`.

## Release-candidate checks for 1.0.0

Clean-Mac Gatekeeper acceptance (#73), live auto-update and the signed-upgrade workflow (#74), a real print (#78), a real MCP client against the packaged app (#79), the rendering and memory profile (#338) and real iCloud sync were checked on the betas before 1.0.0; #464 records the results. The rejections of a newer book format, a later template contract and an unknown required capability (#77) are checked in the signed app by every release: `scripts/smoke-compat-books.mjs --packaged` is part of `npm run test:packaged:existing`.
