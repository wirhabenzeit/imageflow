# Native Mac app

ImageFlow for the Mac. AppKit owns the window, the book canvas, the thumbnail sidebar and every gesture, and Swift owns the book. The sheet that is edited is a small React page
(`web/editor.tsx`) in an embedded browser, placed over the selected sheet. Books are documents of the app, which needs no Node for them.

This page says how to build, run and test the app. How it works is in [How the native app works](../docs/development/native/index.md):

| | |
| --- | --- |
| [Overview](../docs/development/native/index.md) | How the pieces work together, what each folder is, and the rule for threads |
| [Template code](../docs/development/native/template-code.md) | The sandbox, the sites a template may reach, compiling and checking templates |
| [Pages and the live editor](../docs/development/native/pages-and-editor.md) | The live sheet, the channel to the pages, Chromium and WebKit |
| [Pictures and linked files](../docs/development/native/pictures.md) | Photos, Lightroom, linked files, the asset strip, print and export |
| [Documents and the window](../docs/development/native/documents-and-window.md) | `NSDocument`, the template library, the canvas and the panels, the Book check, menus and settings |
| [The book store](../docs/development/native/book-store.md) | Opening, saving, recovering and locking a book |
| [The rules of a book](../docs/development/native/document-core.md) | The document core, its golden cases, and the edit queue |
| [Sync](../docs/development/native/sync.md) | The storage, the engine, and when books sync |
| [Agents](../docs/development/native/agents.md) | The MCP tools and how they reach the app |

## Build and run

The app needs macOS 15 and, to build it, Xcode. Its first build downloads the CEF binary distribution into `.build/cef` and verifies its checksum, and fetches the packages of the [agents' helper](../docs/development/native/agents.md#agent-access) at their exact versions.

```sh
npm ci
npm run build                       # the type checks, also of the pages the app embeds
npm run start:mac                   # builds and opens the app with a disposable copy of the starter book
node mac/run.mjs --book PATH        # a copy of an existing book; the original stays untouched
node mac/run.mjs --edit PATH        # the book where it is
```

`node mac/run.mjs --as-app` starts the app as the Finder would, so that ImageFlow and not the terminal answers for access to Photos ([why](../docs/development/native/pictures.md#photos-and-lightroom-pictures)).

### Editing a book in place

`--edit PATH` opens a `.imageflow` book where it is, as the Finder and File → Open do; without it the app works on a copy. A book that is open in ImageFlow 1.0
or in another run is refused, and edits are saved into it ([Books as documents](../docs/development/native/documents-and-window.md#books-as-documents)). Only the flag does this, never a variable that was left in the shell.

## Tests

```sh
npm run test:pr            # what a pull request needs: the Swift tests and the app compiled; posts the result
npm run test:mac:unit      # all tests of the Swift package, about a minute once they are built
npm run test:mac:headless  # the same with nothing left out, some three minutes
npm run test:mac:app       # the tests in the running app, some three minutes
npm run test:mac:quick     # builds the app and runs the sandbox check on it
npm run test:mac           # all Swift tests and all checks of the app
```

After `--`, `-only-testing:SyncTests` runs one target of the package, and `-only-testing:ImageFlowAppTests/SyncAppTests` one class in the app. [Testing and CI](../docs/development/testing.md) says what a pull request needs and what runs on GitHub.

**The package's tests** run by the test plan `ImageFlow.xctestplan` (Cmd+U in Xcode), several classes at once: a class is the unit, so one long test holds up only its own. `swift test --package-path mac` runs them one after the other, unless `--parallel` is given.
They replay the golden cases of each kind once, skip disk images and long timeouts, and do not wait for the disk after each file that is saved (`DiskFlush`). `IMAGEFLOW_FULL_TESTS=1` leaves nothing out, as `test:mac:headless` and the nightly run do; `xcodebuild` hands it to the
tests as `TEST_RUNNER_IMAGEFLOW_FULL_TESTS=1`. Set it after a change of the rules, their fixtures or how a book is saved. A new test target has to be added to `ImageFlow.xctestplan` and to the scheme (a unit test compares both with `Package.swift`).

**The tests in the running app** are in `mac/Tests/AppTests` (`ImageFlowAppTests`, test plan `ImageFlowApp`). A change of the app's window or its views is not tested by the package's tests alone: run these before it is merged. Xcode shares the classes among up to four copies of the app, and each keeps its settings, books, caches and log in
`.build/xcode/app-tests/<process>` (`TestFolder.swift`). So a test must not use what the copies share: a fixed path outside its folder, or the clipboard for longer than a moment. Nothing takes `/tmp/imageflow-checks.lock` for them: do not run them beside `mac/checks/run.mjs`.
Most of their time goes into drawing previews. So a test gets a copy of the starter book with small photos and only the sheets its class names (`AppTestCase.sheets`; all 17 only where their number matters), and previews of a quarter of the size (`IMAGEFLOW_PREVIEW_WIDTH`). Wait for a state (`wait(for:)`), not for a time, and set
the app's own delays low where a test is about what comes after them (`SyncAppTests.timing`).

### Checks

`node mac/checks/run.mjs` runs the checks in `mac/checks` (`no-node`, `sandbox`, `upgrade`, `release`): what only an external process can show, such as OS sandboxing, Sparkle replacing the app, and the hardened release build. The app stays in the background meanwhile:
it has no icon in the Dock, never takes the keyboard, and its windows are all but transparent and let clicks through (`QuietChecks.swift`). `IMAGEFLOW_VISIBLE=1` shows it, one check at a time. A locked screen is no hindrance. A display that sleeps slows assertions about animation (`caffeinate -du` keeps it awake).

A check that fails is run once more by itself. One that then passes is listed as `UNSTEADY`: the check needs work, or is to go. No check may take longer than five minutes.

- **What belongs where.** Rules of the book, its files, sync and the state of a view are tested in the package; flows of the window, the editor, the assets, sync and agents in `ImageFlowAppTests`; a check is for the rest.
- **Not in a check:** each case of a rule (one edit of a kind is enough to see that edits arrive), and limits on how long something takes.
- **No new test compares with the Electron app or runs its code.** What still has to be true of 1.0 is that its books and settings open here. The golden cases were recorded from its rules and stay as cases of the book rules.

### The compiler of the hosted Macs

GitHub's hosted Macs, which build the releases, have an older compiler than Xcode 27: Swift 6.3.3, of Xcode 26.6. They compile the modules, the tests and the app for a version commit or by hand (`packaged.yml`), each night (`desktop-full.yml`), and in every release, but pull requests are tested with the Swift of your Mac.
Which one that is, [`xcode.json`](xcode.json) alone says: the image of the hosted Macs, the Xcode, its build and its SDK. `scripts/select-xcode.mjs` selects it in each job, and `mac/checks/release.mjs` asks the app that was built there for it. To move to another one, change that file and `runs-on` in the workflows.
So what only the older one refuses shows late. To build the app with it on a Mac that has both, without `xcode-select` and in a worktree of its own, so that the two builds do not mix, after `npm ci && npm run build` (`SDKROOT`, since without it `clang++` can take the SDK of the Command Line Tools):

```sh
export DEVELOPER_DIR="/path/to/Xcode_26.6.app/Contents/Developer"
SDKROOT="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" bash mac/build.sh   # the tests: npm run test:mac:unit
```

## Xcode

`mac/ImageFlow.xcodeproj` is the build of the app, whole: Xcode 27 builds, runs, debugs, profiles and archives it from there, and `mac/build.sh` runs the same project with `xcodebuild` into `.build/xcode` and copies the app to `.build/mac` or `.build/mac-release`. Nothing is added to the app after that but its signature (`mac/sign.mjs`). Run `npm ci` first.

- **Targets.** Everything that the app uses of its own modules comes from `Package.swift`, as its product `ImageFlowModules`. All of it is in Swift 6 language mode.

  | Target | |
  | --- | --- |
  | `ImageFlow` | the app. It has `Sources/App` and `Sources/Editor` as folders, so a new file there needs no change of the project |
  | `ImageFlow Helper`, `… (GPU)`, `… (Renderer)`, `… (Plugin)`, `… (Alerts)` | the five apps that Chromium runs its processes in. They are one program, of the library target `ImageFlowCEFHelper` (`Sources/Editor/CEF/Helper.mm`), and differ in their name and ID (`Config/CEFHelper.xcconfig`) |
  | `ImageFlowThumbnail` | the sandboxed Quick Look extension (`Sources/ThumbnailExtension`), in `Contents/PlugIns` |
  | `ImageFlowPreview` | the one that shows the pages of a book in Quick Look (`Sources/PreviewExtension`), there too |
  | `ImageFlowAgentHelper` | the program that agents start: the package `AgentHelper`, which SwiftPM builds on its own, so that the app's package has none of its dependencies |
  | `Prepare` | CEF and Sparkle, with the parts of them that the app gets, and whether the generated sources are up to date |
- **The bundle.** `mac/Info.plist` is the property list, with the documents. What the app gets as it is, the project copies: frameworks, helper apps, icons, the plug-in for Lightroom, the skills. What Node or a shell has to make are script phases, each with one step of `mac/bundle.sh`: the pages, the compiler and type checker of templates, the templates of New Book, the licences.
- **An unchanged build runs no script.** A phase names what it makes and the script itself, and writes a list of the files that it read (`mac/dependencies.mjs`), by which Xcode sees when it has to run again. So a step that reads something new has to put that into its list. A phase never runs because of a file that it does not read.
- **What differs between builds** is in `mac/Config`, one file for each configuration, and nowhere else: the ID, the build number, the rank for documents, the key of the updates. `tests/mac-project.test.ts` compares it with `mac/identity.mjs`, to which the signing holds an app.
- **Signatures.** Xcode signs the helper apps and the extension ad hoc, as macOS starts no extension without its sandbox, and the app itself not at all. `mac/sign.mjs` signs all of it again for a release.
- **Debug** is for Run and Test in Xcode. **Profile** is an optimized development build: that of `mac/build.sh`, and of Product → Profile.
- **Release** is the app as users get it, with the ID of the Electron app that it replaces. Xcode tells macOS of every app it builds, which could then open `.imageflow` books; the scheme takes that back after a build and an archive of Release. Do not launch such a build on a Mac where ImageFlow is used.
- **Product → Archive** gives the app of `mac/build.sh --release`, byte for byte but for the UUIDs of the programs. `mac/checks/archive.mjs` makes both and compares them ([what differs](../docs/development/native-release.md#an-archive-is-the-same-app)).
- **`IMAGEFLOW_RELEASE`** leaves out what is only for checks. `Config/Release.xcconfig` sets it, so every build in the Release configuration has it, whether `mac/build.sh --release` or Xcode makes it. It reaches the targets of the project and no module of `Package.swift`; none that the app uses asks for it.
  The fake Photos library is left out like this too: the app compiles `Sources/PhotosFake` into itself behind that flag, and the module of it (`ImageFlowPhotosFake`) is for the package's tests and in no product. So is `Sources/UIChecks` (`ImageFlowUIChecks`), by which checks and tests read and press the views of `ImageFlowUI`.

## Release builds

`mac/build.sh --release` builds `.build/mac-release/ImageFlow.app`: ImageFlow's own bundle ID, versions, icons and documents, and none of what is only for checks (`#if !IMAGEFLOW_RELEASE` around whole files such as `DocumentTestControl.swift`). Like an archive, and unlike another build of that configuration in Xcode, it has no debug information in the app, its helpers and the Quick Look extension (`DEPLOYMENT_POSTPROCESSING` in `Config/Release.xcconfig`); that is kept beside the app.
`mac/sign.mjs` signs the app, `mac/release.mjs` packages it, and `mac/checks/release.mjs` launches copies of it with the hardened runtime. Never launch the build itself in the account where you use ImageFlow: it opens that app's books and settings. What only checks may do is not in it, so a release build cannot be told to do it:

- **`AppRun`** (`Sources/App/AppRun.swift`) is the one look at what kind of run this is, in the first lines of `main.swift`. In a release it has no variables at all, whatever is set; it only knows that a check started it, and then keeps off the user's folders and looks for no updates.
- **`AppServices`** is put together from it once: what the app uses of the Mac, of other programs and of the user's choices. `AppServices.live` is for whoever works with the app; `AppServices.check` (`AppServices+Checks.swift`, in no release) answers from a `CheckRecord` and its own folders. The app delegate hands each window, document and service the parts that it needs (`WindowServices`, `DocumentSetup`, an `AppPorts`, folders, timings). Nothing looks them up, and nothing below asks whether it runs in a check.
- So a test can put together several of them in one process (`AppServicesAppTests`, `SyncAppTests`).

**Updates.** Sparkle looks for updates and installs them in release builds, from one signed appcast for each channel (`mac/appcast.mjs`). `Sources/Updates`, a module without AppKit that the iPad does not get, says when it may: not while the import of the Electron app's data runs, and after one that failed only a release that repeats it.
It also looks into the archive before it is offered (`ArchiveCheck`). `Sources/App/SparkleUpdater.swift` is what Sparkle talks to and shows none of its windows; the state is `UpdatesState` in `Sources/UI`. A development build looks for nothing. `mac/checks/upgrade.mjs` updates a throwaway app with the real Sparkle.

[Releasing the native Mac app](../docs/development/native-release.md) has the whole procedure.
