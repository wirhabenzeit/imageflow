# Testing iCloud sync

First the automated check with the real iCloud, on one Mac. Then, before the first native beta, what it cannot show, by hand with two Macs: first in CloudKit's **Development** environment, then briefly in **Production** with the notarized app. The two are separate databases, so neither the check nor the first part by hand can reach the books that the Electron app has synced.

## The automated check

```sh
APPLE_PROVISIONING_PROFILE="<path>/<Mac Development profile>.provisionprofile" node mac/checks/icloud.mjs
```

It takes two to three minutes, once the tests are built. It needs the one Apple Development certificate in the keychain (name it in `APPLE_SIGNING_IDENTITY` if there are several), the Mac Development profile with this Mac in it, and a Mac that is signed in to iCloud. Without certificate or profile it says so and does nothing. macOS may ask once to let `codesign` use the key. It refuses to start while ImageFlow runs, and never signs with a Developer ID. It is neither in `mac/checks/run.mjs` nor in CI. There the same tests run over a stand-in for iCloud (`FakeCloudKit`), so both are held to the same: `mac/Tests/SyncTests/ICloudTests.swift` has the list.

Two connections with state of their own are the two Macs. The check covers:

- the account, zones made from nothing, a second start, the subscription (saved, not received);
- a book sent, listed, downloaded and edited both ways; edits of three Macs joined; conflicts reported, chosen and kept as copies; stopped and started; deleted from sync; Clean Up;
- originals and previews, sizes around the limit for bytes in a record, 620 records at once, two writers of one key;
- the change feed with tokens of an earlier start, and with ones that iCloud no longer takes;
- the template library;
- an upload that is cancelled, and one whose process is killed;
- how long the first sync of a book with 300 previews takes, its download on the other Mac, and a start after it. Beside each is the time of the way it was before: previews one at a time, and the book listed in full. Last, and alone, so that nothing slows it down.

It prints times, whatever iCloud asks to wait for, and what else there is in Development. It works in zones of its own, named `check-<time>-<random>-…`, with generated content of about 100 MB, and deletes them at the end, also after Ctrl-C. What a crash of the check leaves, the next run deletes if it is over an hour old.

The program that talks to iCloud is no app: a small bundle in a temporary folder, with ImageFlow's ID, signed for Development, which loads the tests and has a home folder of its own. Of the real ImageFlow it touches nothing, and the check compares before and after. One thing it cannot prevent: macOS (`cloudd`) keeps copies of what goes to and from iCloud in `~/Library/Caches/CloudKit/ch.wirhabenzeit.imageflow`, in a folder for Development beside that of Production, and clears it when it needs the room.

Not covered, and so by hand below: pushes, the app itself (Settings, the conflict sheet, asking before it quits), a network that goes away, sleep, iCloud switched off, and Production.

# By hand, with two Macs

**Do not double-click any ImageFlow book in Finder, on either Mac, until part 5 is done** (after part 6, until its cleanup is done). Open books only in the test app, with File → Open.

## What is tested, and how it is kept apart

The app is the release build, signed with an Apple Development certificate (`node mac/sign.mjs --development`). It has to be that build for this test: its provisioning profile is for `ch.wirhabenzeit.imageflow`. The build of `mac/build.sh` without `--release` is `….native`, which has an App ID and a Mac Development profile of its own for the same container; `node mac/sign.mjs --development .build/mac/ImageFlow.app` signs it with that profile, for everyday work on sync with the app's checks switched on.

It therefore has the ID of your installed ImageFlow, but none of the switches for checks (no `IMAGEFLOW_…` variable has any effect). `--user-data` gives it another folder for settings, templates, sync records and the caches of originals. These it shares with the installed app all the same:

| Place | What happens |
|---|---|
| Preferences `ch.wirhabenzeit.imageflow` | panels, view options and hidden covers change; the steps save them and put them back whole |
| `~/Library/Logs/ImageFlow/app.log`, `sync.log` | lines are added |
| `~/Library/Caches/ch.wirhabenzeit.imageflow`, `~/Library/Caches/CloudKit/ch.wirhabenzeit.imageflow` | previews, compiled templates and CloudKit's files are added; caches only |
| `~/Library/Application Support/ch.wirhabenzeit.imageflow/inline-drafts` | drafts of texts being edited, by the ID of the book. The test books have IDs of their own, so no real book is offered one. They expire after 30 days |
| Permission for Photos and folders | belongs to the bundle ID and the signature, so an answer given to the test app may replace that of the installed one. The test needs no Photos: import photos from a folder, and refuse if you are asked. If the installed app has lost its access afterwards: `tccutil reset Photos ch.wirhabenzeit.imageflow`, then allow it again there |
| Launch Services | the test app is registered when it starts; the steps unregister it |

Two things keep it from your real books. It declares no documents, so Finder has no reason to open a book in it. And it refuses to start without `--user-data`, or with ImageFlow's own folder, before it reads or writes anything. It also leaves the system's recent documents alone.

It never looks for updates: that needs a Developer ID signature (`UpdateLocation.team`). Settings says so.

**While the test app exists:**

- Start it only with the command below. Opened from the Dock, Finder or “Reopen” after a crash, it says that it is only for testing iCloud, and quits.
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

On both Macs, with ImageFlow closed, first keep its preferences. A second time, this leaves the first copy alone:

```sh
[ -e ~/ImageFlow-iCloud-Test/preferences.plist ] || defaults export ch.wirhabenzeit.imageflow ~/ImageFlow-iCloud-Test/preferences.plist
```

Then start it, now and whenever a step says so:

```sh
open -n ~/ImageFlow-iCloud-Test/ImageFlow.app --args --user-data ~/ImageFlow-iCloud-Test/data
```

In another window, follow the log:

```sh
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
| “This copy of ImageFlow is only for testing iCloud.” | It was started without `--user-data`, or with ImageFlow's own folder |
| The app ends at once, without a window | This Mac is not in the profile, or the profile is not in the app. Console.app, search `amfid` or `ImageFlow` |
| iCloud cannot be chosen | The app has no iCloud entitlements: it was not signed with `--development` |
| `storage - iCloud, … (Sign in to iCloud …)` | Not signed in, or iCloud is off for ImageFlow in System Settings |
| `Invalid bundle ID for container` | Apple has not linked the App ID to the container yet; wait 15 minutes |
| `push-register` with an error | No push on this Mac: sync still works, but by looking every 15–60 s |

## 4. The test

Use a **new** book: on Mac A, File → New Book… in `~/ImageFlow-iCloud-Test`, some pages, and some twenty photos from a folder with Assets → Import…. With Assets → Copy Imported Files into Book on, they are all in the book. Do not use a copy of a real book made in Finder: it has the ID of the real one, by which ImageFlow keeps text drafts and other things of the book.

To test with a book of real size, copy one in Finder into `~/ImageFlow-iCloud-Test`, open that copy in the test app **before** you choose iCloud, edit nothing, and use File → Duplicate… with the files included. The duplicate has an ID of its own; test with that. Close the Finder copy, delete it, and never edit or sync it.

Where to look when a step fails: the status in the book's status bar and its tooltip, `sync.log`, `app.log`, and in Console.app the processes `ImageFlow` and `cloudd`.

Expected times: a change is sent 8 s after the last edit (60 s at most while you go on editing). iCloud then tells the other Mac, which syncs a second later. Without push, Mac B looks every 15 s for the book in front and every 60 s for others.

| | Do | Expect |
|---|---|---|
| 1 | A: open the test book. If it does not sync yet, File → Sync → Start Syncing; trust it if asked | “Syncing…”, then “In sync”. The tooltip counts the originals still uploading |
| 2 | B: File → Sync → Manage Synced Books… | The book is listed with title, cover and size |
| 3 | B: download it into `~/ImageFlow-iCloud-Test` and open it | Same pages. Previews come first, originals follow by themselves |
| 4 | Book in front on both. A: change a title, note the time | On B within about 15 s; B logs `push-received`, then `sync … in sync in X s`. Do it five times and note each time |
| 5 | The same with another app in front on B | Again a `push-received`, and the change is there when you come back |
| 6 | B: change something | Arrives on A in the same way, with a push |
| 7 | Wi-Fi off on B. Change **the same** title differently on both. Wi-Fi on | B says “Waiting for network” while off, then “Changed on two Macs”. A click opens the choices. Choose one; both Macs then show it |
| 8 | As 7, but choose Keep Both | The other version lies beside the book as a copy of its own |
| 9 | A: import many photos; when the upload has begun, quit. Start it again with the command | It asks first: “Originals are still uploading.” Choose Quit; that takes a few seconds at most. After the start the upload goes on by itself, also with the book closed |
| 10 | A: Window → Templates, import a template | It appears in Templates on B; network access, if it declares any, is off there |
| 11 | B: Settings → Sync → Off, change something on A, then iCloud again | Nothing arrives while it is off; afterwards it does. No book is asked about anew or doubled |
| 12 | B: let it sleep for ten minutes; change something on A; wake B | The change arrives within seconds of waking |
| 13 | B: System Settings → Apple Account → iCloud → apps that use iCloud: ImageFlow off, then on | “Sync unavailable”, with “Sign in to iCloud, or turn on iCloud for ImageFlow.” The books stay as they are. After switching on it goes on, at the latest when the app comes to the front |
| 14 | A: Manage Synced Books… → Delete from Sync | B says “Removed from sync”; both folders stay |

Another iCloud account is not in the test: signing a Mac out of iCloud can remove local iCloud Drive files and stop iCloud Photos. That a book does not go to another account is held by the tests with the stand-in (`SyncSchedulerTests`, `SyncSetupTests`).

Note for each step: the times, what differed, and the lines of `sync.log`. They name books by ID only.

## 5. Clean up

**In iCloud.** Delete the book as in step 14. What the app leaves in the zone `index` (the ID of the storage, a small marker for each deleted book, templates) it cannot remove. To be rid of that too, use the [CloudKit Console](https://icloud.developer.apple.com): container `iCloud.ch.wirhabenzeit.imageflow`, environment **Development**. Either act as your iCloud account and delete the zones of the private database, or choose **Reset Environment**, which empties Development and gives it Production's schema. Check that it says Development before you confirm. System Settings may not list Development data.

**On each Mac**, after quitting the test app:

```sh
cd ~/ImageFlow-iCloud-Test && plutil -lint preferences.plist && { defaults delete ch.wirhabenzeit.imageflow; defaults import ch.wirhabenzeit.imageflow preferences.plist; }
```

The preferences are deleted first because an import only adds to what is there. On a Mac that never had ImageFlow the saved file is empty, so none are left. If this says that the file is missing or damaged, stop: nothing has been deleted. Otherwise:

```sh
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$lsregister" -u ~/ImageFlow-iCloud-Test/ImageFlow.app
rm -r ~/ImageFlow-iCloud-Test                 # the app, its data and the test books
"$lsregister" -dump | grep "ImageFlow.app"    # only the installed app, if any
```

On Mac A, also make sure that `.build/mac-release/ImageFlow.app` in the repository is gone.

## 6. Later: Production, with the notarized app

For the app of [Releasing the native Mac app](native-release.md), signed with the Developer ID and its own profile. Do this only after part 4 has passed **and part 5 is done on both Macs**.

**Production holds the books you synced with the Electron app, and this app sees them, also with `--user-data`.** So:

- Use a new folder, `data-production`, never the one of part 3. That one holds Development's test books and templates, which would go to iCloud from there, and so to all your Macs.
- This app is an ordinary release: it does start without `--user-data`, and does open books from Finder. So start it only with the command below, never from the Dock or Finder, quit it before you log out, and double-click no book.
- Work only with a new book made in this app with File → New Book…. A copy of a synced book in Finder has the same ID, so its changes would go to the real one.
- In Manage Synced Books, do not delete, clean up or start anything but the test book.
- Do not import, replace or remove templates, and do not choose “Sync Templates Here”: the template library syncs by itself once iCloud is chosen, to all your Macs.

1. Quit ImageFlow on both Macs. Unpack the notarized app into a new `~/ImageFlow-iCloud-Test` on each, keep the preferences with the command of part 3, and start it:

   ```sh
   open -n ~/ImageFlow-iCloud-Test/ImageFlow.app --args --user-data ~/ImageFlow-iCloud-Test/data-production
   ```

   Choose Settings → Sync → iCloud. The log has to say `storage - iCloud`, **without** “Development environment”, and both `push-…` lines `ok`.
2. Manage Synced Books lists your real books with titles and covers. Look only.
3. Make a new book on A with three photos; do steps 2 to 4 and 7 with it. This shows that Production has the schema and sends pushes.
4. Delete the test book from sync on A. The others are still listed.
5. Do not use Clear Menu under Open Recent: it would also clear ImageFlow's recent documents in the Dock.
6. Quit, and clean up as in part 5, without the CloudKit Console.
7. Open the Electron app, and check that a real book there still says it is in sync.

## What the code says

Findings from reading both apps' code. What the automated check has seen in iCloud is marked so.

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

- Every start lists each book's zone in full, as the list of keys is kept only in memory (`MemoryRemoteCache`). iCloud lists some 260 records a second, 200 in a page: 2.4 s for 620, against 0.2 s with a token (seen).
- If saving the subscription fails, it is tried again only with the next connection (start, or change of account). Until then only regular looking finds changes.
- If the app is killed during an upload, a clone `.imageflow-upload-….tmp` stays beside the original (seen). The first sync of the book after a launch removes it once it is a day old: a younger one may be on its way up from the Electron app, or from another Mac with the same folder. One below a `photos` folder that is itself a symbolic link stays.
- iCloud refuses a request with more than 400 records, and a record with more than about 1 MB beside its asset (seen, `limitExceeded`). The store sends neither: batches have at most 400 records and 1 MB, larger ones are split, and deletions go in parts of 400.
- Requests that write small records into one zone take over half a second each, also when several are sent at once (seen). Previews are sent one by one, so the first sync of a book with 600 photos spends some five minutes on them. Deleting 620 records took 25 s.
