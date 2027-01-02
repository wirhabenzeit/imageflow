# Template code

What keeps the code of a template in, which sites it reaches, and how a template is compiled and checked. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

A book's `template.js` is code from whoever made the book. The app itself, which has the file system and the network, never
evaluates it: what runs it is a page in a renderer process in Chromium's sandbox. For what the template declares
([The template of an open book](#the-template-of-an-open-book)), the Book check, the PDF export and all previews that is a hidden page, `checks/no-node.mjs`
holds that every process the app starts is its own or macOS's.

A hidden page (`Sources/Editor/CEF/CEFHiddenPages.swift`, `HiddenPage.inc`) is a windowless browser in a request context of its own, held in memory, whose
renderer can be ended alone. The app answers each of its requests from the built pages and the one book, runs its own script in the page within a deadline and
size limit, and refuses navigation, popups, downloads, dialogs, permissions and printing (but for an export's page). `checks/sandbox.mjs` tries
to get out of one.

Each sheet preview and each batch of the layout picker's tiles is
a render in a hidden page too (`Sources/OpenBook/HiddenPagePreviewRenderer.swift`), with the network rule of
the check and export. Two pages draw sheets side by side, each navigated from one to the next, and a third draws the tiles.
Their requests are answered off the main thread (`PreviewSource.answer`). The pictures are sRGB,
whatever the display's colour profile. A sheet is ready before the pictures its
template draws itself (`<RenderedImage>`, a map from network tiles, say): its preview shows without them at first, and
is rendered again, waiting for them, in two more hidden pages. These start once every visible sheet
has a preview, so they delay none of them, and take visible sheets first: a map that is looked at does not wait for the
rest of the book. While pictures of the book arrive (Lightroom, Photos) the sheets are drawn again: out of view, those
without any preview come before those with an older one. Only a preview with all its pictures is kept for the next launch.

`PreviewCache` keeps them under the content of the whole book. So whenever a pass has ended, the previews of all sheets are kept as those of the book as it is then,
also of the sheets the last edit did not change (`keepPreviews`): the next launch draws nothing. Where the book is another one than the previews are of (it was
changed outside the app, or the app ended before the pass did), the launch shows the newest preview it has of each spread at once, and draws them all again.
The app logs when each step of the launch was done (`Launch: … at … ms`, `LaunchClock`) and what each preview took.

The picture taken of a sheet as it leaves the live editor follows the same rule: the page asks the sheet's frame whether its
pictures are drawn (`sheet-pictures`) and [tells the app](pages-and-editor.md#the-picture-of-the-sheet-that-leaves), and a picture that lacks some is shown for now, while the sheet waits for those pages.

The live editor runs the template too:

- CEF always runs with Chromium's sandbox on. The app does not start when launched with one of Chromium's own
  switches that would run template code outside it (`--no-sandbox`, `--single-process` and the like). The helpers enter it through the framework's
  `libcef_sandbox.dylib` (`Sources/Editor/CEF/Helper.mm`), and a renderer that was given no sandbox to enter exits.
  Without that library the app says so and does not start.
- `Sources/AppSupport/NavigationRule.swift` decides every navigation: the page loads only the URL the
  app sent it to, and a frame only a render view of the book or an empty document. No popups, new windows or downloads.

### The frames of the live editor

The frames that run the template (the live sheet, the inline text, the element and document editors, the presentation) have the attribute `sandbox="allow-scripts allow-same-origin"`, and those of a template's own editors `allow-forms` as well (`src/origins.ts`,
[ADR 0006](../../decisions/0006-template-capabilities.md#frames-and-their-sandbox)). Chromium then refuses them popups, downloads, dialogs and every move of the page around them, before the app is asked, which still refuses the same by itself. Three things follow:

- **They keep their origin**, `https://render`, which is not the page's (`https://editor`). What a frame cannot do to the page rests on that, and on the [channel](pages-and-editor.md#the-channel-between-the-page-and-the-app), which listens to the page's own context alone.
- **A frame cannot take the keys by itself.** The page gives the keys to the frame whose text opens, and the text then takes the caret (`takeKeys` in `src/InlineTextEditor.tsx`).
- **In WebKit** the answers carry `sandbox allow-scripts` themselves, so the frames have no origin there. A message to one is addressed to `renderTarget()`, never to an origin worked out from its address.

Tests: `testTheFramesOfTheTemplateAreSandboxed` tries the ways out of a real template's frame, `testAFrameOfTheTemplateCannotSpeakForThePage` the channel, and `node mac/checks/sandbox.mjs` the built app.

These frames have a
renderer process of their own, so a layout that computes for seconds does not hold up the editor page. The answers of `https://render`
carry `Origin-Agent-Cluster: ?1`, which parts the processes and leaves cookies and `SameSite` as they were.
The frames still share that one process, so a slow live sheet does hold up the inline text and an element editor.
Known limit: a `<select>` in an inline element
editor that is shown scaled opens its list too far below its field and unscaled; choosing from it works. What Chromium tells input methods of such a frame differs,
which `Sources/Editor/CEF/SurfaceText.inc` makes up for (the size of composed characters, and the text after a
composition).

The app also decides every request of the editor browser itself, those of workers and redirects included (`EditorRequestRule`, asked by `IFMakeResourceFilter` in
`Guard.inc`): it lets through what the app serves, and the [sites the template may reach](#sites-a-template-may-reach). The content security
policy of the pages says the same, but does not reach everything.

CEF asks that filter only about what a page or its own workers load. So each editor browser has a request context of its own, in memory (`Sources/Editor/CEF/EditorContext.inc`), which stops the rest:

- Requests that belong to no page, as those of service and shared workers, are cancelled, in every book.
- Sockets, preconnects, WebTransport and WebRTC over TCP go through a proxy that is not there, but to the `https` sites the template may reach (`HiddenPageProxy`, as in
  hidden pages). It follows the list while the editor is open. A template may not use WebSockets, also not to its declared sites: a policy that names an `https:` site allows no `wss:`.
- Chromium looks up no name and connects to nothing ahead of time (`net.network_prediction_options`), and WebRTC sends no UDP past the proxy (`webrtc.ip_handling_policy`). Both hold in every book.

A browser is created once its context is ready, so an editor may be closed before Chromium was asked for one. Cookies and `localStorage` of an editor are its own and end with it.
What stays open: on a Mac with a proxy of its own the
rules are a PAC script, which knows hosts but neither ports nor schemes, and Chromium never sends connections to this Mac itself through a proxy then.

### What Chromium asks for itself

Chromium also contacts Google of its own accord: for updates of its components, the time, what a form's fields mean (it sends hashes of them) and whether its AI features may be shown.
It also starts its notification services on every launch, so that macOS asks the user to allow notifications of the app and of its Alerts helper; the app shows none, and `SystemNotifications` is off for that.
None of what it asks for passes the rules above, as it belongs to no page. `Sources/Editor/CEF/Outside.inc` stops it twice, for the editor and hidden pages alike:

- **At its source**: each such feature is switched off, by a command line switch, a feature name or a default preference.
- **At the network**: the global request context goes through the proxy that is not there, so what a later Chromium adds goes nowhere either. Chromium asks for the time before CEF lets
  the app set a proxy, so the same preference is written into the profile, a new temporary folder, before CEF starts. If the proxy cannot be set, the app creates no page at all.

The contexts of the pages have their own proxy rules, so the sites the user trusts are still reached. Chromium's net log of a session may still name `2001:4860:4860::8888`: Chromium asks the system for a route there to see whether there is IPv6, and sends nothing.

`checks/sandbox.mjs` fails if the app loses the sandbox or one of those refusals. The content security policy comes with
scripts too, as a worker goes by the policy of its own script (the app's scripts have the one without sites); the frames name `worker-src`, and a service worker's script is refused.

## Sites a template may reach

A template declares the sites it loads maps or data from (`network`, ADR 0006), and the app decides which of them it reaches. Trust belongs to the book, as in Electron:
a trusted one is never asked about again, also not after its template changed.

- **`TemplateGate`** (`Sources/Book/TemplateTrust.swift`, tested without the app) decides from three things: what the template declares, the hash of its files, and the book's record. A trusted book reaches every declared site; a site that is new to it is
  recorded, and the status bar says "This book’s template now also loads maps or data from …", unless no site was recorded before. A template of ImageFlow's own (`Resources/own-templates.json`, written by `mac/bundle.sh starters`) reaches its sites without a
  question, but only while it is that template: its book is not trusted for it, and nothing is recorded. Once it is edited the book is asked like any other (Electron's `updateNetwork` keeps the sites). Any other book reaches none, and is asked. While
  the declarations cannot be read, a book reaches nothing, trusted or not.
- **`BookSites`** (`Sources/OpenBook/`) looks at the opening and whenever the template or what it declares changed, asks with the sheet of `BookTrust.swift`, and writes the answer. The book opens and is drawn without waiting for it. After Not Now the
  book asks again when its template or its sites change, and when it is opened again; nothing is written.
- **The record** is `approvals.json` in the app's own [state of the book](documents-and-window.md#books-as-documents), which has the linked originals of a book from 1.1 too: `trust:book` for the book, and `network:<site>` for each site with the hash of the template that asked. Any of
  these makes a book trusted, as in Electron. The form is Electron's, whose record of a book is copied there when the book is opened here for the first time; a downloaded book has `trust:book` from the start. Electron's own store is only read,
  so what is trusted here afterwards is not known there. A record that cannot be read trusts nothing, and is left as it is. If the answer cannot be written (a read-only book), it holds until the book is closed.
- **Where it is held.** `ReachableSites` is the one list. The request filter of the editor browser reads it for each request, and so does that of a hidden page (previews, layout tiles, Book check, export) for the sites it was made with, so both hold it even if the
  content security policy does not. What the filter is not asked about [goes by the same list](#template-code). The page in which the declarations are read has no network at all. The template is compiled in either case: the compiler runs none of its code.
- Other sites are a reason to draw every sheet again, though the book is the same.
- **Trust given ahead.** A book that is made from a template whose sites the user has allowed in [the library](documents-and-window.md#the-template-library), or from one of ImageFlow's own, is trusted from the start: `NewBook` writes the record into the book's state.
- **Book → Template → Stop Trusting This Book’s Template…** empties `ReachableSites` first, so that no page starts another request, not even a hidden one that Chromium has yet to end; what was sent before is not
  called back, and may still arrive. Then it takes the record back (`BookSession.stopTrustingTemplate`), and ends an export or a Book check that runs, also one of an agent, as its hidden page was made with the sites; a check that the user had asked for is made again. An untrusted book never syncs, so its sync ends on this Mac (`SyncScheduler.endHere`), also without a storage or with one that is out of reach. The question comes again when the book is opened again, or when its template or its sites change.
- Not done: a declined question is not asked again when an element editor opens.

## Template panel surfaces (ADR 0016)

What this app cannot draw is `picker-components`. The app says so in the data of a book (`PageBook`), which render frames, the template's
`capabilities` and the Book check read.

- The native Inspector draws a layout family's `choice` or `choices` and never mounts its `picker.component`. A
  component-only picker shows nothing, and the Book check warns of every component picker
  (`declaration-host-picker`). A template that lists `picker-components` in `requires` is refused as one that
  requires controls this app does not draw, without advice to update.
- `panel-editors` is present: an element's or a document's custom editor opens in the [live sheet](pages-and-editor.md#the-live-sheet), over the sheet
  (or on the page, for `presentation: 'inline'`), from a click on its element or marked node. Neither needs that node
  to be drawn: every document editor has a row under the sidebar's Book settings, which opens it as a dialog on the
  selected sheet (one with a layout), and an element's On this spread row opens its editor. As in the Electron app,
  the document parameters an editor owns get no control of their own.

## Compiling templates in Swift

Two modules, so that an iPad app has no part of a compiler that it could not run:

- `Sources/TemplateBundles/` (`ImageFlowTemplateBundles`) is portable: the files of a template (`TemplateFiles`), the compiled bundle and its file (`TemplateBundle`), the cache of these, the bundles that came with a synced book (`PrecompiledTemplateBundles`), what the
  app writes for code editors (`AuthoringSDK`), and the interfaces of whoever compiles, checks and bundles packages. Whoever shows a book needs this one alone.
- `Sources/TemplateCompiler/` (`ImageFlowTemplateCompiler`) is for the Mac only and in no portable product: it fills those interfaces with the esbuild and the TypeScript that the app carries, as child processes. Only the app itself imports it.

The compiler makes of a book's template what its pages run: the script and its source map, the styles, the pictures and fonts, the URLs of `assets/`, the
picture scopes, the warning about outdated packages, and the template hash. See [The template of an open book](#the-template-of-an-open-book).

- **`TemplateCompiler`** is what a session depends on: `compile(template)` answers a `TemplateBundle`, or throws a `TemplateCompileError` (the template's
  fault: the message and the problems with file, line and column that the Book check shows today) or a `TemplateCompilerFailure` (the compiler gave no
  answer, which says nothing about the template). Neither knows of esbuild or a process, so an iPad app can fill it with something else, or have none and show the bundles it was sent.
- **`TemplateFiles`** is where the files come from. `TemplateSnapshot` holds them in memory and can read them from a folder.
- **`TemplateResolver`** decides what an import means: a file of the template, a package saved in `vendor/`, or `imageflow` and React, which the app gives.
  Everything else is refused, with the messages of the Electron app.
- **`EsbuildTemplateCompiler`** (macOS) runs the native esbuild binary, one process per compile. It asks over its stdout for every import and file and is answered from
  memory; it is told of a folder that does not exist, gets an empty environment and writes nothing. After 30 s, or when the task is cancelled, it is killed. If it dies, that compile fails and the
  next one has a new process. No template code runs here.

**The binary** is the one `npm ci` installs (`node_modules/@esbuild/darwin-arm64/bin/esbuild`), which the Electron app ships too. `mac/bundle.sh template-tools`, a script phase of the Xcode project, copies it to `Contents/Helpers/esbuild`. Its stdio
protocol is private to esbuild, so the build stops when its version is not `EsbuildTemplateCompiler.version`, and `tests/mac-template-compiler.test.ts` fails when `package.json` pins another one. That
test also compares the lists of exports in `HostModules.swift`. A signed app needs the helper signed as nested code before the app: hardened runtime, a timestamp and no entitlements (it needs neither JIT nor
files). In an app with the App Sandbox it would need `com.apple.security.app-sandbox` and `com.apple.security.inherit`, and nothing else. A packaged app also has to carry esbuild's licence.

### Checking types

`TemplateTypeChecker` (`check(template)` answers a `TemplateTypeReport`, or throws a `TemplateTypeCheckFailure`) is as free of processes as `TemplateCompiler`, so an iPad app can fill it with the JavaScript
TypeScript in a web view. `TypeCheckProgram` holds the rules: the compiler options, which files are checked, the limits (512 files, 8 MiB, 32 levels) and which findings count.

`NativeTypeChecker` (macOS) runs TypeScript 7, the native compiler, one process per check: `tsc --api -async`, JSON-RPC over its stdin and stdout. The whole file system it sees goes with the first question
(`fileSystem` of kind `full`): the template's sources, the declarations in `vendor/types`, the app's `imageflow` and React types, and TypeScript's libraries. It has no other. The callbacks it could ask for the disk with are set to
`error` as well, its environment is empty and it writes nothing. The names in that file system are made up (`/imageflow-book/template/…`), so a report is the same for every book with the template. It is killed after 15 s, above
1 GB of memory (looked at every 50 ms) and when the task is cancelled.

**The binary** is `@typescript/typescript-darwin-arm64` (Apache 2.0; 25 MB, arm64 only), an optional dependency whose version and checksum `package-lock.json` has. `mac/bundle.sh template-tools` copies it to `Contents/Helpers/tsc`, and the declarations with
TypeScript's licence and notices to `Contents/Resources/template-types` (5 MB). It does not start without a `lib.d.ts` beside it, though it reads none of it: `Helpers/lib.d.ts` is a link, as a file there would keep the app from being signed. The API belongs to one version: the build stops when it is not `NativeTypeChecker.version`. For another one, run `TypeCheckTests`, which compares its findings with
those of the Electron app's TypeScript 5.9. In a signed app it needs what esbuild needs; Microsoft's signature and its entitlements are not needed.

What it finds otherwise than the check of the Electron app, all from TypeScript 7 itself, also on its command line:

- `import './nothing'` that is not found is error 2882, not 2307.
- While a field of `defineTemplate` itself is wrong, the functions inside have no types: that is reported (7006, 7031), and what is wrong inside them only when the field is mended. 5.9 reports both at once.
- Messages: of several overloads only the last is explained; the members of a union or an `Omit` may be in another order. Paths in a message are the book's (`template/parts/a.ts`), not those of this Mac.

And from the snapshot it is given: dotfiles are not checked, and a link that leads nowhere counts as absent (Electron gives up on the whole check).

**Tests:** `npm run test:mac:unit -- -only-testing:TemplateCompilerTests`.

Differences from the Electron app, all in what a template hardly does:

- An `import()` or `require()` whose path is put together at run time (``import(`./maps/${name}.ts`)``) is an error that says so. Electron looks for matching files on the disk.
- An import that leads out of `template/` is always refused as that. Electron says "Could not resolve" when there is no such file.
- Dotfiles in `assets/` get no URL.
- `"type": "module"` in a `package.json` does not change how `index.tsx` sees the default export of a CommonJS file, and an object as `browser` field is not read.
- The source map of a script that itself names a `.map` file leads to that script, not to what it was made from.
- `vendor/manifest.json` that is no JSON is reported as an invalid manifest, without the parser's message.

### Rebuilding packages

A template's npm packages are a bundle in the book, `template/vendor/` ([ADR 0006](../../decisions/0006-template-capabilities.md)); a `node_modules` is never read. **Book → Template → Rebuild Template Dependencies** makes it anew; in a book that is open for reading only `BookTemplate.rebuildPackages()` refuses it, whoever asks, before anything is built or written. `TemplatePackages` (`build(for: template, installedIn: folder)` answers a `PackageBuild`, or throws a `TemplatePackagesFailure`) is as free of processes as
the other two interfaces; a platform without packages passes none. `InstalledTemplatePackages` (macOS) fills it:

- **The app installs nothing** ([#813](https://github.com/wirhabenzeit/imageflow/issues/813)). It neither looks for npm nor starts a shell. `PackageCheckout` makes the folder `~/Library/Caches/<bundle id>/template-dependencies/<hash of package.json and lockfile>/<name>` (in checks
  `$IMAGEFLOW_PREVIEW_CACHE/template-dependencies`) with the template's `package.json` (its `file:` links made absolute) and lockfile, and throws `.notInstalled` with the command for it: `cd '…' && npm install --ignore-scripts --no-audit --no-fund`. The window shows it in a sheet
  (`PackageInstallationView`), the agent tool as the error `PACKAGES_NOT_INSTALLED`. Whoever works on the template runs it, and rebuilds again.
- **When they are there:** npm writes `node_modules/.package-lock.json` last, so without it the install is not done. A folder whose `package.json` somebody changed since is made anew. The key is that of ImageFlow 1.2, whose installations are found again. The last four stay.
- **A folder of the user's own**, such as a checkout of the template, can be chosen in the sheet. Its `package.json` must list the same packages. TypeScript gets its question as a file beside `node_modules`, which is removed again; else nothing is written there.
- **What it needs** is `Contents/Helpers/esbuild` and `tsc`, for an installed package is only read: no Node, and no code of a package runs. `mac/checks/no-node.mjs` shows it with a package that has a `postinstall`.
- **The bundle** is esbuild's, reading the installed packages from the disk. TypeScript's command line says which declarations each import reaches (`PackageTypes`), and `tsconfig.json` is written for code editors.
- **Into the book:** `BookSession.replaceResources` exchanges `vendor/` and writes `package-lock.json` and `tsconfig.json` in one turn of the session, so all of it is one change: the template is compiled once and the page loads once. The same bundle again
  changes nothing. The template hash covers `vendor/`, and with it the key of the bundle cache.

**For code editors and agents** the rebuild also writes this app's declarations into `template/.imageflow-sdk/` and the skill into `.claude/skills/imageflow-templates/` (`AuthoringSDK`), byte for byte as the Electron app does, so neither takes
the other's for old. Both are no part of the book, and opening a book writes neither. [A new book and an exported template](documents-and-window.md#starting-a-book) get the declarations at once. The agent tool `rebuild_dependencies` is this same rebuild.
Nothing is written through a symbolic link in the book, such as a `.claude/skills` that leads to a shared folder. What was not written, for that or another reason, the window and the tool's `notice` say; the bundle is saved all the same.

No test asks a registry: `PackagesTests` put down what npm would have, and `no-node.mjs` runs npm on a package of its own.

### The template of an open book

`BookTemplate` (`Sources/BookPages/`), one per open book, follows the book's session. When something under `template/` changed it takes a `TemplateSnapshot` and compiles it;
a newer change ends the compile before, and an edit of the book does nothing here. `current()` waits for the template as it is now and answers with a file that holds the bundle, or
with what is wrong. It knows the `TemplateCompiler` protocol only. The session, the edit queue and the rules know of neither.

**Who draws from it.** `SwiftPages` serves the file to the page, to the previews and to the hidden pages of the Book check and the export.

**The cache** (`TemplateBundleCache`) is `~/Library/Caches/<bundle id>/templates`, one per user, for all books; in checks `$IMAGEFLOW_PREVIEW_CACHE/templates`.

- The key is the template hash and the compiler's `fingerprint`: the version of esbuild, its flags, the lists of exports of `imageflow` and React, and `EsbuildTemplateCompiler.generation`,
  **which has to be counted up when a change of the Swift code changes what comes out**. Books with the same template share an entry.
- A template with symbolic links has no hash. It is compiled each time the book opens, and its file is never looked up.
- It holds at most 256 MB, the type reports included. What was used longest ago goes first, never the entry just written.
- An entry is written beside its place and moved there. It starts with its own SHA-256, so one that is not whole is removed and compiled again.

**Types.** `types()` checks them when the Book check asks, once for each state of the template, also between launches: the report is in the same cache, under the template hash and the checker's `fingerprint` (version,
options and a hash of all declarations). `SwiftPages.check()` puts the findings first in the report: `typescript-error`, with file, line and column; `typescript-timeout`, `typescript-out-of-memory` and `typescript-unavailable` for a check without a result, which is not kept.
Without the helper there is no type check, and the log says
`The Book check leaves out the template's types:` and why. A template that cannot be compiled is reported as that alone.

**Errors.** A `TemplateCompileError` is said in the status bar, the sheets of before stay, and the Book check lists its problems as `template-compile-error`. It is kept until the template
changes. A `TemplateCompilerFailure` has words of its own (`template-compiler-failed` in the check), and is tried again at the next question. Without the helper in the app bundle, or when the cache cannot be
written, the book cannot be shown, and the window says why.

`swift test --package-path mac --filter BookTemplateTests` tests the cache and when it compiles.

**What it declares.** `TemplatePages` (`Sources/OpenBook/`) is the `TemplateDeclarationsSource` of the rules. It opens a hidden page (`view=declarations` of `src/render.tsx`) with the compiled bundle.
`DeclarationsPage` (`Sources/BookPages/`) answers each request of that page and refuses all others: the page has no network.

- It gets the scripts and assets of the template and the ID of the template that the book names, which the page compares. The photos, texts and files of the book are empty: declarations are made when the
  template is loaded, before there is a book. A template that calls `file()` while it is loaded gets no file. The styles are left out too.
- It is read in the default format, once for each compiled bundle. An edit of the book opens no page. Until new declarations are there, or if they are not valid, edits are judged by those before.
- The page is of the template's author, so its answer is not trusted: at most 8 MB, within 30 s, and checked (`Template(reported:)`).
- The renderer comes from `Contents/Resources/editor`, where `bundle.sh` puts what `web/build.mjs` built. It is the same in development and in a packaged app.
- What is wrong is said in the status bar. In the Book check it is `template-declaration-invalid` or `template-id-mismatch` for each problem of the declarations, `template-load-failed` for a template that throws or does not
  finish, and `template-page-failed` when the page itself failed, which is tried again at the next question.
- Without the helper in the app bundle there is no compiled bundle here and so there are no declarations: edits are refused with the reason.
