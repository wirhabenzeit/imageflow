# Testing iCloud sync with two Macs

The native app's iCloud store has been tested only against a stand-in in memory. This page is the test with the real iCloud before the first native beta: first in CloudKit's **Development** environment, then briefly in **Production** with the notarized app. The two are separate databases, so the first part cannot reach the books that the Electron app has synced.

## What is tested, and how it is kept apart

The app is the release build, signed with an Apple Development certificate (`node mac/sign.mjs --development`). It has to be that build: the provisioning profile is for `ch.wirhabenzeit.imageflow`, and the build of `mac/build.sh` without `--release` is `….native`.

It therefore has the ID of your installed ImageFlow, but none of the switches for checks (no `IMAGEFLOW_…` variable has any effect). `--user-data` gives it another folder for settings, templates, sync records and the caches of originals. These it shares with the installed app all the same:

| Place | What happens |
|---|---|
| Preferences `ch.wirhabenzeit.imageflow` | panels and view options change; the steps save and restore them |
| `~/Library/Logs/ImageFlow/app.log`, `sync.log` | lines are added |
| `~/Library/Caches/ch.wirhabenzeit.imageflow`, `~/Library/Caches/CloudKit/ch.wirhabenzeit.imageflow` | previews, compiled templates and CloudKit's files are added; caches only |
| `~/Library/Application Support/ch.wirhabenzeit.imageflow/inline-drafts` | drafts of texts being edited, by book |
| The system's recent documents of ImageFlow (Dock menu) | the test books are added |
| Permission for Photos, Launch Services | belong to the bundle ID; the steps unregister the test app |

It never looks for updates: that needs a Developer ID signature (`UpdateLocation.team`). Settings says so.

**Three rules while the test app exists:**

- **Start it only with the command below.** Opened from the Dock, Finder, Spotlight or “Reopen” after a crash, it starts without `--user-data` and uses your real settings and books. For the same reason quit it before you log out or restart.
- Open books with File → Open in the app, not by a double click in Finder.
- Quit the installed ImageFlow first and leave it closed. The test app refuses to start beside it, but the Electron app does not notice the test app.

## 1. Prepare

You need the Mac Development provisioning profile with both Macs in it, the Apple Development certificate with its private key on the Mac that signs (Mac A), and both Macs signed in to the same iCloud account with iCloud Drive on. Do not double-click the profile: an installed one hides that it is missing in the app.

On Mac A:

```sh
security find-identity -v -p codesigning      # the line with "Apple Development: …"
export APPLE_SIGNING_IDENTITY="Apple Development: <name> (<ID>)"
export APPLE_PROVISIONING_PROFILE="<path>/<Mac Development profile>.provisionprofile"
security cms -D -i "$APPLE_PROVISIONING_PROFILE" | plutil -extract ProvisionedDevices xml1 -o - -
```

On **both** Macs, this ID has to be in that list, or macOS kills the app when it starts:

```sh
system_profiler SPHardwareDataType | grep "Provisioning UDID"
```

## 2. Build, sign and copy

On Mac A, in the repository, in the same shell:

```sh
npm ci && npm run build
eval "$(node mac/update-key.mjs throwaway)"   # the app never updates, so the real key is not needed
bash mac/build.sh --release
node mac/sign.mjs --development
```

The report has to say **“Apple Development of team …, iCloud in the Development environment, not for distribution”**. “Gatekeeper: … rejected” is expected, as the app is not notarized. `mac/release.mjs` refuses this app.

Move it out of the repository, and send a copy to Mac B. `scp` sets no quarantine; after AirDrop, run `xattr -dr com.apple.quarantine` on the app.

```sh
mkdir -p ~/ImageFlow-iCloud-Test && mv .build/mac-release/ImageFlow.app ~/ImageFlow-iCloud-Test/
ditto -c -k --keepParent ~/ImageFlow-iCloud-Test/ImageFlow.app /tmp/ImageFlow-test.zip
scp /tmp/ImageFlow-test.zip <Mac B>:/tmp/ && rm /tmp/ImageFlow-test.zip
```

On Mac B:

```sh
mkdir -p ~/ImageFlow-iCloud-Test && ditto -x -k /tmp/ImageFlow-test.zip ~/ImageFlow-iCloud-Test && rm /tmp/ImageFlow-test.zip
```

If Mac B has the certificate with its private key, you can build and sign there with the same commands instead.

## 3. Start

On both Macs, with ImageFlow closed:

```sh
defaults export ch.wirhabenzeit.imageflow ~/ImageFlow-iCloud-Test/preferences.plist   # once, before the first start
open -n ~/ImageFlow-iCloud-Test/ImageFlow.app --args --user-data ~/ImageFlow-iCloud-Test/data
tail -n 0 -F ~/Library/Logs/ImageFlow/sync.log
```

Choose **Settings → Sync → iCloud**. Before you go on, the log on each Mac must have:

```text
… storage - iCloud, Development environment
… push-subscribe - ok
… push-register - ok
```

**If the first line does not say “Development environment”, quit: the app is not the one signed here.**

| Instead | Meaning |
|---|---|
| The app ends at once, without a window | This Mac is not in the profile, or the profile is not in the app. Console.app, search `amfid` or `ImageFlow` |
| iCloud cannot be chosen | The app has no iCloud entitlements: it was not signed with `--development` |
| `storage - iCloud, … (Sign in to iCloud …)` | Not signed in, or iCloud is off for ImageFlow in System Settings |
| `Invalid bundle ID for container` | Apple has not linked the App ID to the container yet; wait 15 minutes |
| `push-register` with an error | No push on this Mac: sync still works, but by looking every 15–60 s |

## 4. The test

In Finder, copy a real book with some twenty photos into `~/ImageFlow-iCloud-Test` on Mac A, and use only the copy. Where to look when a step fails: the status in the book's status bar and its tooltip, `sync.log`, `app.log`, and in Console.app the processes `ImageFlow` and `cloudd`.

Expected times: a change is sent 8 s after the last edit (60 s at most while you go on editing). iCloud then tells the other Mac, which syncs a second later. Without push, Mac B looks every 15 s for the book in front and every 60 s for others.

| | Do | Expect |
|---|---|---|
| 1 | A: open the copy, File → Sync → Start Syncing; trust it if asked | “Syncing…”, then “In sync”. The tooltip counts the originals still uploading |
| 2 | B: File → Sync → Manage Synced Books… | The book is listed with title, cover and size |
| 3 | B: download it into `~/ImageFlow-iCloud-Test` and open it | Same pages. Previews come first, originals follow by themselves |
| 4 | When both say “In sync” and nothing uploads: compare `shasum -a 256 photos/*` in both books | The same files and sums; no `.sync-*` or `.imageflow-upload-*` file left (`ls -A photos`) |
| 5 | Book in front on both. A: change a title, note the time | On B within about 15 s; B logs `push-received`, then `sync … in sync in X s`. Do it five times and note each time |
| 6 | The same with another app in front on B | Again a `push-received`, and the change is there when you come back |
| 7 | B: change something | Arrives on A in the same way |
| 8 | Wi-Fi off on B. Change the title of page 1 on A and a text on page 3 on B. Wi-Fi on | B says “Waiting for network” while off. Then both changes are on both Macs, without a question |
| 9 | Wi-Fi off on B. Change **the same** title differently on both. Wi-Fi on | “Changed on two Macs” on B. A click opens the choices. Choose one; both Macs then show it |
| 10 | As 9, but choose Keep Both | The other version lies beside the book as a copy of its own |
| 11 | A: import three photos, one of them over 50 MB if you have one | They appear on B, first as previews. The tooltip on A counts uploads |
| 12 | A: import many photos; when the upload has begun, quit. Start it again with the command | Quitting takes a few seconds at most. After the start the upload goes on by itself, also with the book closed. Then compare as in 4 |
| 13 | A: Window → Templates, import a template | It appears in Templates on B; network access, if it declares any, is off there |
| 14 | A: File → New Book… | It syncs from the start and is listed on B; step 5 works with both books open |
| 15 | B: Stop Syncing on This Mac…, change something on A, wait a minute, B: Start Syncing | Nothing arrives while stopped; afterwards it does, as the same book |
| 16 | B: Settings → Sync → Off, then iCloud again | As 15, for all books. No book is asked about anew or doubled |
| 17 | B: let it sleep for ten minutes; change something on A; wake B | The change arrives within seconds of waking |
| 18 | B: System Settings → Apple Account → iCloud → apps that use iCloud: ImageFlow off, then on | “Sync unavailable”, with “Sign in to iCloud, or turn on iCloud for ImageFlow.” The books stay as they are. After switching on it goes on, at the latest when the app comes to the front |
| 19 | Only if you can sign Mac B out of iCloud and in with another account | “Another account” in the status bar, `off (otherAccount)` in the log. Nothing is uploaded unless you choose Start Syncing Here. Sign in with the first account again: it goes on |
| 20 | A: Manage Synced Books… → Delete from Sync | B says “Removed from sync”; both folders stay |

Note for each step: the times, what differed, and the lines of `sync.log`. They name books by ID only.

## 5. Clean up

**In iCloud.** Delete both books as in step 20. What the app leaves in the zone `index` (the ID of the storage, a small marker for each deleted book, templates) it cannot remove. To be rid of that too, use the [CloudKit Console](https://icloud.developer.apple.com): container `iCloud.ch.wirhabenzeit.imageflow`, environment **Development**. Either act as your iCloud account and delete the zones of the private database, or choose **Reset Environment**, which empties Development and gives it Production's schema. Check that it says Development before you confirm. System Settings may not list Development data.

**On each Mac**, after quitting the test app:

```sh
cd ~/ImageFlow-iCloud-Test
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$lsregister" -u "$PWD/ImageFlow.app"
defaults import ch.wirhabenzeit.imageflow preferences.plist
cd ~ && rm -r ~/ImageFlow-iCloud-Test       # the app, its data and the test books
"$lsregister" -dump | grep "ImageFlow.app"    # only the installed app, if any
```

If ImageFlow was never used on that Mac, there were no preferences to export: use `defaults delete ch.wirhabenzeit.imageflow` instead of the import. On Mac A, also make sure that `.build/mac-release/ImageFlow.app` in the repository is gone.

## 6. Later: Production, with the notarized app

For the app of [Releasing the native Mac app](native-release.md), signed with the Developer ID and its own profile. Do this only after part 4 has passed.

**Production holds the books you synced with the Electron app, and this app sees them, also with `--user-data`.** So:

- Work only with a new book made in the test app with File → New Book…. A copy of a synced book in Finder has the same ID, so its changes would go to the real one.
- In Manage Synced Books, do not delete, clean up or start anything but the test book.
- Do not import, replace or remove templates: the template library syncs by itself once iCloud is chosen, to all your Macs.

1. Quit ImageFlow on both Macs. Unpack the notarized app into `~/ImageFlow-iCloud-Test` on each and start it as in part 3. The log has to say `storage - iCloud`, **without** “Development environment”, and both `push-…` lines `ok`.
2. Manage Synced Books lists your real books with titles and covers. Look only.
3. Make a new book on A with three photos; do steps 2 to 5, 9 and 11 with it. This shows that Production has the schema and sends pushes.
4. Delete the test book from sync on A. The others are still listed.
5. Quit, open the Electron app, and check that a real book there still says it is in sync.
6. Clean up as in part 5, without the CloudKit Console.

## What the code says

Findings from reading both apps' code; none of it has run against iCloud.

**Schema.** The native store uses exactly what the Electron app does (`SystemCloudKitDatabase.swift`, `desktop/native/cloudkit.mm`):

| | |
|---|---|
| Record type | `Blob`: `size` (Int64), `sha256` (String), and `data` (Bytes, up to 900 KB) or `asset` (Asset) |
| Zones in the private database | `index`, and one for each book, named by its ID |
| Subscription | one for the database, `books`, with silent pushes |
| Queries, indexes, other types | none |

Zones and subscriptions are data, not schema. So **nothing new has to be deployed to Production**; check in the Console once that `Blob` there has all four fields. Development creates the type and its fields with the first write. Any later record type or field has to be deployed to Production before a release that writes it.

**Data of the Electron app.** The keys, zones and record formats are the same, so the native app reads and continues it. Commits and the files they name are only ever added, never written over (`putIfAbsent`), and a format newer than it knows stops the sync. What does change it for the other Macs is what the user does: edits become new versions, a decided conflict becomes one, and Delete from Sync and Clean Up delete after a question. Templates sync without one.

**Known limits, to watch in the test:**

- Every start lists each book's zone in full, as the list of keys is kept only in memory (`MemoryRemoteCache`). Large books take longer to sync first.
- If saving the subscription fails, it is tried again only with the next connection (start, or change of account). Until then only regular looking finds changes.
- If the app is killed during an upload, a clone `.imageflow-upload-….tmp` stays in the book's `photos` folder. The native app never removes it. It takes no space of its own on APFS until the original changes.
- A request that iCloud answers with `limitExceeded` is not split and fails. Batches are at most 1 MB, and deletions 400 records, so it should not happen.
