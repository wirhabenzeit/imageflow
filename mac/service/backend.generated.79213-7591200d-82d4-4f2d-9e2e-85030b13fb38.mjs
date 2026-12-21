import { createRequire as __nodeCreateRequire } from 'node:module';
import { fileURLToPath as __nodeFileURLToPath } from 'node:url';
const __filename = __nodeFileURLToPath(import.meta.url);
const __dirname = __nodeFileURLToPath(new URL('../../.build/desktop', import.meta.url));
const require = __nodeCreateRequire(import.meta.url);
var __defProp = Object.defineProperty;
var __getOwnPropNames = Object.getOwnPropertyNames;
var __require = /* @__PURE__ */ ((x) => typeof require !== "undefined" ? require : typeof Proxy !== "undefined" ? new Proxy(x, {
  get: (a, b) => (typeof require !== "undefined" ? require : a)[b]
}) : x)(function(x) {
  if (typeof require !== "undefined") return require.apply(this, arguments);
  throw Error('Dynamic require of "' + x + '" is not supported');
});
var __esm = (fn, res, err) => function __init() {
  if (err) throw err[0];
  try {
    return fn && (res = (0, fn[__getOwnPropNames(fn)[0]])(fn = 0)), res;
  } catch (e) {
    throw err = [e], e;
  }
};
var __export = (target, all) => {
  for (var name3 in all)
    __defProp(target, name3, { get: all[name3], enumerable: true });
};

// src/render-budget.ts
var pictureTimeoutMs, renderSetupMs, renderIdleMs;
var init_render_budget = __esm({
  "src/render-budget.ts"() {
    "use strict";
    pictureTimeoutMs = { preview: 6e4, check: 6e4, export: 12e4 };
    renderSetupMs = 6e4;
    renderIdleMs = (mode) => pictureTimeoutMs[mode] + renderSetupMs;
  }
});

// mac/service/pages.ts
function readyToPrint(status) {
  if (status.state !== "ready") throw new Error(status.state === "error" ? status.message : "The book did not render.");
  return status;
}
async function within(work, ms, failure2) {
  let timer2;
  try {
    return await Promise.race([work, new Promise((_, reject) => {
      timer2 = setTimeout(() => reject(failure2), ms);
    })]);
  } finally {
    clearTimeout(timer2);
  }
}
var declarationsLoadMs, titlesMs, printSettings, paperInches, renderTimedOut, TemplateTimeout, declarationsTimeout, reportDeclarations;
var init_pages = __esm({
  "mac/service/pages.ts"() {
    "use strict";
    declarationsLoadMs = 3e4;
    titlesMs = 15e3;
    printSettings = { preferCSSPageSize: true, printBackground: true, scale: 1 };
    paperInches = (mm) => mm * 3.78 / 96;
    renderTimedOut = (idleMs) => "Timed out rendering the book: nothing finished drawing for " + Math.round(idleMs / 1e3) + " s.";
    TemplateTimeout = class extends Error {
    };
    declarationsTimeout = () => new TemplateTimeout("Timed out loading the template: it did not finish within " + declarationsLoadMs / 1e3 + " s.");
    reportDeclarations = () => {
      const status = window.imageflowRenderStatus;
      return JSON.stringify(window.imageflowSheetTitles ? { info: window.imageflowTemplate } : status?.state === "error" ? { error: status.message, issue: status.declarationIssues?.[0] } : { error: "The template did not load." });
    };
  }
});

// mac/service/chromium.ts
var chromium_exports = {};
__export(chromium_exports, {
  ServiceChromium: () => ServiceChromium,
  SharedChromium: () => SharedChromium,
  playwrightPages: () => playwrightPages
});
import { access as access4, readdir as readdir11 } from "node:fs/promises";
import { homedir, userInfo } from "node:os";
import { join as join28 } from "node:path";
async function chromiumExecutable(build) {
  if (process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE) return process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE;
  for (const { folder, paths } of build === "shell" ? [builds.shell, builds.full] : [builds.full]) {
    for (const home of /* @__PURE__ */ new Set([homedir(), userInfo().homedir])) {
      const cache = join28(home, "Library", "Caches", "ms-playwright");
      let names2 = [];
      try {
        names2 = await readdir11(cache);
      } catch {
        continue;
      }
      for (const name3 of names2.filter((entry) => folder.test(entry)).sort((a, b) => Number(b.split("-")[1]) - Number(a.split("-")[1]))) {
        for (const path of paths) {
          const candidate = join28(cache, name3, ...path);
          try {
            await access4(candidate);
            return candidate;
          } catch {
          }
        }
      }
    }
  }
  return void 0;
}
function playwrightPages() {
  const template = new SharedChromium("shell");
  const service = new SharedChromium();
  return {
    frames() {
      template.warm();
      return new ServiceChromium(template);
    },
    renderer(server) {
      const book = new ServiceChromium(service);
      const visit = ({ path, budget, network }) => {
        const { origin: origin2, secret, cookieName } = server();
        return { url: origin2 + path, session: { secret, cookieName, renderOrigin: origin2, budget, network } };
      };
      return {
        renderStatus(job, signal) {
          const { url, session } = visit(job);
          return book.renderStatus(url, session, signal);
        },
        printPdf(job, signal, targetFor) {
          const { url, session } = visit(job);
          return book.printPdf(url, session, signal, targetFor);
        },
        close: () => book.close()
      };
    },
    async close() {
      await Promise.all([template.close(), service.close()]);
    }
  };
}
async function waitForRenderStatus(page2, session, signal) {
  const idleMs = renderIdleMs(session.budget);
  const rendering = page2.evaluate(({ idleMs: idleMs2, message: message2 }) => new Promise((resolve10) => {
    const start = Date.now();
    const activity = () => window.imageflowRenderActivity || 0;
    function check() {
      if (window.imageflowRenderStatus) resolve10(window.imageflowRenderStatus);
      else if (Date.now() - Math.max(start, activity()) > idleMs2) {
        resolve10({ state: "error", message: message2 });
      } else setTimeout(check, 50);
    }
    check();
  }), { idleMs, message: renderTimedOut(idleMs) });
  if (!signal) return await rendering;
  const cancelled2 = new Promise((_, reject) => {
    const abort = () => reject(signal.reason instanceof Error ? signal.reason : new Error("Cancelled."));
    if (signal.aborted) abort();
    else signal.addEventListener("abort", abort, { once: true });
  });
  return await Promise.race([rendering, cancelled2]);
}
var nowhere, webrtc, builds, SharedChromium, closeContext, ServiceChromium;
var init_chromium = __esm({
  "mac/service/chromium.ts"() {
    "use strict";
    init_render_budget();
    init_pages();
    nowhere = "http://127.0.0.1:9";
    webrtc = ["--webrtc-ip-handling-policy=disable_non_proxied_udp", "--force-webrtc-ip-handling-policy=disable_non_proxied_udp"];
    builds = {
      full: { folder: /^chromium-\d+$/, paths: ["chrome-mac-arm64", "chrome-mac-x64"].map((arch) => [arch, "Google Chrome for Testing.app", "Contents", "MacOS", "Google Chrome for Testing"]) },
      shell: { folder: /^chromium_headless_shell-\d+$/, paths: ["chrome-headless-shell-mac-arm64", "chrome-headless-shell-mac-x64"].map((arch) => [arch, "chrome-headless-shell"]) }
    };
    SharedChromium = class {
      constructor(build = "full") {
        this.build = build;
      }
      build;
      browser;
      launch;
      closed = false;
      async ensure() {
        if (this.browser?.isConnected()) return this.browser;
        if (this.closed) throw new Error("The service renderer is closed.");
        if (this.browser) {
          this.browser = void 0;
          this.launch = void 0;
        }
        if (!this.launch) {
          this.launch = (async () => {
            try {
              const { chromium } = await import("playwright-core");
              const executablePath = await chromiumExecutable(this.build);
              return await chromium.launch({
                headless: true,
                chromiumSandbox: true,
                args: webrtc,
                handleSIGINT: false,
                handleSIGTERM: false,
                handleSIGHUP: false,
                ...executablePath ? { executablePath } : {}
              });
            } catch (error) {
              throw new Error("This build has no browser of its own for template code, and the document service could not start Playwright\u2019s Chromium (install it with `npx playwright-core install chromium`): " + (error instanceof Error ? error.message : String(error)).split("\n")[0]);
            }
          })();
          this.launch.catch(() => {
            if (this.launch) this.launch = void 0;
          });
        }
        const browser = await this.launch;
        if (this.closed) throw new Error("The service renderer is closed.");
        if (!this.browser) this.browser = browser;
        return browser;
      }
      /** Starts the browser ahead of the first page that needs it; a failure is reported by that page. */
      warm() {
        void this.ensure().catch(() => {
        });
      }
      async close() {
        this.closed = true;
        const closing = this.launch?.then((browser) => browser.close()).catch(() => {
        });
        this.launch = void 0;
        this.browser = void 0;
        await closing;
      }
    };
    closeContext = (context) => within(context.close(), 5e3, new Error("The renderer did not close.")).catch(() => {
    });
    ServiceChromium = class {
      constructor(shared) {
        this.shared = shared;
      }
      shared;
      contexts = /* @__PURE__ */ new Set();
      closed = false;
      async newContext(options2) {
        const closed = () => new Error("The service renderer is closed.");
        if (this.closed) throw closed();
        const browser = await this.shared.ensure();
        if (this.closed) throw closed();
        const context = await browser.newContext(options2);
        if (this.closed) {
          await closeContext(context);
          throw closed();
        }
        this.contexts.add(context);
        context.once("close", () => this.contexts.delete(context));
        return context;
      }
      /** One render URL through a fresh context carrying the session cookie. `use` runs while it is open. */
      async withPage(url, session, signal, use) {
        const context = await this.newContext(session.network.length ? {} : { proxy: { server: nowhere, bypass: new URL(session.renderOrigin).host } });
        try {
          signal.throwIfAborted();
          await context.addCookies([{ name: session.cookieName, value: session.secret, url: session.renderOrigin, httpOnly: true, sameSite: "Strict" }]);
          const page2 = await context.newPage();
          context.on("page", (popup) => {
            void popup.close().catch(() => {
            });
          });
          try {
            await page2.goto(url, { waitUntil: "commit", timeout: renderIdleMs(session.budget) + 3e4 });
          } catch (error) {
            signal.throwIfAborted();
            if (page2.url() !== url) throw error;
          }
          return await use(page2);
        } finally {
          await context.close().catch(() => {
          });
        }
      }
      /** The status a render URL reports (BookRenderer.renderStatus) — the value renderOffscreen waits for in the
       *  Electron app, which the render view publishes as `window.imageflowRenderStatus`. */
      async renderStatus(url, session, signal) {
        return await this.withPage(url, session, signal ?? new AbortController().signal, async (page2) => {
          return await waitForRenderStatus(page2, session, signal);
        });
      }
      /** The printed PDF of a render URL (BookRenderer.printPdf). */
      async printPdf(url, session, signal, targetFor) {
        return await this.withPage(url, session, signal ?? new AbortController().signal, async (page2) => {
          const status = readyToPrint(await waitForRenderStatus(page2, session, signal));
          const target = targetFor(status);
          signal?.throwIfAborted();
          const printed3 = await page2.pdf({
            width: target.outputWidth + "mm",
            height: target.height + "mm",
            ...printSettings,
            margin: { top: "0mm", right: "0mm", bottom: "0mm", left: "0mm" }
          });
          return { status, bytes: new Uint8Array(printed3) };
        });
      }
      /** The `view=declarations` page of one template (template-reader.ts), every request of which `serve` answers or
       *  refuses: no server, cookie or network is behind it. */
      async openDeclarations(url, serve) {
        const context = await this.newContext({ proxy: { server: nowhere }, serviceWorkers: "block", acceptDownloads: false });
        let crashed = false;
        let closed = false;
        const close = async () => {
          closed = true;
          await closeContext(context);
        };
        try {
          await context.route("**/*", async (route) => {
            try {
              const found = await serve(new URL(route.request().url()));
              if (found) await route.fulfill(found);
              else await route.abort("aborted");
            } catch {
            }
          });
          const page2 = await context.newPage();
          context.on("page", (popup) => {
            void popup.close().catch(() => {
            });
          });
          page2.on("crash", () => {
            crashed = true;
          });
          const declarations = await within((async () => {
            await page2.goto(url, { waitUntil: "commit" });
            await page2.waitForFunction(() => window.imageflowSheetTitles || window.imageflowRenderStatus, void 0, { timeout: 0, polling: 20 });
            return await page2.evaluate(reportDeclarations);
          })(), declarationsLoadMs, declarationsTimeout());
          return {
            declarations,
            alive: () => !closed && !crashed && !page2.isClosed(),
            close,
            async titles(data) {
              const hung = new Error("Timed out naming the sheets.");
              try {
                return await within(page2.evaluate((data2) => JSON.stringify(window.imageflowSheetTitles(data2)), data), titlesMs, hung);
              } catch (error) {
                if (error === hung) await close();
                throw error;
              }
            }
          };
        } catch (error) {
          await close();
          throw error;
        }
      }
      /** Closes this book's pages. The shared browser stays. */
      async close() {
        this.closed = true;
        await Promise.all([...this.contexts].map(closeContext));
      }
    };
  }
});

// src/service-protocol.ts
import { z } from "zod";
var protocolVersion = 4;
var types = z.registry();
function named(id2, schema) {
  types.add(schema, { id: id2 });
  return schema;
}
var int = z.int();
var string = z.string();
var boolean = z.boolean();
var number = z.number();
var page = z.enum(["left", "right"]);
var parameterValue = named("ParameterValue", z.union([boolean, number, string, z.null()]));
var parameterValues = z.record(string, parameterValue);
var condition = z.record(string, z.array(parameterValue)).nullable();
var history = named("BookHistory", z.object({
  canUndo: boolean,
  canRedo: boolean,
  undo: string.optional(),
  redo: string.optional(),
  /** Why the history is empty although the book had steps. */
  reset: z.enum(["sync-pull", "outside-change"]).optional()
}));
var sidebarSheetLabel = named("SidebarSheetLabel", z.object({ pages: string, name: string }));
var sidebarSheetActions = named("SidebarSheetActions", z.object({
  add: boolean,
  duplicate: boolean,
  delete: boolean,
  up: boolean,
  down: boolean,
  start: boolean,
  end: boolean
}));
var sidebarSheetLayouts = named("SidebarSheetLayouts", z.object({
  current: string.nullable(),
  choices: z.array(z.object({ id: string, label: string }))
}));
var sidebarBookInfo = named("SidebarBookInfo", z.object({
  title: string,
  pages: int,
  spreads: int,
  /** 'laid-out' the format has an exterior cover, which the book always has, in a layout (the default one while the
   * book chose none); 'none' the format has no exterior cover, so the sidebar lists no cover entry. */
  cover: z.enum(["laid-out", "none"]),
  /** The cover layout's label; null without a cover. */
  coverLabel: string.nullable()
}));
var sidebarState = named("SidebarState", z.object({
  /** The sheets in order; the exterior cover is ".cover". */
  ids: z.array(string),
  movable: z.array(boolean),
  swappable: z.array(boolean),
  canUndo: boolean,
  canRedo: boolean,
  /** One per sheet, in `ids` order, as are `actions` and `layouts`. */
  labels: z.array(sidebarSheetLabel).optional(),
  actions: z.array(sidebarSheetActions).optional(),
  layouts: z.array(sidebarSheetLayouts).optional(),
  book: sidebarBookInfo.optional()
}));
var assetPlace = named("AssetPlace", z.object({
  /** What a person reads, such as "Page 3". */
  label: string,
  /** The sidebar's sheet index, for Go to Page. */
  sheet: int
}));
var sourceStatus = {
  /** 'available', or why the source cannot be read (`missing`, `unapproved`, `denied`, `unreadable`, `offline`,
   * `needs-sign-in`). */
  sourceState: string.nullable().optional(),
  sourceProblem: string.nullable().optional(),
  /** The repairs the source's provider offers while it is unavailable: 'locate', 'locate-folder', 'launch'. */
  repairs: z.array(string).optional()
};
var photoAsset = named("PhotoAsset", z.object({
  id: string,
  title: string,
  fileName: string,
  /** A local thumbnail file, decoded straight from disk. */
  thumbnailPath: string.nullable(),
  /** The readable original on disk, for Quick Look. */
  originalPath: string.nullable(),
  rating: int.nullable(),
  /** 'pick' or 'reject'. */
  flag: string.nullable(),
  /** Where the photo is placed, such as "Page 3"; "Not placed" otherwise. */
  usage: string,
  unused: boolean,
  /** Width divided by height, when known. */
  aspectRatio: number.nullable(),
  color: string.nullable().optional(),
  favorite: boolean.optional(),
  /** `package`, `linked`, `lightroom` or `photos`. */
  provider: string.nullable().optional(),
  ...sourceStatus,
  /** The mark kinds the photo's provider declares (`stars`, `flag`, `color`, `heart`). */
  properties: z.array(string).optional(),
  keywords: z.array(string).optional(),
  caption: string.nullable().optional(),
  /** Capture wall time `YYYY-MM-DDTHH:MM:SS`; null when undated. */
  captured: string.nullable().optional(),
  capturedEstimated: boolean.optional(),
  importIndex: int.optional(),
  places: z.array(assetPlace).optional()
}));
var textAsset = named("TextAsset", z.object({
  id: string,
  title: string,
  fileName: string,
  excerpt: string,
  words: int,
  originalPath: string.nullable(),
  usage: string,
  unused: boolean,
  provider: string.nullable().optional(),
  ...sourceStatus,
  importIndex: int.optional(),
  places: z.array(assetPlace).optional()
}));
var fileAsset = named("FileAsset", z.object({
  id: string,
  fileName: string,
  originalPath: string.nullable(),
  usage: string,
  unused: boolean,
  provider: string.nullable().optional(),
  ...sourceStatus,
  places: z.array(assetPlace).optional()
}));
var assetState = named("AssetState", z.object({
  photos: z.array(photoAsset),
  texts: z.array(textAsset),
  files: z.array(fileAsset).optional(),
  /** The extensions the template's file parameters accept. */
  fileTypes: z.array(string).optional(),
  /** The book's identity for per-book view settings (not the handle of an open book). */
  book: string.optional(),
  importMode: z.enum(["copy", "link"]).optional()
}));
var layoutChoice = named("LayoutChoice", z.object({
  /** The layout's ID, or '__blank__' for the blank page a full facing sheet can split off. */
  id: string,
  label: string,
  /** False when the tile is shown for context only; a switch refuses it. */
  allowed: boolean,
  span: z.enum(["spread", "page"]),
  /** What switching would do; empty when it changes nothing. */
  consequence: string,
  aspectRatio: number
}));
var layoutsState = named("LayoutsState", z.object({
  spreadId: string,
  page: page.nullable(),
  current: string.nullable(),
  previewKey: string,
  /** One page on the render origin that draws every choice's tile. */
  batchRenderURL: string,
  choices: z.array(layoutChoice)
}));
var parameterField = named("ParameterField", z.object({
  key: string,
  scope: z.enum(["spread", "document", "box", "attached"]),
  label: string,
  description: string.nullable(),
  kind: z.enum(["boolean", "number", "string", "enum", "color", "file", "unsupported"]),
  value: parameterValue,
  defaultValue: parameterValue.nullable(),
  min: number.optional(),
  max: number.optional(),
  step: number.optional(),
  unit: string.optional(),
  options: z.array(named("ParameterOption", z.object({ value: string, label: string }))).optional(),
  multiline: boolean.optional(),
  when: condition,
  /** The shared edit path of a selected photo's box or attached field (`boxes.hero.caption`). */
  path: string.optional()
}));
var parameterSection = named("ParameterSection", z.object({
  title: string.nullable(),
  description: string.nullable(),
  when: condition,
  fields: z.array(parameterField)
}));
var familyChoiceGroup = named("FamilyChoiceGroup", z.object({
  family: string,
  label: string,
  /** The variant tag this control chooses by. */
  tag: string,
  current: string,
  options: z.array(named("FamilyChoiceOption", z.object({
    value: string,
    label: string,
    /** The layout to switch to, keeping the other axes' current values. */
    definition: string
  })))
}));
var formatChoices = named("FormatChoices", z.object({
  current: string,
  /** A saved format the template no longer declares. */
  missing: string.nullable().optional(),
  options: z.array(z.object({ id: string, label: string }))
}));
var documentEditorEntry = named("DocumentEditorEntry", z.object({ id: string, label: string }));
var spreadContentItem = named("SpreadContentItem", z.object({
  id: string,
  /** 'photo', 'markdown', 'photoSet' or 'element'; the app adds 'text' for the inline texts it finds on the page. */
  kind: string,
  label: string,
  value: string,
  page: page.nullable(),
  source: string.optional(),
  get items() {
    return z.array(spreadContentItem).optional();
  },
  overLimit: boolean.optional(),
  edits: z.array(string).optional(),
  occurrence: int.optional()
}));
var selectedPhotoState = named("SelectedPhotoState", z.object({
  spreadId: string,
  page: page.nullable(),
  box: string,
  label: string,
  readOnly: boolean,
  photo: z.object({ id: string, name: string }).nullable(),
  caption: z.object({ text: string, printed: boolean }).nullable(),
  values: parameterValues,
  documentValues: parameterValues.optional(),
  boxSections: z.array(parameterSection),
  attachedSections: z.array(parameterSection)
}));
var inspectorState = named("InspectorState", z.object({
  spreadId: string,
  page: page.nullable(),
  title: string,
  readOnly: boolean,
  familyChoices: z.array(familyChoiceGroup),
  sections: z.array(parameterSection),
  /** The sheet's resolved layout settings, and the book's, for the `when` clauses of their fields. */
  values: parameterValues,
  documentValues: parameterValues.optional(),
  contents: z.array(spreadContentItem).optional(),
  /** 'On this spread', 'On this page' or 'On the cover'. */
  contentsTitle: string.optional(),
  /** Null when the template has one fixed format. */
  formats: formatChoices.nullable().optional(),
  documentEditors: z.array(documentEditorEntry).optional(),
  /** When the request named the box whose photo is being edited. */
  selectedPhoto: selectedPhotoState.optional()
}));
var bookInfo = named("BookInfo", z.object({
  title: string,
  hasCover: boolean,
  /** The service edits the user's book where it is, not a disposable copy. */
  editsInPlace: boolean.optional(),
  formatLabel: string.optional(),
  sheetWidthMM: number.optional(),
  sheetHeightMM: number.optional()
}));
var exportProgress = named("ServiceProgress", z.object({
  text: string,
  done: int.optional(),
  total: int.optional(),
  cancel: boolean.optional()
}));
var jobIssue = named("JobIssue", z.object({ message: string, code: string.optional() }));
var findingPlace = named("FindingPlace", z.object({
  spread: string.optional(),
  cover: boolean.optional(),
  page: string.optional(),
  box: string.optional(),
  where: string.optional().meta({ swift: "place" })
}));
var checkReport = named("CheckReport", z.object({
  state: string.optional(),
  revision: string.nullable().optional(),
  issues: z.array(named("CheckFinding", z.object({
    code: string.optional(),
    stage: string.optional(),
    severity: string,
    message: string,
    suggestion: string.optional(),
    location: findingPlace.optional(),
    occurrences: z.array(findingPlace).optional()
  }))).optional()
}));
var lightroomConnection = named("LightroomConnection", z.object({ catalog: string.optional(), plugin: string }));
var lightroomSelection = named("LightroomSelection", z.object({
  catalog: string,
  photos: z.array(z.object({ uuid: string, name: string.optional() }))
}));
var photoLocator = named("PhotoLocatorEntry", z.strictObject({
  provider: z.enum(["photos", "lightroom"]),
  cloud: string.optional(),
  local: string.optional(),
  catalog: string.optional(),
  uuid: string.optional(),
  name: string.optional()
}));
var hello = named("HelloResult", z.object({
  protocolVersion: int,
  /** A folder the service made for this run, where the app hosts hidden pages: the only one the app prints into, and
   * where it puts what a preview's page sends. */
  printFolder: string.optional()
}));
var openedBook = named("OpenedBook", z.object({
  /** The handle every later request and event names the book by. */
  book: string,
  /** The editor page the app's browser loads, and the name of the session cookie its render origin requires. */
  url: string,
  cookieName: string,
  /** Render URLs of every sheet at `revision`, for the app to capture. */
  previews: z.array(string),
  sidebar: sidebarState,
  revision: string,
  history,
  assets: assetState.optional(),
  info: bookInfo.optional()
}));
var openedSheet = named("OpenedSheet", z.object({ sheet: int }));
var finishedSheet = named("FinishedSheet", z.object({
  /** Where the finished sheet is now. */
  sheet: int,
  preview: string.optional(),
  sidebar: sidebarState,
  revision: string.optional(),
  affectedSpreadIDs: z.array(string),
  history: history.optional(),
  assets: assetState.optional()
}));
var reloadedBook = named("ReloadedBook", z.object({
  templateHash: string.optional(),
  revision: string.optional(),
  history: history.optional(),
  assets: assetState.optional(),
  info: bookInfo.optional()
}));
var bookEdit = named("BookEdit", z.object({
  /** The sheet the selection goes to. */
  sheet: int,
  previews: z.array(string),
  sidebar: sidebarState,
  revision: string,
  /** The sheets whose rendered output the change can have touched. */
  affectedSpreadIDs: z.array(string),
  history,
  assets: assetState.optional(),
  info: bookInfo.optional(),
  layouts: layoutsState.optional(),
  inspector: inspectorState.optional(),
  /** For the status bar: what an import or a repair finished with, or why the template could not be read. */
  message: string.optional()
}));
var sheetLayouts = named("SheetLayouts", z.object({ sheet: int, layouts: layoutsState, revision: string.optional() }));
var sheetInspector = named("SheetInspector", z.object({ sheet: int, inspector: inspectorState, revision: string.optional() }));
var bookAssets = named("BookAssets", z.object({ assets: assetState.optional(), revision: string.optional() }));
var lightroomStatus = named("LightroomStatus", z.object({
  /** Absent while the plugin is not connected. */
  lightroom: lightroomConnection.optional()
}));
var selectedInLightroom = named("SelectedInLightroom", z.object({ selection: lightroomSelection }));
var notice = named("ServiceNotice", z.object({ message: string.optional() }));
var exportResult = named("ExportResult", z.object({
  token: string.optional(),
  path: string.optional(),
  warnings: z.array(jobIssue).optional(),
  errors: z.array(jobIssue).optional(),
  cancelled: boolean.optional()
}));
var savedExport = named("SavedExport", z.object({ saved: string }));
var discardedExport = named("DiscardedExport", z.object({ discarded: boolean }));
var checkStarted = named("CheckStarted", z.object({
  started: boolean,
  /** A check was running: one more follows it. */
  queued: boolean.optional()
}));
var bookInfoResult = named("BookInfoResult", z.object({ info: bookInfo.optional() }));
var pong = named("PingResult", z.object({ message: string }));
var hiddenPageReply = named("HiddenPageReply", z.object({
  /** What the script evaluated to. Absent with `failure`. */
  value: string.optional(),
  /** 'timeout' the job passed its deadline; 'crashed' the page's renderer ended; 'closed' the page is gone;
   * 'too-large' the value was over the limit and was not read; 'failed' the page did not load or the script threw.
   * After 'timeout', 'crashed' and 'closed' the app has closed the page. */
  failure: z.enum(["timeout", "crashed", "closed", "too-large", "failed"]).optional(),
  message: string.optional()
}));
var hiddenPageClosed = named("HiddenPageClosed", z.object({}));
var pageResource = named("PageResource", z.object({
  status: int,
  headers: z.record(string, string),
  /** The body: a file the app reads in pieces, or, for a small one that exists only in the service's memory, base64. */
  path: string.optional(),
  body: string.optional()
}));
var previewPage = named("PreviewPage", z.object({
  /** The render URL on the host name the page is answered under. */
  url: string,
  /** The origins the page may also reach over the network, as the book's template declares them (ADR 0006). */
  network: z.array(string)
}));
var previewReleased = named("PreviewReleased", z.object({}));
var onBook = (params, result2) => ({ params: z.strictObject(params), result: result2, book: true });
var withoutBook = (params, result2) => ({ params: z.strictObject(params), result: result2, book: false });
var sheet = int;
var spreadEdit = { sheet, spread: string, revision: string.optional() };
var pageEdit = { sheet, page: page.optional(), revision: string.optional() };
var selectedBox = { spread: string, box: string, attached: z.array(string) };
var sheetOnly = { sheet };
var serviceOperations = {
  /** `hiddenPages`: the app has an engine that runs them, so the service asks for its pages there. */
  hello: withoutBook({ protocolVersion: int, hiddenPages: boolean.optional() }, hello),
  openBook: withoutBook({}, openedBook),
  /** Mounts the sheet in the embedded editor. */
  openSheet: onBook(sheetOnly, openedSheet),
  /** Saves and unmounts the live sheet. */
  finishSheet: onBook(sheetOnly, finishedSheet),
  reloadBook: onBook({}, reloadedBook),
  getSidebar: onBook(sheetOnly, bookEdit),
  moveSpread: onBook({ ...spreadEdit, target: int }, bookEdit),
  swapSpreadPages: onBook(spreadEdit, bookEdit),
  undo: onBook(spreadEdit, bookEdit),
  redo: onBook(spreadEdit, bookEdit),
  addSpread: onBook(spreadEdit, bookEdit),
  duplicateSpread: onBook(spreadEdit, bookEdit),
  deleteSpread: onBook(spreadEdit, bookEdit),
  moveSpreadToStart: onBook(spreadEdit, bookEdit),
  moveSpreadToEnd: onBook(spreadEdit, bookEdit),
  changeFormat: onBook({ ...spreadEdit, format: string }, bookEdit),
  getLayouts: onBook({ sheet, page: page.optional() }, sheetLayouts),
  switchLayout: onBook({ ...pageEdit, definition: string }, bookEdit),
  getInspector: onBook({
    sheet,
    page: page.optional(),
    spread: string.optional(),
    box: string.optional(),
    attached: z.array(string).optional()
  }, sheetInspector),
  setParameter: onBook({ ...pageEdit, key: string, value: parameterValue, scope: z.enum(["spread", "document"]).optional() }, bookEdit),
  /** Sets a box parameter or attached field of the selected photo. */
  setSelectedParameter: onBook({ ...pageEdit, ...selectedBox, path: string, value: parameterValue }, bookEdit),
  replacePhoto: onBook({ ...pageEdit, ...selectedBox, photo: string }, bookEdit),
  getAssets: onBook({}, bookAssets),
  getBookInfo: onBook({}, bookInfoResult),
  importFiles: onBook({
    sheet,
    paths: z.array(string),
    mode: z.enum(["copy", "link"]).optional(),
    kind: z.enum(["photo", "markdown", "file"]).optional(),
    accept: z.array(string).optional()
  }, bookEdit),
  importPhotos: onBook({ sheet, locators: z.array(photoLocator) }, bookEdit),
  retrySources: onBook(sheetOnly, bookEdit),
  locateSource: onBook({ sheet, key: string, path: string }, bookEdit),
  locateSourcesInFolder: onBook({ sheet, folder: string }, bookEdit),
  removeSources: onBook({ sheet, keys: z.array(string) }, bookEdit),
  renameSource: onBook({ sheet, key: string, name: string }, bookEdit),
  createText: onBook({ sheet, name: string }, bookEdit),
  getLightroomConnection: onBook({}, lightroomStatus),
  getLightroomSelection: onBook({}, selectedInLightroom),
  showInLightroom: onBook({ keys: z.array(string) }, notice),
  launchLightroom: onBook({}, notice),
  /** Renders a print PDF. It stays in flight while the book renders, sends `exportProgress` meanwhile and can be
   * cancelled. */
  exportBook: onBook({ surface: z.enum(["content", "cover"]).optional() }, exportResult),
  commitExport: onBook({ token: string, path: string }, savedExport),
  discardExport: onBook({ token: string }, discardedExport),
  /** Starts the authoring check; its report arrives as `checkFinished`. */
  checkBook: onBook({}, checkStarted),
  /** The app is about to load a sheet preview or a batch of layout previews in the hidden page `page` (a name of its
   * own): `url` is a render URL the service handed out. From now on `pageResource` answers that page for that render
   * and no other, until the next one for the page or `releasePreview`. Not in turn: a command that is under way does
   * not hold previews up. */
  preparePreview: onBook({ page: string, url: string }, previewPage),
  /** The app has closed a preview's page. */
  releasePreview: withoutBook({ page: string }, previewReleased),
  /** A hidden page asks for something. The service answers from the set it keeps for that page and refuses every
   * other URL with an error. It names the page, not the book: a page is read while `openBook` is still in flight.
   * With `upload` the page sends a picture for the picture cache: a file the app wrote in the service's folder (the
   * `printFolder` of `hello`), which the app removes once answered; `type` is its content type. */
  pageResource: withoutBook({ page: string, url: string, upload: string.optional(), type: string.optional() }, pageResource)
};
var hiddenPageJob = {
  page: string,
  script: string,
  timeoutMs: int,
  /** The most UTF-16 code units the value may have. */
  maxLength: int
};
var appOperations = {
  /** For tests of the direction only: nothing in the product sends it. The app answers with the same message. */
  ping: withoutBook({ message: string }, pong),
  /** Loads `url` in a new hidden page, which keeps it for later jobs under the ID `page`, and runs a first one.
   * The page reaches nothing but what `pageResource` answers for it. */
  openHiddenPage: withoutBook({
    ...hiddenPageJob,
    url: string,
    /** The origins the page may also reach over the network, as the book's template declares them (ADR 0006), such as
     * `https://tiles.example` or `https://*.maps.example`. Without any, it reaches none. */
    network: z.array(string).optional(),
    /** The page will be printed. Only then does the engine print anything of it. */
    print: boolean.optional(),
    /** The most `pageResource` requests the page may make; a book's render needs one per picture. */
    maxRequests: int.optional()
  }, hiddenPageReply),
  /** Prints a page opened with `print` to a new PDF file at `path`, directly inside the `printFolder` of the `hello`
   * reply; any other path is refused. Margins, header and footer, outline and tags are all off. */
  printHiddenPage: withoutBook({
    page: string,
    path: string,
    timeoutMs: int,
    paperWidthInches: number,
    paperHeightInches: number,
    scale: number,
    preferCSSPageSize: boolean,
    printBackground: boolean
  }, hiddenPageReply),
  evaluateHiddenPage: withoutBook(hiddenPageJob, hiddenPageReply),
  /** Also for a page whose `openHiddenPage` has not been answered, or has not arrived: it is not kept. */
  closeHiddenPage: withoutBook({ page: string }, hiddenPageClosed)
};
var bookChanged = named("BookChanged", z.object({
  building: boolean.optional(),
  /** Only texts, photos or files of the book changed. */
  quiet: boolean.optional(),
  error: string.optional(),
  revision: string.optional(),
  previews: z.array(string).optional(),
  sidebar: sidebarState.optional(),
  history: history.optional(),
  assets: assetState.optional(),
  info: bookInfo.optional()
}));
var serviceEvents = {
  bookChanged,
  exportProgress,
  checkFinished: checkReport
};
var requestID = z.int().min(1);
var errorInfo = named("ServiceError", z.object({ message: string }));
var requestLine = named("RequestLine", z.strictObject({
  kind: z.literal("request"),
  id: requestID,
  op: string,
  book: string.optional(),
  params: z.unknown()
}));
var responseLine = named("ResponseLine", z.strictObject({
  kind: z.literal("response"),
  id: requestID,
  result: z.unknown().optional(),
  error: errorInfo.optional()
}));
var eventLine = named("EventLine", z.strictObject({
  kind: z.literal("event"),
  event: string,
  book: string.optional(),
  data: z.unknown()
}));
var cancelLine = named("CancelLine", z.strictObject({ kind: z.literal("cancel"), id: requestID }));
var envelope = z.discriminatedUnion("kind", [requestLine, responseLine, eventLine, cancelLine]);

// mac/service/app-frames.ts
init_render_budget();
init_pages();
import { createHash as createHash12, randomUUID as randomUUID10 } from "node:crypto";
import { lstat as lstat8, mkdir as mkdir10, mkdtemp as mkdtemp6, readdir as readdir9, readFile as readFile9, realpath as realpath13, rm as rm13, writeFile as writeFile7 } from "node:fs/promises";
import { tmpdir as tmpdir2 } from "node:os";
import { basename as basename4, dirname as dirname10, join as join20 } from "node:path";

// mac/service/template-reader.ts
import { randomUUID as randomUUID9 } from "node:crypto";
import { stat as stat10 } from "node:fs/promises";
import { extname as extname10, join as join19 } from "node:path";
import { z as z16 } from "zod";

// src/project.ts
import { z as z3 } from "zod";

// src/source-locations.ts
import { z as z2 } from "zod";

// src/source-locator.ts
var readableFileName = (path) => (path.split("/").pop() ?? path).replace(/^(?:ph|tx|fl)-[a-f0-9-]{12}-/, "");
var fileNameOf = (path) => path.split(/[\\/]/).filter(Boolean).at(-1) ?? "";
var unlocatedRoot = "/imageflow-unlocated/";
var unlocatedPath = (name3) => unlocatedRoot + (fileNameOf(name3).replace(/[\x00-\x1f]/g, "-") || "original");
var isUnlocatedPath = (path) => path.startsWith(unlocatedRoot);
var packageLocator = {
  provider: "package",
  reach: "book",
  // `linked: false` is a package entry too, so the key goes with the entry when its provider changes.
  fields: ["path", "linked"],
  read: (entry) => typeof entry.path === "string" && entry.linked !== true ? { provider: "package", path: entry.path } : void 0,
  write: ({ path }) => ({ path }),
  portable: ({ path }) => ({ path }),
  shared: (locator) => locator,
  adopt: (shared) => shared,
  key: ({ path }) => path,
  name: ({ path }) => readableFileName(path)
};
var linkedLocator = {
  provider: "linked",
  reach: "mac",
  fields: ["path", "linked"],
  read: (entry) => typeof entry.path === "string" && entry.linked === true ? { provider: "linked", path: entry.path } : void 0,
  write: ({ path }) => ({ path, linked: true }),
  // Only that it is linked: the path is this Mac's.
  portable: () => ({ linked: true }),
  shared: (locator) => ({ ...locator, path: fileNameOf(locator.path) }),
  adopt: (shared, here) => here ?? { ...shared, path: unlocatedPath(shared.path) },
  key: ({ path }) => path,
  name: ({ path }) => readableFileName(path)
};
var lightroomIdentifier = /^[A-Za-z0-9][A-Za-z0-9-]{7,63}$/;
var isLightroomIdentifier = (value) => typeof value === "string" && lightroomIdentifier.test(value);
var lightroomName = (value) => typeof value === "string" && value && value.length <= 255 && !/[\x00-\x1f/\\]/.test(value) ? value : void 0;
var lightroomLocator = {
  provider: "lightroom",
  // The catalog is on this Mac: another Mac prints the photo only where it has the catalog too (ADR 0011).
  reach: "mac",
  fields: ["lightroom"],
  read: (entry) => {
    const value = entry.lightroom;
    if (!value || typeof value !== "object" || !isLightroomIdentifier(value.catalog) || !isLightroomIdentifier(value.uuid)) return void 0;
    const name3 = lightroomName(value.name);
    return { provider: "lightroom", catalog: value.catalog, uuid: value.uuid, ...name3 ? { name: name3 } : {} };
  },
  write: ({ catalog, uuid: uuid2, name: name3 }) => ({ lightroom: { catalog, uuid: uuid2, ...name3 ? { name: name3 } : {} } }),
  // The catalog identity and the UUID are the same on every Mac; the name is only a hint and may differ.
  portable: ({ catalog, uuid: uuid2 }) => ({ lightroom: { catalog, uuid: uuid2 } }),
  shared: (locator) => locator,
  // Nothing in it is this Mac's, so a pull takes it as it is.
  adopt: (shared) => shared,
  // UUIDs are upper-case hex in Lightroom; one written in another case is the same photo.
  key: ({ catalog, uuid: uuid2 }) => catalog.toLowerCase() + ":" + uuid2.toLowerCase(),
  name: ({ name: name3 }) => name3
};
var photosIdentifier = /^[A-Za-z0-9][A-Za-z0-9:/+=_.-]{7,199}$/;
var isPhotosIdentifier = (value) => typeof value === "string" && photosIdentifier.test(value);
var photosLocator = {
  provider: "photos",
  // The library is on this Mac: another Mac prints the photo only where its own Photos library has it too.
  reach: "mac",
  fields: ["photos"],
  read: (entry) => {
    const value = entry.photos;
    if (!value || typeof value !== "object" || !isPhotosIdentifier(value.cloud)) return void 0;
    const name3 = lightroomName(value.name);
    return { provider: "photos", cloud: value.cloud, ...isPhotosIdentifier(value.local) ? { local: value.local } : {}, ...name3 ? { name: name3 } : {} };
  },
  write: ({ cloud, local, name: name3 }) => ({ photos: { cloud, ...local ? { local } : {}, ...name3 ? { name: name3 } : {} } }),
  portable: ({ cloud }) => ({ photos: { cloud } }),
  // The local identifier is this Mac's.
  shared: ({ local: _local, ...shared }) => shared,
  // This Mac's local identifier, where it has one for the same photo.
  adopt: (shared, here) => here?.cloud === shared.cloud && here.local ? { ...shared, local: here.local } : shared,
  key: ({ cloud }) => cloud,
  name: ({ name: name3 }) => name3
};
var isFileLocator = (locator) => locator.provider === "package" || locator.provider === "linked";
var locatorKinds = [packageLocator, linkedLocator, lightroomLocator, photosLocator];
var kindOf = (locator) => {
  const kind = locatorKinds.find(({ provider }) => provider === locator.provider);
  if (!kind) throw new Error("This photo names no source this version of ImageFlow can read.");
  return kind;
};
var locatorKindOf = (locator) => kindOf(locator);
function readLocator(entry) {
  for (const kind of locatorKinds) {
    const locator = kind.read(entry);
    if (locator) return locator;
  }
}
function locatorOf(entry) {
  const locator = readLocator(entry);
  if (!locator) throw new Error("This photo names no source this version of ImageFlow can read.");
  return locator;
}
var fileLocatorOf = (entry) => {
  const locator = readLocator(entry);
  return locator && isFileLocator(locator) ? locator : void 0;
};
var namesFile = (entry) => typeof entry.path === "string";
var locatorName = (id2, locator) => kindOf(locator).name(locator) || id2;
var without = (entry, keys) => Object.fromEntries(Object.entries(entry).filter(([key]) => !keys.includes(key)));
function rewritten(entry, fields) {
  const locator = readLocator(entry);
  if (!locator) return entry;
  const kind = kindOf(locator);
  return { ...without(entry, Object.keys(kind.write(locator))), ...fields(kind, locator) };
}
var portableEntry = (entry) => rewritten(entry, (kind, locator) => kind.portable(locator));
var adoptedEntry = (shared, here) => rewritten(shared, (kind, locator) => {
  if (kind.reach !== "mac") return kind.write(locator);
  const mine = here && readLocator(here);
  return kind.write(kind.adopt(locator, mine?.provider === locator.provider ? mine : void 0));
});
function relocatedEntry(entry, locator) {
  const own6 = readLocator(entry);
  return { ...without(entry, own6 ? kindOf(own6).fields : []), ...kindOf(locator).write(locator) };
}

// src/source-locations.ts
var looseObject = (shape) => z2.looseObject(shape);
var importModeSchema = z2.enum(["copy", "link"]);
var sourceReferenceSchema = z2.union([z2.string(), looseObject({ path: z2.string(), linked: z2.literal(true) })]);
var textReferenceSchema = z2.union([
  z2.string(),
  looseObject({ path: z2.string(), linked: z2.literal(true), dialect: z2.string().min(1).max(64).optional() }),
  looseObject({ path: z2.string(), dialect: z2.string().min(1).max(64) })
]);
var textDialectId = (reference2) => {
  const dialect = reference2 && typeof reference2 === "object" ? reference2.dialect : void 0;
  return typeof dialect === "string" && dialect ? dialect : void 0;
};
function withTextDialect(reference2, dialect) {
  if (typeof reference2 === "string") return dialect ? { path: reference2, dialect } : reference2;
  const { dialect: _, ...rest } = reference2;
  if (dialect) return { ...rest, dialect };
  return !sourceLinked(rest) && Object.keys(rest).length === 1 ? rest.path : rest;
}
function relocatedReference(previous, path, linked) {
  const { path: _path, linked: _linked, ...kept } = previous && typeof previous === "object" ? previous : {};
  return linked ? { ...kept, path, linked: true } : Object.keys(kept).length ? { ...kept, path } : path;
}
var sourcePath = (source) => typeof source === "string" ? source : source.path;
var sourceFileName = (source) => readableFileName(sourcePath(source));
var sourceLinked = (source) => typeof source !== "string" && "linked" in source && source.linked === true;
var sourceFile = (source) => source.kind !== "photo" ? { path: source.path, linked: source.linked } : isFileLocator(source.locator) ? { path: source.locator.path, linked: source.locator.provider === "linked" } : void 0;
var fileSourceOf = (source) => {
  const file = sourceFile(source);
  return file && { key: source.key, kind: source.kind, id: source.id, ...file };
};
var storedFileName = (name3) => name3.normalize("NFC").replace(/[^\p{L}\p{M}\p{N} ._-]/gu, "-");
var sourceFolder = (kind) => kind === "photo" ? "photos" : kind === "markdown" ? "texts" : "files";
function photoTitle(files, id2) {
  const entry = files.photoIndex[id2];
  return entry && (Object.hasOwn(entry, "title") ? entry.title : files.photoProvided?.[id2]?.title);
}
function photoSourceName(files, id2) {
  const entry = files.photoIndex[id2];
  const locator = entry && readLocator(entry);
  return locator ? locatorName(id2, locator) : id2;
}
var photoName = (files, id2) => photoTitle(files, id2) || photoSourceName(files, id2);
function sourceEntries(files) {
  return [
    // A photo's source is read through its locator (ADR 0011), and named by it.
    ...Object.entries(files.photoIndex).map(([id2, entry]) => {
      const locator = locatorOf(entry);
      return { key: `photo:${id2}`, kind: "photo", id: id2, locator, name: locatorName(id2, locator) };
    }),
    ...Object.entries(files.project.texts).map(([id2, ref]) => ({ key: `markdown:${id2}`, kind: "markdown", id: id2, path: sourcePath(ref), linked: sourceLinked(ref), name: sourceFileName(ref) })),
    ...Object.entries(files.project.files).map(([id2, ref]) => ({ key: `file:${id2}`, kind: "file", id: id2, path: sourcePath(ref), linked: sourceLinked(ref), name: sourceFileName(ref) }))
  ];
}

// src/photo-metadata.ts
var captureFields = ["captured", "location", "camera"];
var sizes = { 1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8 };
function readIfd(view, little, tiff, offset) {
  const entries = /* @__PURE__ */ new Map();
  const start = tiff + offset;
  if (offset <= 0 || start + 2 > view.byteLength) return entries;
  const count = view.getUint16(start, little);
  if (count > 1e3 || start + 2 + count * 12 > view.byteLength) return entries;
  for (let i = 0; i < count; i++) {
    const at = start + 2 + i * 12;
    const tag = view.getUint16(at, little);
    const type = view.getUint16(at + 2, little);
    const items = view.getUint32(at + 4, little);
    const size = sizes[type];
    if (!size || items > 65536) continue;
    const bytes = size * items;
    const value = bytes <= 4 ? at + 8 : tiff + view.getUint32(at + 8, little);
    if (value + bytes > view.byteLength) continue;
    entries.set(tag, { type, count: items, at: value });
  }
  return entries;
}
var ascii = (view, entry) => {
  if (!entry || entry.type !== 2 && entry.type !== 7) return void 0;
  let text3 = "";
  for (let i = 0; i < entry.count; i++) {
    const code2 = view.getUint8(entry.at + i);
    if (code2 === 0) break;
    text3 += String.fromCharCode(code2);
  }
  return text3;
};
var rationals = (view, little, entry) => {
  if (!entry || entry.type !== 5) return void 0;
  return Array.from({ length: entry.count }, (_, i) => {
    const denominator = view.getUint32(entry.at + i * 8 + 4, little);
    return denominator ? view.getUint32(entry.at + i * 8, little) / denominator : NaN;
  });
};
var pointer = (view, little, entry) => entry && (entry.type === 4 || entry.type === 13) && entry.count === 1 ? view.getUint32(entry.at, little) : 0;
var pad = (value) => String(value).padStart(2, "0");
function exifDateTime(text3) {
  const match = text3?.trim().match(/^(\d{4})[:-](\d{2})[:-](\d{2})[ T](\d{2}):(\d{2}):(\d{2})$/);
  if (!match) return void 0;
  const [year, month, day, hour, minute, second] = match.slice(1).map(Number);
  const days = new Date(Date.UTC(year, month, 0)).getUTCDate();
  if (year < 1800 || month < 1 || month > 12 || day < 1 || day > days || hour > 23 || minute > 59 || second > 59) return void 0;
  return year + "-" + pad(month) + "-" + pad(day) + "T" + pad(hour) + ":" + pad(minute) + ":" + pad(second);
}
function exifOffset(text3) {
  const match = text3?.trim().match(/^([+-])(\d{2}):(\d{2})$/);
  if (!match) return null;
  const minutes = Number(match[2]) * 60 + Number(match[3]);
  if (Number(match[3]) > 59 || (match[1] === "+" ? minutes > 14 * 60 : minutes > 12 * 60)) return null;
  return match[1] === "-" && minutes === 0 ? "+00:00" : match[0];
}
function coordinate(values2, reference2, positive2, negative, limit) {
  const ref = reference2?.trim().toUpperCase();
  if (!values2 || values2.length !== 3 || ref !== positive2 && ref !== negative) return void 0;
  const [degrees, minutes, seconds] = values2;
  if (![degrees, minutes, seconds].every(Number.isFinite) || minutes >= 60 || seconds >= 60) return void 0;
  const value = (degrees + minutes / 60 + seconds / 3600) * (ref === negative ? -1 : 1);
  return Math.abs(value) <= limit ? Math.round(value * 1e7) / 1e7 : void 0;
}
var label = (text3) => {
  const trimmed = text3?.replace(/[\u0000-\u001f\u007f]/g, "").trim();
  return trimmed ? trimmed.slice(0, 100) : void 0;
};
function captureMetadata(exif) {
  if (!exif || exif.byteLength < 8) return {};
  try {
    const start = exif[0] === 69 && exif[1] === 120 && exif[2] === 105 && exif[3] === 102 ? 6 : 0;
    const view = new DataView(exif.buffer, exif.byteOffset, exif.byteLength);
    const order2 = view.getUint16(start);
    if (order2 !== 18761 && order2 !== 19789) return {};
    const little = order2 === 18761;
    if (view.getUint16(start + 2, little) !== 42) return {};
    const ifd0 = readIfd(view, little, start, view.getUint32(start + 4, little));
    const exifIfd = readIfd(view, little, start, pointer(view, little, ifd0.get(34665)));
    const gps = readIfd(view, little, start, pointer(view, little, ifd0.get(34853)));
    const result2 = {};
    const original = exifDateTime(ascii(view, exifIfd.get(36867)));
    const digitized = original ? void 0 : exifDateTime(ascii(view, exifIfd.get(36868)));
    if (original) result2.captured = { dateTime: original, offset: exifOffset(ascii(view, exifIfd.get(36881))) };
    else if (digitized) result2.captured = { dateTime: digitized, offset: exifOffset(ascii(view, exifIfd.get(36882))) };
    if (ascii(view, gps.get(9))?.trim().toUpperCase() !== "V") {
      const latitude = coordinate(rationals(view, little, gps.get(2)), ascii(view, gps.get(1)), "N", "S", 90);
      const longitude = coordinate(rationals(view, little, gps.get(4)), ascii(view, gps.get(3)), "E", "W", 180);
      if (latitude !== void 0 && longitude !== void 0) result2.location = { latitude, longitude };
    }
    const make = label(ascii(view, ifd0.get(271)));
    const model = label(ascii(view, ifd0.get(272)));
    if (make || model) result2.camera = { ...make ? { make } : {}, ...model ? { model } : {} };
    return result2;
  } catch {
    return {};
  }
}

// src/project.ts
var identifier = z3.string().regex(/^[a-zA-Z0-9][a-zA-Z0-9_-]*$/, "Use letters, digits, underscores, or hyphens.").refine((id2) => !Object.hasOwn(Object.prototype, id2), "This identifier is reserved.");
var label2 = z3.string().trim().min(1);
var scalar = z3.union([z3.string(), z3.boolean(), z3.number()]);
var values = z3.record(identifier, z3.union([scalar, z3.array(z3.record(z3.string(), scalar))])).default({});
var unit = z3.number().min(0).max(1);
var object = (shape) => z3.looseObject(shape);
var reservedKeys = ["__proto__", "constructor", "prototype"];
function reservedKeyPath(value, path = []) {
  if (!value || typeof value !== "object") return void 0;
  for (const key of Object.keys(value)) {
    if (reservedKeys.includes(key)) return [...path, key];
    const found = reservedKeyPath(value[key], [...path, key]);
    if (found) return found;
  }
  return void 0;
}
var guarded = (schema) => z3.preprocess((input, ctx) => {
  const path = reservedKeyPath(input);
  if (path) ctx.issues.push({ code: "custom", input, path, message: "The key " + String(path.at(-1)) + " is reserved. Remove it." });
  return input;
}, schema);
var crop = object({ centerX: unit, centerY: unit, zoom: z3.number().min(1).max(20) });
var box = object({
  photo: identifier.optional(),
  text: identifier.optional(),
  crops: z3.record(identifier, crop).optional(),
  focus: object({ centerX: unit, centerY: unit }).optional(),
  rotation: z3.literal([90, 180, 270]).optional(),
  mirror: z3.literal(true).optional(),
  params: values
}).refine(
  ({ photo, text: text3, crops, focus, rotation, mirror }) => !(photo && text3) && (!(crops || focus || rotation || mirror) || !!photo),
  "A box holds one assignment, and only photos have a crop."
);
var bookFormatVersion = 7;
var newerBookMessage = (version) => "This book was saved by a newer version of ImageFlow (book format " + version + "; this version reads formats up to " + bookFormatVersion + "). Update ImageFlow to open it. The book was not changed.";
var pageStatesSupported = true;
var pageLayoutsShown = true;
var pagesUnsupportedMessage = "This book uses page layouts, which this version of ImageFlow does not support yet. Update ImageFlow to open it. The book was not changed.";
var photoSetsSupported = true;
var photoSetsUnsupportedMessage = "This book uses photo sets, which this version of ImageFlow does not support yet. Update ImageFlow to open it. The book was not changed.";
var gated = (spread) => !!spread && (!pageStatesSupported && (spread.pages !== void 0 || spread.displaced !== void 0) || !pageLayoutsShown && spread.split !== void 0);
var setsGated = (spread) => !photoSetsSupported && !!spread && [spread, ...pageSides.map((side) => spread.pages?.[side])].some((state) => !!state && !!state.sets && typeof state.sets === "object" && Object.keys(state.sets).length > 0);
function unsupportedBookMessage(value) {
  if (!value || typeof value !== "object") return void 0;
  const { schemaVersion: version, spreads } = value;
  if (typeof version === "number" && Number.isInteger(version) && version > bookFormatVersion) return newerBookMessage(version);
  if (Array.isArray(spreads) && spreads.some((spread) => gated(spread))) return pagesUnsupportedMessage;
  if (Array.isArray(spreads) && spreads.some((spread) => setsGated(spread))) return photoSetsUnsupportedMessage;
  return void 0;
}
var schemaVersion = z3.literal([1, 2, 3, 4, 5, 6, bookFormatVersion], {
  error: ({ input }) => typeof input === "number" && Number.isInteger(input) && input > bookFormatVersion ? newerBookMessage(input) : void 0
});
var layoutState = {
  definition: identifier,
  params: values,
  boxes: z3.record(identifier, box).default({}),
  elements: z3.record(identifier, object({ params: values })).default({})
};
var sets = z3.record(identifier, z3.array(identifier).min(1, "A photo set without items has no entry in sets.")).optional();
var setMembers = (state) => Object.values(state.sets ?? {}).flat();
var withSetRules = (schema) => schema.refine(
  (state) => setMembers(state).every((key) => !!(Object.hasOwn(state.boxes, key) && state.boxes[key].photo)),
  { message: "Every item of a photo set needs a box state with a photo.", path: ["sets"] }
).refine(
  (state) => new Set(setMembers(state)).size === setMembers(state).length,
  { message: "A box key is an item of one photo set at most once.", path: ["sets"] }
);
var pageState = withSetRules(object({ ...layoutState, definition: identifier.optional(), sets }));
var pageSides = ["left", "right"];
var spreadSchema = withSetRules(object({
  id: identifier,
  ...layoutState,
  sets,
  // Each page's own state, once the spread was shown as page layouts (ADR 0009). A page keeps it, and its layout,
  // while the spread shows a spread layout, so showing pages again restores them.
  pages: object({ left: pageState.optional(), right: pageState.optional() }).optional(),
  // The spread shows its pages' layouts rather than `definition`.
  split: z3.literal(true).optional(),
  // Content a layout change replaced (ADR 0009 §3), with the state it came from. Unlike content a layout has no box
  // for, it never shows again by itself: only *Place in…* returns it, and *Discard* removes it.
  displaced: z3.array(object({
    from: z3.enum(["spread", ...pageSides]),
    box: identifier,
    state: box.refine(({ photo, text: text3 }) => !!(photo || text3), "Only content is set aside: a photo or a text.")
  })).optional()
})).refine(({ pages, split }) => !split || !!(pages?.left || pages?.right), { message: "A spread shown as pages needs the state of at least one page.", path: ["split"] });
function bookFormatOf(project, photoIndex) {
  const turned = (state) => Object.values(state?.boxes ?? {}).some((box3) => !!box3 && (box3.rotation !== void 0 || box3.mirror !== void 0));
  const hasSets = (state) => Object.keys(state?.sets ?? {}).length > 0;
  if (project.spreads.some((spread) => hasSets(spread) || Object.values(spread.pages ?? {}).some(hasSets))) return 7;
  if (Object.values(project.texts ?? {}).some((reference2) => textDialectId(reference2) !== void 0)) return 6;
  if (turned(project.cover) || project.spreads.some((spread) => turned(spread) || Object.values(spread.pages ?? {}).some(turned) || Array.isArray(spread.displaced) && spread.displaced.some((item) => item?.state?.rotation !== void 0 || item?.state?.mirror !== void 0))) return 5;
  if (photoIndex && Object.values(photoIndex).some((entry) => !namesFile(entry))) return 4;
  if (project.cover !== void 0) return 3;
  return project.spreads.some(({ pages, split, displaced }) => pages !== void 0 || split !== void 0 || displaced !== void 0) ? 2 : 1;
}
var withBookFormat = (project, photoIndex) => {
  const schemaVersion2 = bookFormatOf(project, photoIndex);
  return project.schemaVersion === schemaVersion2 ? project : { ...project, schemaVersion: schemaVersion2 };
};
var coverState = object(layoutState);
var projectSchema = guarded(object({
  schemaVersion,
  title: label2,
  // The book's logical lineage across copies of one book (ADR 0010). Never an instance or security key (that is
  // `sourceBookKey`): a Finder copy shares it. New Book, Duplicate and Save a Copy start a new one.
  bookId: z3.uuid().optional(),
  importMode: importModeSchema.optional(),
  // `hash` is the template source's hash when the book was created from the template library; it tells a later
  // template update whether the book's copy was edited since.
  template: object({ id: identifier, version: label2, hash: z3.string().regex(/^[a-f0-9]{64}$/).optional() }),
  // The template format chosen in template controls; templates with one format ignore it.
  format: identifier.optional(),
  params: values,
  texts: z3.record(identifier, textReferenceSchema).default({}),
  // File parameter sources (such as GPX tracks), by ID: owned relative paths or explicit external links.
  files: z3.record(identifier, sourceReferenceSchema).default({}),
  cover: coverState.optional(),
  // Each spread keeps one state for all its layouts: `definition` picks which boxes and elements are shown.
  spreads: z3.array(spreadSchema.refine((spread) => !gated(spread), pagesUnsupportedMessage).refine((spread) => !setsGated(spread), photoSetsUnsupportedMessage)).refine((spreads) => new Set(spreads.map((spread) => spread.id)).size === spreads.length, "Spread IDs must be unique.")
  // Every parsed book carries the format that holds it, so saving it writes that format.
}).transform((project) => ({ ...project, schemaVersion: bookFormatOf(project) })));
var photoIndexSchema = guarded(z3.record(identifier, object({
  // A file, relative to the book or, `linked`, absolute. An entry without one names a photo that is not a file (book
  // format 4, ADR 0011) in the fields of its provider's locator, which this schema keeps as unknown keys.
  path: z3.string().optional(),
  linked: z3.boolean().optional(),
  caption: z3.string().optional(),
  title: z3.string().optional(),
  credit: z3.string().optional(),
  altText: z3.string().optional(),
  // Capture time, location and camera are read from the photo file and cannot be written here.
  ...Object.fromEntries(captureFields.map((field) => [field, z3.custom(
    () => false,
    { message: field + " is read from the photo file and is read-only. Remove it from photos.json." }
  ).optional()]))
}).refine((entry) => !!readLocator(entry), { message: "This photo has no path and names no source this version of ImageFlow can read. If a newer version of ImageFlow saved it, update ImageFlow to open it.", path: ["path"] })));
var coverInstance = ".cover";
function sheetIn(project, id2) {
  if (id2 === coverInstance) return project.cover;
  return project.spreads.find((spread) => spread.id === id2);
}
var sheetIdentifier = z3.union([z3.literal(coverInstance), identifier]);
var coverSheet = (cover) => cover && { ...cover, id: coverInstance };
var emptyCoverSheet = { id: coverInstance, definition: "", params: {}, boxes: {}, elements: {} };
var scopeState = (spread, page2) => page2 ? spread.pages?.[page2] : spread;
var boxBase = (box3) => {
  const { photo: _photo, text: _text, crops: _crops, focus: _focus, rotation: _rotation, mirror: _mirror, params, ...rest } = box3 ?? {};
  return { ...rest, params: params ?? {} };
};
function storedStates(spread) {
  return [
    { location: "spread", state: spread },
    ...pageSides.flatMap((side) => spread.pages?.[side] ? [{ location: side, state: spread.pages[side] }] : [])
  ];
}
function storedBoxes(spread) {
  return [
    ...storedStates(spread).flatMap(({ location, state }) => Object.entries(state.boxes).map(([box3, item]) => ({ location, box: box3, state: item }))),
    ...(spread.displaced ?? []).map(({ from, box: box3, state }, displaced) => ({ location: from, box: box3, state, displaced }))
  ];
}
function parseDocument(schema, input, label4) {
  const result2 = schema.safeParse(input);
  if (result2.success) return result2.data;
  const issue = result2.error.issues[0];
  const path = issue.path.length ? " \u2192 " + issue.path.join(" \u2192 ") : "";
  throw new Error(label4 + path + ": " + issue.message);
}
function scopeSpread(spread, page2) {
  if (!spread) return void 0;
  if (!page2) return spread;
  const state = spread.pages?.[page2];
  return state && { ...state, id: spread.id, definition: state.definition ?? "" };
}

// desktop/project.ts
import { constants as constants8 } from "node:fs";
import { createHash as createHash11, randomUUID as randomUUID8 } from "node:crypto";
import { access as access3, copyFile as copyFile4, mkdir as mkdir9, readFile as readFile8, readdir as readdir8, realpath as realpath12, rmdir as rmdir2, stat as stat9, utimes } from "node:fs/promises";
import * as ReactExports from "react";

// desktop/dependencies.ts
import { createHash } from "node:crypto";
import { cp, mkdir, readdir, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import { basename, dirname, extname, isAbsolute, join, relative, resolve, sep } from "node:path";

// desktop/esbuild-idle.ts
var defaultIdleMs = 3e4;
var maxTimerMs = 2147483647;
var loaded;
var active = 0;
var contexts = 0;
var serviceUsed = false;
var timer;
var stopping;
function esbuildIdleMs() {
  const raw = process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
  if (raw === void 0) return defaultIdleMs;
  const trimmed = raw.trim();
  if (trimmed === "") return defaultIdleMs;
  if (trimmed.toLowerCase() === "off") return Number.POSITIVE_INFINITY;
  const parsed = Number(trimmed);
  if (parsed === Number.POSITIVE_INFINITY) return Number.POSITIVE_INFINITY;
  return Number.isFinite(parsed) && parsed >= 0 ? Math.min(parsed, maxTimerMs) : defaultIdleMs;
}
function cancelIdleStop() {
  if (timer !== void 0) {
    clearTimeout(timer);
    timer = void 0;
  }
}
function scheduleIdleStop() {
  if (timer !== void 0 || active > 0 || contexts > 0 || !serviceUsed || !loaded) return;
  const delay = esbuildIdleMs();
  if (!Number.isFinite(delay)) return;
  timer = setTimeout(stopWhenIdle, delay);
  timer.unref?.();
}
function stopWhenIdle() {
  timer = void 0;
  if (active > 0 || contexts > 0 || !serviceUsed || !loaded) return;
  serviceUsed = false;
  let stopped;
  try {
    stopped = Promise.resolve(loaded.stop());
  } catch {
    stopped = Promise.resolve();
  }
  const pending2 = stopped.catch(() => {
  });
  stopping = pending2;
  void pending2.finally(() => {
    if (stopping === pending2) stopping = void 0;
    scheduleIdleStop();
  });
}
async function track(call) {
  cancelIdleStop();
  active++;
  try {
    if (stopping) await stopping;
    const esbuild = loaded ??= await import("esbuild");
    serviceUsed = true;
    return await call(esbuild);
  } finally {
    active--;
    if (active === 0) scheduleIdleStop();
  }
}
function esbuildBuild(options2) {
  return track((esbuild) => esbuild.build(options2));
}

// desktop/dependencies.ts
import { z as z4 } from "zod";
var vendorFolder = "vendor";
var manifestSchema = z4.object({
  version: z4.literal(1),
  // SHA-256 of template/package-lock.json when the bundle was built, or '' without one.
  lockfile: z4.string(),
  packages: z4.record(z4.string(), z4.string()),
  modules: z4.record(z4.string(), z4.object({ js: z4.string().optional(), css: z4.string().optional(), exports: z4.array(z4.string()) })),
  // Imports without declarations: the type check sees them as `any` and warns.
  untyped: z4.array(z4.string()),
  // The declaration entry of each typed import (subpaths included), relative to vendor/, as resolved when rebuilding.
  types: z4.record(z4.string(), z4.string()).optional(),
  licenses: z4.record(z4.string(), z4.string()),
  // Each package's declared licence (its package.json `license`), shown before a template is imported.
  licenseNames: z4.record(z4.string(), z4.string()).optional()
});
var isBareImport = (path) => !path.startsWith("./") && !path.startsWith("../") && !path.startsWith("/") && !/^[a-z]+:/i.test(path);
async function readDependencyManifest(root3) {
  const source = await readFile(join(root3, vendorFolder, "manifest.json"), "utf8").catch((error) => {
    if (error.code === "ENOENT") return void 0;
    throw error;
  });
  if (source === void 0) return void 0;
  const parsed = manifestSchema.safeParse(JSON.parse(source));
  if (!parsed.success) throw new Error("template/vendor/manifest.json is invalid. Rebuild the template dependencies.");
  return parsed.data;
}
async function lockfileHash(root3) {
  const lock = await readFile(join(root3, "package-lock.json")).catch(() => void 0);
  return lock ? createHash("sha256").update(lock).digest("hex") : "";
}
var rebuildHint = "Rebuild the dependencies with the rebuild_dependencies agent tool or Book \u2192 Template \u2192 Rebuild Template Dependencies.";
async function dependencyWarning(root3, manifest2) {
  const hasPackage = await stat(join(root3, "package.json")).then(() => true, () => false);
  const leftover = await stat(join(root3, "node_modules")).then((info) => info.isDirectory(), () => false) ? "template/node_modules is not used: the book renders the saved bundle in template/vendor/, and ImageFlow installs packages outside the book when it rebuilds them. Delete the folder to make the book smaller." : void 0;
  const joined = (...parts) => parts.filter(Boolean).join(" ") || void 0;
  if (!hasPackage) return leftover;
  if (!manifest2) return joined("The template has a package.json but no saved dependency bundle. " + rebuildHint, leftover);
  const lock = await lockfileHash(root3);
  if (lock && lock !== manifest2.lockfile) {
    return joined("template/package-lock.json changed since the dependency bundle was saved; the book still uses the saved bundle. " + rebuildHint, leftover);
  }
  return joined(manifest2.untyped.length ? "These template dependencies have no type declarations, so the type check treats them as any: " + manifest2.untyped.join(", ") + ". Add their @types packages to package.json and rebuild the dependencies." : void 0, leftover);
}
function vendoredModule(_root, manifest2, specifier) {
  const entry = manifest2?.modules[specifier];
  if (!entry) return void 0;
  const lines = [];
  const at = (path) => JSON.stringify("./" + vendorFolder + "/" + path);
  if (entry.css) lines.push("import " + at(entry.css) + ";");
  if (entry.js) {
    lines.push("export * from " + at(entry.js) + ";");
    if (entry.exports.includes("default")) lines.push("export { default } from " + at(entry.js) + ";");
  }
  return lines.join("\n") + "\n";
}
var missingDependency = (specifier) => "The template imports " + specifier + ", which is not in its saved dependency bundle (template/vendor/manifest.json). Add it to template/package.json, then " + rebuildHint.charAt(0).toLowerCase() + rebuildHint.slice(1);
var assetLoaders = Object.fromEntries([".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".woff", ".woff2", ".ttf", ".otf"].map((extension3) => [extension3, "dataurl"]));

// desktop/fonts.ts
import { brotliDecompressSync, inflateSync } from "node:zlib";
var woff2Tags = { cmap: 0, name: 5 };
function woff2Table(font, wanted) {
  if (font.toString("ascii", 4, 8) === "ttcf") return;
  let cursor = 48;
  let offset = 0;
  let table;
  function length() {
    let value = 0;
    for (let i = 0; i < 5; i++) {
      const byte = font.readUInt8(cursor++);
      value = value * 128 + (byte & 127);
      if (!(byte & 128)) return value;
    }
    throw new Error("Invalid WOFF2 table length.");
  }
  for (let i = 0; i < font.readUInt16BE(12); i++) {
    const flags2 = font.readUInt8(cursor++);
    const tag = flags2 & 63;
    const version = flags2 >> 6;
    const custom = tag === 63 ? font.toString("ascii", cursor, cursor += 4) : "";
    const original = length();
    const size = (tag === 10 || tag === 11 ? version !== 3 : version !== 0) ? length() : original;
    if (tag === woff2Tags[wanted] || custom === wanted) table = { offset, length: size };
    offset += size;
  }
  if (!table) return;
  const data = brotliDecompressSync(font.subarray(cursor, cursor + font.readUInt32BE(20)), { maxOutputLength: 32 << 20 });
  return data.subarray(table.offset, table.offset + table.length);
}
function fontTable(font, wanted) {
  const signature = font.toString("ascii", 0, 4);
  if (signature === "wOF2") return woff2Table(font, wanted);
  const woff = signature === "wOFF";
  const count = font.readUInt16BE(woff ? 12 : 4);
  for (let i = 0; i < count; i++) {
    const record = woff ? 44 + i * 20 : 12 + i * 16;
    if (font.toString("ascii", record, record + 4) !== wanted) continue;
    const offset = font.readUInt32BE(record + (woff ? 4 : 8));
    const length = font.readUInt32BE(record + (woff ? 8 : 12));
    const bytes = font.subarray(offset, offset + length);
    return woff && length < font.readUInt32BE(record + 12) ? inflateSync(bytes, { maxOutputLength: 32 << 20 }) : bytes;
  }
}
function fontCoverage(bytes) {
  const cmap = fontTable(Buffer.from(bytes), "cmap");
  if (!cmap) return;
  const records = Array.from({ length: cmap.readUInt16BE(2) }, (_, i) => ({
    platform: cmap.readUInt16BE(4 + i * 8),
    encoding: cmap.readUInt16BE(6 + i * 8),
    offset: cmap.readUInt32BE(8 + i * 8)
  }));
  const unicode = ({ platform, encoding }) => platform === 0 || platform === 3 && (encoding === 1 || encoding === 10);
  const subtables = records.filter(unicode).map((record) => ({ ...record, format: cmap.readUInt16BE(record.offset) })).filter(({ format }) => format === 12 || format === 4).sort((a, b) => (b.format === 12 ? 1 : 0) - (a.format === 12 ? 1 : 0));
  const table = subtables[0];
  if (!table) return;
  const ranges = [];
  const add = (first, last) => {
    const previous = ranges[ranges.length - 1];
    if (previous && first <= previous[1] + 1) previous[1] = Math.max(previous[1], last);
    else ranges.push([first, last]);
  };
  const at = table.offset;
  if (table.format === 12) {
    const groups = cmap.readUInt32BE(at + 12);
    for (let i = 0; i < groups; i++) {
      const group = at + 16 + i * 12;
      add(cmap.readUInt32BE(group), cmap.readUInt32BE(group + 4));
    }
  } else {
    const segments = cmap.readUInt16BE(at + 6) / 2;
    const ends = at + 14, starts = ends + segments * 2 + 2, deltas = starts + segments * 2, rangeOffsets = deltas + segments * 2;
    for (let i = 0; i < segments; i++) {
      const end = cmap.readUInt16BE(ends + i * 2), start = cmap.readUInt16BE(starts + i * 2);
      const delta = cmap.readInt16BE(deltas + i * 2), rangeOffset = cmap.readUInt16BE(rangeOffsets + i * 2);
      for (let code2 = start; code2 <= end && code2 !== 65535; code2++) {
        const glyph = rangeOffset === 0 ? code2 + delta & 65535 : cmap.readUInt16BE(rangeOffsets + i * 2 + rangeOffset + (code2 - start) * 2);
        if (glyph !== 0) add(code2, code2);
      }
    }
  }
  ranges.sort((a, b) => a[0] - b[0]);
  return ranges;
}
var coverages = /* @__PURE__ */ new WeakMap();
function bundledFontCoverage(files) {
  let found = coverages.get(files);
  if (found) return found;
  found = {};
  for (const [file, bytes] of files) {
    if (!/\.(woff2?|otf|ttf)$/i.test(file)) continue;
    try {
      const coverage = fontCoverage(bytes);
      if (coverage) found[file] = coverage;
    } catch {
    }
  }
  coverages.set(files, found);
  return found;
}
var nameTable = (font) => fontTable(font, "name");
function bundledFontNames(files) {
  const names2 = /* @__PURE__ */ new Set();
  for (const [file, bytes] of files) {
    if (!/\.(woff2?|otf|ttf)$/i.test(file)) continue;
    try {
      const table = nameTable(Buffer.from(bytes));
      if (!table) continue;
      const base = table.readUInt16BE(4);
      for (let i = 0; i < table.readUInt16BE(2); i++) {
        const entry = 6 + i * 12;
        if (table.readUInt16BE(entry + 6) !== 6) continue;
        const platform = table.readUInt16BE(entry);
        const size = table.readUInt16BE(entry + 8);
        const start = base + table.readUInt16BE(entry + 10);
        const name3 = table.subarray(start, start + size);
        const text3 = platform === 0 || platform === 3 ? Buffer.from(name3).swap16().toString("utf16le") : name3.toString("latin1");
        if (/^[!-~]+$/.test(text3)) names2.add(text3);
      }
    } catch {
    }
  }
  return [...names2];
}

// desktop/project.ts
import { basename as basename3, extname as extname9, isAbsolute as isAbsolute7, join as join18, relative as relative7, resolve as resolve4, sep as sep7 } from "node:path";

// src/photo-sets.ts
var own = (record, key) => Object.hasOwn(record, key) ? record[key] : void 0;
var isSet = (declared) => declared.type === "photoSet";
function itemDeclaration(set, id2, index) {
  const { type: _type, min: _min, max: _max, ...rest } = set;
  return { ...rest, ...set.label !== void 0 ? { label: set.label + " " + (index + 1) } : {}, type: "photo", set: id2, index };
}
function itemSet(state, key) {
  const sets2 = state?.sets;
  if (!sets2 || typeof sets2 !== "object") return void 0;
  return Object.keys(sets2).find((id2) => Array.isArray(sets2[id2]) && sets2[id2].includes(key));
}
function setItemKeys(definition, state, setId, { beyondMax = false } = {}) {
  const declared = own(definition.boxes, setId);
  if (!declared || !isSet(declared)) return [];
  const members = own(state?.sets ?? {}, setId) ?? [];
  return (beyondMax || declared.max === void 0 ? members : members.slice(0, declared.max)).filter((key) => !Object.hasOwn(definition.boxes, key));
}
function boxDeclaration(layout2, state, boxId, { beyondMax = false } = {}) {
  if (!layout2) return void 0;
  const declared = own(layout2.boxes, boxId);
  if (declared) return isSet(declared) ? void 0 : declared;
  const set = itemSet(state, boxId);
  const container = set === void 0 ? void 0 : own(layout2.boxes, set);
  if (!container || !isSet(container)) return void 0;
  const index = state.sets[set].indexOf(boxId);
  return beyondMax || container.max === void 0 || index < container.max ? itemDeclaration(container, set, index) : void 0;
}
function newSetItemKey(setId, layouts, spread, taken = []) {
  const used = new Set(taken);
  for (const layout2 of Object.values(layouts)) for (const id2 of Object.keys(layout2.boxes)) used.add(id2);
  for (const state of [spread, spread.pages?.left, spread.pages?.right]) if (state) {
    for (const key of Object.keys(state.boxes)) used.add(key);
    for (const members of Object.values(state.sets ?? {})) for (const key of members) used.add(key);
  }
  for (const { box: box3 } of spread.displaced ?? []) used.add(box3);
  for (; ; ) {
    const key = setId + "-" + Array.from(crypto.getRandomValues(new Uint8Array(8)), (byte) => (byte % 36).toString(36)).join("");
    if (!used.has(key)) return key;
  }
}
function removeSetItem(state, key) {
  const set = itemSet(state, key);
  if (set === void 0) return false;
  delete state.boxes[key];
  const members = state.sets[set].filter((member) => member !== key);
  if (members.length) state.sets[set] = members;
  else delete state.sets[set];
  if (!Object.keys(state.sets).length) delete state.sets;
  return true;
}
function setRoom(declared, state, setId) {
  return declared?.max === void 0 ? Infinity : Math.max(0, declared.max - (own(state?.sets ?? {}, setId)?.length ?? 0));
}
function appendSetItems(state, setId, content, layouts, spread) {
  const keys = [];
  for (const item of content) {
    const key = newSetItemKey(setId, layouts, spread, keys);
    state.boxes[key] = { params: {}, ...item };
    keys.push(key);
  }
  if (keys.length) (state.sets ??= {})[setId] = [...state.sets[setId] ?? [], ...keys];
  return keys;
}

// src/source-placement.ts
function dropSet(definition, state, target) {
  if (target === void 0) return void 0;
  const set = Object.hasOwn(definition.boxes, target) ? target : itemSet(state, target);
  return set !== void 0 && Object.hasOwn(definition.boxes, set) && definition.boxes[set].type === "photoSet" ? set : void 0;
}
function placeImported(sheet2, page2, box3, kind, ids, layouts) {
  const state = scopeState(sheet2, page2);
  if (!state) return void 0;
  const layout2 = state.definition === void 0 || !layouts || !Object.hasOwn(layouts, state.definition) ? void 0 : layouts[state.definition];
  const set = kind === "photo" && layout2 ? dropSet(layout2, state, box3) : void 0;
  if (set === void 0 || set !== box3) {
    state.boxes[box3] = { ...boxBase(state.boxes[box3]), ...kind === "photo" ? { photo: ids[0] } : { text: ids[0] } };
    return { placed: 1 };
  }
  const photos = ids.slice(0, setRoom(layout2.boxes[set], state, set));
  appendSetItems(state, set, photos.map((photo) => ({ photo })), layouts, sheet2);
  return { placed: photos.length, set };
}

// src/desktop.ts
var desktopScheme = "imageflow";
var editorURL = desktopScheme + "://editor/";
var startURL = desktopScheme + "://editor/start";
var starterURL = desktopScheme + "://editor/new";
var markdownURL = desktopScheme + "://editor/markdown";
var presentationURL = desktopScheme + "://editor/presentation";
var assetsURL = desktopScheme + "://editor/assets";
var templatesURL = desktopScheme + "://editor/templates";
var syncURL = desktopScheme + "://editor/sync";
var settingsURL = desktopScheme + "://editor/settings";
var renderOrigin = desktopScheme + "://render";

// src/import-feedback.ts
var heicAdvice = "If they are in Photos or Lightroom Classic, add them from there instead (drag them in from Photos, or import them from Lightroom), which renders them; or export them as JPEG first, for example from Preview.";
var isHeic = (path) => /\.(heic|heif)$/i.test(path);
var amount = (count, singular) => count + " " + singular + (count === 1 ? "" : "s");
function importFeedback(imported, counts) {
  if (!counts) return imported ? "Imported " + amount(imported, "file") + "." : "No files found to import.";
  const other = counts.skipped - (counts.heic ?? 0);
  const skipped2 = [
    counts.heic && amount(counts.heic, "HEIC photo") + " skipped. " + heicAdvice,
    other > 0 && amount(other, "unsupported file") + " skipped.",
    counts.failed && amount(counts.failed, "unreadable or invalid file") + " skipped."
  ].filter(Boolean);
  if (!imported) return [counts.failed ? "No files imported." : counts.skipped ? counts.heic && !other ? "ImageFlow cannot read HEIC photos." : "No supported files were selected." : "No files found to import. Empty folders and hidden files are ignored.", ...skipped2].join(" ");
  const kinds = [[counts.photos, "photo"], [counts.texts, "text"], [counts.files, "file"]];
  const parts = kinds.filter(([count]) => count > 0).map(([count, kind]) => amount(count, kind));
  const description2 = parts.length < 2 ? parts[0] : parts.slice(0, -1).join(", ") + " and " + parts.at(-1);
  const existing = counts.existing ? (counts.existing === 1 ? "1 file is" : counts.existing + " files are") + " already in this book" : "";
  if (!parts.length && existing) return [existing + "; nothing new to import.", ...skipped2].join(" ");
  return ["Imported " + description2 + (existing ? "; " + existing : "") + ".", ...skipped2].join(" ");
}

// src/spread.ts
var upright = { rotation: 0, mirror: false };
var orientationKey = ({ rotation, mirror }) => rotation + (mirror ? "m" : "");
function parseOrientation(key) {
  const match = /^(0|90|180|270)(m?)$/.exec(key);
  return match ? { rotation: Number(match[1]), mirror: !!match[2] } : void 0;
}

// desktop/photo-route.ts
var hashKey = /^[a-f0-9]{64}$/;
var scopeUuid = /^[a-f0-9-]{36}$/;
function editorPhotoUrl(sessionId, photoId, key, options2, kind = "photo") {
  if (options2?.scope && scopeUuid.test(options2.scope) && hashKey.test(key)) {
    return renderOrigin + "/render/photos/" + options2.scope + "/" + (options2.epoch ?? 0) + "-" + key + "/" + kind + "/" + photoId;
  }
  return renderOrigin + "/render/" + sessionId + "/" + kind + "/" + photoId;
}
function editorThumbUrl(sessionId, photoId, key, options2) {
  return editorPhotoUrl(sessionId, photoId, key, options2, "thumb");
}
var keyedPhotoPath = /^\/render\/photos\/([a-f0-9-]{36})\/(\d+)-([a-f0-9]{64})\/(?:turned\/(\d+m?)\/)?(photo|thumb|proof-photo)\/([\w-]+)(?:\/([1-9]\d{0,5}))?$/;
function parseKeyedPhotoPath(pathname) {
  const match = keyedPhotoPath.exec(pathname);
  if (!match) return void 0;
  const [, scope, epoch, key, turned, kind, photoId, width] = match;
  const orientation = turned === void 0 ? upright : parseOrientation(turned);
  if (!orientation) return void 0;
  return { scope, epoch: Number(epoch), key, kind, photoId, ...width ? { width: Number(width) } : {}, orientation };
}
function keyedPhotoRendition(kind) {
  return kind === "thumb" ? "thumb" : kind === "proof-photo" ? "export" : "preview";
}
async function resolveKeyedPhoto(pathname, scopes, serveFile) {
  if (!pathname.startsWith("/render/photos/")) return void 0;
  const parsed = parseKeyedPhotoPath(pathname);
  if (!parsed) return new Response(null, { status: 404 });
  const photo = scopes.get(parsed.scope)?.(parsed.photoId, parsed.key);
  if (!photo) return new Response(null, { status: 404 });
  const rendition = keyedPhotoRendition(parsed.kind);
  const serve = serveFile;
  return serve(photo, rendition, rendition === "preview" ? 0 : 1, parsed.orientation, parsed.width);
}

// desktop/file-stamp.ts
var fileStamp = (info) => [info.ino, info.size, info.mtimeNs, info.ctimeNs].join(":");

// desktop/capture-time.ts
function estimatedCapture(captured, mtime) {
  return captured || !Number.isFinite(mtime) ? void 0 : new Date(mtime).toISOString();
}
function photoDate(photo) {
  if (photo.captured) return { captured: photo.captured.dateTime + (photo.captured.offset ?? "") };
  return photo.estimatedCapture ? { captured: photo.estimatedCapture, capturedEstimated: true } : void 0;
}

// desktop/photos.ts
import { createHash as createHash2 } from "node:crypto";
import { access, mkdir as mkdir2, mkdtemp, realpath, rename as rename2, rm as rm2, stat as stat2 } from "node:fs/promises";
import { extname as extname3, join as join3 } from "node:path";

// desktop/sharp-runtime.ts
import sharp from "sharp";
var sharpThreads = 2;
sharp.concurrency(sharpThreads);
var sharp_runtime_default = sharp;

// desktop/photo-decode.ts
import { extname as extname2 } from "node:path";

// desktop/photos-library.ts
import { join as join2 } from "node:path";
var loaded2;
function photosLibrary() {
  if (loaded2 === void 0) {
    try {
      loaded2 = process.platform === "darwin" ? __require(join2(__dirname, "native", "photos.node")) : null;
    } catch (error) {
      console.warn("ImageFlow could not load its Photos library addon:", error instanceof Error ? error.message : error);
      loaded2 = null;
    }
  }
  return loaded2 ?? void 0;
}
var photosLibraryOf = (path) => /^(.*?\.photoslibrary)(?:\/|$)/i.exec(path)?.[1];

// desktop/photo-decode.ts
var nativeExtensions = /* @__PURE__ */ new Set([".heic", ".heif"]);
var decodedNatively = (path) => nativeExtensions.has(extname2(path).toLowerCase());
var nativeRenditionExtensions = /* @__PURE__ */ new Set([".jpg", ".jpeg", ".png", ".webp", ...nativeExtensions]);
function decoder() {
  const library = photosLibrary();
  return library && typeof library.decode === "function" ? library : void 0;
}
function renderer() {
  const library = photosLibrary();
  return library && typeof library.rendition === "function" ? library : void 0;
}
var canDecodeNatively = () => !!decoder();
function importablePhotoExtensions(photoExtensions2) {
  return /* @__PURE__ */ new Set([...photoExtensions2, ...canDecodeNatively() ? nativeExtensions : []]);
}
var unreadable = (path) => new Error((path.split("/").pop() ?? path) + " is a HEIC photo, which this Mac cannot read.");
function nativeImageInfo(path) {
  const library = decoder();
  if (!library) throw unreadable(path);
  const info = library.imageInfo(path);
  if (!info) throw new Error((path.split("/").pop() ?? path) + " is not a picture macOS can read.");
  return info;
}
async function decodeNatively(path, options2 = {}) {
  const library = decoder();
  if (!library) throw unreadable(path);
  return library.decode(path, options2);
}
var renderedNatively = (path) => nativeRenditionExtensions.has(extname2(path).toLowerCase()) && !!renderer();
async function renderNatively(path, options2) {
  const library = renderer();
  if (!library) throw new Error((path.split("/").pop() ?? path) + " cannot be rendered by macOS.");
  return library.rendition(path, options2);
}

// desktop/photos.ts
var photoExtensions = /* @__PURE__ */ new Set([".jpg", ".jpeg", ".png", ".webp", ".avif"]);
var formats = "JPEG, PNG, WebP, AVIF or HEIC";
var observation = fileStamp;
async function photoDetails(original, maximumBytes3 = 50 * 1024 * 1024) {
  const native = decodedNatively(original);
  if (!native && !photoExtensions.has(extname3(original).toLowerCase())) throw new Error("Use " + formats + " images.");
  const info = await stat2(original, { bigint: true });
  if (!info.isFile() || maximumBytes3 !== null && info.size > BigInt(maximumBytes3)) throw new Error("Photos must be files up to 50 MB.");
  const metadata = await sharp_runtime_default(original).metadata();
  const size = native ? nativeImageInfo(original) : void 0;
  const still = native ? metadata.format === "heif" && ["hevc", "av1"].includes(metadata.compression ?? "") : (["jpeg", "png", "webp"].includes(metadata.format ?? "") || metadata.format === "heif" && metadata.compression === "av1") && (metadata.pages ?? 1) === 1;
  if (!still || !metadata.width || !metadata.height) throw new Error("Expected a still " + formats + " image.");
  const turned = (metadata.orientation ?? 1) >= 5;
  const capture2 = captureMetadata(metadata.exif);
  return {
    width: size?.width ?? (turned ? metadata.height : metadata.width),
    height: size?.height ?? (turned ? metadata.width : metadata.height),
    alpha: size?.alpha ?? !!metadata.hasAlpha,
    // Read from the original on every load, never stored in photos.json: existing books get it without re-importing,
    // and a replaced or edited source refreshes it.
    ...capture2,
    // Editor-only: photo views sort undated photos by file time. For a snapshot, the caller supplies the original's.
    estimatedCapture: estimatedCapture(capture2.captured, Number(info.mtimeMs)),
    passthrough: metadata.format === "jpeg" && !metadata.icc && metadata.space === "srgb" && (metadata.orientation ?? 1) === 1,
    observation: observation(info),
    // Renditions are kept across restarts, so the key leaves out the device number, which a restart may change (F-012).
    key: createHash2("sha256").update([original, fileStamp(info), "rendition-3"].join(":")).digest("hex")
  };
}
async function importPhotoDetails(original) {
  const details = await photoDetails(original);
  await checkPixels(original);
  return details;
}
async function checkPixels(original) {
  if (decodedNatively(original)) await decodeNatively(original, { size: 512 });
  else await sharp_runtime_default(original, { failOn: "warning" }).resize({ width: 1, height: 1 }).toBuffer();
}
var slots = 4;
var waiting = [];
var active2 = 0;
function startNext() {
  while (active2 < slots && waiting.length) {
    const index = waiting.reduce((best, job2, i) => job2.priority < waiting[best].priority ? i : best, 0);
    const [job] = waiting.splice(index, 1);
    active2++;
    job.start();
  }
}
async function scheduled(job, run3) {
  await new Promise((start) => {
    job.start = start;
    waiting.push(job);
    startNext();
  });
  try {
    return await run3();
  } finally {
    active2--;
    startNext();
  }
}
var pending = /* @__PURE__ */ new Map();
async function photoFile(photo, rendition, width, priority = 1, orientation = upright) {
  const turned = orientation.rotation !== 0 || orientation.mirror;
  const fullWidth = orientation.rotation % 180 ? photo.height : photo.width;
  const resample = rendition === "export" && width !== void 0 && width < fullWidth ? width : void 0;
  const unchanged = async () => {
    if (await realpath(photo.original) !== photo.original || photo.observation && observation(await stat2(photo.original, { bigint: true })) !== photo.observation) {
      throw new Error("The original photo changed. Reload the book.");
    }
  };
  if (rendition === "export" && !resample && !turned && photo.passthrough) {
    await unchanged();
    return photo.original;
  }
  const extension3 = photo.alpha ? ".png" : ".jpg";
  const path = join3(photo.cache, photo.key + "-" + rendition + (resample ? "-" + resample : "") + (turned ? "-t" + orientationKey(orientation) : "") + extension3);
  const queued = pending.get(path);
  if (queued) {
    if (priority < queued.job.priority) queued.job.priority = priority;
    return queued.work;
  }
  const job = { priority };
  const work = (async () => {
    try {
      await access(path);
      return path;
    } catch {
      return scheduled(job, make);
    }
  })();
  async function make() {
    await unchanged();
    await mkdir2(photo.cache, { recursive: true });
    const staging = await mkdtemp(join3(photo.cache, ".render-"));
    try {
      const size = rendition === "thumb" ? 240 : rendition === "preview" ? 1400 : void 0;
      const candidate = join3(staging, "photo" + extension3);
      let nativeRendered = false;
      if (size && renderedNatively(photo.original)) {
        try {
          await renderNatively(photo.original, {
            file: candidate,
            size,
            format: photo.alpha ? "png" : "jpeg",
            quality: 86,
            rotation: orientation.rotation,
            mirror: orientation.mirror
          });
          nativeRendered = true;
        } catch {
          await rm2(candidate, { force: true });
        }
      }
      if (nativeRendered) {
        await unchanged();
        await rename2(candidate, path);
        return path;
      }
      let input = photo.original;
      if (decodedNatively(photo.original)) {
        input = join3(staging, "decoded.tiff");
        const needed = size ?? (resample ? Math.ceil(resample * Math.max(photo.width, photo.height) / fullWidth) : void 0);
        await decodeNatively(photo.original, { file: input, ...needed ? { size: needed * 2 } : {} });
      }
      const image = sharp_runtime_default(input).autoOrient().withIccProfile("srgb");
      if (orientation.mirror) image.flop();
      if (orientation.rotation) image.rotate(orientation.rotation);
      if (size) {
        image.resize({ width: size, height: size, fit: "inside", withoutEnlargement: true });
      } else if (resample) {
        image.resize({ width: resample, kernel: "lanczos3", withoutEnlargement: true });
      }
      if (photo.alpha) image.png();
      else image.jpeg({ quality: rendition === "export" ? 95 : 86, chromaSubsampling: rendition === "export" ? "4:4:4" : "4:2:0" });
      await image.toFile(candidate);
      await unchanged();
      await rename2(candidate, path);
      return path;
    } finally {
      await rm2(staging, { recursive: true, force: true });
    }
  }
  pending.set(path, { job, work });
  try {
    return await work;
  } finally {
    pending.delete(path);
  }
}

// desktop/rendition-cache.ts
import { dirname as dirname2, join as join4 } from "node:path";
var configured;
function renditionCacheFor(scratch) {
  return configured?.scratch === scratch ? configured.persistent : scratch;
}
function isRenditionPath(path, scratch) {
  return dirname2(path) === renditionCacheFor(scratch) || dirname2(path) === configured?.persistent;
}

// desktop/persistence.ts
import { constants } from "node:fs";
import { createHash as createHash3, randomUUID } from "node:crypto";
import fs, { link, lstat as lstat2, mkdir as mkdir3, mkdtemp as mkdtemp3, open, readdir as readdir3, realpath as realpath4, rm as rm4, stat as stat4, unlink, writeFile as writeFile2 } from "node:fs/promises";
import { dirname as dirname4, isAbsolute as isAbsolute3, join as join7, relative as relative2, sep as sep2 } from "node:path";
import { z as z5 } from "zod";

// desktop/book-folders.ts
import { realpath as realpath2 } from "node:fs/promises";
var books = /* @__PURE__ */ new Map();
async function keepBookIn(folder, folders) {
  const key = await realpath2(folder);
  books.set(key, folders);
  return () => {
    if (books.get(key) !== folders) return;
    const closed = {};
    for (const kind of Object.keys(folders)) {
      Object.defineProperty(closed, kind, { get() {
        throw new Error("The book is closed.");
      } });
    }
    books.set(key, closed);
  };
}
async function ownBookFolders(folder) {
  if (!books.size) return void 0;
  return books.get(await realpath2(folder).catch(() => folder));
}

// desktop/lock-owner.ts
import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import { chmod, lstat, mkdtemp as mkdtemp2, realpath as realpath3, rm as rm3 } from "node:fs/promises";
import net from "node:net";
import { tmpdir } from "node:os";
import { basename as basename2, dirname as dirname3, isAbsolute as isAbsolute2, join as join5 } from "node:path";
function errorCode(error) {
  return error?.code;
}
var proofFor = (token2, challenge) => createHmac("sha256", token2).update(challenge).digest("hex");
async function socketRoot() {
  return realpath3(process.platform === "darwin" ? "/tmp" : tmpdir());
}
async function createLockOwner(token2) {
  const directory2 = await mkdtemp2(join5(await socketRoot(), "if-owner-"));
  await chmod(directory2, 448);
  const endpoint = join5(directory2, "s");
  const clients = /* @__PURE__ */ new Set();
  const server = net.createServer((socket) => {
    if (clients.size >= 8) {
      socket.destroy();
      return;
    }
    clients.add(socket);
    socket.unref();
    socket.setTimeout(750, () => socket.destroy());
    let buffered = "";
    socket.on("data", (bytes) => {
      buffered += bytes.toString("utf8");
      if (buffered.length > 128) {
        socket.destroy();
        return;
      }
      if (!buffered.endsWith("\n")) return;
      const challenge = buffered.slice(0, -1);
      if (!/^[a-f0-9]{64}$/.test(challenge)) {
        socket.destroy();
        return;
      }
      socket.end(proofFor(token2, challenge) + "\n");
    });
    socket.on("error", () => socket.destroy());
    socket.on("close", () => clients.delete(socket));
  });
  try {
    await new Promise((resolve10, reject) => {
      server.once("error", reject);
      server.listen(endpoint, () => {
        server.removeListener("error", reject);
        resolve10();
      });
    });
    await chmod(endpoint, 384);
    server.unref();
  } catch (error) {
    server.close();
    await rm3(directory2, { recursive: true, force: true });
    throw error;
  }
  let closed = false;
  return {
    endpoint,
    async close() {
      if (closed) return;
      closed = true;
      for (const client of clients) client.destroy();
      await new Promise((resolve10, reject) => server.close((error) => error ? reject(error) : resolve10()));
      await rm3(directory2, { recursive: true, force: true });
    }
  };
}
async function isLockOwnerAlive(endpoint, token2) {
  const directory2 = dirname3(endpoint);
  if (!isAbsolute2(endpoint) || basename2(endpoint) !== "s" || !/^if-owner-[A-Za-z0-9]+$/.test(basename2(directory2)) || dirname3(directory2) !== await socketRoot()) {
    throw new Error("The book writer endpoint is invalid. Its ownership record was preserved.");
  }
  for (const [path, socket] of [[directory2, false], [endpoint, true]]) {
    const info = await lstat(path).catch((error) => {
      if (errorCode(error) !== "ENOENT") throw error;
      return void 0;
    });
    if (!info) return false;
    if (info.isSymbolicLink() || (socket ? !info.isSocket() : !info.isDirectory()) || (info.mode & 63) !== 0 || process.getuid && info.uid !== process.getuid()) {
      throw new Error("The book writer endpoint is not private. Its ownership record was preserved.");
    }
  }
  return new Promise((resolve10, reject) => {
    const challenge = randomBytes(32).toString("hex");
    const expected = Buffer.from(proofFor(token2, challenge));
    const socket = net.createConnection(endpoint);
    let settled = false;
    const finish = (alive, error) => {
      if (settled) return;
      settled = true;
      socket.destroy();
      if (error) reject(error);
      else resolve10(alive);
    };
    const unknown = () => finish(void 0, new Error("ImageFlow could not verify the book writer. Its ownership record was preserved."));
    socket.setTimeout(750, unknown);
    socket.once("connect", () => socket.write(challenge + "\n"));
    let buffered = Buffer.alloc(0);
    socket.on("data", (bytes) => {
      buffered = Buffer.concat([buffered, bytes]);
      if (buffered.length > 65) {
        unknown();
        return;
      }
      if (buffered.at(-1) !== 10) return;
      const proof = buffered.subarray(0, -1);
      if (proof.length === expected.length && timingSafeEqual(proof, expected)) finish(true);
      else unknown();
    });
    socket.once("error", (error) => {
      if (errorCode(error) === "ENOENT" || errorCode(error) === "ECONNREFUSED") finish(false);
      else finish(void 0, new Error("ImageFlow could not contact the book writer (" + (errorCode(error) ?? "unknown error") + "). Its ownership record was preserved."));
    });
    socket.once("end", unknown);
  });
}

// desktop/source-identity.ts
import { execFile } from "node:child_process";
import { stat as stat3, readdir as readdir2, readFile as readFile2 } from "node:fs/promises";
import { join as join6 } from "node:path";
import { promisify } from "node:util";
var run = promisify(execFile);
var volumes = /* @__PURE__ */ new Map();
async function volumeIdentity(folder, device) {
  if (process.platform !== "darwin") return String(device);
  const key = String(device);
  if (!volumes.has(key)) {
    const task = (async () => {
      const { stdout: usage } = await run("/bin/df", ["-P", folder], { timeout: 5e3 });
      const devicePath = usage.trim().split("\n").at(-1)?.split(/\s+/)[0];
      if (!devicePath?.startsWith("/dev/")) return key;
      const { stdout } = await run("/usr/sbin/diskutil", ["info", "-plist", devicePath], { timeout: 5e3 });
      const uuid2 = stdout.match(/<key>VolumeUUID<\/key>\s*<string>([A-Fa-f0-9-]+)<\/string>/)?.[1];
      return uuid2 ? "volume-" + uuid2.toLowerCase() : key;
    })().catch(() => key);
    volumes.set(key, task);
  }
  return volumes.get(key);
}
async function sourceBookKey(folder) {
  const info = await stat3(folder, { bigint: true });
  return `${await volumeIdentity(folder, info.dev)}-${info.ino}-${info.birthtimeNs}`;
}
async function readSourceRegistry(directory2, folder, key, parse2) {
  try {
    return { entries: parse2(JSON.parse(await readFile2(join6(directory2, key + ".json"), "utf8"))) };
  } catch (error) {
    if (error.code !== "ENOENT") return { entries: {} };
  }
  if (!key.startsWith("volume-")) return { entries: {} };
  const info = await stat3(folder, { bigint: true });
  if (info.ino === 0n || info.birthtimeNs <= 0n) return { entries: {} };
  const suffix = `-${info.ino}-${info.birthtimeNs}.json`;
  const names2 = await readdir2(directory2).catch(() => []);
  const legacy = {};
  const conflicts = /* @__PURE__ */ new Set();
  for (const name3 of names2.filter((name4) => /^\d+-\d+-\d+\.json$/.test(name4) && name4.endsWith(suffix) && name4 !== key + ".json").sort()) {
    let record;
    try {
      record = parse2(JSON.parse(await readFile2(join6(directory2, name3), "utf8")));
    } catch {
      continue;
    }
    for (const [id2, value] of Object.entries(record)) {
      if (Object.hasOwn(legacy, id2) && JSON.stringify(legacy[id2]) !== JSON.stringify(value)) conflicts.add(id2);
      else legacy[id2] = value;
    }
  }
  for (const id2 of conflicts) delete legacy[id2];
  return { entries: legacy, migrated: Object.keys(legacy).length > 0 };
}

// desktop/persistence.ts
var names = ["project.json", "photos.json"];
var maximumManifestBytes = 16 * 1024 * 1024;
var maximumJournalBytes = maximumManifestBytes * 6;
var entrySchema = z5.object({
  before: z5.string().max(Math.ceil(maximumManifestBytes / 3) * 4),
  after: z5.string().max(Math.ceil(maximumManifestBytes / 3) * 4)
}).strict();
var guardedEntrySchema = z5.union([entrySchema, z5.object({ sha256: z5.string().regex(/^[a-f0-9]{64}$/) }).strict()]);
var sha256 = z5.string().regex(/^[a-f0-9]{64}$/);
var checkpointMcpSchema = z5.object({
  // apply_project_changes is what apply_book_changes was called in the betas: their checkpoints keep that name.
  tool: z5.enum(["apply_book_changes", "apply_project_changes", "import_sources", "rename_source"]),
  idempotencyKey: z5.string().max(128),
  requestFingerprint: sha256,
  session: z5.string().max(64),
  client: z5.string().max(120).optional(),
  changes: z5.array(z5.string().max(300)).max(200).optional(),
  affectedSpreads: z5.array(z5.string().max(256)).max(200).optional(),
  affectedCover: z5.literal(true).optional(),
  references: z5.record(z5.string().max(256), z5.string().max(256)).optional(),
  sources: z5.array(z5.string().max(256)).max(20).optional(),
  truncated: z5.literal(true).optional()
}).strict();
var checkpointRecordSchema = z5.object({
  version: z5.literal(1),
  checkpoint: z5.string().uuid(),
  time: z5.string().datetime(),
  origin: z5.enum(["app", "mcp"]),
  label: z5.string().max(160),
  manifests: z5.object({
    "project.json": z5.object({ before: sha256, after: sha256 }).strict(),
    "photos.json": z5.object({ before: sha256, after: sha256 }).strict()
  }).strict(),
  mcp: checkpointMcpSchema.optional(),
  // A sync pull (API-015): its changes to spreads, and the template, text and other files it wrote or removed. The files are
  // named only: their contents are not recorded.
  pull: z5.object({
    spreads: z5.object({ added: z5.int(), removed: z5.int(), changed: z5.int() }).strict(),
    files: z5.array(z5.string().max(300)).max(50),
    truncated: z5.literal(true).optional()
  }).strict().optional()
}).strict();
var maximumCheckpointBytes = 64 * 1024;
var ledgerLimits = { bytes: 4 * 1024 * 1024, retainedBytes: 2 * 1024 * 1024 };
var journalSchema = z5.discriminatedUnion("version", [
  z5.object({
    version: z5.literal(1),
    transaction: z5.string().uuid(),
    manifests: z5.object({ "project.json": entrySchema, "photos.json": entrySchema }).strict()
  }).strict(),
  z5.object({
    version: z5.literal(2),
    transaction: z5.string().uuid(),
    manifests: z5.object({ "project.json": guardedEntrySchema, "photos.json": guardedEntrySchema }).strict()
  }).strict(),
  // Version 3 also carries the ledger line this save appends, serialized once so recovery appends the same bytes.
  z5.object({
    version: z5.literal(3),
    transaction: z5.string().uuid(),
    manifests: z5.object({ "project.json": guardedEntrySchema, "photos.json": guardedEntrySchema }).strict(),
    checkpoint: z5.string().max(maximumCheckpointBytes)
  }).strict()
]);
var ownerFields = { pid: z5.number().int().positive().max(2147483647), token: z5.string().uuid() };
var ownerSchema = z5.discriminatedUnion("version", [
  z5.object({ version: z5.literal(1), ...ownerFields }).strict(),
  z5.object({
    version: z5.literal(2),
    ...ownerFields,
    endpoint: z5.string().min(1).max(256),
    directory: z5.object({ device: z5.string(), inode: z5.string() }).strict().optional()
  }).strict()
]);
var digest = (bytes) => createHash3("sha256").update(bytes).digest("hex");
var CommittedProjectSaveError = class extends Error {
  constructor(message2, options2) {
    super(message2, options2);
    this.name = "CommittedProjectSaveError";
  }
};
function code(error) {
  return error?.code;
}
async function syncDirectory(path) {
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_DIRECTORY);
  try {
    await handle.sync();
  } finally {
    await handle.close();
  }
}
async function directory(path, parent, create) {
  let info = await lstat2(path).catch((error) => {
    if (code(error) !== "ENOENT") throw error;
    return void 0;
  });
  if (!info && create) {
    await mkdir3(path, { mode: 448 }).catch((error) => {
      if (code(error) !== "EEXIST") throw error;
    });
    await syncDirectory(parent);
    info = await lstat2(path);
  }
  if (!info) return void 0;
  if (!info.isDirectory() || info.isSymbolicLink() || await realpath4(path) !== path) {
    throw new Error(path + " must be a real directory.");
  }
  return path;
}
var stateRoot;
function configurePersistence(directory2) {
  stateRoot = directory2;
}
async function stateFolder(folder, create) {
  const root3 = (await ownBookFolders(folder))?.persistence ?? stateRoot;
  if (!root3) {
    if (create) throw new Error("Book persistence is not configured.");
    return void 0;
  }
  const key = await sourceBookKey(await realpath4(folder));
  if (create) await mkdir3(root3, { recursive: true, mode: 448 });
  else if (!await lstat2(root3).catch(() => void 0)) return void 0;
  return directory(join7(await realpath4(root3), key), await realpath4(root3), create);
}
var bookStateFolder = (folder, create) => stateFolder(folder, create);
async function legacyFolder(folder, ...names2) {
  let path = await realpath4(folder);
  for (const name3 of [".imageflow", ...names2]) {
    const next = await directory(join7(path, name3), path, false);
    if (!next) return void 0;
    path = next;
  }
  return path;
}
var stagingName = () => ".imageflow-write-" + randomUUID() + ".tmp";
async function boundedFile(path, maximum) {
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = await handle.stat();
    if (!info.isFile() || info.size > maximum) throw new Error(path + " is not a bounded regular file.");
    const bytes = Buffer.alloc(info.size + 1);
    let count = 0;
    while (count < bytes.length) {
      const result2 = await handle.read(bytes, count, bytes.length - count, count);
      if (!result2.bytesRead) break;
      count += result2.bytesRead;
    }
    const after = await handle.stat();
    if (count !== info.size || after.size !== info.size || after.mtimeMs !== info.mtimeMs || after.ctimeMs !== info.ctimeMs) {
      throw new Error(path + " changed while it was being read.");
    }
    return { bytes: bytes.subarray(0, count), info };
  } finally {
    await handle.close();
  }
}
async function manifest(folder, name3) {
  const root3 = await realpath4(folder);
  const actual = await realpath4(join7(root3, name3));
  const path = relative2(root3, actual);
  if (!path || path === ".." || path.startsWith(".." + sep2) || isAbsolute3(path)) {
    throw new Error(name3 + " points outside the book folder.");
  }
  return (await boundedFile(actual, maximumManifestBytes)).bytes;
}
function validateManifest(name3, bytes) {
  if (bytes.length > maximumManifestBytes) throw new Error(name3 + " exceeds the 16 MB save limit.");
  let value;
  try {
    value = JSON.parse(bytes.toString("utf8"));
  } catch {
    throw new Error(name3 + " contains invalid JSON in the pending save.");
  }
  if (!(name3 === "project.json" ? projectSchema : photoIndexSchema).safeParse(value).success) {
    throw new Error(name3 + " contains invalid book data in the pending save.");
  }
}
function requireBookFormat(manifests3) {
  const project = projectSchema.parse(JSON.parse(manifests3["project.json"].toString("utf8")));
  const photos = photoIndexSchema.parse(JSON.parse(manifests3["photos.json"].toString("utf8")));
  const written = JSON.parse(manifests3["project.json"].toString("utf8")).schemaVersion;
  const needed = bookFormatOf(project, photos);
  if (needed >= 4 && written < needed) throw new Error("project.json must be saved as book format " + needed + (needed === 4 ? " for photos.json" : "") + ". Nothing was saved.");
}
function decodeSource(name3, text3) {
  const bytes = Buffer.from(text3, "base64");
  if (bytes.toString("base64") !== text3) throw new Error("The pending save contains invalid base64 manifest data.");
  validateManifest(name3, bytes);
  return bytes;
}
function decodeJournal(bytes) {
  let value;
  try {
    value = JSON.parse(bytes.toString("utf8"));
  } catch {
    throw new Error("The pending save journal contains invalid JSON. Preserve it and restore a valid journal before opening this book.");
  }
  const parsed = journalSchema.safeParse(value);
  if (!parsed.success) throw new Error("The pending save journal has an unsupported version or invalid manifest entries. Preserve it before repairing this book.");
  const { transaction, manifests: manifests3 } = parsed.data;
  const checkpoint = parsed.data.version === 3 ? parsed.data.checkpoint : void 0;
  if (checkpoint !== void 0 && parseCheckpoint(checkpoint)?.checkpoint !== transaction) {
    throw new Error("The pending save journal has an invalid history record. Preserve it before repairing this book.");
  }
  return {
    transaction,
    checkpoint,
    manifests: Object.fromEntries(names.map((name3) => {
      const entry = manifests3[name3];
      return [name3, "sha256" in entry ? entry : { before: decodeSource(name3, entry.before), after: decodeSource(name3, entry.after) }];
    }))
  };
}
async function writeDurably(path, bytes) {
  const handle = await open(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 384);
  try {
    await handle.writeFile(bytes);
    await handle.sync();
  } finally {
    await handle.close();
  }
}
function parseCheckpoint(line) {
  try {
    const parsed = checkpointRecordSchema.safeParse(JSON.parse(line));
    return parsed.success ? parsed.data : void 0;
  } catch {
    return void 0;
  }
}
function checkpointLine(transaction, checkpoint, before, after) {
  const manifests3 = Object.fromEntries(names.map((name3) => [name3, { before: digest(before[name3]), after: digest(after[name3]) }]));
  const time = (/* @__PURE__ */ new Date()).toISOString();
  const given = checkpoint.mcp;
  const pulled = checkpoint.pull?.files.filter((path) => path.length <= 300) ?? [];
  const pull = checkpoint.pull && {
    spreads: checkpoint.pull.spreads,
    files: pulled.slice(0, 50),
    ...checkpoint.pull.files.length > Math.min(50, pulled.length) ? { truncated: true } : {}
  };
  const lists = given && {
    changes: given.changes?.slice(0, 200).map((change) => change.slice(0, 300)),
    affectedSpreads: given.affectedSpreads?.slice(0, 200),
    references: given.references && Object.fromEntries(Object.entries(given.references).slice(0, 200)),
    sources: given.sources?.slice(0, 20)
  };
  let truncated = !!given && (given.changes?.length !== lists?.changes?.length || given.affectedSpreads?.length !== lists?.affectedSpreads?.length || Object.keys(given.references ?? {}).length !== Object.keys(lists?.references ?? {}).length || given.sources?.length !== lists?.sources?.length);
  for (let keep = 200; ; keep = Math.floor(keep / 2)) {
    const mcp = given && lists && {
      ...given,
      changes: lists.changes?.slice(0, keep),
      affectedSpreads: lists.affectedSpreads?.slice(0, keep),
      references: lists.references && Object.fromEntries(Object.entries(lists.references).slice(0, keep)),
      sources: lists.sources,
      ...truncated ? { truncated: true } : {}
    };
    const line = JSON.stringify({
      version: 1,
      checkpoint: transaction,
      time,
      origin: checkpoint.origin,
      label: checkpoint.label.slice(0, 160),
      manifests: manifests3,
      ...mcp ? { mcp } : {},
      ...pull ? { pull } : {}
    });
    if (Buffer.byteLength(line) <= maximumCheckpointBytes && parseCheckpoint(line)) return line;
    if (!given || !keep) throw new Error("Could not record this save in the book history.");
    truncated = true;
  }
}
async function historyFolder(root3, create) {
  const state = await stateFolder(root3, create);
  return state && directory(join7(state, "history"), state, create);
}
async function readAt(handle, position, length) {
  const bytes = Buffer.alloc(length);
  let count = 0;
  while (count < length) {
    const { bytesRead } = await handle.read(bytes, count, length - count, position + count);
    if (!bytesRead) break;
    count += bytesRead;
  }
  return bytes.subarray(0, count);
}
async function writeAt(handle, bytes, position) {
  let count = 0;
  while (count < bytes.length) {
    const { bytesWritten } = await handle.write(bytes, count, bytes.length - count, position + count);
    if (!bytesWritten) throw new Error("Could not write the book history.");
    count += bytesWritten;
  }
}
async function tailLines(handle, size, maximum) {
  const start = Math.max(0, size - maximum);
  const bytes = await readAt(handle, Math.max(0, start - 1), size - Math.max(0, start - 1));
  const text3 = (start > 0 ? bytes.subarray(bytes.indexOf(10) + 1) : bytes).toString("utf8");
  return text3.split("\n").filter(Boolean);
}
async function appendCheckpoint(root3, line, transaction) {
  const folder = await historyFolder(root3, true);
  if (!folder) throw new Error("Could not create the book history directory.");
  const path = join7(folder, "ledger.jsonl");
  const record = Buffer.from(line + "\n");
  const handle = await open(path, constants.O_RDWR | constants.O_CREAT | constants.O_NOFOLLOW, 384);
  try {
    const info = await handle.stat();
    if (!info.isFile()) throw new Error(path + " is not a regular file.");
    let size = info.size;
    if (!size) {
      const legacy = await ledgerLines(await legacyFolder(root3, "history"), Math.max(0, ledgerLimits.retainedBytes - record.length));
      if (legacy?.length) {
        const seed = Buffer.from(legacy.map((entry) => entry + "\n").join(""));
        await writeAt(handle, seed, 0);
        size = seed.length;
      }
    }
    const window2 = 2 * record.length + 2;
    const tail = await readAt(handle, Math.max(0, size - window2), Math.min(size, window2));
    if (tail.length && tail.at(-1) !== 10) {
      const start = tail.lastIndexOf(10) + 1;
      const fragment = tail.subarray(start);
      const whole = start > 0 || tail.length === size;
      if (whole && record.subarray(0, fragment.length).equals(fragment)) {
        size -= fragment.length;
        await handle.truncate(size);
      } else {
        await writeAt(handle, Buffer.from("\n"), size);
        size += 1;
      }
    }
    const end = (await readAt(handle, Math.max(0, size - record.length - 1), Math.min(size, record.length + 1))).toString("utf8");
    const last = end.slice(0, -1).split("\n").at(-1) ?? "";
    if (parseCheckpoint(last)?.checkpoint === transaction) {
      await handle.sync();
    } else if (size + record.length <= ledgerLimits.bytes) {
      await writeAt(handle, record, size);
      await handle.sync();
    } else {
      const kept = await tailLines(handle, size, Math.max(0, ledgerLimits.retainedBytes - record.length));
      const temporary = join7(folder, "ledger-" + randomUUID() + ".tmp");
      await writeDurably(temporary, kept.map((entry) => entry + "\n").join("") + record.toString("utf8"));
      await fs.rename(temporary, path);
    }
  } finally {
    await handle.close();
  }
  await syncDirectory(folder);
}
async function ledgerLines(history2, maximum = ledgerLimits.bytes + 2 * maximumCheckpointBytes) {
  if (!history2) return void 0;
  const path = join7(history2, "ledger.jsonl");
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK).catch((error) => {
    if (code(error) !== "ENOENT") throw error;
    return void 0;
  });
  if (!handle) return void 0;
  try {
    const info = await handle.stat();
    if (!info.isFile()) throw new Error(path + " is not a regular file.");
    return await tailLines(handle, info.size, maximum);
  } finally {
    await handle.close();
  }
}
function conflict(name3, journal) {
  return new Error(name3 + " changed outside ImageFlow during an interrupted save. Preserve " + journal + " and restore this manifest to its recorded original or saved bytes before reopening.");
}
async function recoveryManifest(folder, name3, journal) {
  try {
    return await manifest(folder, name3);
  } catch (error) {
    if (code(error) === "ENOENT") throw conflict(name3, journal);
    throw error;
  }
}
async function pendingJournal(folder) {
  for (const internal of [await stateFolder(folder, false), await legacyFolder(folder, "persistence")]) {
    if (!internal) continue;
    const path = join7(internal, "pending-save.json");
    const pending2 = await boundedFile(path, maximumJournalBytes).catch((error) => {
      if (code(error) !== "ENOENT") throw error;
      return void 0;
    });
    if (pending2) return { internal, path, ...pending2 };
  }
  return void 0;
}
async function finishSave(folder, pending2, journal) {
  const staged = /* @__PURE__ */ new Map();
  try {
    for (const name3 of names) {
      const bytes = await recoveryManifest(folder, name3, pending2.path);
      const entry = journal.manifests[name3];
      if ("sha256" in entry) {
        if (digest(bytes) !== entry.sha256) throw conflict(name3, pending2.path);
        validateManifest(name3, bytes);
      } else {
        if (!bytes.equals(entry.before) && !bytes.equals(entry.after)) throw conflict(name3, pending2.path);
        if (!bytes.equals(entry.after)) {
          const path = join7(folder, stagingName());
          staged.set(name3, path);
          await writeDurably(path, entry.after);
        }
      }
    }
    if (staged.size) await syncDirectory(folder);
    for (const name3 of names) {
      const bytes = await recoveryManifest(folder, name3, pending2.path);
      const entry = journal.manifests[name3];
      if ("sha256" in entry) {
        if (digest(bytes) !== entry.sha256) throw conflict(name3, pending2.path);
        continue;
      }
      if (bytes.equals(entry.after)) continue;
      if (!bytes.equals(entry.before)) throw conflict(name3, pending2.path);
      await fs.rename(staged.get(name3), join7(folder, name3));
      staged.delete(name3);
      await syncDirectory(folder);
    }
  } finally {
    await Promise.all([...staged.values()].map((path) => rm4(path, { force: true })));
  }
  const current = await boundedFile(pending2.path, maximumJournalBytes);
  if (current.info.ino !== pending2.info.ino || current.info.dev !== pending2.info.dev || !current.bytes.equals(pending2.bytes)) {
    throw new Error("The pending save journal changed during recovery. Preserve it and reopen the book after resolving the conflict.");
  }
  if (journal.checkpoint) await appendCheckpoint(folder, journal.checkpoint, journal.transaction);
  await unlink(pending2.path);
  await syncDirectory(pending2.internal);
}
async function recoverProjectSave(folder, { readOnly = false } = {}) {
  for (let pending2 = await pendingJournal(folder); pending2; pending2 = await pendingJournal(folder)) {
    if (readOnly) throw new Error("This book has an interrupted save. Open it as a writable book to recover " + pending2.path + " before checking or previewing it.");
    await finishSave(await realpath4(folder), pending2, decodeJournal(pending2.bytes));
  }
  if (!readOnly) await settleImports(folder);
}
var stagingPattern = /^\.imageflow-write-import-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.tmp$/;
var recordPattern = /^import-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.json$/;
var importTarget = (target) => {
  const [folder, name3, ...more] = target.split("/");
  return !more.length && ["photos", "texts", "files"].includes(folder) && !!name3 && name3 !== "." && name3 !== ".." && !/[\\\0]/.test(name3);
};
var importRecordSchema = z5.object({
  version: z5.literal(1),
  staging: z5.string().regex(stagingPattern),
  targets: z5.array(z5.string().refine(importTarget)).max(1e5)
}).strict();
var linkless = ["EPERM", "ENOTSUP", "EOPNOTSUPP", "EXDEV", "EMLINK", "EINVAL", "ENOSYS"];
var activeImports = /* @__PURE__ */ new Set();
async function beginImport(folder) {
  const root3 = await realpath4(folder);
  const internal = await stateFolder(root3, true);
  if (!internal) throw new Error("Could not create the book save directory.");
  const id2 = randomUUID();
  const staging = ".imageflow-write-import-" + id2 + ".tmp";
  const recordPath = join7(internal, "import-" + id2 + ".json");
  activeImports.add(recordPath);
  const write = async (targets) => {
    const temporary = join7(internal, ".import-" + id2 + ".tmp");
    await rm4(temporary, { force: true });
    await writeDurably(temporary, JSON.stringify({ version: 1, staging, targets }) + "\n");
    await fs.rename(temporary, recordPath);
    await syncDirectory(internal);
  };
  const moved = [];
  try {
    await write([]);
    await mkdir3(join7(root3, staging), { mode: 448 });
  } catch (error) {
    activeImports.delete(recordPath);
    await rm4(recordPath, { force: true });
    throw error;
  }
  const forget = async () => {
    await rm4(join7(root3, staging), { recursive: true, force: true });
    await rm4(recordPath, { force: true });
  };
  return {
    /** Where a file is copied to, under the staging folder. */
    path: (name3) => join7(root3, staging, name3),
    /**
     * Gives the staged files their final names (`to`, as `photos/<name>`), one by one. A name that exists already, or a
     * file that is not in the staging folder any more, is an error: nothing is replaced and nothing is skipped.
     */
    async moveIn(moves) {
      for (const { to } of moves) if (!importTarget(to)) throw new Error(to + " is not a place an import may put a file.");
      await write(moves.map(({ to }) => to));
      for (const { from, to } of moves) {
        const source = join7(root3, staging, from);
        const target = join7(root3, to);
        if (!(await lstat2(source).catch(() => void 0))?.isFile()) throw new Error("The staged copy of " + to + " is missing. The import was not saved.");
        let linked = false;
        try {
          await link(source, target);
          linked = true;
        } catch (error) {
          if (!linkless.includes(code(error) ?? "")) throw error;
          if (await lstat2(target).catch(() => void 0)) throw Object.assign(new Error("EEXIST: " + to + " exists already."), { code: "EEXIST" });
          await fs.rename(source, target);
        }
        moved.push(target);
        if (linked) await unlink(source);
      }
      for (const parent of new Set(moves.map(({ to }) => dirname4(join7(root3, to))))) await syncDirectory(parent);
    },
    /** The save failed before its journal was published: the import leaves nothing behind. */
    async abort() {
      activeImports.delete(recordPath);
      for (const target of moved) await rm4(target, { force: true });
      await forget();
    },
    /** The save is done and the files are in place. A failure here leaves the record, which the next open settles. */
    async finish() {
      activeImports.delete(recordPath);
      await write([]).catch(() => rm4(recordPath, { force: true }));
      await rm4(join7(root3, staging), { recursive: true, force: true }).then(() => rm4(recordPath, { force: true })).catch(() => {
      });
    },
    /** The save's journal was published and it needs recovery: the files stay, and the next writable open settles them. */
    release() {
      activeImports.delete(recordPath);
    }
  };
}
function manifestStrings(bytes, into) {
  const collect = (value) => {
    if (typeof value === "string") into.add(value);
    else if (Array.isArray(value)) value.forEach(collect);
    else if (value && typeof value === "object") Object.values(value).forEach(collect);
  };
  collect(JSON.parse(bytes.toString("utf8")));
}
async function settleImports(folder) {
  const location = await realpath4(folder).catch(() => void 0);
  const lock = location ? [...heldLocks].find((held2) => held2.folder === location) : void 0;
  if (!lock) return;
  const first = !lock.settled;
  lock.settled = true;
  try {
    const root3 = await realpath4(folder);
    const internal = await stateFolder(root3, false);
    if (!internal) return;
    const records = (await readdir3(internal)).filter((name3) => recordPattern.test(name3) && !activeImports.has(join7(internal, name3)));
    if (!records.length) return;
    const mentioned = /* @__PURE__ */ new Set();
    for (const name3 of names) manifestStrings(await manifest(root3, name3), mentioned);
    for (const name3 of records) {
      const path = join7(internal, name3);
      try {
        const record = importRecordSchema.parse(JSON.parse((await boundedFile(path, 16 * 1024 * 1024)).bytes.toString("utf8")));
        if (!first && !record.targets.every((target) => mentioned.has(target))) continue;
        let done = true;
        for (const target of record.targets) {
          if (mentioned.has(target)) continue;
          const file = join7(root3, target);
          try {
            if ((await lstat2(file).catch(() => void 0))?.isFile()) await rm4(file, { force: true });
          } catch {
            done = false;
          }
        }
        await rm4(join7(root3, record.staging), { recursive: true, force: true });
        if (done) await rm4(path, { force: true });
      } catch {
      }
    }
  } catch {
  }
}
async function persistProjectManifests(folder, before, after, checkpoint = { origin: "app", label: "Book edit" }) {
  const root3 = await realpath4(folder);
  for (const name3 of names) {
    validateManifest(name3, before[name3]);
    if (!before[name3].equals(after[name3])) validateManifest(name3, after[name3]);
  }
  requireBookFormat(after);
  const internal = await stateFolder(root3, true);
  if (!internal) throw new Error("Could not create the book save directory.");
  if (await pendingJournal(root3)) throw new Error("A previous book save needs recovery. Reload this book before making another edit.");
  for (const name3 of names) if (!(await manifest(root3, name3)).equals(before[name3])) throw new Error("The book changed on disk. Reload before making more edits.");
  const transaction = randomUUID();
  const line = checkpointLine(transaction, checkpoint, before, after);
  const edits = Object.fromEntries(names.map((name3) => [name3, before[name3].equals(after[name3]) ? { sha256: digest(before[name3]) } : { before: before[name3], after: after[name3] }]));
  const bytes = Buffer.from(JSON.stringify({ version: 3, transaction, manifests: Object.fromEntries(names.map((name3) => {
    const entry = edits[name3];
    return [name3, "sha256" in entry ? entry : { before: entry.before.toString("base64"), after: entry.after.toString("base64") }];
  })), checkpoint: line }) + "\n");
  const staging = await mkdtemp3(join7(internal, "save-"));
  let published = false;
  let complete = false;
  try {
    const source = join7(staging, "journal.json");
    await writeDurably(source, bytes);
    await syncDirectory(staging);
    const path = join7(internal, "pending-save.json");
    await link(source, path);
    published = true;
    checkpoint.id = transaction;
    await syncDirectory(internal);
    const pending2 = { internal, path, ...await boundedFile(path, maximumJournalBytes) };
    await finishSave(root3, pending2, { transaction, manifests: edits, checkpoint: line });
    complete = true;
  } catch (error) {
    if (published) throw new CommittedProjectSaveError("The save was interrupted after its recovery journal was committed. Reload this book to finish saving before making more edits.", { cause: error });
    throw error;
  } finally {
    if (!published || complete) {
      try {
        await rm4(staging, { recursive: true });
      } catch (error) {
        if (published) throw new CommittedProjectSaveError("The book was saved, but its internal staging folder could not be removed. Reload the book before making more edits.", { cause: error });
        throw error;
      }
    }
  }
}
function processAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    if (code(error) === "ESRCH") return false;
    if (code(error) === "EPERM") return true;
    throw error;
  }
}
async function readOwner(path) {
  const file = await boundedFile(path, 2048);
  let value;
  try {
    value = JSON.parse(file.bytes.toString("utf8"));
  } catch {
    throw new Error("The book writer lock is invalid. Preserve " + path + " and resolve its ownership before opening the book.");
  }
  const result2 = ownerSchema.safeParse(value);
  if (!result2.success) throw new Error("The book writer lock is invalid. Preserve " + path + " and resolve its ownership before opening the book.");
  return { ...file, owner: result2.data };
}
var liveMessage = (owner2) => owner2.version === 1 ? "This book has a legacy writer lock for a live or reused process ID. Close other ImageFlow sessions and resolve the recorded ownership before reopening." : "This book is already open for editing in another ImageFlow session.";
async function ownerLive(owner2, directory2) {
  if (owner2.version === 1) return processAlive(owner2.pid);
  return (!owner2.directory || owner2.directory.device === directory2.device && owner2.directory.inode === directory2.inode) && await isLockOwnerAlive(owner2.endpoint, owner2.token);
}
var heldLocks = /* @__PURE__ */ new Set();
async function holdsProjectLock(folder) {
  const location = await realpath4(folder).catch(() => void 0);
  return !!location && [...heldLocks].some((held2) => held2.folder === location);
}
var gateGraceMs = 3e4;
async function readGateRecord(path) {
  let file;
  try {
    file = await boundedFile(path, 2048);
  } catch (error) {
    if (code(error) === "ENOENT") return "absent";
    if (code(error) !== void 0) throw error;
    return "unusable";
  }
  let value;
  try {
    value = JSON.parse(file.bytes.toString("utf8"));
  } catch {
    return "incomplete";
  }
  const result2 = ownerSchema.safeParse(value);
  return result2.success ? { owner: result2.data } : "unusable";
}
async function takeOverDeadGate(internal, gate, directoryIdentity) {
  const missing = (error) => {
    if (code(error) !== "ENOENT") throw error;
    return void 0;
  };
  const first = await lstat2(gate, { bigint: true }).catch(missing);
  if (!first) return true;
  if (!first.isDirectory()) return false;
  const recordPath = join7(gate, "owner.json");
  const record = await readGateRecord(recordPath);
  if (record === "unusable") return false;
  let dead;
  if (typeof record === "object") dead = !await ownerLive(record.owner, directoryIdentity);
  else {
    const abandoned = (time) => Math.abs(Date.now() - time) > gateGraceMs;
    const written = await lstat2(recordPath).catch(missing);
    dead = abandoned(Number(first.mtimeMs)) && (!written || abandoned(written.mtimeMs));
  }
  if (!dead) return false;
  const same5 = (info) => !!info && info.ino === first.ino && info.dev === first.dev;
  const again = await lstat2(gate, { bigint: true }).catch(missing);
  if (!again) return true;
  if (!same5(again)) return true;
  try {
    await writeFile2(join7(gate, "taken-over"), String(process.pid));
  } catch (error) {
    if (code(error) === "ENOENT") return true;
    throw error;
  }
  try {
    await fs.rename(gate, join7(internal, "writer-lock-acquire-dead-" + first.dev + "-" + first.ino + "-" + first.birthtimeNs));
  } catch (error) {
    if (!["ENOENT", "ENOTEMPTY", "EEXIST"].includes(code(error) ?? "")) throw error;
    return true;
  }
  if (typeof record === "object") await rm4(join7(internal, "writer-" + record.owner.token + ".json"), { force: true });
  await syncDirectory(internal);
  return true;
}
var ownGate = async (gate, made) => {
  const now = await lstat2(gate, { bigint: true }).catch(() => void 0);
  return !!now && !!made && now.dev === made.dev && now.ino === made.ino;
};
async function removeOwnGate(gate, made) {
  for (let attempt = 0; ; attempt++) {
    const now = await lstat2(gate, { bigint: true }).catch((error) => {
      if (code(error) !== "ENOENT") throw error;
      return void 0;
    });
    if (!now || !made || now.dev !== made.dev || now.ino !== made.ino) return;
    try {
      await rm4(gate, { recursive: true });
      return;
    } catch (error) {
      if (code(error) === "ENOENT") return;
      if (code(error) !== "ENOTEMPTY" || attempt >= 3) throw error;
    }
  }
}
async function replaceStaleLock(internal, path, mine, previous, directoryIdentity, taken, stillAtTheGate) {
  const token2 = previous.owner.token;
  let claim;
  for (let n = 0; n < 4096 && !claim; n++) {
    const name3 = join7(internal, "writer-claim-" + token2 + "-" + n + ".json");
    try {
      await link(mine, name3);
      claim = name3;
    } catch (error) {
      if (code(error) !== "EEXIST") throw error;
      const claimant = await readOwner(name3).catch((problem) => {
        if (code(problem) !== "ENOENT") throw problem;
        return void 0;
      });
      if (claimant && await ownerLive(claimant.owner, directoryIdentity)) throw taken;
    }
  }
  if (!claim) throw taken;
  try {
    await retireStaleLock(internal, path, token2, taken, stillAtTheGate);
  } catch (error) {
    await rm4(claim, { force: true }).catch(() => {
    });
    throw error;
  }
  for (const name3 of await readdir3(internal)) if (name3.startsWith("writer-claim-" + token2 + "-")) await rm4(join7(internal, name3), { force: true });
}
async function retireStaleLock(internal, path, token2, taken, stillAtTheGate) {
  const retiring = join7(internal, "writer-retiring-" + token2 + "-" + randomUUID() + ".json");
  try {
    await link(path, retiring);
  } catch (error) {
    if (code(error) === "ENOENT") throw taken;
    throw error;
  }
  try {
    const held2 = await readOwner(retiring);
    const [current, linked] = await Promise.all([lstat2(path, { bigint: true }), lstat2(retiring, { bigint: true })]);
    if (held2.owner.token !== token2 || current.ino !== linked.ino || current.dev !== linked.dev) throw taken;
    if (!await stillAtTheGate()) throw taken;
    await unlink(path);
    await syncDirectory(internal);
    await link(retiring, join7(internal, "writer-stale-" + token2 + ".json")).catch((error) => {
      if (code(error) !== "EEXIST") throw error;
    });
  } catch (error) {
    if (code(error) === "ENOENT") throw taken;
    throw error;
  } finally {
    await rm4(retiring, { force: true });
  }
}
async function sweepAcquisitionLeftovers(internal, directoryIdentity) {
  const old = (time) => Math.abs(Date.now() - time) > gateGraceMs;
  for (const name3 of await readdir3(internal)) {
    const file = join7(internal, name3);
    try {
      if (/^writer-[0-9a-f-]{36}\.json$/.test(name3)) {
        const info = await lstat2(file);
        const record = await readOwner(file).then((value) => value.owner, () => void 0);
        if (record ? !await ownerLive(record, directoryIdentity) : old(info.mtimeMs)) await rm4(file, { force: true });
      } else if (/^writer-retiring-[0-9a-f-]{36}-[0-9a-f-]{36}\.json$/.test(name3)) {
        const retired = await readOwner(file);
        if (name3.startsWith("writer-retiring-" + retired.owner.token + "-")) await link(file, join7(internal, "writer-stale-" + retired.owner.token + ".json")).catch((error) => {
          if (code(error) !== "EEXIST") throw error;
        });
        await rm4(file, { force: true });
      } else if (/^\.import-[0-9a-f-]{36}\.tmp$/.test(name3)) {
        if (old((await lstat2(file)).mtimeMs)) await rm4(file, { force: true });
      }
    } catch {
    }
  }
}
async function acquireProjectLock(folder) {
  const location = await realpath4(folder);
  const rootInfo = await stat4(location, { bigint: true });
  const directoryIdentity = { device: String(rootInfo.dev), inode: String(rootInfo.ino) };
  const identity = await sourceBookKey(location);
  const legacy = await legacyFolder(location);
  const legacyOwner = legacy && await readOwner(join7(legacy, "writer.lock")).catch((error) => {
    if (code(error) !== "ENOENT") throw error;
    return void 0;
  });
  if (legacyOwner && await ownerLive(legacyOwner.owner, directoryIdentity)) throw new Error(liveMessage(legacyOwner.owner));
  const internal = await stateFolder(location, true);
  if (!internal) throw new Error("Could not create the book lock directory.");
  const gate = join7(internal, "writer-lock-acquire");
  const gateMessage = "Book lock acquisition is in progress or was interrupted. Close other ImageFlow instances and inspect " + gate + " before retrying.";
  for (let attempt = 0; ; attempt++) {
    try {
      await mkdir3(gate, { mode: 448 });
      break;
    } catch (error) {
      if (code(error) !== "EEXIST") throw error;
      if (attempt < 3 && await takeOverDeadGate(internal, gate, directoryIdentity)) continue;
      throw new Error(gateMessage);
    }
  }
  const made = await lstat2(gate, { bigint: true }).catch(() => void 0);
  const token2 = randomUUID();
  const path = join7(internal, "writer.lock");
  const mine = join7(internal, "writer-" + token2 + ".json");
  const taken = new Error("This book is already open for editing in another ImageFlow session.");
  let owned;
  let proof;
  let displaced = false;
  try {
    try {
      const previous = await readOwner(path).catch((error) => {
        if (code(error) !== "ENOENT") throw error;
        return void 0;
      });
      if (previous && await ownerLive(previous.owner, directoryIdentity)) throw new Error(liveMessage(previous.owner));
      proof = await createLockOwner(token2);
      const owner2 = { version: 2, pid: process.pid, token: token2, endpoint: proof.endpoint, directory: directoryIdentity };
      await writeDurably(mine, JSON.stringify(owner2));
      await syncDirectory(internal);
      try {
        await link(mine, join7(gate, "owner.json"));
      } catch (error) {
        if (code(error) === "EEXIST" || code(error) === "ENOENT") throw new Error(gateMessage);
        throw error;
      }
      await syncDirectory(gate);
      if (!await ownGate(gate, made)) {
        const [there, own6] = await Promise.all([lstat2(join7(gate, "owner.json"), { bigint: true }), lstat2(mine, { bigint: true })]).catch(() => []);
        if (there && own6 && there.ino === own6.ino && there.dev === own6.dev) await rm4(join7(gate, "owner.json"), { force: true });
        throw new Error(gateMessage);
      }
      if (previous) await replaceStaleLock(internal, path, mine, previous, directoryIdentity, taken, () => ownGate(gate, made));
      try {
        await link(mine, path);
      } catch (error) {
        if (code(error) === "EEXIST") throw taken;
        throw error;
      }
      await syncDirectory(internal);
      owned = await readOwner(path);
      if (owned.owner.version !== 2 || owned.owner.token !== token2) throw taken;
    } finally {
      displaced = !await ownGate(gate, made);
      await rm4(mine, { force: true });
      await removeOwnGate(gate, made);
      await syncDirectory(internal);
    }
  } catch (error) {
    await proof?.close();
    if (displaced && ["ENOENT", "EEXIST", "EINVAL", "ENOTEMPTY"].includes(code(error) ?? "") && error.syscall) throw new Error(gateMessage);
    throw error;
  }
  await sweepAcquisitionLeftovers(internal, directoryIdentity).catch(() => {
  });
  try {
    for (const name3 of await readdir3(location)) {
      if (!/^\.imageflow-write-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.tmp$/.test(name3)) continue;
      const file = join7(location, name3);
      if ((await lstat2(file)).isFile()) await unlink(file);
    }
  } catch {
  }
  let released = false;
  const held2 = { folder: location };
  heldLocks.add(held2);
  const matchesOwner = (current2) => current2.owner.version === 2 && current2.owner.token === token2 && current2.owner.endpoint === proof.endpoint && current2.info.ino === owned.info.ino && current2.info.dev === owned.info.dev;
  const release = async () => {
    if (released) return;
    try {
      if (await directory(internal, dirname4(internal), false) === internal) {
        const current2 = await readOwner(path).catch((error) => {
          if (code(error) !== "ENOENT") throw error;
          return void 0;
        });
        if (current2 && matchesOwner(current2)) {
          await unlink(path);
          await syncDirectory(internal);
        }
      }
    } catch (error) {
      if (code(error) !== "ENOENT") {
        throw new Error("Book ownership was retired, but its writer record could not be checked or removed. Preserve the remaining lock evidence in " + internal + " before repairing this book.", { cause: error });
      }
    } finally {
      released = true;
      heldLocks.delete(held2);
      await proof.close();
    }
  };
  let current = location;
  return Object.assign(release, {
    // The lock is keyed by the book's identity, not its path, so a same-volume move leaves it where it is. Only confirm
    // that the new location is this same folder and that our lock record is still the one on disk.
    async tryRelocate(newFolder) {
      if (released) return false;
      try {
        const candidate = await realpath4(newFolder);
        const candidateInfo = await stat4(candidate, { bigint: true });
        if (String(candidateInfo.dev) !== directoryIdentity.device || String(candidateInfo.ino) !== directoryIdentity.inode) return false;
        if (await sourceBookKey(candidate) !== identity) return false;
        if (!matchesOwner(await readOwner(path))) return false;
        const previousExists = await lstat2(current).catch((error) => {
          if (code(error) !== "ENOENT") throw error;
          return void 0;
        });
        if (previousExists && await realpath4(current) !== candidate) return false;
        if (released) return false;
        current = candidate;
        held2.folder = candidate;
        return true;
      } catch {
        return false;
      }
    }
  });
}

// src/canonical-json.ts
var CanonicalJsonError = class extends TypeError {
};
var plain = (value) => {
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
};
function encode(value, indent, level, path, active3) {
  if (value === null || typeof value === "boolean" || typeof value === "string") return JSON.stringify(value);
  if (typeof value === "number") {
    if (!Number.isFinite(value)) throw new CanonicalJsonError("Cannot serialize a non-finite number at " + path + ".");
    return JSON.stringify(value);
  }
  if (typeof value !== "object") throw new CanonicalJsonError("Cannot serialize a " + typeof value + " at " + path + ".");
  if (active3.has(value)) throw new CanonicalJsonError("Cannot serialize a circular structure at " + path + ".");
  const items = Array.isArray(value) ? value : void 0;
  if (!items && !plain(value)) throw new CanonicalJsonError("Cannot serialize a non-plain object at " + path + ".");
  active3.add(value);
  const inner = level + indent;
  let parts;
  if (items) {
    parts = Array.from({ length: items.length }, (_, index) => {
      if (!(index in items) || items[index] === void 0) throw new CanonicalJsonError("Cannot serialize an undefined array item at " + path + "[" + index + "].");
      return encode(items[index], indent, inner, path + "[" + index + "]", active3);
    });
  } else {
    const record = value;
    parts = Object.keys(record).sort().filter((key) => record[key] !== void 0).map((key) => JSON.stringify(key) + (indent ? ": " : ":") + encode(record[key], indent, inner, path + "." + key, active3));
  }
  active3.delete(value);
  const [open9, close] = items ? ["[", "]"] : ["{", "}"];
  if (!parts.length) return open9 + close;
  return indent ? open9 + "\n" + inner + parts.join(",\n" + inner) + "\n" + level + close : open9 + parts.join(",") + close;
}
var canonicalJson = (value) => encode(value, "", "", "$", /* @__PURE__ */ new Set());
var canonicalJsonIndented = (value, indent = 2) => encode(value, " ".repeat(indent), "", "$", /* @__PURE__ */ new Set());

// src/source-properties.ts
var sourceColors = ["red", "yellow", "green", "blue", "purple"];
var isColor = (value) => sourceColors.includes(value);
var sourceProperties = [
  { provider: "lightroom", label: "Lightroom Classic", properties: [
    {
      id: "lightroom:rating",
      kind: "stars",
      viewLabel: "Show Stars",
      defaultVisible: true,
      inspectorLabel: "Rating",
      read: (extra) => {
        const value = extra?.rating;
        return value === 1 || value === 2 || value === 3 || value === 4 || value === 5 ? { kind: "stars", value } : void 0;
      }
    },
    {
      id: "lightroom:flag",
      kind: "flag",
      viewLabel: "Show Flags",
      defaultVisible: true,
      inspectorLabel: "Flag",
      read: (extra) => {
        const value = extra?.flag;
        return value === "pick" || value === "reject" ? { kind: "flag", value } : void 0;
      }
    },
    {
      id: "lightroom:color",
      kind: "color",
      viewLabel: "Show Color Labels",
      defaultVisible: false,
      inspectorLabel: "Color label",
      read: (extra) => {
        const value = extra?.color, label4 = extra?.colorLabel;
        if (!isColor(value)) return void 0;
        return { kind: "color", value, ...typeof label4 === "string" && label4.trim() && label4.trim().toLowerCase() !== value ? { label: label4.trim() } : {} };
      }
    }
  ] },
  { provider: "photos", label: "Apple Photos", properties: [
    {
      id: "photos:favorite",
      kind: "heart",
      viewLabel: "Show Favorites",
      defaultVisible: true,
      inspectorLabel: "Favorite",
      read: (extra) => extra?.favorite === true ? { kind: "heart" } : void 0
    }
  ] }
];
var propertiesOf = (provider) => sourceProperties.find((entry) => entry.provider === provider);
function readPhotoMarks(provider, extra) {
  return (propertiesOf(provider)?.properties ?? []).flatMap((spec) => {
    const mark = spec.read(extra);
    return mark ? [{ spec, mark }] : [];
  });
}
function declaredExtra(provider, extra) {
  const marks2 = readPhotoMarks(provider, extra);
  const result2 = {};
  for (const { mark } of marks2) {
    if (mark.kind === "stars") result2.rating = mark.value;
    else if (mark.kind === "flag") result2.flag = mark.value;
    else if (mark.kind === "heart") result2.favorite = true;
    else {
      result2.color = mark.value;
      if (mark.label) result2.colorLabel = mark.label;
    }
  }
  return result2;
}

// desktop/providers/files.ts
import { constants as constants2, watch as watchDirectory } from "node:fs";
import { randomUUID as randomUUID3 } from "node:crypto";
import { copyFile, realpath as realpath6, rm as rm5, stat as stat5 } from "node:fs/promises";
import { dirname as dirname6, extname as extname5, isAbsolute as isAbsolute4, join as join8, relative as relative3, resolve as resolve2, sep as sep3 } from "node:path";

// desktop/source-access.ts
import { randomUUID as randomUUID2 } from "node:crypto";
import { mkdir as mkdir4, realpath as realpath5, rename as rename3, writeFile as writeFile3 } from "node:fs/promises";
import { dirname as dirname5, extname as extname4 } from "node:path";
import { z as z6 } from "zod";
var grantsSchema = z6.record(z6.string(), z6.object({ path: z6.string(), accept: z6.array(z6.string()).optional(), hash: z6.string().optional() }));
var root;
var books2 = /* @__PURE__ */ new Map();
function configureSourceAccess(directory2) {
  root = directory2;
  books2.clear();
}
var SourceAccessError = class extends Error {
  code = "SOURCE_NOT_APPROVED";
};
async function accessFor(folder) {
  const identity = await sourceBookKey(folder);
  const directory2 = (await ownBookFolders(folder))?.sourceAccess ?? root;
  const key = (directory2 ?? memory) + "/" + identity;
  if (!books2.has(key)) books2.set(key, (async () => {
    let grants = {};
    if (directory2) {
      const registry2 = await readSourceRegistry(directory2, folder, identity, (value) => grantsSchema.parse(value));
      grants = registry2.entries;
      if (registry2.migrated) await saveGrants(key, grants).catch((error) => console.warn("Could not save migrated source approvals", error));
    }
    return { grants, writes: Promise.resolve() };
  })());
  return { key, book: await books2.get(key) };
}
var memory = "memory";
async function saveGrants(key, grants) {
  if (dirname5(key) === memory) return;
  await mkdir4(dirname5(key), { recursive: true });
  const temporary = key + "." + randomUUID2() + ".tmp";
  await writeFile3(temporary, JSON.stringify(grants), { flag: "wx", mode: 384 });
  await rename3(temporary, key + ".json");
}
async function approvedSource(folder, source) {
  if (!source.linked) return true;
  if (!source.key) return false;
  const { book } = await accessFor(folder);
  const grant = book.grants[source.key];
  return grant?.path === source.path && (source.kind !== "file" || !!grant.accept?.includes(extname4(source.path).toLowerCase()));
}
async function requireSourceAccess(folder, source) {
  if (!await approvedSource(folder, source)) throw new SourceAccessError("Locate this original to approve access on this Mac.");
}
async function approvedExtensions(folder, key) {
  return (await accessFor(folder)).book.grants[key]?.accept;
}
async function approveSource(folder, source, accept) {
  await approveSources(folder, [source], accept);
}
async function approveSources(folder, sources, accept) {
  const approved = {};
  for (const source of sources) {
    if (!source.linked || !source.key) throw new Error("Choose an external source to link.");
    const path = await realpath5(source.path);
    if (source.kind === "file" && !accept?.includes(extname4(path).toLowerCase())) throw new Error("Choose a file with an extension accepted by the parameter.");
    approved[source.key] = { path, ...source.kind === "file" ? { accept } : {} };
  }
  if (!sources.length) return;
  const { key, book } = await accessFor(folder);
  const task = book.writes.then(async () => {
    const grants = { ...book.grants, ...approved };
    await saveGrants(key, grants);
    book.grants = grants;
  });
  book.writes = task.catch(() => {
  });
  await task;
}
var folderKey = (path) => "folder:" + path;
async function rememberChosenFolder(folder, path) {
  if (Object.keys((await accessFor(folder)).book.grants).filter((key) => key.startsWith("folder:")).at(-1) === folderKey(path)) return;
  await changeGrants(folder, (grants) => {
    delete grants[folderKey(path)];
    const older = Object.keys(grants).filter((key) => key.startsWith("folder:"));
    for (const key of older.slice(0, Math.max(0, older.length - chosenFoldersKept + 1))) delete grants[key];
    return { ...grants, [folderKey(path)]: { path } };
  });
}
async function forgetChosenFolder(folder, path) {
  if (!(await accessFor(folder)).book.grants[folderKey(path)]) return;
  await changeGrants(folder, (grants) => {
    delete grants[folderKey(path)];
    return grants;
  });
}
var chosenFoldersKept = 8;
async function changeGrants(folder, change) {
  const { key, book } = await accessFor(folder);
  const task = book.writes.then(async () => {
    const grants = change({ ...book.grants });
    await saveGrants(key, grants);
    book.grants = grants;
  });
  book.writes = task.catch(() => {
  });
  await task;
}

// desktop/providers/files.ts
function within2(root3, path) {
  const rel = relative3(root3, path);
  return !!rel && rel !== ".." && !rel.startsWith(".." + sep3) && !isAbsolute4(rel);
}
async function originalPath(folder, source) {
  if (source.linked) {
    await requireSourceAccess(folder, source);
    if (!isAbsolute4(source.path)) throw new Error("Linked sources must name an absolute file path.");
    const actual2 = await realpath6(source.path);
    if (actual2 !== source.path) throw new SourceAccessError("The linked target changed. Locate this original again.");
    if (within2(folder, actual2)) throw new Error("A linked source must be outside the book. Use Copy into Book for internal files.");
    return actual2;
  }
  const root3 = join8(folder, sourceFolder(source.kind));
  const path = resolve2(folder, source.path);
  if (isAbsolute4(source.path) || !within2(root3, path)) throw new Error("Source must be inside " + sourceFolder(source.kind) + "/.");
  const actual = await realpath6(path);
  if (!within2(root3, actual)) throw new Error("Source points outside " + sourceFolder(source.kind) + "/.");
  return actual;
}
function fileFailure(error, source) {
  if (error instanceof SourceAccessError) return { state: "unapproved", problem: error.message };
  const code2 = error.code;
  const state = code2 === "ENOENT" || code2 === "ENOTDIR" ? "missing" : code2 === "EACCES" || code2 === "EPERM" ? "denied" : "unreadable";
  return { state, problem: state === "missing" ? (source.linked ? "Original missing: " : "Missing book file: ") + source.path : state === "denied" ? "Access denied" : "Original unavailable: " + (error instanceof Error ? error.message : String(error)) };
}
var maximumSize = (source) => source.kind === "photo" ? source.linked ? 50 : void 0 : source.kind === "markdown" ? 5 : 20;
async function observeFile(folder, source) {
  try {
    const file = await originalPath(folder, source);
    const info = await stat5(file, { bigint: true });
    if (source.kind === "markdown" && extname5(source.path).toLowerCase() !== ".md") throw new Error("Expected a Markdown (.md) file.");
    const maximum = maximumSize(source);
    if (!info.isFile() || maximum && info.size > BigInt(maximum * 1024 * 1024)) throw new Error(`Expected a regular file${maximum ? ` up to ${maximum} MB` : ""}.`);
    return { state: "available", revisions: { revision: fileStamp(info) }, modified: new Date(Number(info.mtimeMs)).toISOString(), file };
  } catch (error) {
    return fileFailure(error, source);
  }
}
async function cloneFile(folder, source, staging) {
  const before = await observeFile(folder, source);
  if (before.state !== "available") return before;
  const file = join8(staging, randomUUID3() + ".tmp");
  try {
    await copyFile(before.file, file, constants2.COPYFILE_FICLONE | constants2.COPYFILE_EXCL);
  } catch (error) {
    await rm5(file, { force: true });
    return fileFailure(error, source);
  }
  const after = await observeFile(folder, source);
  if (after.state !== "available") {
    await rm5(file, { force: true });
    return after;
  }
  return { file, before: before.revisions, after: after.revisions };
}
var photoSource = ({ id: id2, locator }) => ({ key: "photo:" + id2, kind: "photo", path: locator.path, linked: locator.provider === "linked" });
async function* clonePhotos(folder, refs, { staging, signal }) {
  for (const ref of refs) {
    if (signal.aborted) return;
    yield { id: ref.id, ...await cloneFile(folder, photoSource(ref), staging) };
  }
}
var observePhotos = (folder, refs) => Promise.all(refs.map((ref) => observeFile(folder, photoSource(ref))));
var fileRepairs = (state) => state === "offline" || state === "needs-sign-in" ? [] : ["locate", "locate-folder"];
var packageProvider = {
  provider: "package",
  observe: observePhotos,
  materialize: clonePhotos,
  // The book folder is the host's, and its own watcher covers `photos/`.
  watch: () => () => {
  },
  repairs: fileRepairs
};
var pollInterval = 1500;
var retryInterval = 1e4;
function watchLinkedFiles(folder, files, changed) {
  if (!files.length) return () => {
  };
  const stamps = new Map(files.flatMap(({ id: id2, known }) => known ? [[id2, known]] : []));
  const unavailable2 = new Set(files.filter(({ known }) => !known).map(({ id: id2 }) => id2));
  const retryAt = /* @__PURE__ */ new Map();
  const watchers = /* @__PURE__ */ new Map();
  let stopped = false;
  let scanning = false;
  let again = false;
  const scan = async () => {
    if (stopped) return;
    if (scanning) {
      again = true;
      return;
    }
    scanning = true;
    try {
      const moved = [];
      for (const { id: id2, source } of files) {
        const stamp = await stat5(source.path, { bigint: true }).then(fileStamp, () => "");
        const previous = stamps.get(id2);
        stamps.set(id2, stamp);
        if (previous !== void 0 && previous !== stamp) {
          moved.push(id2);
          continue;
        }
        if (!unavailable2.has(id2) || Date.now() <= (retryAt.get(id2) ?? 0)) continue;
        retryAt.set(id2, Date.now() + retryInterval);
        if ((await observeFile(folder, source)).state === "available") {
          unavailable2.delete(id2);
          moved.push(id2);
        }
      }
      if (stopped) return;
      for (const directory2 of new Set(files.map(({ source }) => dirname6(source.path)))) {
        if (watchers.has(directory2)) continue;
        try {
          const watcher = watchDirectory(directory2, (_event, name3) => {
            if (!name3 || files.some(({ source }) => source.path === join8(directory2, String(name3)))) void scan();
          });
          watcher.on("error", () => {
            watcher.close();
            watchers.delete(directory2);
          });
          watchers.set(directory2, watcher);
        } catch {
        }
      }
      if (moved.length) changed(moved);
    } finally {
      scanning = false;
      if (again) {
        again = false;
        void scan();
      }
    }
  };
  const timer2 = setInterval(() => void scan(), pollInterval);
  timer2.unref();
  void scan();
  return () => {
    stopped = true;
    clearInterval(timer2);
    for (const watcher of watchers.values()) watcher.close();
    watchers.clear();
  };
}
var linkedProvider = {
  provider: "linked",
  observe: observePhotos,
  materialize: clonePhotos,
  watch: (folder, refs, changed) => watchLinkedFiles(folder, refs.map((ref) => ({ id: ref.id, source: photoSource(ref), known: ref.known?.revision })), changed),
  repairs: fileRepairs
};

// desktop/providers/index.ts
var providers = /* @__PURE__ */ new Map([
  ["package", packageProvider],
  ["linked", linkedProvider]
]);
function providerOf(locator) {
  const provider = providers.get(locator.provider);
  if (!provider) throw new Error("This photo names no source this version of ImageFlow can read.");
  return provider;
}
function registerProvider(provider) {
  if (providers.has(provider.provider)) throw new Error("The source provider " + provider.provider + " is registered already.");
  providers.set(provider.provider, provider);
  return () => {
    if (providers.get(provider.provider) === provider) providers.delete(provider.provider);
  };
}

// desktop/provided-photos.ts
import { createHash as createHash4 } from "node:crypto";
import { mkdir as mkdir5, mkdtemp as mkdtemp4, readFile as readFile3, realpath as realpath7, rm as rm6 } from "node:fs/promises";
import { join as join9 } from "node:path";

// src/asset-facts.ts
import { z as z7 } from "zod";
var assetsMetaFile = "assets-meta.json";
var captureTime = z7.object({ dateTime: z7.string(), offset: z7.string().nullable() });
var object2 = (shape) => z7.looseObject(shape);
var providedFieldNames = ["title", "caption", "credit", "altText"];
var providedSchema = object2(Object.fromEntries(providedFieldNames.map((field) => [field, z7.string().optional()])));
var assetFactSchema = object2({
  /**
   * SHA-256 of the original's bytes, as hex. For a photo without a file (ADR 0011), of its stored preview's bytes
   * without their metadata segments: what the proxy store keys it by.
   */
  digest: z7.string().regex(/^[a-f0-9]{64}$/),
  width: z7.number().int().positive(),
  height: z7.number().int().positive(),
  captured: captureTime.optional(),
  location: z7.object({ latitude: z7.number(), longitude: z7.number() }).optional(),
  camera: z7.object({ make: z7.string().optional(), model: z7.string().optional() }).optional(),
  /** When this replica last observed the original at this digest, as an ISO instant. */
  verified: z7.iso.datetime(),
  /**
   * For a photo without a file: the provider's two tokens (desktop/source-provider.ts) its stored facts and preview
   * were read at. The host hands them back to the provider and compares them; it never reads them.
   */
  revisions: object2({ revision: z7.string(), contentRevision: z7.string().optional() }).optional(),
  /** For a photo without a file: its provider's title, caption, credit and alt text. */
  provided: providedSchema.optional(),
  /**
   * For a photo without a file: what its provider keeps with the fact. The host reads the keys the provider declares in
   * src/source-properties.ts (its curation marks, ADR 0014), through those specs only; every other key is the provider's own.
   */
  extra: z7.record(z7.string(), z7.unknown()).optional()
});
var assetsMetaVersion = 1;
var assetsMetaSchema = object2({ version: z7.literal(assetsMetaVersion), assets: z7.record(z7.string(), assetFactSchema) });

// desktop/proxy-store.ts
var maximumBytes = 16 * 1024 * 1024;
var configured2;
function proxyStore() {
  return configured2?.catch(() => void 0) ?? Promise.resolve(void 0);
}

// desktop/provided-photos.ts
var jpegMetadata = /* @__PURE__ */ new Set([225, 254]);
var pngMetadata = /* @__PURE__ */ new Set(["tEXt", "zTXt", "iTXt", "tIME", "eXIf"]);
var pngSignature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
function strippedPreview(input) {
  const bytes = Buffer.from(input.buffer, input.byteOffset, input.byteLength);
  if (bytes[0] === 255 && bytes[1] === 216) {
    const kept = [bytes.subarray(0, 2)];
    let at = 2;
    while (at < bytes.length) {
      if (bytes[at] !== 255) throw new Error("The preview is not a whole JPEG image.");
      let marker = at + 1;
      while (bytes[marker] === 255) marker++;
      const code2 = bytes[marker];
      if (code2 === void 0) throw new Error("The preview is not a whole JPEG image.");
      if (code2 === 218 || code2 === 217) {
        kept.push(bytes.subarray(at));
        break;
      }
      if (code2 === 1 || code2 >= 208 && code2 <= 215) {
        kept.push(bytes.subarray(at, marker + 1));
        at = marker + 1;
        continue;
      }
      if (marker + 2 >= bytes.length) throw new Error("The preview is not a whole JPEG image.");
      const length = bytes.readUInt16BE(marker + 1);
      const end = marker + 1 + length;
      if (length < 2 || end > bytes.length) throw new Error("The preview is not a whole JPEG image.");
      if (!jpegMetadata.has(code2)) kept.push(bytes.subarray(at, end));
      at = end;
    }
    return Buffer.concat(kept);
  }
  if (bytes.subarray(0, 8).equals(pngSignature)) {
    const kept = [pngSignature];
    let at = 8;
    while (at < bytes.length) {
      if (at + 12 > bytes.length) throw new Error("The preview is not a whole PNG image.");
      const end = at + 12 + bytes.readUInt32BE(at);
      if (end > bytes.length) throw new Error("The preview is not a whole PNG image.");
      const type = bytes.toString("latin1", at + 4, at + 8);
      if (!pngMetadata.has(type)) kept.push(bytes.subarray(at, end));
      at = end;
      if (type === "IEND") break;
    }
    return Buffer.concat(kept);
  }
  throw new Error("A preview must be a JPEG or PNG image.");
}
var contentKey = (revisions) => revisions.contentRevision ?? revisions.revision;
var instantOf = (captured) => captured?.offset ? new Date(captured.dateTime + captured.offset).getTime() : NaN;
function ownOffsetKept(previous, { captured, extra }) {
  if (extra?.offsetGuessed !== true || !captured || !previous?.captured || previous.extra?.offsetGuessed === true) return { captured, extra };
  const instant = instantOf(captured);
  if (!Number.isFinite(instant) || instant !== instantOf(previous.captured)) return { captured, extra };
  const { offsetGuessed: _guessed, ...own6 } = extra;
  return { captured: previous.captured, extra: own6 };
}
var factOf = (facts, id2, digest3, { facts: reported, revisions }, verified) => {
  const { width, height, location, camera, provided } = reported;
  const { captured, extra } = ownOffsetKept(facts.get(id2), reported);
  return facts.provide(id2, { digest: digest3, width, height, captured, location, camera, revisions, provided, extra, ...verified ? { verified } : {} }) === void 0 ? void 0 : facts.get(id2);
};
var invalidFacts = "Original unavailable: The source reported facts ImageFlow cannot use.";
var usable = ({ facts: { width, height, captured, location, camera, provided, extra }, revisions }) => assetFactSchema.safeParse({ digest: "0".repeat(64), width, height, captured, location, camera, revisions, provided, extra, verified: (/* @__PURE__ */ new Date()).toISOString() }).success;
var queues = /* @__PURE__ */ new Map();
function serialized(folder, task) {
  const run3 = (queues.get(folder) ?? Promise.resolve()).then(task, task);
  const settled = run3.catch(() => {
  });
  queues.set(folder, settled);
  void settled.then(() => {
    if (queues.get(folder) === settled) queues.delete(folder);
  });
  return run3;
}
var previewEdge = 1400;
async function compactPreview(input) {
  const stripped = strippedPreview(input);
  const image = sharp_runtime_default(stripped, { failOn: "error" });
  const { hasAlpha } = await image.metadata();
  const sized = image.resize({ width: previewEdge, height: previewEdge, fit: "inside", withoutEnlargement: true }).keepIccProfile();
  const compact = await (hasAlpha ? sized.png({ compressionLevel: 9 }) : sized.jpeg({ quality: 82, mozjpeg: true, chromaSubsampling: "4:2:0" })).toBuffer();
  return compact.length < stripped.length ? compact : stripped;
}
var background = /* @__PURE__ */ new Map();
var provisionalFact = ({ facts: { width, height, captured, location, camera, provided, extra }, revisions }) => assetFactSchema.safeParse({ digest: "0".repeat(64), width, height, captured, location, camera, revisions, provided, extra, verified: (/* @__PURE__ */ new Date(0)).toISOString() }).data;
function outOfDateFact(facts, previous, { ref, facts: reported, revisions }) {
  if (!revisions.contentRevision) return void 0;
  const fact = factOf(facts, ref.id, previous.digest, { facts: { ...reported, width: previous.width, height: previous.height }, revisions: { revision: revisions.revision } }, previous.verified);
  return fact && { state: "available", fact, previous, outOfDate: true, change: previous.revisions?.revision === revisions.revision ? "unchanged" : "metadata" };
}
var compressions = 8;
var smallestKept = 1e3;
var largestKept = previewEdge * 2;
async function refreshProvided(folder, provider, refs, observed, facts, options2) {
  const later = options2.previews === "background" || options2.previews === "none" ? background.get(folder) : void 0;
  if (later || options2.previews === "held" || options2.previews === "none") {
    const outcomes = /* @__PURE__ */ new Map();
    const missing = await recordReported(refs, observed, facts, outcomes, await proxyStore(), options2.again, options2.previews);
    if (later || options2.previews === "none") {
      for (const { reported } of missing) {
        const problem = later?.problem({ id: reported.ref.id, key: contentKey(reported.revisions) });
        const fact = provisionalFact(reported);
        outcomes.set(reported.ref.id, problem !== void 0 || !fact ? { state: "unreadable", problem: problem ?? invalidFacts } : { state: "pending", fact });
      }
      if (!later || options2.previews === "none") return outcomes;
      const wanted = [...missing.map(({ reported }) => reported), ...refs.flatMap((ref, index) => {
        const result2 = observed[index], outcome = outcomes.get(ref.id);
        return outcome?.state === "available" && outcome.outOfDate && result2.state === "available" ? [{ ref, revisions: result2.revisions }] : [];
      })].map(({ ref, revisions }) => ({ id: ref.id, key: contentKey(revisions) }));
      if (wanted.length) later.wanted(wanted);
      return outcomes;
    }
    if (!missing.length) return outcomes;
    const asked = new Set(missing.map(({ reported }) => reported.ref.id));
    const indexes = refs.flatMap((ref, index) => asked.has(ref.id) ? [index] : []);
    for (const [id2, outcome] of await refreshProvided(folder, provider, indexes.map((index) => refs[index]), indexes.map((index) => observed[index]), facts, { ...options2, previews: void 0 })) outcomes.set(id2, outcome);
    return outcomes;
  }
  return serialized(folder, () => fetchPreviews(folder, provider, refs, observed, facts, options2));
}
async function recordReported(refs, observed, facts, outcomes, store, again, previews) {
  const wanted = [];
  for (const [index, ref] of refs.entries()) {
    const result2 = observed[index];
    if (result2.state !== "available") {
      outcomes.set(ref.id, { state: result2.state, problem: result2.problem });
      continue;
    }
    if (!result2.facts) continue;
    const reported = { ref, facts: result2.facts, revisions: result2.revisions };
    const failed = (problem) => outcomes.set(ref.id, { state: "unreadable", problem, ...facts.get(ref.id) ? { fact: facts.get(ref.id) } : {} });
    if (!usable(reported)) {
      failed(invalidFacts);
      continue;
    }
    let previous = facts.get(ref.id), held2 = false;
    for (let looked, first = true; first || looked !== previous; first = false) {
      looked = previous;
      held2 = !!previous && !!await store?.path(previous.digest);
      previous = facts.get(ref.id);
    }
    if (!again && held2 && previous.revisions && contentKey(previous.revisions) === contentKey(result2.revisions)) {
      const fact = factOf(facts, ref.id, previous.digest, reported);
      if (!fact) failed(invalidFacts);
      else outcomes.set(ref.id, { state: "available", fact, previous, change: previous.revisions.revision === result2.revisions.revision ? "unchanged" : "metadata" });
      continue;
    }
    const stale = previews && held2 ? outOfDateFact(facts, previous, reported) : void 0;
    if (stale) outcomes.set(ref.id, stale);
    else wanted.push({ reported, held: held2, rendering: again ? "always" : held2 && result2.revisions.contentRevision ? "never" : "fallback" });
  }
  return wanted;
}
async function fetchPreviews(folder, provider, refs, observed, facts, { staging, signal = new AbortController().signal, again: remake, settled }) {
  const outcomes = /* @__PURE__ */ new Map();
  const store = await proxyStore();
  const failedOutcome = ({ ref }, problem) => ({ state: "unreadable", problem, ...facts.get(ref.id) ? { fact: facts.get(ref.id) } : {} });
  const wanted = await recordReported(refs, observed, facts, outcomes, store, remake, void 0);
  if (!wanted.length) return outcomes;
  let done = 0;
  const finished = /* @__PURE__ */ new Set();
  const settle = ({ ref: { id: id2 } }, outcome) => {
    outcomes.set(id2, outcome);
    if (!finished.has(id2)) {
      finished.add(id2);
      done++;
    }
    settled?.(id2, outcome, done, wanted.length);
  };
  const failed = (reported, problem) => settle(reported, failedOutcome(reported, problem));
  if (!store) {
    for (const { reported } of wanted) failed(reported, "Preview unavailable: ImageFlow has no proxy store.");
    return outcomes;
  }
  if (!provider.preview) {
    for (const { reported } of wanted) failed(reported, "Preview unavailable: The source provides no previews.");
    return outcomes;
  }
  await mkdir5(staging, { recursive: true });
  const directory2 = await mkdtemp4(join9(await realpath7(staging), "previews-"));
  const keep = ({ reported, held: held2 }, problem) => {
    const previous = facts.get(reported.ref.id);
    const stored = outcomes.get(reported.ref.id);
    if (held2 && stored?.state === "available" && !stored.outOfDate && stored.fact === previous) {
      settle(reported, stored);
      return;
    }
    const stale = held2 && previous && (previous.revisions && contentKey(previous.revisions) === contentKey(reported.revisions) ? { state: "available", fact: previous, previous, change: "unchanged" } : outOfDateFact(facts, previous, reported));
    settle(reported, stale ? { ...stale, problem } : failedOutcome(reported, problem));
  };
  try {
    let pending2 = wanted;
    const changedOnce = /* @__PURE__ */ new Set();
    while (pending2.length && !signal.aborted) {
      const next = [];
      for (const rendering of ["fallback", "never", "always"]) {
        const group = pending2.filter((entry) => entry.rendering === rendering);
        if (!group.length || signal.aborted) {
          next.push(...signal.aborted ? group : []);
          continue;
        }
        const byId = new Map(group.map((entry) => [entry.reported.ref.id, entry]));
        const changed = [];
        const take = async (entry, result2) => {
          const { reported } = entry, { ref } = reported;
          try {
            if (result2.before.revision !== result2.after.revision || contentKey(result2.before) !== contentKey(result2.after)) {
              if (!changedOnce.has(ref.id)) {
                changedOnce.add(ref.id);
                changed.push({ ...entry, reported: { ...reported, revisions: result2.after } });
              } else keep(entry, "Preview unavailable: The photo changed while its preview was made.");
              return;
            }
            const input = await readFile3(result2.file);
            const previous = facts.get(ref.id);
            const { width = 0, height = 0 } = result2.kept ? await sharp_runtime_default(input).metadata() : {};
            const first = entry.first === void 0 ? previous ?? null : entry.first;
            if (result2.kept && !result2.sized && Math.max(width, height) > largestKept) {
              if (entry.held) keep(entry, "Preview unavailable: The source answered with a provisional picture.");
              next.push({ ...entry, first, rendering: "always" });
              return;
            }
            const small = result2.kept && Math.max(width, height) < Math.min(smallestKept, Math.max(reported.facts.width, reported.facts.height));
            const bytes = await compactPreview(input);
            const digest3 = createHash4("sha256").update(bytes).digest("hex");
            const moved = !!previous?.revisions && contentKey(previous.revisions) !== contentKey(result2.after);
            if (result2.kept && entry.held && moved && digest3 === previous.digest) {
              keep(entry, "Preview unavailable: The source still shows the photo before its latest edit.");
              next.push({ ...entry, first, rendering: "always" });
              return;
            }
            await store.put(digest3, bytes);
            const fact = factOf(facts, ref.id, digest3, { facts: reported.facts, revisions: result2.after });
            if (!fact) {
              failed(reported, invalidFacts);
              return;
            }
            settle(reported, { state: "available", fact, ...first ? { previous: first } : {}, change: first?.digest === digest3 ? first.revisions?.revision === result2.after.revision ? "unchanged" : "metadata" : "content" });
            if (small) next.push({ ...entry, held: true, first, rendering: "always" });
          } catch (error) {
            keep({ ...entry, held: false }, "Preview unavailable: " + (error instanceof Error ? error.message : String(error)));
          } finally {
            await rm6(result2.file, { force: true });
          }
        };
        const running = /* @__PURE__ */ new Set();
        try {
          for await (const result2 of provider.preview(folder, group.map(({ reported: { ref, revisions } }) => ({ ...ref, known: revisions })), { staging: directory2, signal, rendering })) {
            const entry = byId.get(result2.id);
            if (!entry) continue;
            byId.delete(result2.id);
            if ("deferred" in result2) {
              keep(entry, "Preview unavailable: The source has no preview of this photo now.");
              continue;
            }
            if (!("file" in result2)) {
              if (rendering === "always" && entry.held && result2.state === "unreadable") keep(entry, result2.problem);
              else settle(entry.reported, { state: result2.state, problem: result2.problem });
              continue;
            }
            const task = take(entry, result2).finally(() => running.delete(task));
            running.add(task);
            if (running.size >= compressions) await Promise.race(running);
          }
        } finally {
          await Promise.all(running);
        }
        for (const entry of byId.values()) keep({ ...entry, held: entry.held && rendering === "always" }, "Preview unavailable: The source produced no preview.");
        if (changed.length && !signal.aborted) next.push(...await reobserved(provider, folder, changed, settle));
        else next.push(...changed);
      }
      pending2 = next;
    }
    for (const entry of pending2) keep(entry, "Preview unavailable: The preview was cancelled.");
  } catch (error) {
    for (const { reported } of wanted) if (!outcomes.has(reported.ref.id)) failed(reported, "Preview unavailable: " + (error instanceof Error ? error.message : String(error)));
  } finally {
    await rm6(directory2, { recursive: true, force: true });
  }
  return outcomes;
}
async function reobserved(provider, folder, pending2, unavailable2) {
  let results2;
  try {
    results2 = await provider.observe(folder, pending2.map(({ reported: { ref } }) => ref));
  } catch (error) {
    results2 = pending2.map(() => ({ state: "unreadable", problem: "Original unavailable: " + (error instanceof Error ? error.message : String(error)) }));
  }
  return pending2.flatMap((entry, index) => {
    const result2 = results2[index], { reported } = entry;
    if (result2?.state === "available" && result2.facts && usable({ facts: result2.facts, revisions: result2.revisions })) return [{ ...entry, reported: { ...reported, facts: result2.facts, revisions: result2.revisions } }];
    if (result2?.state === "available" && result2.facts) {
      unavailable2(reported, { state: "unreadable", problem: invalidFacts });
      return [];
    }
    unavailable2(reported, result2 && result2.state !== "available" ? { state: result2.state, problem: result2.problem } : { state: "unreadable", problem: "Preview unavailable: The source no longer reports this photo." });
    return [];
  });
}

// desktop/materialized-photos.ts
import { rm as rm7 } from "node:fs/promises";

// src/parameters.ts
import { z as z8 } from "zod";

// src/formatted-text.ts
var marks = ["bold", "italic", "strike"];
var space = (ch) => ch === void 0 || /\s/.test(ch);
var escapable = (ch) => ch === "*" || ch === "~" || ch === "\\";
function tokenize(source) {
  const tokens2 = [];
  let text3 = "";
  const flush = () => {
    if (text3) tokens2.push({ kind: "text", text: text3 });
    text3 = "";
  };
  for (let i = 0; i < source.length; ) {
    const ch = source[i];
    if (ch === "\\" && escapable(source[i + 1])) {
      text3 += source[i + 1];
      i += 2;
      continue;
    }
    if (ch !== "*" && ch !== "~") {
      text3 += ch;
      i++;
      continue;
    }
    let end = i;
    while (source[end] === ch) end++;
    const length = end - i;
    if (ch === "*" ? length > 3 : length !== 2) {
      text3 += source.slice(i, end);
      i = end;
      continue;
    }
    flush();
    tokens2.push({ kind: "delim", char: ch, length, canOpen: !space(source[end]), canClose: i > 0 && !space(source[i - 1]), close: [], open: [], literal: 0 });
    i = end;
  }
  flush();
  return tokens2;
}
function parseFormatted(source) {
  const tokens2 = tokenize(source);
  const openers = [];
  const stacks = { "*": [], "~": [] };
  const matched = /* @__PURE__ */ new Set();
  for (const token2 of tokens2) {
    if (token2.kind !== "delim") continue;
    const stack = stacks[token2.char];
    let remaining = token2.length;
    const close = (length) => {
      const at = stack.findLastIndex((id3) => openers[id3].length === length);
      if (at < 0) return false;
      const [id2] = stack.splice(at, 1);
      matched.add(id2);
      token2.close.push(id2);
      remaining -= length;
      return true;
    };
    if (token2.canClose && !close(remaining) && remaining === 3) {
      const nearest = [1, 2].sort((a, b) => stack.findLastIndex((id2) => openers[id2].length === b) - stack.findLastIndex((id2) => openers[id2].length === a));
      nearest.forEach(close);
    }
    if (remaining > 0 && token2.canOpen) {
      for (const length of remaining === 3 ? [2, 1] : [remaining]) {
        openers.push({ char: token2.char, length });
        token2.open.push(openers.length - 1);
        stack.push(openers.length - 1);
      }
      remaining = 0;
    }
    token2.literal = remaining;
  }
  const markOf = (id2) => openers[id2].char === "~" ? "strike" : openers[id2].length === 2 ? "bold" : "italic";
  const depth = { bold: 0, italic: 0, strike: 0 };
  const segments = [];
  const push = (text3) => {
    if (text3) segments.push({ text: text3, bold: depth.bold > 0, italic: depth.italic > 0, strike: depth.strike > 0 });
  };
  for (const token2 of tokens2) {
    if (token2.kind === "text") {
      push(token2.text);
      continue;
    }
    for (const id2 of token2.close) depth[markOf(id2)]--;
    push(token2.char.repeat(token2.literal));
    for (const id2 of token2.open) {
      if (matched.has(id2)) depth[markOf(id2)]++;
      else push(token2.char.repeat(openers[id2].length));
    }
  }
  return mergeSegments(segments);
}
function plainFormatted(source) {
  return parseFormatted(source).map(({ text: text3 }) => text3).join("");
}
var sameMarks = (a, b) => marks.every((mark) => a[mark] === b[mark]);
function mergeSegments(segments) {
  const merged = [];
  for (const segment of segments) {
    if (!segment.text) continue;
    const last = merged[merged.length - 1];
    if (last && sameMarks(last, segment)) last.text += segment.text;
    else merged.push({ ...segment });
  }
  return merged;
}

// src/parameters.ts
var label3 = z8.string().trim().min(1);
var color = z8.string().regex(/^#[0-9a-f]{6}$/i);
var date = z8.iso.date();
var extension = z8.string().regex(/^\.[a-z0-9]{1,10}$/, "Use lowercase file extensions such as .gpx.");
var maxParameterDescription = 1e3;
var description = z8.string().trim().min(1).max(maxParameterDescription).optional();
var common = { label: label3, description };
var numeric = { min: z8.number().optional(), max: z8.number().optional(), step: z8.number().positive().optional(), unit: z8.string().optional() };
var scalarParameterOptions = [
  // `shows`: on a photo box, this says whether the box prints that field of its photo, so the app can offer the field beside
  // it and switch it on for the first caption (UI-014). Elsewhere it has no meaning.
  z8.object({ ...common, type: z8.literal("boolean"), default: z8.boolean(), shows: z8.literal("caption").optional() }),
  // `markdown: 'inline'` lets the value carry **bold** and *italic* (src/formatted-text.ts). Opt-in, so plain strings
  // never change meaning; `maxLength` then counts the visible characters, not the markers.
  z8.object({
    ...common,
    type: z8.literal("string"),
    default: z8.string(),
    multiline: z8.boolean().optional(),
    maxLength: z8.int().nonnegative().optional(),
    placeholder: z8.string().optional(),
    markdown: z8.literal("inline").optional()
  }),
  z8.object({ ...common, ...numeric, type: z8.literal("integer"), default: z8.int() }),
  z8.object({ ...common, ...numeric, type: z8.literal("number"), default: z8.number() }),
  z8.object({ ...common, type: z8.literal("enum"), default: z8.string(), options: z8.array(z8.string()).min(1), labels: z8.record(z8.string(), z8.string()).optional() }),
  z8.object({ ...common, type: z8.literal("color"), default: color }),
  z8.object({ ...common, type: z8.literal("date"), default: date, min: date.optional(), max: date.optional(), precision: z8.enum(["day", "month"]).optional() }),
  // A file the user adds to the project. The value is its ID in the project's `files` registry, or '' when none is
  // assigned, which is always allowed. `accept` lists the extensions offered when choosing a file.
  z8.object({ ...common, type: z8.literal("file"), default: z8.literal(""), accept: z8.array(extension).min(1) })
];
var validDefault = (param) => isParameterValue(param, param.default);
var defaultMessage = "Default must satisfy the parameter constraints.";
var scalarParameterSchema = z8.discriminatedUnion("type", scalarParameterOptions).refine(validDefault, defaultMessage);
var itemField = identifier.refine((key) => key !== "id", "id is the item's own ID; give the field another name.");
var scalarValue = z8.union([z8.string(), z8.boolean(), z8.number()]);
var listOption = z8.object({
  ...common,
  type: z8.literal("list"),
  item: z8.record(itemField, scalarParameterSchema).refine((fields) => Object.keys(fields).length > 0, "A list item needs at least one field."),
  min: z8.int().nonnegative().optional(),
  max: z8.int().positive().optional(),
  default: z8.array(z8.record(z8.string(), scalarValue))
}).refine(({ min, max }) => min === void 0 || max === void 0 || min <= max, "A list's min cannot be more than its max.");
var parameterSchema = z8.discriminatedUnion("type", [...scalarParameterOptions, listOption]).refine(validDefault, defaultMessage);
var parametersSchema = z8.record(identifier, parameterSchema).default({});
var own2 = (record, key) => Object.hasOwn(record, key) ? record[key] : void 0;
var isRecord = (value) => !!value && typeof value === "object" && !Array.isArray(value);
function listProblems(param, value) {
  if (!Array.isArray(value)) return ["is not a list of items"];
  const problems = [];
  if (value.length < (param.min ?? 0)) problems.push("has " + value.length + " items; it needs at least " + param.min);
  if (param.max !== void 0 && value.length > param.max) problems.push("has " + value.length + " items; it allows at most " + param.max);
  const seen = /* @__PURE__ */ new Set();
  value.forEach((item, index) => {
    const name3 = "item " + (index + 1);
    if (!isRecord(item)) {
      problems.push(name3 + " is not an object");
      return;
    }
    if (typeof item.id !== "string" || !identifier.safeParse(item.id).success) problems.push(name3 + " has no valid id");
    else if (seen.has(item.id)) problems.push(name3 + " repeats the id " + item.id);
    else seen.add(item.id);
    for (const [key, field] of Object.entries(item)) {
      if (key === "id") continue;
      const declared = own2(param.item, key);
      if (!declared) problems.push(name3 + " has a field " + key + " the list does not declare");
      else if (!isParameterValue(declared, field)) problems.push(name3 + " \xB7 " + declared.label + " has a value the template does not allow");
    }
  });
  return problems;
}
function isParameterValue(param, value) {
  if (param.type === "list") return listProblems(param, value).length === 0;
  if (param.type === "boolean") return typeof value === "boolean";
  if (param.type === "number" || param.type === "integer") {
    return typeof value === "number" && Number.isFinite(value) && (param.type !== "integer" || Number.isInteger(value)) && value >= (param.min ?? -Infinity) && value <= (param.max ?? Infinity);
  }
  if (typeof value !== "string") return false;
  switch (param.type) {
    case "string":
      return param.maxLength === void 0 || (param.markdown ? plainFormatted(value) : value).length <= param.maxLength;
    case "enum":
      return param.options.includes(value);
    case "color":
      return color.safeParse(value).success;
    case "date":
      return date.safeParse(value).success && (!param.min || value >= param.min) && (!param.max || value <= param.max);
    // Any ID is a valid value: a reference to a file that is gone is kept and reported, not replaced.
    case "file":
      return value === "" || identifier.safeParse(value).success;
  }
}
function parameter(type) {
  return (options2) => ({ ...options2, type });
}
function listParameter(options2) {
  const items = options2.default ?? [];
  const taken = new Set(items.map(({ id: id2 }) => id2));
  const positional = (index) => {
    let id2 = "item" + (index + 1);
    for (let n = 2; taken.has(id2); n++) id2 = "item" + (index + 1) + "-" + n;
    taken.add(id2);
    return id2;
  };
  const declared = { ...options2, type: "list", default: items.map((item, index) => ({ ...item, id: typeof item.id === "string" ? item.id : positional(index) })) };
  return declared;
}
function enumParameter(options2) {
  return Array.isArray(options2.options) ? { ...options2, type: "enum" } : {
    label: options2.label,
    ...options2.description !== void 0 ? { description: options2.description } : {},
    type: "enum",
    default: options2.default,
    options: Object.keys(options2.options),
    labels: { ...options2.options }
  };
}
var p = {
  boolean: parameter("boolean"),
  string: parameter("string"),
  integer: parameter("integer"),
  number: parameter("number"),
  enum: enumParameter,
  color: parameter("color"),
  date: parameter("date"),
  // A file parameter starts unassigned.
  file: (options2) => ({ ...options2, type: "file", default: "" }),
  list: listParameter
};
function resolveList(param, value) {
  const items = (source) => {
    const seen = /* @__PURE__ */ new Set();
    return source.flatMap((item) => {
      if (!isRecord(item) || typeof item.id !== "string" || !identifier.safeParse(item.id).success || seen.has(item.id)) return [];
      seen.add(item.id);
      return [{ id: item.id, ...Object.fromEntries(Object.entries(param.item).map(([key, field]) => [key, isParameterValue(field, item[key]) ? item[key] : field.default])) }];
    });
  };
  const resolved = Array.isArray(value) ? items(value) : void 0;
  if (resolved && resolved.length >= (param.min ?? 0) && resolved.length <= (param.max ?? Infinity)) return resolved;
  return items(param.default);
}
function resolveValue(param, value) {
  if (param.type === "list") return resolveList(param, value);
  return isParameterValue(param, value) ? value : param.default;
}
function resolveParams(schema, values2) {
  return Object.fromEntries(Object.entries(schema).map(([id2, param]) => [id2, resolveValue(param, own2(values2, id2))]));
}
var captionSwitch = (parameters2) => Object.keys(parameters2 ?? {}).find((key) => {
  const param = parameters2[key];
  return param.type === "boolean" && param.shows === "caption";
});

// src/format.ts
import { z as z10 } from "zod";

// src/compact-controls.ts
function compactParameter(param) {
  return param.type === "boolean" || param.type === "integer" || param.type === "number" || param.type === "enum" && param.options.length <= 4;
}

// src/controls.ts
import { z as z9 } from "zod";
var scalar2 = z9.union([z9.string(), z9.number(), z9.boolean()]);
var condition2 = z9.record(identifier, z9.union([scalar2, z9.array(scalar2).min(1)]));
var text = z9.string().trim().min(1).max(200);
var controlItem = z9.lazy(() => z9.union([
  identifier,
  z9.strictObject({ parameter: identifier, label: text.optional(), description: z9.string().trim().min(1).max(maxParameterDescription).optional(), when: condition2.optional() }),
  z9.strictObject({ group: text, description: z9.string().trim().min(1).max(maxParameterDescription).optional(), controls: z9.array(controlItem).min(1), when: condition2.optional() })
]));
var controlsSchema = z9.array(controlItem).optional();
var barSchema = z9.array(identifier).optional();
function controlTree(parameters2, controls2, exclude = []) {
  const field = (key, label4, description2, when) => {
    const param = Object.hasOwn(parameters2, key) && !exclude.includes(key) ? parameters2[key] : void 0;
    return param ? [{ kind: "field", key, param, label: label4 ?? param.label, ...description2 ? { description: description2 } : {}, ...when ? { when } : {} }] : [];
  };
  const walk = (items) => items.flatMap((item) => {
    if (typeof item === "string") return field(item);
    if ("group" in item) {
      const children = walk(item.controls);
      return children.length ? [{ kind: "group", label: item.group, ...item.description ? { description: item.description } : {}, ...item.when ? { when: item.when } : {}, children }] : [];
    }
    return field(item.parameter, item.label, item.description, item.when);
  });
  return controls2 ? walk(controls2) : Object.keys(parameters2).flatMap((key) => field(key));
}

// src/runtime-exports.ts
var runtimeExports = [
  "defineTemplate",
  "spreadFor",
  "p",
  "mm",
  "pt",
  "inch",
  "printFormat",
  "Spread",
  "Page",
  "PhotoBox",
  "MarkdownBox",
  "Element",
  "asset",
  "file",
  "geometry",
  "box",
  "issue",
  "capabilities",
  "RenderedImage",
  "FormattedText",
  "plainText",
  "Choice",
  "fonts",
  "memoize"
];
var contract1Capabilities = [
  "anchors",
  "geometry",
  "box-helpers",
  "template-issues",
  "typed-components",
  // `spreads: ({ spread }) => …`, `ctx.geometry` with `rect` props, `ctx.Text`, `printFormat`, and `box.photos`.
  "spread-builder",
  "bound-geometry",
  "text-component",
  "format-helper",
  "box-records",
  // `controls` on spreads, boxes and elements; `Control` and `importFile` in custom element editors.
  "editor-controls",
  "editor-native-controls",
  // `layoutFamilies`, with `family` and `variant` on layouts, and a family's picker: a built-in choice or a component.
  "layout-families",
  // `spread` on an element editor: layout parameters it edits together with the element's own.
  "editor-spread-parameters",
  // `openingSpreads`: the spreads a new book starts with.
  "opening-spreads",
  // `facingPages: false` formats and `span: 'page'` layouts: one page per unit instead of facing spreads.
  "single-pages",
  // Page layouts compose either side of a facing sheet, with <Page>, page-local geometry and per-page editing.
  "page-layouts",
  // `context` in custom editors: the spread they were opened from, as `render` sees it, kept current.
  "editor-context",
  // `editors`: editors of document parameters, opened from nodes marked with them.
  "document-editors",
  // `network`: HTTPS origins element editors may reach once the user allows them (ADR 0006).
  "editor-network",
  // `<RenderedImage>`: host-managed asynchronous pictures, which may use the `network` origins in previews, checks
  // and export (ADR 0006).
  "rendered-images",
  // `image/svg+xml` pictures from <RenderedImage>, placed in the page as vectors with the template's fonts.
  "rendered-vectors",
  // `fonts`: the template's bundled faces and the characters they can set, for text drawn outside the page's own
  // text, such as map labels in a vector picture.
  "font-coverage",
  // `credits` on layouts, collected for the book in `ctx.book.credits`, with a warning for credits printed nowhere.
  "book-credits",
  // `presentation: 'inline'` on element and document editors: editing on the page, in the frame it was opened from.
  "inline-editors",
  // Plain string ctx.Text parameters edited in the template's typography.
  "inline-text",
  // `ctx.Caption`: a photo box's caption, marked so it is typed on the page and saved with the photo (UI-019).
  "inline-caption",
  // `p.list`: lists of flat items with stable IDs, a generated list control and item-level project commands (#115).
  "list-parameters",
  // `preview`: the template's own image for New Book, instead of a render of its opening spread.
  "template-preview",
  // `<PhotoBox>` children: a callback that draws the box's photo from its crop, such as through an SVG mask.
  "photo-render",
  // `markdown: 'inline'` on string parameters: **bold**, *italic* and ~~strikethrough~~, shown by ctx.Text and
  // `<FormattedText>` and typed with live conversion and shortcuts in the inline text editor.
  "formatted-text",
  // `<Choice>`: ImageFlow's own segmented choice for custom editors and layout-family pickers.
  "app-controls",
  // `text.meta` on Markdown boxes: the source's YAML header, the same on every box its text flows through; every
  // placed text in `ctx.book.texts`; and `boxes` in `anchors`.
  "text-metadata",
  // `compositions`: named functions that compose a text from its blocks, adding, replacing or wrapping them; a
  // Markdown box names one with `composition`. `data-keep-next` marks elements that stay with the next one (#230).
  "text-composition",
  // `basedOn`: the template a fork was copied from, so it can take an ID of its own in a book made from that one.
  "template-lineage",
  // `language`: the book's language as `lang` on every rendered page, `lang` on platform components and a Markdown
  // text's `lang` header, so hyphenation and :lang() follow it (API-024).
  "book-language",
  // `paragraphs` on ctx.Text: one `<p>` per paragraph of a multiline string, typed on the page as paragraphs (F-056).
  "text-paragraphs",
  // `coverFormats` and `coverLayouts`: the book's exterior cover as one sheet, sized by the printer's specification.
  // Until beta.30 an extension that cover templates had to name in `requires`; the name stays accepted there.
  "physical-covers",
  // `box.photoSet`: an ordered list of photos in a spread or page layout, drawn item by item with `item` on
  // ctx.PhotoBox and ctx.Caption, with ctx.PhotoSetTarget where the editor takes more (#423).
  "photo-sets",
  // `title` on layouts: the name of the page a layout is on, such as a calendar page's month, shown in the spread list,
  // on the canvas and in the Book check in place of the layout's label.
  "page-titles",
  // `ctx.facing()` on page layouts: the facing page's measured boxes, elements and resolved parameters on a split sheet,
  // plus `geometry.mirror` for spine-symmetric horizontal coordinates.
  "facing-page",
  // Markdown boxes in cover layouts (`type: 'markdown'`, `ctx.MarkdownBox`): a text that starts and ends in its box on
  // the cover, such as a flap text, assigned and checked as on a page; `cover: true` on its `ctx.book.texts` placement.
  "cover-text"
];
var hostSurfaces = [
  // The host draws a layout family's `picker.component`. Without it the family is to show its declared `choices`.
  "picker-components",
  // The host shows custom element and document editors in its panel, `presentation: 'inline'` editors' panel fallback
  // included. Without it the parameters an editor owns are to be shown as generated controls.
  "panel-editors"
];
var extensions = [
  // `memoize(fn)`: cache the result of a pure calculation with primitive arguments, frozen and bounded, for the
  // lifetime of the template in a render frame (#210).
  "memoize",
  // `picker: { choices: [...] }` on a layout family: one app-drawn segmented choice per variant tag (#541). A 1.0 build
  // does not know `choices`, so a template using it as its only picker form lists this in `requires`.
  "layout-family-choices",
  ...hostSurfaces,
  // `bar` on a box of a cover layout: the parameters its edit bar shows in its row (ADR 0017). ImageFlow 1.0 rejects
  // the key there, so such a template lists this in `requires`; `bar` anywhere else needs no entry.
  "cover-box-bar"
];
function capabilitiesFor({ without: without3 = [] } = {}) {
  return [...contract1Capabilities, ...extensions].filter((name3) => !without3.includes(name3));
}
var capabilities = capabilitiesFor();

// src/declaration-check.ts
var chosenShapes = /* @__PURE__ */ new WeakMap();
function walkShape(schema, choose) {
  chosenShapes.set(schema, choose);
  return schema;
}

// src/format.ts
var lengthSchema = z10.object({ value: z10.number().min(0), unit: z10.enum(["mm", "pt", "in"]) });
var positiveLength = lengthSchema.refine(({ value }) => value > 0, "Trim must be greater than zero.");
var facingInsets = z10.object({ top: lengthSchema, bottom: lengthSchema, outside: lengthSchema, binding: lengthSchema });
var pageInsets = z10.object({ top: lengthSchema, bottom: lengthSchema, left: lengthSchema, right: lengthSchema });
var resolution = z10.object({ min: z10.number().positive(), target: z10.number().positive(), max: z10.number().positive() }).refine(({ min, target, max }) => min <= target && target <= max, "Resolution must satisfy min \u2264 target \u2264 max.");
var pageCount = (step) => z10.object({ min: z10.int().positive(), max: z10.int().positive(), step }).refine(({ min, max }) => max >= min, "Maximum page count must be at least the minimum.");
var printOutputSchema = z10.object({
  container: z10.literal("pdf", "container must be 'pdf': ImageFlow delivers print files as PDF."),
  colorSpace: z10.literal("sRGB"),
  transparency: z10.enum(["allow", "forbid"], "transparency must be 'allow' or 'forbid'."),
  resolution: resolution.optional(),
  minTextSize: positiveLength.optional(),
  maxFileSize: z10.int().positive().optional()
});
var common2 = {
  label: z10.string().trim().min(1),
  trim: z10.object({ width: positiveLength, height: positiveLength }),
  output: printOutputSchema
};
var facingFormat = z10.object({
  ...common2,
  bleed: facingInsets,
  safe: facingInsets,
  structure: z10.object({
    facingPages: z10.literal(true).optional(),
    delivery: z10.enum(["pages", "spreads"]),
    ends: z10.enum(["single-pages", "inside-covers"]),
    pageCount: pageCount(z10.union([z10.literal(2), z10.literal(4)]))
  }).refine(({ delivery, ends }) => !(delivery === "spreads" && ends === "single-pages"), {
    // `ends` is what the printer requires, so a PDF of whole spreads cannot also open on a single right page.
    path: ["ends"],
    message: "delivery: 'spreads' cannot have ends: 'single-pages': a PDF of whole spreads cannot open on a single right page. Use ends: 'inside-covers', or delivery: 'pages'."
  })
});
var singlePageFormat = z10.object({
  ...common2,
  bleed: pageInsets,
  safe: pageInsets,
  structure: z10.strictObject({
    facingPages: z10.literal(false),
    pageCount: pageCount(z10.union([z10.literal(1), z10.literal(2), z10.literal(4)]))
  }, { error: (issue) => issue.code === "unrecognized_keys" ? "Formats without facing pages have no " + issue.keys.join(" or ") + ": every page is its own PDF page." : void 0 })
});
var hasFacingPages = (format) => format.structure.facingPages !== false;
function toMillimeters({ value, unit: unit2 }) {
  if (unit2 === "in") return value * 25.4;
  if (unit2 === "pt") return value * 25.4 / 72;
  return value;
}
var resolveSides = (inset2) => Object.fromEntries(Object.entries(inset2).map(([side, value]) => [side, toMillimeters(value)]));
function pdfSizeProblem(width, height) {
  if (![width, height].every((edge) => edge >= 10 && edge <= 1e3)) {
    return "PDF dimensions must be between 10 and 1000 mm on each edge.";
  }
}
function geometry(format) {
  const trim = { width: toMillimeters(format.trim.width), height: toMillimeters(format.trim.height) };
  const height = trim.height + toMillimeters(format.bleed.top) + toMillimeters(format.bleed.bottom);
  const base = { trim, height, resolution: format.output.resolution };
  if (!hasFacingPages(format)) {
    const bleed2 = resolveSides(format.bleed), safe2 = resolveSides(format.safe);
    const pageWidth2 = trim.width + bleed2.left + bleed2.right;
    const problem2 = pdfSizeProblem(pageWidth2, height) ?? (safe2.left + safe2.right >= trim.width || safe2.top + safe2.bottom >= trim.height ? "Template safe insets leave no space inside the trim." : void 0);
    return { problem: problem2, resolved: { ...base, facingPages: false, bleed: bleed2, safe: safe2, pageWidth: pageWidth2, spreadWidth: pageWidth2, outputWidth: pageWidth2 } };
  }
  const bleed = resolveSides(format.bleed), safe = resolveSides(format.safe);
  const pageWidth = trim.width + bleed.outside + bleed.binding;
  const spreadWidth = (trim.width + bleed.outside) * 2;
  const outputWidth = format.structure.delivery === "pages" ? pageWidth : spreadWidth;
  const problem = pdfSizeProblem(outputWidth, height) ?? (bleed.binding > trim.width + bleed.outside ? "Binding bleed exceeds the facing page." : safe.outside + safe.binding >= trim.width || safe.top + safe.bottom >= trim.height ? "Template safe insets leave no space inside the trim." : void 0);
  return { problem, resolved: { ...base, facingPages: true, bleed, safe, pageWidth, spreadWidth, outputWidth } };
}
function sideNameProblems(input, facing) {
  const problems = [];
  for (const key of ["bleed", "safe"]) {
    const insets = input?.[key];
    if (!insets || typeof insets !== "object") continue;
    const foreign = (facing ? ["left", "right"] : ["outside", "binding"]).filter((side) => Object.hasOwn(insets, side));
    if (foreign.length) {
      problems.push({ path: [key], message: facing ? "Formats with facing pages use outside and binding instead of left and right. For one page per unit, set facingPages: false." : "Formats without facing pages use left and right instead of outside and binding." });
    }
  }
  return problems;
}
var facingInput = (input) => input?.structure?.facingPages !== false;
var formatSchema = walkShape(z10.unknown().transform((input, context) => {
  const facing = facingInput(input);
  const hints = sideNameProblems(input, facing);
  for (const hint of hints) context.addIssue({ code: "custom", ...hint });
  const parsed = (facing ? facingFormat : singlePageFormat).safeParse(input);
  if (!parsed.success) {
    for (const issue of parsed.error.issues) {
      if (hints.some(({ path }) => issue.path[0] === path[0])) continue;
      context.addIssue({ code: "custom", message: issue.message, path: issue.path });
    }
    return z10.NEVER;
  }
  if (hints.length) return z10.NEVER;
  const { problem } = geometry(parsed.data);
  if (problem) {
    context.addIssue({ code: "custom", message: problem });
    return z10.NEVER;
  }
  return parsed.data;
}), (input) => facingInput(input) ? facingFormat : singlePageFormat);
function resolveFormat(format) {
  const { problem, resolved } = geometry(format);
  if (problem) throw new Error(problem);
  return resolved;
}
function sheetPages(format) {
  if (!format.facingPages) {
    return [{ side: "page", trimX: format.bleed.left, safeLeft: format.safe.left, safeRight: format.safe.right, bleedX: 0, bleedWidth: format.pageWidth }];
  }
  const { trim, bleed, safe, pageWidth } = format;
  return [
    { side: "left", trimX: bleed.outside, safeLeft: safe.outside, safeRight: safe.binding, bleedX: 0, bleedWidth: pageWidth },
    {
      side: "right",
      trimX: bleed.outside + trim.width,
      safeLeft: safe.binding,
      safeRight: safe.outside,
      bleedX: bleed.outside + trim.width - bleed.binding,
      bleedWidth: pageWidth
    }
  ];
}
var sheetBleed = (format) => format.facingPages ? { left: format.bleed.outside, right: format.bleed.outside } : { left: format.bleed.left, right: format.bleed.right };
function trimBox(format, side) {
  const { trim, bleed } = format;
  const pages = sheetPages(format);
  const page2 = pages.find((candidate) => candidate.side === side);
  const left = side === "spread" || !page2 ? sheetBleed(format).left : page2.trimX - page2.bleedX;
  return { x: left, y: bleed.bottom, width: trim.width * (side === "spread" ? 2 : 1), height: trim.height };
}
var hasSingleEnds = (format) => hasFacingPages(format) && format.structure.delivery === "pages" && format.structure.ends === "single-pages";
function spanRequiredAt(index, count, format) {
  if (!hasFacingPages(format)) return "page";
  if (!hasSingleEnds(format)) return "spread";
  return index === 0 ? "right" : index === count - 1 ? "left" : "spread";
}
function spanAllowedAt(span, index, count, format, sides) {
  const required = spanRequiredAt(index, count, format);
  if (span === "page" && hasFacingPages(format)) return required !== "spread" && (!sides || sides.includes(required));
  return span === required;
}
var pageNumbers = (page2) => [page2.left, page2.right, page2.number].filter((n) => n !== void 0);
var pageLabel = (page2) => pageNumbers(page2).join("\u2013");
function endIssue(required, index, format) {
  return "Spread " + (index + 1) + " is a full spread, but " + format.label + " requires the book to " + (required === "right" ? "open on a single right" : "close on a single left") + " page. Switch it to a page layout that allows the " + required + " side.";
}
function pageSequence(spans, format) {
  let count = 0;
  const issues2 = [];
  const facing = hasFacingPages(format);
  const spreads = spans.map((entry, index) => {
    const { span, sides: allowedSides } = typeof entry === "string" ? { span: entry } : entry;
    if (!facing) {
      if (span !== "page") {
        issues2.push({ kind: "layout", text: "Page " + (count + 1) + " uses a spread layout, but " + format.label + " has no facing pages. Switch it to a single-page layout." });
      }
      const page3 = { number: ++count };
      return { span, page: page3, sides: ["page"] };
    }
    const required = spanRequiredAt(index, spans.length, format);
    const shown2 = span === "page" ? required : span;
    if (span === "page" && required === "spread") {
      issues2.push({ kind: "layout", text: "Spread " + (index + 1) + " uses a single-page layout without being shown as pages. Choose a spread layout or split it into page layouts." });
    } else if (span === "page" && required !== "spread" && allowedSides && !allowedSides.includes(required)) {
      issues2.push({ kind: "layout", text: "Spread " + (index + 1) + " requires a single " + required + " page, but this layout allows only the " + allowedSides.join(" and ") + " side. Choose a page layout that allows " + required + "." });
    } else if (span === "spread" && (required === "left" || required === "right")) {
      issues2.push({ kind: "end", text: endIssue(required, index, format) });
    }
    const left = shown2 === "right" ? void 0 : ++count;
    const right = shown2 === "left" ? void 0 : ++count;
    const sides = format.structure.delivery === "spreads" ? ["spread"] : shown2 === "spread" ? ["left", "right"] : [shown2];
    const page2 = { left, right };
    return { span: shown2, page: page2, sides };
  });
  if (facing && hasSingleEnds(format) && spans.length === 1 && spreads[0].span === "right") {
    issues2.push({ kind: "end", text: "The book has only its opening page, but " + format.label + " requires it to close on a single left page. Add a page layout that allows the left side at the end." });
  }
  const { min, max, step } = format.structure.pageCount;
  const shortfall = pageCountShortfall(count, format.structure.pageCount);
  if (shortfall) {
    const pages = (n) => n + (n === 1 ? " page" : " pages");
    const todo = shortfall.add !== void 0 ? pages(shortfall.add) + " to fill before export" + (shortfall.remove !== void 0 ? ", or " + pages(shortfall.remove) + " to remove" : "") : pages(shortfall.remove) + " to remove before export";
    issues2.push({ kind: "count", text: "Page count is " + count + ". " + format.label + " requires " + min + "\u2013" + max + " pages" + (step > 1 ? " in steps of " + step : "") + ": " + todo + "." });
  }
  return { spreads, count, issues: issues2, ...shortfall ? { shortfall } : {} };
}
function pageCountShortfall(count, rule) {
  if (isAllowedPageCount(count, rule)) return void 0;
  const { min, max, step } = rule;
  if (count < min) return { add: min - count };
  const last = max - (max - min) % step;
  if (count > last) return { remove: count - last };
  const over = (count - min) % step;
  return { add: step - over, remove: over };
}
function isAllowedPageCount(count, { min, max, step }) {
  return Number.isSafeInteger(count) && count >= min && count <= max && (count - min) % step === 0;
}
var pdfPoints = (value) => value * 72 / 25.4;

// src/layouts.ts
var own3 = (record, key) => Object.hasOwn(record, key) ? record[key] : void 0;
function sheetLayoutLabel(layouts, spread) {
  const label4 = (id2) => id2 === void 0 || !layouts ? void 0 : own3(layouts, id2)?.label;
  return spread.split ? pageSides.map((side) => label4(spread.pages?.[side]?.definition) ?? "Blank page").join(" / ") : label4(spread.definition);
}
function editorLayoutChoices(layouts, sheet2, format, position, side) {
  const required = spanRequiredAt(position.index, position.count, format);
  if (!hasFacingPages(format)) return Object.keys(layouts).filter((id2) => layouts[id2].span === "page");
  const page2 = required === "left" || required === "right" ? required : side ?? "left";
  return Object.keys(layouts).filter((id2) => {
    const layout2 = layouts[id2];
    if (layout2.span === "page") return !layout2.sides || layout2.sides.includes(page2);
    return layout2.span === required;
  });
}
function editorLayoutTarget(layouts, definition, format, position, side) {
  const required = spanRequiredAt(position.index, position.count, format);
  const split = hasFacingPages(format) && required === "spread" && (definition === void 0 || layouts[definition]?.span === "page");
  return split ? { ...definition ? { definition } : {}, page: side ?? "left" } : { definition, ...side ? { side } : {} };
}
function familyLayouts(layouts, family) {
  return Object.keys(layouts).filter((id2) => layouts[id2].family === family);
}
function editorLayoutPreviews(layouts, sheet2, families = {}, format, position, side, includeRestricted = false) {
  const allowed = editorLayoutChoices(layouts, sheet2, format, position, side);
  const choices = includeRestricted && hasFacingPages(format) ? Object.keys(layouts).filter((id2) => layouts[id2].span === "page" || allowed.includes(id2)) : allowed;
  const current = sheet2.split ? sheet2.pages?.[side ?? "left"]?.definition : sheet2.definition;
  const shown2 = [];
  const done = /* @__PURE__ */ new Set();
  for (const id2 of choices) {
    const family = layouts[id2].family;
    if (!family || !Object.hasOwn(families, family)) {
      shown2.push(id2);
      continue;
    }
    if (done.has(family)) continue;
    done.add(family);
    const variants = choices.filter((choice) => layouts[choice].family === family);
    shown2.push(...families[family].picker ? [current && variants.includes(current) ? current : variants[0]] : variants);
  }
  return shown2;
}
function pickerFamily(layouts, id2, families = {}) {
  const family = own3(layouts, id2)?.family;
  return family !== void 0 && own3(families, family)?.picker ? family : void 0;
}
var kindOf2 = (box3) => box3?.photo ? "photo" : box3?.text ? "text" : void 0;
var boxKind = (layout2, state, id2) => {
  const box3 = boxDeclaration(layout2, state, id2);
  return box3 ? box3.type === "photo" ? "photo" : "text" : void 0;
};
var blankPage = { label: "Blank page", span: "page", parameters: {}, boxes: {}, elements: {} };
var stateLayout = (layouts, definition) => definition === void 0 ? blankPage : own3(layouts, definition);
function shownBoxes(state, layout2) {
  return Object.entries(state.boxes).filter(([id2, box3]) => kindOf2(box3) && kindOf2(box3) === boxKind(layout2, state, id2)).map(([id2]) => id2);
}
function declaredUnits(layout2) {
  if (!layout2) return [];
  return [
    ...Object.entries(layout2.parameters).map(([id2, param]) => ({ key: "param\0" + id2, kind: "param", id: id2, label: param.label })),
    ...Object.entries(layout2.boxes).map(([id2, box3]) => box3.type === "photoSet" ? { key: "set\0" + id2, kind: "set", id: id2, label: box3.label } : { key: "box\0" + id2, kind: "box", id: id2, label: box3.label }),
    ...Object.entries(layout2.elements).flatMap(([id2, element2]) => Object.entries(element2.parameters).map(([param, declared]) => ({ key: "element\0" + id2 + "\0" + param, kind: "element", id: id2, param, label: declared.label })))
  ];
}
var declares = (layout2, unit2) => !!layout2 && (unit2.kind === "param" ? !!own3(layout2.parameters, unit2.id) : unit2.kind === "box" ? !!own3(layout2.boxes, unit2.id) : unit2.kind === "set" ? own3(layout2.boxes, unit2.id)?.type === "photoSet" : !!own3(own3(layout2.elements, unit2.id)?.parameters ?? {}, unit2.param));
function hasValue(state, unit2) {
  if (!state) return false;
  if (unit2.kind === "box") return !!kindOf2(own3(state.boxes, unit2.id));
  if (unit2.kind === "set") return !!own3(state.sets ?? {}, unit2.id)?.length;
  if (unit2.kind === "param") return Object.hasOwn(state.params, unit2.id);
  return Object.hasOwn(own3(state.elements, unit2.id)?.params ?? {}, unit2.param);
}
var where = (location) => location === "spread" ? "the spread" : "the " + location + " page";
var opposite = (side) => side === "left" ? "right" : "left";
function planLayoutChange(spread, request, layouts) {
  const target = typeof request === "string" ? { definition: request } : request;
  const layout2 = target.page && target.definition === void 0 ? blankPage : own3(layouts, target.definition ?? "");
  if (!layout2) throw new Error("The template has no layout " + target.definition + ".");
  const next = structuredClone(spread);
  const stateAt = (location) => location === "spread" ? next : next.pages?.[location];
  const ensure = (location) => stateAt(location) ?? ((next.pages ??= {})[location] = { params: {}, boxes: {}, elements: {} });
  const before = (location) => location === "spread" ? own3(layouts, spread.definition) : stateLayout(layouts, spread.pages?.[location]?.definition);
  let replaced;
  let targets;
  let selected = target.side ?? "left";
  let blank2;
  if (!target.page) {
    replaced = spread.split ? pageSides.filter((side) => spread.pages?.[side]) : ["spread"];
    targets = [{ location: "spread", layout: layout2 }];
  } else if (spread.split) {
    selected = target.page;
    replaced = [target.page];
    targets = [{ location: target.page, layout: layout2 }];
  } else {
    selected = target.page;
    const other = opposite(target.page);
    replaced = ["spread"];
    targets = [{ location: target.page, layout: layout2 }, { location: other, layout: before(other) }];
    if (spread.pages?.[other]?.definition === void 0) blank2 = other;
  }
  const shownIn = (locations, layoutOf) => new Set(locations.flatMap((location) => {
    const state = stateAt(location);
    return state ? shownBoxes(state, layoutOf(location)).map((id2) => state.boxes[id2]) : [];
  }));
  const shownBefore = shownIn(replaced, before);
  const displaced = [];
  const moves = [];
  const replacedContent = [];
  const origin2 = /* @__PURE__ */ new Map();
  function move(from, to, unit2) {
    origin2.set(to + "\0" + unit2.key, before(from));
    if (from === to) return;
    if (unit2.kind === "set") return moveSet([from], to, unit2);
    const source = stateAt(from);
    const destination = ensure(to);
    if (hasValue(source, unit2)) moves.push({ label: unit2.label, from, to });
    if (unit2.kind === "box") {
      const incoming = source && own3(source.boxes, unit2.id);
      if (source) delete source.boxes[unit2.id];
      const old = own3(destination.boxes, unit2.id);
      if (old && kindOf2(old)) {
        displaced.push({ from: to, box: unit2.id, state: old });
        replacedContent.push({ label: unit2.label, location: to });
      }
      if (incoming) destination.boxes[unit2.id] = incoming;
      else delete destination.boxes[unit2.id];
    } else if (unit2.kind === "param") {
      if (source && Object.hasOwn(source.params, unit2.id)) destination.params[unit2.id] = source.params[unit2.id];
      else delete destination.params[unit2.id];
      if (source) delete source.params[unit2.id];
    } else {
      const incoming = source && own3(source.elements, unit2.id);
      const has = !!incoming && Object.hasOwn(incoming.params, unit2.param);
      const value = has ? incoming.params[unit2.param] : void 0;
      if (has) {
        delete incoming.params[unit2.param];
        if (!Object.keys(incoming.params).length) delete source.elements[unit2.id];
      }
      const element2 = own3(destination.elements, unit2.id);
      if (has) (element2 ?? (destination.elements[unit2.id] = { params: {} })).params[unit2.param] = value;
      else if (element2) {
        delete element2.params[unit2.param];
        if (!Object.keys(element2.params).length) delete destination.elements[unit2.id];
      }
    }
  }
  function moveSet(froms, to, unit2) {
    const destination = ensure(to);
    const incoming = [];
    const held2 = /* @__PURE__ */ new Set([...Object.keys(destination.boxes), ...Object.values(destination.sets ?? {}).flat()]);
    for (const from of froms) {
      const source = stateAt(from);
      const keys = source && from !== to ? own3(source.sets ?? {}, unit2.id) ?? [] : [];
      if (!keys.length) continue;
      moves.push({ label: unit2.label, from, to });
      for (const key of keys) {
        const state = source.boxes[key];
        removeSetItem(source, key);
        const fresh = held2.has(key) ? newSetItemKey(unit2.id, layouts, next, [...held2, ...incoming]) : key;
        destination.boxes[fresh] = state;
        held2.add(fresh);
        incoming.push(fresh);
      }
    }
    if (incoming.length) (destination.sets ??= {})[unit2.id] = [...incoming, ...own3(destination.sets ?? {}, unit2.id) ?? []];
  }
  const claimed = /* @__PURE__ */ new Set();
  for (const { location, layout: shows } of targets) for (const unit2 of declaredUnits(shows)) {
    const showing = claimed.has(unit2.key) ? [] : replaced.filter((from) => declares(before(from), unit2));
    if (showing.length) {
      claimed.add(unit2.key);
      const valued = showing.filter((from) => hasValue(stateAt(from), unit2));
      if (unit2.kind === "set") {
        origin2.set(location + "\0" + unit2.key, before(valued.find((from) => from === selected) ?? valued[0] ?? showing[0]));
        moveSet([...valued.filter((from) => from === selected), ...valued.filter((from) => from !== selected)], location, unit2);
        continue;
      }
      const pool = valued.length ? valued : showing;
      move(pool.find((from) => from === selected) ?? pool[0], location, unit2);
      continue;
    }
    if (location === "spread" || hasValue(stateAt(location), unit2)) {
      origin2.set(location + "\0" + unit2.key, before(location));
      continue;
    }
    if (hasValue(next, unit2)) move("spread", location, unit2);
    else origin2.set(location + "\0" + unit2.key, before(location));
  }
  if (!target.page) {
    next.definition = target.definition;
    delete next.split;
  } else {
    const page2 = ensure(target.page);
    if (target.definition === void 0) delete page2.definition;
    else page2.definition = target.definition;
    next.split = true;
  }
  if (displaced.length) next.displaced = [...next.displaced ?? [], ...displaced];
  const counts = () => ({ photo: 0, text: 0 });
  const change = {
    spread: next,
    carried: counts(),
    restored: counts(),
    kept: counts(),
    fallbacks: [],
    reflow: false,
    moves: [],
    keptIn: [],
    replaced: replacedContent,
    ...blank2 ? { blank: blank2 } : {}
  };
  const shownAfter = shownIn(targets.map(({ location }) => location), (location) => targets.find((item) => item.location === location).layout);
  for (const box3 of shownAfter) change[shownBefore.has(box3) ? "carried" : "restored"][kindOf2(box3)]++;
  const targetLocations = targets.map(({ location }) => location);
  for (const box3 of shownBefore) {
    if (shownAfter.has(box3)) continue;
    change.kept[kindOf2(box3)]++;
    for (const { location, box: id2, state } of storedBoxes(next)) {
      if (state !== box3 || targetLocations.includes(location)) continue;
      change.keptIn.push({ label: storedLabel(before(location), scopeState(next, location === "spread" ? void 0 : location), id2), location });
    }
  }
  change.reflow = [...shownBefore, ...shownAfter].some((box3) => kindOf2(box3) === "text");
  for (const item of moves) if (!change.moves.some((other) => other.label === item.label && other.from === item.from && other.to === item.to)) change.moves.push(item);
  for (const { location, layout: shows } of targets) {
    const state = stateAt(location);
    if (!state || !shows) continue;
    const from = (key) => origin2.has(location + "\0" + key) ? origin2.get(location + "\0" + key) : before(location);
    for (const [id2, value] of Object.entries(state.params)) {
      change.fallbacks.push(...rejected(own3(from("param\0" + id2)?.parameters ?? {}, id2), own3(shows.parameters, id2), value));
    }
    for (const [id2, box3] of Object.entries(state.boxes)) for (const [key, value] of Object.entries(box3.params)) {
      const set = itemSet(state, id2), was = from(set === void 0 ? "box\0" + id2 : "set\0" + set);
      const declared = (layout3) => set === void 0 ? own3(layout3?.boxes ?? {}, id2) : boxDeclaration(layout3, state, id2, { beyondMax: true });
      change.fallbacks.push(...rejected(own3(declared(was)?.parameters ?? {}, key), own3(declared(shows)?.parameters ?? {}, key), value));
    }
    for (const [id2, element2] of Object.entries(state.elements)) for (const [key, value] of Object.entries(element2.params)) {
      const was = from("element\0" + id2 + "\0" + key);
      change.fallbacks.push(...rejected(own3(own3(was?.elements ?? {}, id2)?.parameters ?? {}, key), own3(own3(shows.elements, id2)?.parameters ?? {}, key), value));
    }
  }
  change.fallbacks = [...new Set(change.fallbacks)];
  return change;
}
function storedLabel(layout2, state, id2) {
  const set = itemSet(state, id2);
  return own3(layout2?.boxes ?? {}, set ?? id2)?.label ?? set ?? id2;
}
function rejected(was, param, value) {
  return param && !isParameterValue(param, value) && (!was || isParameterValue(was, value)) ? [param.label] : [];
}
function describeLayoutChange(change) {
  const amount2 = (counts) => [
    counts.photo && counts.photo + (counts.photo === 1 ? " photo" : " photos"),
    counts.text && counts.text + (counts.text === 1 ? " text" : " texts")
  ].filter(Boolean).join(", ");
  const list = (labels) => labels.length < 2 ? labels.join("") : labels.slice(0, -1).join(", ") + " and " + labels[labels.length - 1];
  const grouped = (items, key) => [...new Set(items.map(key))].map((group) => ({ group, labels: [...new Set(items.filter((item) => key(item) === group).map(({ label: label4 }) => label4))] }));
  const parts = [
    ...grouped(change.moves, ({ to }) => to).map(({ group, labels }) => list(labels) + (labels.length === 1 ? " moves" : " move") + " to " + where(group)),
    // Content kept in a state that still has a layout is counted; content left in a state no longer shown is named.
    !change.keptIn.length && amount2(change.kept) && amount2(change.kept) + " set aside",
    ...grouped(change.keptIn, ({ location }) => location).map(({ group, labels }) => list(labels) + " kept on " + where(group)),
    change.blank && change.blank + " page becomes blank",
    ...grouped(change.replaced, ({ location }) => location).map(({ group, labels }) => list(labels) + " on " + where(group) + " replaced"),
    ...change.fallbacks.map((label4) => label4 + " will reset")
  ].filter(Boolean);
  return parts.join(" \xB7 ");
}
function switchLayout(spread, target, layouts) {
  const change = planLayoutChange(spread, target, layouts);
  for (const key of Object.keys(spread)) delete spread[key];
  Object.assign(spread, change.spread);
  return change;
}
function swapPages(spread) {
  if (!spread.split || !spread.pages) throw new Error("Only a spread shown as pages has pages to swap.");
  const { left, right } = spread.pages;
  spread.pages = { ...right ? { left: right } : {}, ...left ? { right: left } : {} };
  for (const item of spread.displaced ?? []) if (item.from !== "spread") item.from = opposite(item.from);
}
function layoutFootprint(spread, layouts) {
  const layout2 = own3(layouts, spread.definition);
  return spread.split ? { span: "spread" } : { span: layout2?.span ?? "spread", sides: layout2?.sides };
}
function shownLayoutStates(spread) {
  return (spread.split ? pageSides : [void 0]).flatMap((page2) => {
    const state = scopeSpread(spread, page2);
    return state?.definition ? [{ page: page2, state }] : [];
  });
}
function pickerAxes(family) {
  const picker = family?.picker;
  if (!picker) return [];
  if (picker.choices?.length) return picker.choices.map((axis) => ({ ...axis }));
  return picker.choice ? [{ ...picker.choice, label: picker.label ?? family.label }] : [];
}
function axisOptions(layouts, family, current, axis, axes = [axis]) {
  const tagOf = (id2) => String(layouts[id2]?.variant?.[axis.tag]);
  const options2 = Object.entries(axis.options).flatMap(([value, label4]) => {
    const id2 = resolveVariant(layouts, family, current, axis.tag, value, axes.map(({ tag }) => tag));
    return id2 ? [{ value: id2, label: label4 }] : [];
  });
  const shown2 = options2.find(({ value }) => current && tagOf(value) === tagOf(current))?.value ?? (familyLayouts(layouts, family).includes(current) ? current : void 0);
  return { options: options2, shown: shown2 };
}
function resolveVariant(layouts, family, current, tag, value, among) {
  const held2 = current !== void 0 && own3(layouts, current)?.variant ? layouts[current].variant : {};
  let best;
  for (const id2 of familyLayouts(layouts, family)) {
    const tags = layouts[id2].variant ?? {};
    if (!Object.hasOwn(tags, tag) || String(tags[tag]) !== value) continue;
    const score = Object.entries(held2).filter(([key, held3]) => key !== tag && (!among || among.includes(key)) && Object.hasOwn(tags, key) && tags[key] === held3).length;
    if (!best || score > best.score) best = { id: id2, score };
  }
  return best?.id;
}

// src/editing.ts
function newSpread(definition) {
  return { id: crypto.randomUUID(), definition, params: {}, boxes: {}, elements: {} };
}
function editorLayoutsAt(layouts, format, position) {
  const required = spanRequiredAt(position.index, position.count, format);
  return Object.keys(layouts).filter((id2) => {
    const layout2 = layouts[id2];
    if (hasFacingPages(format) && required === "spread" && layout2.span === "page") {
      return !layout2.sides || layout2.sides.includes("left") || layout2.sides.includes("right");
    }
    return spanAllowedAt(layout2.span, position.index, position.count, format, layout2.sides);
  });
}
function newEditorSpread(definition, layouts, format, position) {
  if (!Object.hasOwn(layouts, definition) || !editorLayoutsAt(layouts, format, position).includes(definition)) return;
  const sheet2 = newSpread(definition);
  if (hasFacingPages(format) && spanRequiredAt(position.index, position.count, format) === "spread" && layouts[definition].span === "page") {
    const side = !layouts[definition].sides || layouts[definition].sides.includes("left") ? "left" : "right";
    sheet2.split = true;
    sheet2.pages = { [side]: { definition, params: {}, boxes: {}, elements: {} } };
  }
  return sheet2;
}
function continuedSpread(previous, layouts, format, position) {
  const required = spanRequiredAt(position.index, position.count, format);
  const declared = (id2) => id2 !== void 0 && Object.hasOwn(layouts, id2);
  if (!previous.split) {
    if (!declared(previous.definition)) return;
    const span = layouts[previous.definition].span ?? "spread";
    if (hasFacingPages(format) && span !== "spread" && required === "spread") return;
    return newEditorSpread(previous.definition, layouts, format, position);
  }
  if (!hasFacingPages(format) || required !== "spread") return;
  const pages = {};
  for (const side of ["left", "right"]) {
    const definition = previous.pages?.[side]?.definition;
    if (!declared(definition) || layouts[definition].span !== "page") continue;
    if (layouts[definition].sides && !layouts[definition].sides.includes(side)) continue;
    pages[side] = { definition, params: {}, boxes: {}, elements: {} };
  }
  const first = pages.left?.definition ?? pages.right?.definition;
  if (!first) return;
  return { ...newSpread(first), split: true, pages };
}
function shown(spread, layouts) {
  if (!layouts) return storedBoxes(spread).map(({ state }) => state);
  const layout2 = (definition) => definition !== void 0 && Object.hasOwn(layouts, definition) ? layouts[definition] : void 0;
  const states = spread.split ? Object.values(spread.pages ?? {}) : [spread];
  return states.flatMap((state) => shownBoxes(state, layout2(state.definition)).map((id2) => state.boxes[id2]));
}
function sourceUsage(project, pages, layouts, coverBoxIds) {
  const usage = { photo: {}, text: {} };
  function record(boxes, place2) {
    for (const box3 of boxes) {
      for (const [kind, id2] of [["photo", box3.photo], ["text", box3.text]]) {
        if (!id2) continue;
        const list = usage[kind][id2] ??= [];
        if (!list.some((entry) => entry.spread === place2.spread)) list.push(place2);
      }
    }
  }
  project.spreads.forEach((spread, i) => record(shown(spread, layouts), { spread: spread.id, pages: pages[i] }));
  if (project.cover) {
    const boxes = project.cover.boxes;
    record(
      coverBoxIds ? coverBoxIds.flatMap((id2) => Object.hasOwn(boxes, id2) ? [boxes[id2]] : []) : Object.values(boxes),
      { spread: coverInstance, pages: "Cover", cover: true }
    );
  }
  return usage;
}
var own4 = (record, key) => record && Object.hasOwn(record, key) ? record[key] : void 0;
function resolveEditPath(template, definition, path, page2, state) {
  const spread = own4(template.spreads, definition);
  if (!spread) return;
  const parts = path.split(".");
  if (parts.length === 1) {
    const param = own4(spread.parameters, parts[0]);
    return param && { ...page2 ? { page: page2 } : {}, path, scope: "spread", key: parts[0], param };
  }
  if (parts.length === 2 && parts[0] === "document") {
    const param = own4(template.parameters, parts[1]);
    return param && { ...page2 ? { page: page2 } : {}, path, scope: "document", key: parts[1], param };
  }
  if (parts.length === 3 && (parts[0] === "elements" || parts[0] === "boxes")) {
    const owner2 = parts[0] === "elements" ? own4(spread.elements, parts[1]) : boxDeclaration(spread, state, parts[1], { beyondMax: true });
    const param = own4(owner2?.parameters, parts[2]);
    return param && { ...page2 ? { page: page2 } : {}, path, scope: parts[0] === "elements" ? "element" : "box", owner: parts[1], key: parts[2], param };
  }
}
function editValues(project, state, target, create = false) {
  if (target.scope === "document") return project.params;
  if (!state) return;
  if (target.scope === "spread") return state.params;
  const group = target.scope === "element" ? state.elements : state.boxes;
  if (create) group[target.owner] ??= { params: {} };
  return group[target.owner]?.params;
}
function readEdit(project, spread, target) {
  const value = editValues(project, scopeState(spread, target.page), target)?.[target.key];
  return resolveValue(target.param, value);
}
function writeEdit(project, spreadId, target, value) {
  if (target.scope === "document") {
    project.params[target.key] = value;
    return;
  }
  const sheet2 = sheetIn(project, spreadId);
  const state = sheet2 && scopeState(sheet2, target.page);
  const values2 = editValues(project, state, target, true);
  if (values2) values2[target.key] = value;
}

// src/asset-usage.ts
var usageLabel = (pages) => /^\d/.test(pages) ? (pages.includes("\u2013") ? "Pages " : "Page ") + pages : pages;
var asideText = (places) => places?.length ? "set aside on " + places.map(({ pages }) => asidePlace(pages)).join(", ") : void 0;
var asidePlace = (pages) => pages === "Cover" ? "the cover" : usageLabel(pages).replace(/^P/, "p");
function parameterValues2(project) {
  const layouts = project.cover ? [...project.spreads, { ...project.cover, id: coverInstance }] : project.spreads;
  return [{ values: project.params, spread: "" }, ...layouts.flatMap((spread) => [
    ...storedStates(spread).flatMap(({ state }) => [
      { values: state.params, spread: spread.id },
      ...Object.values(state.elements).map(({ params }) => ({ values: params, spread: spread.id }))
    ]),
    ...storedBoxes(spread).map(({ state }) => ({ values: state.params, spread: spread.id }))
  ])];
}
var held = (value) => Array.isArray(value) ? value.flatMap((item) => item && typeof item === "object" ? Object.entries(item).filter(([key]) => key !== "id").map(([, field]) => field) : []) : [value];
function assetUsage(files, pages, coverBoxIds, layouts) {
  if (!layouts) return countUsage(files, pages, coverBoxIds);
  const usage = countUsage(files, pages, coverBoxIds, layouts);
  const stored = countUsage(files, pages);
  const aside = { photo: {}, text: {} };
  for (const kind of ["photo", "text"]) for (const [id2, places] of Object.entries(stored[kind])) {
    const kept = places.filter(({ spread }) => !usage[kind][id2]?.some((place2) => place2.spread === spread));
    if (kept.length) aside[kind][id2] = kept;
  }
  return { ...usage, aside };
}
function countUsage({ project, photoIndex }, pages, coverBoxIds, layouts) {
  const cover = project.cover;
  if (cover && coverBoxIds !== void 0) {
    project = { ...project, cover: coverBoxIds === null ? void 0 : {
      ...cover,
      boxes: Object.fromEntries(Object.entries(cover.boxes).filter(([id2]) => coverBoxIds.includes(id2)))
    } };
  }
  const usage = { ...sourceUsage(project, pages, layouts), file: {} };
  function record(value, spread, page2) {
    if (typeof value !== "string") return;
    const kinds = [Object.hasOwn(photoIndex, value) && "photo", Object.hasOwn(project.texts, value) && "text", Object.hasOwn(project.files, value) && "file"];
    for (const kind of kinds) if (kind) {
      const list = usage[kind][value] ??= [];
      if (!list.some((entry) => entry.spread === spread)) list.push({ spread, pages: page2, ...spread === coverInstance ? { cover: true } : {} });
    }
  }
  const labels = new Map(project.spreads.map(({ id: id2 }, i) => [id2, pages[i]]));
  labels.set(coverInstance, "Cover");
  for (const { values: values2, spread } of parameterValues2(project)) for (const value of Object.values(values2)) for (const item of held(value)) record(item, spread, spread ? labels.get(spread) : "Book settings");
  return usage;
}
function clearFileAssignments(project, ids) {
  const gone3 = new Set(ids);
  for (const { values: values2 } of parameterValues2(project)) for (const [key, value] of Object.entries(values2)) {
    if (typeof value === "string" && gone3.has(value)) delete values2[key];
    else if (Array.isArray(value)) {
      for (const item of value) if (item && typeof item === "object") {
        for (const [field, assigned] of Object.entries(item)) if (field !== "id" && typeof assigned === "string" && gone3.has(assigned)) delete item[field];
      }
    }
  }
}
function fileExtensions(template) {
  const layouts = template ? [...Object.values(template.spreads), ...Object.values(template.coverLayouts ?? {})] : [];
  const groups = template ? [template.parameters, ...layouts.flatMap((spread) => [
    spread.parameters,
    ...Object.values(spread.boxes).map((box3) => box3.parameters),
    ...Object.values(spread.elements).map((element2) => element2.parameters)
  ])] : [];
  return [...new Set(groups.flatMap((group) => Object.values(group).flatMap((param) => param.type === "list" ? Object.values(param.item) : [param]).flatMap((param) => param.type === "file" ? param.accept : [])))];
}

// desktop/materialized-photos.ts
var attempts = 3;
var cancelled = "Original unavailable: Cancelled.";
var message = (error) => error instanceof Error ? error.message : String(error);
var placedPhotos = (files) => new Set(Object.keys(assetUsage(files, []).photo));
var coverPhotos = (files) => new Set(Object.entries(assetUsage(files, []).photo).filter(([, places]) => places.some(({ spread }) => spread === coverInstance || spread === "")).map(([id2]) => id2));
async function materializePhotos(folder, store, requests, { signal = new AbortController().signal, progress } = {}) {
  const results2 = /* @__PURE__ */ new Map();
  let done = 0;
  const total = requests.length;
  const finish = (id2, result2) => {
    results2.set(id2, result2);
    progress?.({ done: ++done, total });
  };
  progress?.({ done, total });
  const missing = [];
  for (const request of requests) {
    const stored = await store.materialization(request.source, request.revisions.revision).catch(() => void 0);
    if (stored) finish(request.source.id, { state: "available", stored, revision: request.revisions.revision, reused: true });
    else missing.push(request);
  }
  for (const name3 of new Set(missing.map(({ source }) => source.locator.provider))) {
    const group = missing.filter(({ source }) => source.locator.provider === name3);
    await materializeGroup(folder, store, group, signal, finish);
  }
  for (const { source } of requests) if (!results2.has(source.id)) finish(source.id, { state: "unreadable", problem: cancelled });
  return results2;
}
async function materializeGroup(folder, store, group, signal, finish) {
  const provider = providerOf(group[0].source.locator);
  let pending2 = group;
  for (let attempt = 0; pending2.length && attempt < attempts && !signal.aborted; attempt++) {
    if (attempt > 0) pending2 = await reobserved2(folder, pending2, finish);
    if (!pending2.length) break;
    const byId = new Map(pending2.map((request) => [request.source.id, request]));
    const again = [];
    let staging;
    try {
      staging = await store.staging();
      const refs = pending2.map(({ source }) => ({ id: source.id, locator: source.locator }));
      for await (const result2 of provider.materialize(folder, refs, { staging, signal })) {
        const request = byId.get(result2.id);
        try {
          if (!request) continue;
          byId.delete(result2.id);
          if (!("file" in result2)) {
            finish(result2.id, { state: result2.state, problem: result2.problem });
            continue;
          }
          if (result2.before.revision !== result2.after.revision || result2.before.revision !== request.revisions.revision) {
            if (attempt + 1 < attempts) again.push(request);
            else finish(result2.id, { state: "unreadable", problem: "Original unavailable: The photo kept changing while its original was made." });
            continue;
          }
          if (signal.aborted) {
            byId.set(result2.id, request);
            continue;
          }
          const stored = await store.keepMaterialized(request.source, result2.before.revision, result2.file);
          finish(result2.id, { state: "available", stored, revision: result2.before.revision, reused: false });
        } catch (error) {
          if (request) finish(result2.id, { state: "unreadable", problem: "Original unavailable: " + message(error) });
        } finally {
          if ("file" in result2) await rm7(result2.file, { force: true });
        }
        if (signal.aborted) break;
      }
      if (!signal.aborted) for (const { source } of byId.values()) finish(source.id, { state: "unreadable", problem: "Original unavailable: The source produced no original." });
    } catch (error) {
      if (!signal.aborted) for (const { source } of [...byId.values(), ...again]) finish(source.id, { state: "unreadable", problem: "Original unavailable: " + message(error) });
      again.length = 0;
    } finally {
      if (staging) await rm7(staging, { recursive: true, force: true });
    }
    pending2 = again;
  }
}
async function reobserved2(folder, pending2, finish) {
  let observed;
  try {
    observed = await providerOf(pending2[0].source.locator).observe(folder, pending2.map(({ source, revisions }) => ({ id: source.id, locator: source.locator, known: { ...revisions } })));
    if (observed.length !== pending2.length) throw new Error("The source answered for " + observed.length + " of " + pending2.length + " photos.");
  } catch (error) {
    observed = pending2.map(() => ({ state: "unreadable", problem: "Original unavailable: " + message(error) }));
  }
  return pending2.flatMap((request, index) => {
    const result2 = observed[index];
    if (result2.state === "available" && result2.facts) return [{ ...request, revisions: result2.revisions }];
    finish(request.source.id, result2.state !== "available" ? { state: result2.state, problem: result2.problem } : { state: "unreadable", problem: "Original unavailable: The source now reports this photo as a file." });
    return [];
  });
}

// desktop/source-store.ts
import { constants as constants3 } from "node:fs";
import { createHash as createHash5, randomUUID as randomUUID4 } from "node:crypto";
import { copyFile as copyFile2, lstat as lstat3, mkdir as mkdir6, mkdtemp as mkdtemp5, open as open2, readFile as readFile4, readdir as readdir4, realpath as realpath8, rename as rename4, rm as rm8, stat as stat6, writeFile as writeFile4 } from "node:fs/promises";
import { extname as extname6, join as join10 } from "node:path";
import { z as z11 } from "zod";
var persistentRoot;
var stores = /* @__PURE__ */ new Map();
var digestBytes = (bytes) => createHash5("sha256").update(bytes).digest("hex");
var SourceChanged = class extends Error {
  constructor() {
    super("Source changed while being read.");
  }
};
var changedRetries = 3;
var photoRef = (source) => ({ id: source.id, locator: source.locator });
var materializedKey = (source) => "full:" + source.key;
var locatorKey = (locator) => locator.provider + ":" + locatorKindOf(locator).key(locator);
var asObservedSource = (observed) => observed.state !== "available" ? observed : observed.file !== void 0 ? { state: "available", revisions: observed.revisions, modified: observed.modified ?? (/* @__PURE__ */ new Date(0)).toISOString(), file: observed.file } : { state: "available", facts: true };
async function observeSource(folder, source) {
  if (source.kind !== "photo") return observeFile(folder, source);
  const ref = photoRef(source);
  const [observed] = await providerOf(ref.locator).observe(folder, [ref]);
  return asObservedSource(observed);
}
async function cloneSource(folder, source, staging) {
  if (source.kind !== "photo") return cloneFile(folder, source, staging);
  const ref = photoRef(source);
  for await (const copy of providerOf(ref.locator).materialize(folder, [ref], { staging, signal: new AbortController().signal })) {
    if ("file" in copy) return copy;
    return { state: copy.state, problem: copy.problem };
  }
  return { state: "unreadable", problem: "Original unavailable: The provider produced no file." };
}
var fileOf = (source) => fileSourceOf(source) ?? { kind: source.kind, path: source.name, linked: true };
async function hashFile(path) {
  const hash = createHash5("sha256");
  const handle = await open2(path, constants3.O_RDONLY | constants3.O_NOFOLLOW | constants3.O_NONBLOCK);
  for await (const chunk of handle.createReadStream()) hash.update(chunk);
  return hash.digest("hex");
}
var storedIndexSchema = z11.record(z11.string(), z11.object({
  digest: z11.string().regex(/^[a-f0-9]{64}$/).optional(),
  snapshot: z11.string(),
  path: z11.string(),
  observation: z11.string(),
  snapshotObservation: z11.string().optional(),
  width: z11.number().optional(),
  height: z11.number().optional(),
  modified: z11.string().optional(),
  direct: z11.boolean().optional(),
  key: z11.string().optional(),
  preview: z11.string().optional(),
  thumb: z11.string().optional(),
  earlier: z11.array(z11.string()).max(4).optional()
}));
var SourceStore = class _SourceStore {
  constructor(folder, root3, index) {
    this.folder = folder;
    this.root = root3;
    this.index = index;
  }
  folder;
  root;
  index;
  saved = {};
  version = 0;
  written = 0;
  writes = Promise.resolve();
  pins = /* @__PURE__ */ new Set();
  static async forBook(folder, fallback) {
    const requestedRoot = (await ownBookFolders(folder))?.sourceCache ?? persistentRoot ?? join10(fallback, "sources");
    await mkdir6(join10(requestedRoot, "content"), { recursive: true });
    await mkdir6(join10(requestedRoot, "books"), { recursive: true });
    const root3 = await realpath8(requestedRoot);
    const identity = await sourceBookKey(folder);
    const index = join10(root3, "books", identity + ".json");
    if (!stores.has(index)) stores.set(index, (async () => {
      const store = new _SourceStore(folder, root3, index);
      const registry2 = await readSourceRegistry(join10(root3, "books"), folder, identity, (value) => storedIndexSchema.parse(value));
      store.saved = registry2.entries;
      if (registry2.migrated) store.version++;
      return store;
    })());
    return stores.get(index);
  }
  /** Waits for the background digests and registry writes of every open store (tests, before removing their folders). */
  static async drain() {
    for (const store of await Promise.all([...stores.values()].map((promise) => promise.catch(() => void 0)))) await store?.digested().catch(() => {
    });
  }
  static async release(folder) {
    const identity = await sourceBookKey(folder).catch(() => void 0);
    for (const [key, promise] of stores) {
      const ownKey = !!identity && key.endsWith("/" + identity + ".json");
      const store = await promise.catch(() => void 0);
      if (!store) {
        if (ownKey) stores.delete(key);
        continue;
      }
      if (store.folder === folder || ownKey) {
        await store.settled().catch((error) => console.warn("ImageFlow could not retain source previews", error));
        stores.delete(key);
      }
    }
  }
  remember(source, stored) {
    this.saved[source.key] = stored;
    this.version++;
    if (within2(join10(this.root, "content"), stored.snapshot)) this.pins.add(stored.snapshot);
  }
  /**
   * Reads a source as the editor (in place) or an export (a private copy) needs it. `observed` is the state its provider
   * already reported for it in a batch (`readContent`), so a book's photos are observed once per provider.
   */
  async resolve(folder, source, options2 = {}) {
    const file = fileOf(source);
    try {
      const observed = options2.observed ? asObservedSource(options2.observed) : await observeSource(folder, source);
      if (observed.state !== "available") return await this.unavailable(source, observed, options2);
      if ("facts" in observed) return { status: { ...source, state: "available" } };
      const { file: actual, revisions: { revision } } = observed;
      const privatePin = options2.pin && source.kind === "photo";
      if (source.kind === "photo" && !options2.pin) {
        const details = await photoDetails(actual, null);
        const current = await observeSource(folder, source);
        if (current.state !== "available") return await this.unavailable(source, current, options2);
        if (!("revisions" in current) || current.revisions.revision !== revision) {
          if (options2.observed) return await this.resolve(folder, source, { ...options2, observed: void 0 });
          throw new SourceChanged();
        }
        const cache = renditionCacheFor(options2.cache ?? "");
        const extension3 = details.alpha ? ".png" : ".jpg";
        const previous2 = this.saved[source.key];
        const digest3 = previous2?.digest && previous2.path === file.path && previous2.observation === revision ? previous2.digest : void 0;
        const earlier = previous2?.direct && previous2.key !== details.key ? [previous2.preview, previous2.thumb].filter((path) => !!path) : previous2?.direct ? previous2.earlier : void 0;
        const stored = {
          path: file.path,
          snapshot: actual,
          observation: revision,
          direct: true,
          key: details.key,
          ...digest3 ? { digest: digest3 } : {},
          ...earlier?.length ? { earlier } : {},
          width: details.width,
          height: details.height,
          modified: observed.modified,
          preview: join10(cache, details.key + "-preview" + extension3),
          thumb: join10(cache, details.key + "-thumb" + extension3)
        };
        this.remember(source, stored);
        if (!digest3) this.recordDigest(source.key, actual, revision, async () => {
          const now = await observeSource(folder, source);
          return now.state === "available" && "revisions" in now ? now.revisions.revision : void 0;
        });
        return { status: { ...source, state: "available", ...digest3 ? { digest: digest3 } : {} }, stored };
      }
      const previous = this.saved[source.key];
      if (!privatePin && previous?.digest && !previous.direct && previous.path === file.path && previous.observation === revision && await stat6(previous.snapshot, { bigint: true }).then((info) => within2(join10(this.root, "content"), previous.snapshot) && fileStamp(info) === previous.snapshotObservation, () => false)) {
        if (source.kind === "photo" && !previous.modified) {
          previous.modified = observed.modified;
          this.remember(source, previous);
        }
        this.pins.add(previous.snapshot);
        return { status: { ...source, state: "available", digest: previous.digest }, stored: previous };
      }
      const requestedDirectory = privatePin ? join10(options2.cache, "pinned-sources") : join10(this.root, "content");
      await mkdir6(requestedDirectory, { recursive: true });
      const directory2 = await realpath8(requestedDirectory);
      const copy = await cloneSource(folder, source, directory2);
      if ("state" in copy) return await this.unavailable(source, copy, options2);
      const temporary = copy.file;
      try {
        if (copy.before.revision !== revision || copy.after.revision !== revision) {
          if (options2.observed && copy.before.revision === copy.after.revision) return await this.resolve(folder, source, { ...options2, observed: void 0 });
          throw new SourceChanged();
        }
        const digest3 = await hashFile(temporary);
        let dimensions = {};
        if (source.kind === "photo") {
          const named2 = temporary + extname6(file.path).toLowerCase();
          await rename4(temporary, named2);
          try {
            const { width, height } = await photoDetails(named2, null);
            await checkPixels(named2);
            dimensions = { modified: observed.modified, width, height };
          } finally {
            await rename4(named2, temporary);
          }
        }
        const snapshot = join10(directory2, digest3 + extname6(file.path).toLowerCase());
        if (!privatePin) this.pins.add(snapshot);
        if (!await hashFile(snapshot).then((value) => value === digest3, () => false)) await rename4(temporary, snapshot);
        const stored = { digest: digest3, snapshot, path: file.path, observation: revision, snapshotObservation: fileStamp(await stat6(snapshot, { bigint: true })), ...dimensions };
        if (!privatePin) this.remember(source, stored);
        return { status: { ...source, state: "available", digest: digest3 }, stored };
      } finally {
        await rm8(temporary, { force: true });
      }
    } catch (error) {
      const attempt = options2.attempt ?? 0;
      if (error instanceof SourceChanged && attempt < changedRetries) {
        await new Promise((resolve10) => setTimeout(resolve10, 40 * (attempt + 1)));
        return this.resolve(folder, source, { ...options2, observed: void 0, attempt: attempt + 1 });
      }
      return this.unavailable(source, fileFailure(error, file), options2);
    }
  }
  /** The status of a source that cannot be read now, with what was last read from it when that can stand in. */
  async unavailable(source, { state, problem }, options2) {
    if (state === "unapproved") return { status: { ...source, state, problem, cached: false, ...this.repairs(source, state) } };
    let stored = this.saved[source.key];
    if (stored?.direct) {
      const original = stored;
      stored = void 0;
      for (const path of [original.preview, original.thumb, ...original.earlier ?? []]) if (path && isRenditionPath(path, options2.cache ?? "")) {
        try {
          if (!(await lstat3(path)).isFile()) continue;
          const metadata = await sharp_runtime_default(path).metadata();
          if (metadata.width && metadata.height) {
            stored = { ...original, snapshot: path };
            break;
          }
        } catch {
        }
      }
    } else if (stored && (!stored.digest || !within2(join10(this.root, "content"), stored.snapshot) || await hashFile(stored.snapshot).then((digest4) => digest4 !== stored.digest, () => true))) stored = void 0;
    if (stored && within2(join10(this.root, "content"), stored.snapshot)) this.pins.add(stored.snapshot);
    const digest3 = stored?.digest ?? this.saved[source.key]?.digest;
    return { status: { ...source, state, problem, cached: !!stored, ...digest3 ? { digest: digest3 } : {}, ...this.repairs(source, state) }, stored };
  }
  // What a photo's provider offers for its state; a text or a file is located like a file.
  repairs(source, state) {
    const repairs = source.kind === "photo" ? providerOf(source.locator).repairs(state) : ["locate", "locate-folder"];
    return repairs.length ? { repairs: [...repairs] } : {};
  }
  /**
   * The full-resolution original of a photo without a file that is still valid for `revision` (ADR 0011, Where renders
   * are stored): recorded against that revision for the photo's current locator, and still the file that was stored.
   * Undefined when there is none, or when the revision moved since: the photo is then materialized again.
   */
  async materialization(source, revision) {
    const stored = this.saved[materializedKey(source)];
    if (!stored?.digest || stored.path !== locatorKey(source.locator) || stored.observation !== revision) return void 0;
    const intact = await stat6(stored.snapshot, { bigint: true }).then((info) => within2(join10(this.root, "content"), stored.snapshot) && fileStamp(info) === stored.snapshotObservation, () => false);
    if (!intact) return void 0;
    this.pins.add(stored.snapshot);
    return stored;
  }
  /**
   * A new folder for a provider to write originals into, inside the source cache so a checked file moves into
   * `content/` by a rename. Its caller removes it, with whatever is left in it.
   */
  async staging() {
    const directory2 = join10(this.root, "staging");
    await mkdir6(directory2, { recursive: true });
    return mkdtemp5(join10(directory2, "materialize-"));
  }
  /**
   * Takes a file a provider materialized for `revision` into the source cache: hashed, checked to be one still JPEG,
   * PNG or WebP whose pixels decode, moved to `content/<sha256>.<ext>` and recorded against the revision. The file is
   * the host's from then on; one that fails a check is left where it is for the caller to remove.
   */
  async keepMaterialized(source, revision, file) {
    const digest3 = await hashFile(file);
    const metadata = await sharp_runtime_default(file, { failOn: "warning" }).metadata();
    const extension3 = { jpeg: ".jpg", png: ".png", webp: ".webp" }[metadata.format ?? ""];
    if (!extension3 || !metadata.width || !metadata.height || (metadata.pages ?? 1) > 1) throw new Error("Expected a still JPEG, PNG or WebP image.");
    await sharp_runtime_default(file, { failOn: "warning" }).resize({ width: 1, height: 1 }).toBuffer();
    const turned = (metadata.orientation ?? 1) >= 5;
    const directory2 = join10(this.root, "content");
    const snapshot = join10(directory2, digest3 + extension3);
    this.pins.add(snapshot);
    if (!await hashFile(snapshot).then((value) => value === digest3, () => false)) await rename4(file, snapshot);
    const stored = {
      digest: digest3,
      snapshot,
      path: locatorKey(source.locator),
      observation: revision,
      snapshotObservation: fileStamp(await stat6(snapshot, { bigint: true })),
      width: turned ? metadata.height : metadata.width,
      height: turned ? metadata.width : metadata.height
    };
    this.saved[materializedKey(source)] = stored;
    this.version++;
    return stored;
  }
  /**
   * A private copy of a materialized original in an export job's `pinned-sources`, as every file photo of an export is
   * read (ADR 0005): the job keeps printing these bytes whatever happens to the cache meanwhile. Checked against the
   * digest it was recorded with.
   */
  async pinMaterialized(stored, cache) {
    const requested = join10(cache, "pinned-sources");
    await mkdir6(requested, { recursive: true });
    const pinned = join10(await realpath8(requested), stored.digest + extname6(stored.snapshot));
    if (await hashFile(pinned).then((value) => value === stored.digest, () => false)) return pinned;
    const temporary = pinned + "." + randomUUID4() + ".tmp";
    try {
      await copyFile2(stored.snapshot, temporary, constants3.COPYFILE_FICLONE);
      if (await hashFile(temporary) !== stored.digest) throw new Error("The stored original changed.");
      await rename4(temporary, pinned);
    } finally {
      await rm8(temporary, { force: true });
    }
    return pinned;
  }
  /** The revision a source had when it was last read; what its provider's watch compares the source with. */
  observed(key) {
    return this.saved[key]?.observation;
  }
  digests = Promise.resolve();
  /** Told when a background digest of a photo read in place is known (assets-meta.json records it, ADR 0010). */
  onDigest;
  /** Records a photo's digest after it was read in place, one file at a time, if it is still the same file. */
  recordDigest(key, path, observation2, current) {
    this.digests = this.digests.then(async () => {
      if (this.saved[key]?.observation !== observation2 || this.saved[key]?.digest) return;
      const digest3 = await hashFile(path);
      if (await current() !== observation2 || this.saved[key]?.observation !== observation2) return;
      this.saved[key] = { ...this.saved[key], digest: digest3 };
      this.version++;
      this.onDigest?.(key, observation2, digest3);
      await this.settled();
    }).catch(() => {
    });
  }
  /** Waits for digests being recorded in the background (tests). */
  async digested() {
    await this.digests;
    await this.settled();
  }
  async settled() {
    const task = this.writes.then(async () => {
      while (this.written !== this.version) {
        const version = this.version;
        const temporary = this.index + "." + randomUUID4() + ".tmp";
        await writeFile4(temporary, JSON.stringify(this.saved));
        await rename4(temporary, this.index);
        this.written = version;
      }
    });
    this.writes = task.catch(() => {
    });
    await task;
  }
};
var cleanup = Promise.resolve();

// desktop/mirror.ts
import { createHash as createHash6, randomUUID as randomUUID5 } from "node:crypto";
import { constants as constants4 } from "node:fs";
import { copyFile as copyFile3, lstat as lstat4, mkdir as mkdir7, open as open3, rename as rename5, rm as rm9, writeFile as writeFile5 } from "node:fs/promises";
import { dirname as dirname7, join as join11 } from "node:path";

// src/mirror.ts
import { z as z12 } from "zod";
var mirrorFile = "mirror.json";
var mirrorFolder = "mirror";
var mirrorVersion = 1;
var object3 = (shape) => z12.looseObject(shape);
var mirrorEntrySchema = object3({
  /** SHA-256 of the mirrored bytes, as hex. A mirror file with other bytes counts as absent. */
  digest: z12.string().regex(/^[a-f0-9]{64}$/),
  /** The mirror file's extension: `.md` for a text, the original's for a parameter file, or none. */
  ext: z12.string().regex(/^(\.[a-z0-9]{1,10})?$/),
  /** When a Mac read these bytes from the original, as an ISO instant. */
  observed: z12.iso.datetime()
});
var mirrorSchema = object3({ version: z12.literal(mirrorVersion), sources: z12.record(z12.string(), mirrorEntrySchema) });
var plainId = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
function mirrorExtension(kind, path) {
  if (kind === "markdown") return ".md";
  const name3 = path.slice(path.lastIndexOf("/") + 1);
  const ext = name3.lastIndexOf(".") > 0 ? name3.slice(name3.lastIndexOf(".")).toLowerCase() : "";
  return /^(\.[a-z0-9]{1,10})?$/.test(ext) ? ext : void 0;
}
function mirrorPath(key, ext) {
  const at = key.indexOf(":");
  const kind = key.slice(0, at), id2 = key.slice(at + 1);
  if (kind !== "markdown" && kind !== "file" || !plainId.test(id2) || id2.endsWith(".") || !/^(\.[a-z0-9]{1,10})?$/.test(ext)) return void 0;
  return mirrorFolder + "/" + (kind === "markdown" ? "texts" : "files") + "/" + id2 + ext;
}
var dayOf = (iso) => new Date(iso).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric" });
var mirrorDay = (iso) => iso && !Number.isNaN(new Date(iso).getTime()) ? dayOf(iso) : "";
var mirrorKey = /^(?:markdown|file):[A-Za-z0-9](?:[A-Za-z0-9._-]{0,126}[A-Za-z0-9_-])?$/;

// desktop/mirror.ts
var maximumIndexBytes = 4 * 1024 * 1024;
var maximumFileBytes = 20 * 1024 * 1024;
async function readMirror(folder) {
  try {
    const handle = await open3(join11(folder, mirrorFile), constants4.O_RDONLY | constants4.O_NOFOLLOW | constants4.O_NONBLOCK);
    try {
      const info = await handle.stat();
      if (!info.isFile() || info.size > maximumIndexBytes) return { entries: {}, rest: {} };
      const value = JSON.parse(await handle.readFile("utf8"));
      const version = value && typeof value === "object" ? value.version : void 0;
      if (typeof version === "number" && version !== mirrorVersion) return { entries: {}, newer: true, rest: {} };
      const parsed = mirrorSchema.safeParse(value);
      if (!parsed.success) return { entries: {}, rest: {} };
      const { version: _version, sources, ...rest } = parsed.data;
      return { entries: sources, rest };
    } finally {
      await handle.close();
    }
  } catch {
    return { entries: {}, rest: {} };
  }
}
async function readBytes(path) {
  try {
    const handle = await open3(path, constants4.O_RDONLY | constants4.O_NOFOLLOW | constants4.O_NONBLOCK);
    try {
      const info = await handle.stat();
      return info.isFile() && info.size <= maximumFileBytes ? await handle.readFile() : void 0;
    } finally {
      await handle.close();
    }
  } catch {
    return void 0;
  }
}
var digestOf = (bytes) => createHash6("sha256").update(bytes).digest("hex");
async function ownFolder(folder, relative10, create) {
  const parts = dirname7(relative10).split("/");
  for (let i = 1; i <= parts.length; i++) {
    const directory2 = join11(folder, ...parts.slice(0, i));
    if (create) await mkdir7(directory2, { recursive: true });
    const info = await lstat4(directory2).catch(() => void 0);
    if (!info?.isDirectory()) return false;
  }
  return true;
}
async function mirrored(folder, mirror, key) {
  const entry = mirror.entries[key];
  const relative10 = entry && mirrorPath(key, entry.ext);
  if (!relative10 || !await ownFolder(folder, relative10, false)) return void 0;
  const file = join11(folder, relative10);
  const bytes = await readBytes(file);
  return bytes && digestOf(bytes) === entry.digest ? { bytes, file, entry } : void 0;
}
var writes = /* @__PURE__ */ new Map();
function updateMirror(folder, read, linked) {
  const task = (writes.get(folder) ?? Promise.resolve()).then(async () => {
    if (!await holdsProjectLock(folder)) return;
    const mirror = await readMirror(folder);
    if (mirror.newer) return;
    const entries = { ...mirror.entries };
    let changed = false;
    for (const [key, entry] of Object.entries(entries)) if (!linked.has(key)) {
      const relative10 = mirrorPath(key, entry.ext);
      if (relative10 && await ownFolder(folder, relative10, false)) await rm9(join11(folder, relative10), { force: true });
      delete entries[key];
      changed = true;
    }
    for (const { key, ext, digest: digest3, snapshot, observed } of read) {
      const relative10 = linked.has(key) ? mirrorPath(key, ext) : void 0;
      if (!relative10) continue;
      const previous = entries[key];
      const target = join11(folder, relative10);
      if (previous?.digest === digest3 && previous.ext === ext && await ownFolder(folder, relative10, false) && await lstat4(target).then((info) => info.isFile(), () => false)) continue;
      if (!await ownFolder(folder, relative10, true)) continue;
      const staging2 = join11(dirname7(target), ".imageflow-write-" + randomUUID5() + ".tmp");
      try {
        await copyFile3(snapshot, staging2, constants4.COPYFILE_EXCL);
        const bytes = await readBytes(staging2);
        if (!bytes || digestOf(bytes) !== digest3) continue;
        await rename5(staging2, target);
      } catch {
        continue;
      } finally {
        await rm9(staging2, { force: true });
      }
      const old = previous && previous.ext !== ext ? mirrorPath(key, previous.ext) : void 0;
      if (old) await rm9(join11(folder, old), { force: true });
      entries[key] = { digest: digest3, ext, observed: observed ?? (/* @__PURE__ */ new Date()).toISOString() };
      changed = true;
    }
    if (!changed) return;
    const staging = join11(folder, ".imageflow-write-" + randomUUID5() + ".tmp");
    try {
      await writeFile5(staging, canonicalJsonIndented({ ...mirror.rest, version: mirrorVersion, sources: entries }) + "\n", { flag: "wx", mode: 420 });
      await rename5(staging, join11(folder, mirrorFile));
    } finally {
      await rm9(staging, { force: true });
    }
  }).catch((error) => console.warn("ImageFlow could not write the mirror of linked texts and files", error));
  writes.set(folder, task);
  void task.finally(() => {
    if (writes.get(folder) === task) writes.delete(folder);
  });
  return task;
}

// desktop/providers/file-apps/index.ts
import { extname as extname7 } from "node:path";

// desktop/providers/file-apps/obsidian.ts
import { stat as stat7 } from "node:fs/promises";
import { dirname as dirname8, join as join12 } from "node:path";
var remembered = /* @__PURE__ */ new Map();
var remember = 6e4;
async function obsidianVault(file, now = Date.now()) {
  const looked = [];
  let vault;
  for (let folder = dirname8(file); ; folder = dirname8(folder)) {
    const known = remembered.get(folder);
    if (known && known.until > now) {
      vault = known.vault;
      break;
    }
    looked.push(folder);
    if (await stat7(join12(folder, ".obsidian")).then((info) => info.isDirectory(), () => false)) {
      vault = folder;
      break;
    }
    if (dirname8(folder) === folder) break;
  }
  for (const folder of looked) remembered.set(folder, { vault, until: now + remember });
  return vault;
}
var obsidianURL = (file) => "obsidian://open?path=" + encodeURIComponent(file);
var obsidian = {
  id: "obsidian",
  label: "Obsidian",
  dialect: "obsidian",
  extensions: [".md", ".markdown"],
  claims: async (file) => await obsidianVault(file) !== void 0,
  async open(file) {
    try {
      await (await import("electron")).shell.openExternal(obsidianURL(file));
    } catch {
      throw new Error("Obsidian could not be opened. Is it installed?");
    }
  }
};

// desktop/providers/file-apps/index.ts
var fileApps = [obsidian];
async function fileAppFor(file) {
  const extension3 = extname7(file).toLowerCase();
  for (const app of fileApps) {
    if (app.extensions.includes(extension3) && await app.claims(file).catch(() => false)) return app;
  }
}

// desktop/asset-facts.ts
import { randomUUID as randomUUID6 } from "node:crypto";
import { constants as constants5 } from "node:fs";
import { open as open4, rename as rename6, rm as rm10, writeFile as writeFile6 } from "node:fs/promises";
import { join as join13 } from "node:path";
var maximumBytes2 = 16 * 1024 * 1024;
var flushDelay = 400;
async function readAssetsMeta(folder) {
  try {
    const handle = await open4(join13(folder, assetsMetaFile), constants5.O_RDONLY | constants5.O_NOFOLLOW | constants5.O_NONBLOCK);
    try {
      const info = await handle.stat();
      if (!info.isFile() || info.size > maximumBytes2) return { facts: {}, rest: {} };
      const value = JSON.parse(await handle.readFile("utf8"));
      const version = value && typeof value === "object" ? value.version : void 0;
      if (typeof version === "number" && version !== assetsMetaVersion) return { facts: {}, newer: true, rest: {} };
      const parsed = assetsMetaSchema.safeParse(value);
      if (!parsed.success) return { facts: {}, rest: {} };
      const { version: _version, assets, ...rest } = parsed.data;
      return { facts: assets, rest };
    } finally {
      await handle.close();
    }
  } catch {
    return { facts: {}, rest: {} };
  }
}
async function readAssetFacts(folder) {
  return (await readAssetsMeta(folder)).facts;
}
async function writeAssetFacts(folder, facts, current) {
  const { newer: newer2, rest } = current ?? await readAssetsMeta(folder);
  if (newer2) {
    console.warn("ImageFlow keeps assets-meta.json, which a newer version of ImageFlow wrote.");
    return;
  }
  const bytes = canonicalJsonIndented({ ...rest, version: assetsMetaVersion, assets: facts }) + "\n";
  const staging = join13(folder, ".imageflow-write-" + randomUUID6() + ".tmp");
  try {
    await writeFile6(staging, bytes, { flag: "wx", mode: 420 });
    await rename6(staging, join13(folder, assetsMetaFile));
  } finally {
    await rm10(staging, { force: true });
  }
}
var same = (a, b) => !!a && !!b && canonicalJsonIndented({ ...a, verified: "" }) === canonicalJsonIndented({ ...b, verified: "" });
var knownKeys = new Set(Object.keys(assetFactSchema.shape));
var unknownOf = (fact) => Object.fromEntries(Object.entries(fact ?? {}).filter(([key]) => !knownKeys.has(key)));
var captureOf = (source) => Object.fromEntries(captureFields.flatMap((field) => source[field] ? [[field, source[field]]] : []));
var registry = /* @__PURE__ */ new Map();
var AssetFacts = class _AssetFacts {
  // A read-only set keeps what it learns in memory for its load and never writes it.
  constructor(folder, writable = true) {
    this.folder = folder;
    this.writable = writable;
  }
  folder;
  writable;
  facts = {};
  // What a resolved photo looked like (the original's stamp, size and capture data), until its digest is known.
  notes = /* @__PURE__ */ new Map();
  digests = /* @__PURE__ */ new Map();
  dirty = /* @__PURE__ */ new Set();
  removed = /* @__PURE__ */ new Set();
  timer;
  writes = Promise.resolve();
  /** The facts of a book, loaded once per open session; `release` drops them. */
  static forBook(folder) {
    if (!registry.has(folder)) registry.set(folder, (async () => {
      const facts = new _AssetFacts(folder);
      facts.facts = await readAssetFacts(folder);
      return facts;
    })());
    return registry.get(folder);
  }
  /**
   * The facts of a book that is only read (read-only, pinned or temporary loads): never registered, never written. Of a
   * book that is open here they are the ones its session holds now, which are newer than the file it writes a moment
   * later: a preview stored meanwhile is not looked for again.
   */
  static async readOnly(folder) {
    const facts = new _AssetFacts(folder, false);
    const open9 = registry.get(folder);
    facts.facts = open9 ? { ...(await open9).all() } : await readAssetFacts(folder);
    return facts;
  }
  /** Writes what is pending and forgets the book's facts. */
  static async release(folder) {
    const loaded3 = registry.get(folder);
    registry.delete(folder);
    await (await loaded3?.catch(() => void 0))?.flush();
  }
  /** Whether an open session registered the facts of this book. */
  static registered(folder) {
    return registry.has(folder);
  }
  /**
   * Replaces a book's facts with the ones a sync pull merged (ADR 0010, per-asset rule): written now, whether or not a
   * session holds them, and adopted by a session that does, after writing what it had pending.
   */
  static async adoptSynced(folder, facts) {
    const loaded3 = await registry.get(folder)?.catch(() => void 0);
    if (loaded3) {
      await loaded3.flush();
      loaded3.facts = { ...facts };
      loaded3.notes.clear();
      loaded3.digests.clear();
    }
    await writeAssetFacts(folder, facts);
  }
  get(id2) {
    return this.facts[id2];
  }
  all() {
    return this.facts;
  }
  /** A photo was resolved from its original: remember it, and record it once its digest is known. */
  note(id2, observation2, details, digest3) {
    this.notes.set(id2, { observation: observation2, width: details.width, height: details.height, capture: captureOf(details) });
    if (digest3) this.digests.set(id2, { observation: observation2, digest: digest3 });
    this.commit(id2);
  }
  /** A background digest finished for the original with this stamp. */
  digest(id2, observation2, digest3) {
    this.digests.set(id2, { observation: observation2, digest: digest3 });
    this.commit(id2);
  }
  commit(id2) {
    const note = this.notes.get(id2);
    const digest3 = this.digests.get(id2);
    if (!note || !digest3 || note.observation !== digest3.observation) return;
    const previous = this.facts[id2];
    const fact = assetFactSchema.safeParse({
      ...previous?.digest === digest3.digest ? unknownOf(previous) : {},
      digest: digest3.digest,
      width: note.width,
      height: note.height,
      ...note.capture,
      verified: (/* @__PURE__ */ new Date()).toISOString()
    });
    if (!fact.success) return;
    if (same(this.facts[id2], fact.data)) return;
    this.facts[id2] = fact.data;
    this.removed.delete(id2);
    this.dirty.add(id2);
    this.schedule();
  }
  /**
   * Records what a provider reported for a photo without a file (ADR 0011): its facts, revisions and provided values,
   * with the digest of its stored preview. Keys of the earlier fact this version does not know stay while the digest
   * does. Returns whether the fact changed, or undefined for facts that are not valid, which are not recorded.
   */
  provide(id2, reported) {
    const previous = this.facts[id2];
    const { digest: digest3, width, height, revisions, provided, extra, verified = (/* @__PURE__ */ new Date()).toISOString() } = reported;
    const fact = assetFactSchema.safeParse({
      ...previous?.digest === digest3 ? unknownOf(previous) : {},
      digest: digest3,
      width,
      height,
      ...captureOf(reported),
      ...revisions ? { revisions } : {},
      ...provided && Object.keys(provided).length ? { provided } : {},
      ...extra ? { extra } : {},
      verified
    });
    if (!fact.success) return void 0;
    if (same(previous, fact.data)) return false;
    this.facts[id2] = fact.data;
    this.notes.delete(id2);
    this.digests.delete(id2);
    this.removed.delete(id2);
    this.dirty.add(id2);
    this.schedule();
    return true;
  }
  /** Drops facts of photos that left the book. Facts of photos with a missing original stay: they are the fallback. */
  prune(ids) {
    const keep = new Set(ids);
    for (const id2 of Object.keys(this.facts)) if (!keep.has(id2)) {
      delete this.facts[id2];
      this.dirty.delete(id2);
      this.removed.add(id2);
      this.schedule();
    }
  }
  schedule() {
    if (this.timer || !this.writable) return;
    this.timer = setTimeout(() => {
      this.timer = void 0;
      void this.flush();
    }, flushDelay);
    this.timer.unref?.();
  }
  /** Writes pending changes now, if this process holds the book's writer lock; otherwise they are dropped. */
  flush() {
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = void 0;
    }
    const task = this.writes.then(async () => {
      if (!this.dirty.size && !this.removed.size) return;
      const changed = [...this.dirty], removed = [...this.removed];
      this.dirty.clear();
      this.removed.clear();
      const requeue = () => {
        for (const id2 of changed) if (this.facts[id2] && !this.removed.has(id2)) this.dirty.add(id2);
        for (const id2 of removed) if (!this.facts[id2] && !this.dirty.has(id2)) this.removed.add(id2);
        if (this.dirty.size || this.removed.size) this.schedule();
      };
      if (!await holdsProjectLock(this.folder)) return;
      try {
        const file = await readAssetsMeta(this.folder);
        const current = file.facts;
        for (const id2 of removed) delete current[id2];
        for (const id2 of changed) if (this.facts[id2]) current[id2] = this.facts[id2];
        await writeAssetFacts(this.folder, current, file);
      } catch (error) {
        requeue();
        throw error;
      }
    }).catch((error) => console.warn("ImageFlow could not write assets-meta.json", error));
    this.writes = task;
    return task;
  }
};

// desktop/sync-pull.ts
import { createHash as createHash8, randomUUID as randomUUID7 } from "node:crypto";
import { constants as constants7 } from "node:fs";
import { lstat as lstat5, mkdir as mkdir8, open as open6, readdir as readdir6, readFile as readFile6, realpath as realpath10, rename as rename7, rm as rm11, rmdir } from "node:fs/promises";
import { dirname as dirname9, extname as extname8, join as join15 } from "node:path";
import { z as z14 } from "zod";

// src/sync-merge.ts
import { parseDocument as parseDocument2, stringify } from "yaml";

// src/pull-summary.ts
function pullChanges(before, after, files) {
  const old = new Map(before.spreads.map((spread) => [spread.id, canonicalJson(spread)]));
  const next = new Set(after.spreads.map(({ id: id2 }) => id2));
  return {
    spreads: {
      added: after.spreads.filter(({ id: id2 }) => !old.has(id2)).length,
      removed: before.spreads.filter(({ id: id2 }) => !next.has(id2)).length,
      changed: after.spreads.filter((spread) => old.has(spread.id) && old.get(spread.id) !== canonicalJson(spread)).length
    },
    files: [...files].sort()
  };
}
function pullLabel({ spreads, files }) {
  const parts = summaryParts({ spreads, files });
  return "Sync pull" + (parts ? ": " + parts : "");
}
function summaryParts({ spreads, files }) {
  const counts = [["added", spreads.added], ["removed", spreads.removed], ["changed", spreads.changed]].filter(([, count]) => count).map(([what, count], i) => (i ? String(count) : count + (count === 1 ? " spread" : " spreads")) + " " + what).join(", ");
  const of = (folder, noun) => {
    const count = files.filter((path) => path.startsWith(folder + "/")).length;
    return count ? count + " " + noun + (count === 1 ? "" : "s") : "";
  };
  return [counts, [of("template", "template file"), of("texts", "text"), of("files", "file")].filter(Boolean).join(", ")].filter(Boolean).join("; ");
}

// src/sync-snapshot.ts
import { z as z13 } from "zod";

// src/book-revision.ts
var revisionVersion = "imageflow-book-state-1";
var portableReference = (reference2) => reference2 !== null && typeof reference2 === "object" && reference2.linked === true ? { linked: true, ...textDialectId(reference2) ? { dialect: textDialectId(reference2) } : {} } : reference2;
var portableReferences = (references) => Object.fromEntries(Object.entries(references).map(([id2, reference2]) => [id2, portableReference(reference2)]));
var portableProject = (project) => ({ ...project, texts: portableReferences(project.texts), files: portableReferences(project.files) });
var portablePhotos = (photos) => Object.fromEntries(Object.entries(photos).map(([id2, photo]) => [id2, portableEntry(photo)]));
var hex = (bytes) => [...new Uint8Array(bytes)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
var digestOf2 = async (project, photos, contentDigests) => {
  const text3 = canonicalJson({ version: revisionVersion, project: portableProject(project), photos: portablePhotos(photos), content: contentDigests });
  return hex(await globalThis.crypto.subtle.digest("SHA-256", new TextEncoder().encode(text3)));
};
async function computeBookStateRevision({ project, photos, contentDigests }) {
  return digestOf2({ ...project, schemaVersion: bookFormatOf(project) }, photos, contentDigests);
}
async function computeLegacyMergeRevision({ project, photos, contentDigests }) {
  return digestOf2(withBookFormat({ ...project, schemaVersion: bookFormatOf(project) }, photos), photos, contentDigests);
}

// src/sync-snapshot.ts
var sha2562 = z13.string().regex(/^[a-f0-9]{64}$/);
var uuid = z13.uuid();
var uuidSource = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}";
var uuidPattern = new RegExp("^" + uuidSource + "$");
var extension2 = z13.string().regex(/^\.[a-z0-9]{1,10}$/);
var commitHeaderVersion = 2;
var commitHeaderSchema = z13.object({
  version: z13.literal(commitHeaderVersion),
  commitId: uuid,
  bookId: uuid,
  // `[]` for the first commit, `[previous]` for an ordinary push, every superseded tip when a fork is closed.
  parents: z13.array(uuid).max(16),
  bookStateRevision: sha2562,
  createdAt: z13.iso.datetime(),
  title: z13.string().max(400),
  stateDigest: sha2562,
  // The book's 320 px JPEG cover, `books/<bookId>/covers/<coverDigest>.jpg`, so a book that is only on the remote has a
  // thumbnail in the library (#283). A push without a cover of its own carries its parent's forward.
  coverDigest: sha2562.optional()
}).strict();
var NewerSyncFormatError = class extends Error {
  code = "SYNC_FORMAT_NEWER";
  constructor() {
    super("This book was synced by a newer version of ImageFlow. Update ImageFlow to sync it. The book was not changed.");
    this.name = "NewerSyncFormatError";
  }
};
var newer = (value, schema, current = 1) => {
  if (!value || typeof value !== "object") return false;
  const version = value.version;
  if (typeof version === "number" && version > current) return true;
  return version === current && schema.loose().safeParse(value).success;
};
var remoteIdentitySchema = z13.object({ version: z13.literal(1), remoteId: uuid }).strict();
var bookTombstoneSchema = z13.object({ version: z13.literal(1), bookId: uuid, deletedAt: z13.iso.datetime() }).strict();
var reader = (schema) => (value) => {
  const parsed = schema.safeParse(value);
  if (parsed.success) return parsed.data;
  if (newer(value, schema)) throw new NewerSyncFormatError();
  return void 0;
};
var readRemoteIdentity = reader(remoteIdentitySchema);
var readBookTombstone = reader(bookTombstoneSchema);
var contentPath = z13.string().max(1024).refine((path) => /^(?:texts|files|template)\/./.test(path) && path.split("/").every((part) => part && part !== "." && part !== ".." && !part.includes("\\")), "A content path must stay inside texts/, files/ or template/.");
var stateBlobSchema = z13.object({
  version: z13.literal(1),
  // project.json and photos.json with every linked path reduced to its file name (`portableManifests`).
  project: z13.record(z13.string(), z13.unknown()),
  photos: z13.record(z13.string(), z13.unknown()),
  assetsMeta: assetsMetaSchema,
  // SHA-256 of each owned referenced text and file and of every template file, by its path in the book.
  content: z13.record(contentPath, sha2562),
  // Owned originals (photos/ entries that are not linked), by source ID: `books/<bookId>/originals/<digest><ext>`.
  originals: z13.record(z13.string(), z13.object({ digest: sha2562, ext: extension2 }).strict()),
  // When a commit first named each owned original's version and from which Mac (#283), carried forward while the version
  // stays: a commit names its originals before they upload (ADR 0012), so one that never arrives can be reported as never
  // uploaded from that Mac. A field of its own, so a build that does not know it reads the blob as one a newer version
  // wrote (`NewerSyncFormatError`, "Update ImageFlow") rather than as damaged.
  named: z13.record(z13.string(), z13.object({ digest: sha2562, at: z13.iso.datetime(), by: z13.string().max(100).optional() }).strict()).optional(),
  // Screen proxies by the original's digest: `books/<bookId>/proxies/<originalDigest>-preview-v1<ext>`, with the proxy's own SHA-256.
  proxies: z13.record(sha2562, z13.object({ sha256: sha2562, ext: z13.enum([".jpg", ".png"]) }).strict()),
  // The mirror of the book's linked texts and parameter files (ADR 0015): the `sources` of `mirror.json`, by source
  // key, whose bytes are content blobs (`books/<bookId>/content/<digest>`). Written only for a book that has any, so
  // other books stay readable by a build from before it; such a build refuses a snapshot with it (`NewerSyncFormatError`)
  // instead of dropping the mirror. Not part of the book-state revision: a mirror alone never makes a book diverge.
  mirror: z13.record(z13.string().regex(mirrorKey), mirrorEntrySchema).optional()
}).strict();
var blobKeyPattern = new RegExp("^books/" + uuidSource + "/(?:content/[a-f0-9]{64}|originals/[a-f0-9]{64}\\.[a-z0-9]{1,10}|proxies/[a-f0-9]{64}-preview-v1\\.(?:jpg|png)|covers/[a-f0-9]{64}\\.jpg)$");
var linkedReference = (reference2) => !!reference2 && typeof reference2 === "object" && reference2.linked === true && typeof reference2.path === "string";
var isEntry = (value) => !!value && typeof value === "object" && !Array.isArray(value);
var withPath = (reference2, path) => ({ ...reference2, path });
var mapReferences = (references, map) => Object.fromEntries(Object.entries(references).map(([id2, reference2]) => [id2, linkedReference(reference2) ? map(id2, reference2) : reference2]));
function projectManifests(snapshot, local) {
  const localPath = (references, id2) => {
    const reference2 = references?.[id2];
    return linkedReference(reference2) ? reference2.path : void 0;
  };
  const project = snapshot.project;
  return {
    project: {
      ...project,
      texts: mapReferences(project.texts ?? {}, (id2, reference2) => withPath(reference2, localPath(local.project?.texts, id2) ?? unlocatedPath(reference2.path))),
      files: mapReferences(project.files ?? {}, (id2, reference2) => withPath(reference2, localPath(local.project?.files, id2) ?? unlocatedPath(reference2.path)))
    },
    photos: Object.fromEntries(Object.entries(snapshot.photos).map(([id2, photo]) => [id2, isEntry(photo) ? adoptedEntry(photo, local.photos?.[id2]) : photo]))
  };
}
function missingOwnedContent(project, content) {
  const missing = [];
  for (const references of [project.texts ?? {}, project.files ?? {}]) {
    for (const reference2 of Object.values(references)) {
      if (typeof reference2 !== "string" && !(reference2 !== null && typeof reference2 === "object" && typeof reference2.path === "string")) continue;
      if (sourceLinked(reference2)) continue;
      const path = sourcePath(reference2);
      if (!(path in content)) missing.push(path);
    }
  }
  return [...new Set(missing)].sort();
}
var captureInstant = ({ dateTime, offset }) => offset ? Date.parse(dateTime + offset) : NaN;
function capturedAhead(here, there) {
  const [mine, theirs] = [here?.captured, there?.captured];
  if (!here || !there || !mine?.offset || !theirs || here.extra?.offsetGuessed === true) return false;
  const sameMoment = theirs.offset ? captureInstant(mine) === captureInstant(theirs) : mine.dateTime === theirs.dateTime;
  if (!sameMoment) return false;
  const guessed = there.extra?.offsetGuessed === true;
  if (mine.offset === theirs.offset) return guessed;
  return guessed || !theirs.offset || here.verified > there.verified;
}
function withCaptureOf(there, here) {
  if (!here?.captured || !capturedAhead(here, there)) return there;
  const { extra: kept, ...rest } = there;
  const { offsetGuessed: _guessed, ...extra } = kept ?? {};
  return { ...rest, captured: here.captured, verified: here.verified, ...Object.keys(extra).length ? { extra } : {} };
}

// desktop/revisions.ts
import { createHash as createHash7 } from "node:crypto";
import { constants as constants6 } from "node:fs";
import { access as access2, open as open5, readdir as readdir5, readFile as readFile5, realpath as realpath9, stat as stat8 } from "node:fs/promises";
import { isAbsolute as isAbsolute5, join as join14, relative as relative4, resolve as resolve3, sep as sep4 } from "node:path";
var manifests = ["project.json", "photos.json"];
var contentFolders = ["template", "texts", "photos", "files"];
var isExisting = (state) => state.kind === "file" || state.kind === "directory";
var maximumIndexedFiles = 8192;
var ignoredName = (name3) => name3 === ".DS_Store" || name3 === ".imageflow" || name3 === ".imageflow-sdk" || // A Git repository an agent or user keeps for the template and texts; ImageFlow neither reads nor renders it.
name3 === ".git" || // Installed packages only feed the template dependency rebuild script; books use the saved bundle in template/vendor (ADR 0006).
name3 === "node_modules" || name3.startsWith(".imageflow-write-") || /(?:\.sw[opx]|\.tmp|~)$/.test(name3);
var portable = (path) => path.split(sep4).join("/");
var linkedTextPath = (path) => path.startsWith("@markdown/") || path.startsWith("@file/");
var books3 = /* @__PURE__ */ new Map();
var rememberedBooks = 4096;
function sameBook(a, b) {
  if (typeof a !== "string" || !b) return false;
  if (a === b) return true;
  const book = books3.get(a);
  return book !== void 0 && book === books3.get(b);
}
function isProjectInputPath(path) {
  if (path === "project.json" || path === "photos.json") return true;
  const [folder, ...parts] = path.split(sep4);
  return contentFolders.some((name3) => name3 === folder) && parts.every((name3) => name3 && name3 !== "." && name3 !== ".." && !ignoredName(name3));
}
function quietReloadPath(path) {
  return path !== "project.json" && path !== "photos.json" && path.split(sep4)[0] !== "template";
}
var ProjectRevisionError = class extends Error {
  constructor(code2, path, options2) {
    const messages = {
      "source-changed": "Book inputs changed during revision capture.",
      "source-missing": "A required book input is missing.",
      "source-outside-project": "A book input points outside its folder.",
      "source-unreadable": "A book input could not be read."
    };
    super(path ? messages[code2] + " " + path : messages[code2], options2);
    this.code = code2;
    this.path = path;
    this.name = "ProjectRevisionError";
  }
  code;
  path;
};
function isMissing(error) {
  const code2 = error.code;
  return code2 === "ENOENT" || code2 === "ENOTDIR";
}
function isInside(base, path) {
  const rel = relative4(base, path);
  return rel !== "" && rel !== ".." && !rel.startsWith(".." + sep4) && !isAbsolute5(rel);
}
async function inspect(root3, { path, folder, external, token: token2 }) {
  if (token2 !== void 0) return token2 ? { kind: "provided", token: token2 } : { kind: "unavailable" };
  const base = folder ? join14(root3, folder) : root3;
  const candidate = external ?? resolve3(root3, path);
  const isTemplateRoot = path === "template" && folder === "template";
  if (external && !await approvedSource(root3, { key: path.slice(1).replace("/", ":"), kind: folder === "photos" ? "photo" : folder === "texts" ? "markdown" : "file", path: external, linked: true })) return { kind: "unavailable" };
  if (external ? !isAbsolute5(external) : isAbsolute5(path) || !isTemplateRoot && !isInside(base, candidate)) {
    throw new ProjectRevisionError("source-outside-project", path);
  }
  try {
    const actual = await realpath9(candidate);
    if (external && actual !== external) return { kind: "unavailable" };
    if (!external && (isTemplateRoot ? actual !== base : !isInside(base, actual))) {
      throw new ProjectRevisionError("source-outside-project", path);
    }
    const info = await stat8(actual, { bigint: true });
    if (info.isFile()) {
      if (folder && folder !== "template") {
        const limit = folder === "photos" ? external ? 50 : void 0 : ownedFileLimits[folder === "texts" ? "texts" : "files"] / (1024 * 1024);
        if (limit && info.size > BigInt(limit * 1024 * 1024)) return { kind: "unavailable" };
        try {
          await access2(actual, constants6.R_OK);
        } catch {
          return { kind: "unavailable" };
        }
      }
      return { kind: "file", actual, info };
    }
    if (info.isDirectory()) return { kind: "directory", actual, info };
  } catch (error) {
    if (error instanceof ProjectRevisionError) throw error;
    if (isMissing(error)) return { kind: "missing" };
    if (folder && folder !== "template" && ["EACCES", "EPERM"].includes(error.code ?? "")) return { kind: "unavailable" };
    throw new ProjectRevisionError("source-unreadable", path, { cause: error });
  }
  throw new ProjectRevisionError("source-unreadable", path);
}
function sameFile(a, b) {
  return b.isFile() && a.dev === b.dev && a.ino === b.ino && a.size === b.size && a.mtimeNs === b.mtimeNs && a.ctimeNs === b.ctimeNs;
}
function sameState(a, b) {
  if (a.kind === "provided" || b.kind === "provided") return a.kind === "provided" && b.kind === "provided" && a.token === b.token;
  if (!isExisting(a) || !isExisting(b)) return a.kind === b.kind;
  return a.kind === b.kind && a.actual === b.actual && (a.kind === "file" ? sameFile(a.info, b.info) : a.info.dev === b.info.dev && a.info.ino === b.info.ino);
}
async function readInput(root3, input, state, signal, keepBytes, metrics) {
  const changed = () => new ProjectRevisionError("source-changed", input.path);
  try {
    const handle = await open5(state.actual, constants6.O_RDONLY | constants6.O_NOFOLLOW | constants6.O_NONBLOCK);
    try {
      if (!sameFile(state.info, await handle.stat({ bigint: true })) || !sameState(state, await inspect(root3, input))) throw changed();
      const hash = createHash7("sha256");
      if (metrics) {
        metrics.filesHashed++;
        if (input.folder === "photos") metrics.photoFilesHashed++;
      }
      const hashBytes = (bytes2) => {
        hash.update(bytes2);
        if (metrics) {
          const length = typeof bytes2 === "string" ? Buffer.byteLength(bytes2) : bytes2.length;
          metrics.bytesHashed += length;
          if (input.folder === "photos") metrics.photoBytesHashed += length;
        }
      };
      const bytes = keepBytes ? await handle.readFile({ signal }) : void 0;
      if (bytes) hashBytes(bytes);
      else {
        for await (const chunk of handle.createReadStream({ autoClose: false, signal })) hashBytes(chunk);
      }
      if (!sameFile(state.info, await handle.stat({ bigint: true }))) throw changed();
      return { digest: hash.digest("hex"), bytes };
    } finally {
      await handle.close();
    }
  } catch (error) {
    if (signal?.aborted) throw error;
    if (error instanceof ProjectRevisionError) throw error;
    if (isMissing(error) || error.code === "ELOOP") throw changed();
    throw new ProjectRevisionError("source-unreadable", input.path, { cause: error });
  }
}
async function directoryNames(state, path) {
  try {
    return (await readdir5(state.actual)).filter((name3) => !ignoredName(name3)).sort();
  } catch (error) {
    throw new ProjectRevisionError(isMissing(error) ? "source-changed" : "source-unreadable", path, { cause: error });
  }
}
function readManifest(bytes) {
  try {
    return JSON.parse(bytes.toString("utf8"));
  } catch {
    return void 0;
  }
}
async function capture(folder, signal, index) {
  signal?.throwIfAborted();
  const generation = index && { ...index.generation };
  if (index) {
    if (index.closed) throw new ProjectRevisionError("source-changed");
    index.metrics.captures++;
  }
  let root3;
  try {
    root3 = await realpath9(folder);
  } catch (error) {
    throw new ProjectRevisionError(isMissing(error) ? "source-missing" : "source-unreadable", void 0, { cause: error });
  }
  const entries = /* @__PURE__ */ new Map();
  const visitedDirectories = /* @__PURE__ */ new Set();
  async function record(input, keepBytes = false) {
    signal?.throwIfAborted();
    const state = await inspect(root3, input);
    if (keepBytes && state.kind !== "file") {
      throw new ProjectRevisionError(state.kind === "missing" ? "source-missing" : "source-unreadable", input.path);
    }
    const cached = !keepBytes && index?.entries.get(input.path);
    let result2;
    if (state.kind === "file") {
      if (cached && sameState(cached.state, state)) {
        result2 = { digest: cached.digest };
        index.metrics.cacheHits++;
        index.entries.delete(input.path);
        index.entries.set(input.path, cached);
      } else {
        result2 = await readInput(root3, input, state, signal, keepBytes, index?.metrics);
        if (index && (index.closed || index.generation.content !== generation.content)) throw new ProjectRevisionError("source-changed", input.path);
        if (index && !keepBytes) {
          index.entries.set(input.path, { state, digest: result2.digest });
          while (index.entries.size > maximumIndexedFiles) index.entries.delete(index.entries.keys().next().value);
        }
      }
    }
    const entry = { input, state, digest: result2?.digest };
    entries.set(input.path, entry);
    return { entry, bytes: result2?.bytes };
  }
  const project = projectSchema.safeParse(readManifest((await record({ path: manifests[0] }, true)).bytes));
  const photos = photoIndexSchema.safeParse(readManifest((await record({ path: manifests[1] }, true)).bytes));
  const sources = [];
  if (project.success) {
    for (const [id2, ref] of Object.entries(project.data.texts)) sources.push(sourceLinked(ref) ? { path: "@markdown/" + id2, external: sourcePath(ref), folder: "texts" } : { path: sourcePath(ref), folder: "texts" });
    for (const [id2, ref] of Object.entries(project.data.files)) sources.push(sourceLinked(ref) ? { path: "@file/" + id2, external: sourcePath(ref), folder: "files" } : { path: sourcePath(ref), folder: "files" });
  }
  if (photos.success) {
    let provided;
    for (const [id2, photo] of Object.entries(photos.data)) {
      const locator = fileLocatorOf(photo);
      if (!locator) {
        provided ??= AssetFacts.registered(root3) ? (await AssetFacts.forBook(root3)).all() : await readAssetFacts(root3);
        sources.push({ path: "@photo/" + id2, folder: "photos", token: provided?.[id2]?.revisions?.revision ?? "" });
      } else sources.push(locator.provider === "linked" ? { path: "@photo/" + id2, external: locator.path, folder: "photos" } : { path: locator.path, folder: "photos" });
    }
  }
  for (const input of sources) {
    if (entries.get(input.path)?.input.folder !== input.folder) await record(input);
  }
  async function walkTemplate(path) {
    const { entry } = await record({ path, folder: "template" });
    const { state } = entry;
    if (state.kind === "missing" && path !== "template") throw new ProjectRevisionError("source-changed", path);
    if (state.kind !== "directory" || visitedDirectories.has(state.actual)) return;
    visitedDirectories.add(state.actual);
    entry.children = await directoryNames(state, path);
    for (const child of entry.children) await walkTemplate(join14(path, child));
  }
  await walkTemplate("template");
  const hash = createHash7("sha256").update("imageflow-project-revision-1\n");
  const book = createHash7("sha256").update("imageflow-book-revision-1\n");
  const observation2 = createHash7("sha256").update("imageflow-project-observation-1\n");
  const own6 = createHash7("sha256").update("imageflow-project-observation-1\n");
  const content = createHash7("sha256"), files = createHash7("sha256");
  const parts = /* @__PURE__ */ new Map();
  for (const { input, state, digest: digest3, children } of [...entries.values()].sort((a, b) => a.input.path < b.input.path ? -1 : 1)) {
    signal?.throwIfAborted();
    const { path } = input;
    const current = await inspect(root3, input);
    if (!sameState(state, current) || children && current.kind === "directory" && JSON.stringify(children) !== JSON.stringify(await directoryNames(current, path))) {
      throw new ProjectRevisionError("source-changed", path);
    }
    const actual = isExisting(state) ? portable(relative4(root3, state.actual)) : null;
    const line = JSON.stringify([portable(path), input.external ?? null, state.kind, actual, state.kind === "provided" ? state.token : digest3 ?? null]) + "\n";
    hash.update(line);
    if (input.external === void 0 && input.token === void 0) book.update(line);
    const linkedText = input.external !== void 0 && (input.folder === "texts" || input.folder === "files");
    parts.set(portable(path), createHash7("sha256").update(line).digest("hex").slice(0, 16));
    let stamp = null;
    if (isExisting(current)) {
      const { dev, ino, size, mtimeNs, ctimeNs } = current.info;
      stamp = [dev, ino, size, mtimeNs, ctimeNs].join(":");
      observation2.update(JSON.stringify([portable(path), stamp]) + "\n");
      if (!linkedText) own6.update(JSON.stringify([portable(path), stamp]) + "\n");
    }
    const provided = input.token !== void 0;
    const record2 = JSON.stringify([portable(path), input.external ?? null, provided ? null : state.kind, actual, digest3 ?? null, stamp]) + "\n";
    content.update(record2);
    if (!provided && input.folder && !linkedText) files.update(record2);
  }
  if (await realpath9(folder).catch(() => void 0) !== root3) throw new ProjectRevisionError("source-changed");
  signal?.throwIfAborted();
  const metadataObservation = observation2.copy().digest("hex");
  if (index) {
    if (index.closed || index.generation.content !== generation.content) throw new ProjectRevisionError("source-changed");
    observation2.update("generation:" + generation.all);
    own6.update("generation:" + generation.own);
    content.update("generation:" + generation.content);
    files.update("generation:" + generation.files);
    for (const path of index.entries.keys()) if (!entries.has(path)) index.entries.delete(path);
  }
  const revision = hash.digest("hex"), bookRevision = book.digest("hex");
  books3.delete(revision);
  books3.set(revision, bookRevision);
  while (books3.size > rememberedBooks) books3.delete(books3.keys().next().value);
  return {
    revision,
    book: bookRevision,
    observation: observation2.digest("hex"),
    ownObservation: own6.digest("hex"),
    metadataObservation,
    content: content.digest("hex"),
    files: files.digest("hex"),
    parts
  };
}
var ProjectInputIndex = class {
  constructor(folder) {
    this.folder = folder;
  }
  folder;
  state = {
    entries: /* @__PURE__ */ new Map(),
    generation: { all: 0, content: 0, files: 0, own: 0 },
    closed: false,
    metrics: { captures: 0, filesHashed: 0, bytesHashed: 0, cacheHits: 0, photoFilesHashed: 0, photoBytesHashed: 0 }
  };
  pending = Promise.resolve();
  // Recent watcher events, newest last, so a check that gave up can say what kept changing (API-007).
  changes = [];
  // The inputs of the last revisions captured, oldest first, so a stale revision can say what changed since (27 Nov).
  recent = /* @__PURE__ */ new Map();
  get metrics() {
    return { ...this.state.metrics };
  }
  /**
   * A change of an input: a path in the book folder, a linked source by its input path (`@markdown/<id>`, `@file/<id>`,
   * `@photo/<id>`), or, without a path, anything.
   */
  invalidate(path) {
    if (this.state.closed || path !== void 0 && !path.startsWith("@") && !isProjectInputPath(path)) return;
    this.changes.push({ at: Date.now(), path: path === void 0 ? void 0 : portable(path) });
    if (this.changes.length > 64) this.changes.splice(0, this.changes.length - 64);
    this.state.generation.all++;
    this.state.generation.content++;
    const linkedText = path !== void 0 && linkedTextPath(path);
    if (!linkedText) this.state.generation.own++;
    if (!linkedText && !manifests.some((name3) => name3 === path)) this.state.generation.files++;
    for (const name3 of this.state.entries.keys()) {
      if (path === void 0 || name3 === path || name3.startsWith(path + sep4)) this.state.entries.delete(name3);
    }
  }
  /** Photos without a file changed in their source: no file did, so nothing is read again. */
  providedChanged() {
    if (this.state.closed) return;
    this.changes.push({ at: Date.now(), path: "(photos from Lightroom Classic or Apple Photos)" });
    if (this.changes.length > 64) this.changes.splice(0, this.changes.length - 64);
    this.state.generation.all++;
    this.state.generation.own++;
  }
  capture({ signal, attempts: attempts2 = 2 } = {}) {
    const task = this.pending.then(async () => {
      for (let attempt = 1; ; attempt++) {
        try {
          const result2 = await capture(this.folder, signal, this.state);
          if (result2.parts) {
            this.recent.delete(result2.revision);
            this.recent.set(result2.revision, result2.parts);
            while (this.recent.size > 8) this.recent.delete(this.recent.keys().next().value);
          }
          return result2;
        } catch (error) {
          if (this.state.closed || !(error instanceof ProjectRevisionError) || error.code !== "source-changed" || attempt >= attempts2) throw error;
        }
      }
    });
    this.pending = task.catch(() => {
    });
    return task;
  }
  /**
   * The input paths that differ between two revisions this index captured lately, added and removed ones included, in
   * path order; undefined where it no longer knows one of them.
   */
  changedBetween(from, to) {
    const before = this.recent.get(from), after = this.recent.get(to);
    if (!before || !after) return void 0;
    return [.../* @__PURE__ */ new Set([...before.keys(), ...after.keys()])].filter((path) => before.get(path) !== after.get(path)).sort();
  }
  /** Input paths the watcher reported changed since `time`, at most `limit`. An unnamed change is the project folder. */
  changedSince(time, limit = 8) {
    const paths = [...new Set(this.changes.filter(({ at }) => at >= time).map(({ path }) => path ?? "(book folder)"))];
    return paths.slice(-limit);
  }
  /** Waits until no input has changed for `quietMs`, at most `maxMs`. */
  async settle(quietMs, maxMs, signal) {
    const deadline = Date.now() + maxMs;
    for (; ; ) {
      signal?.throwIfAborted();
      const last = this.changes.at(-1)?.at ?? 0;
      const wait = Math.min(last + quietMs - Date.now(), deadline - Date.now());
      if (wait <= 0) return;
      await new Promise((resolve10, reject) => {
        const timer2 = setTimeout(() => {
          signal?.removeEventListener("abort", abort);
          resolve10();
        }, wait);
        const abort = () => {
          clearTimeout(timer2);
          reject(signal.reason);
        };
        signal?.addEventListener("abort", abort, { once: true });
      });
    }
  }
  close() {
    this.invalidate();
    this.state.closed = true;
    this.state.entries.clear();
  }
};
async function captureProjectInputs(folder, { signal, attempts: attempts2 = 2 } = {}) {
  for (let attempt = 1; ; attempt++) {
    try {
      return await capture(folder, signal);
    } catch (error) {
      if (!(error instanceof ProjectRevisionError) || error.code !== "source-changed" || attempt >= attempts2) throw error;
    }
  }
}
var ownedFileLimits = { texts: 5 * 1024 * 1024, files: 20 * 1024 * 1024 };
async function captureBookStateRevision(folder) {
  return (await captureBookState(folder)).revision;
}
async function captureBookState(folder) {
  const root3 = await realpath9(folder);
  const parse2 = async (name3) => JSON.parse(await readFile5(join14(root3, name3), "utf8"));
  const project = projectSchema.parse(await parse2("project.json"));
  const photos = photoIndexSchema.parse(await parse2("photos.json"));
  const contentDigests = {};
  const files = {};
  const digestOf3 = async (path, folder2) => {
    const state = await inspect(root3, { path, folder: folder2 });
    if (state.kind === "missing") return state;
    if (state.kind === "file") {
      contentDigests[portable(path)] = createHash7("sha256").update(await readFile5(state.actual)).digest("hex");
      files[portable(path)] = state.actual;
    } else if (state.kind !== "directory") throw new ProjectRevisionError("source-unreadable", path);
    return state;
  };
  for (const [folder2, references] of [["texts", project.texts], ["files", project.files]]) {
    for (const reference2 of Object.values(references)) {
      if (!sourceLinked(reference2)) await digestOf3(sourcePath(reference2), folder2);
    }
  }
  const visited = /* @__PURE__ */ new Set();
  const walk = async (relativePath) => {
    const state = await digestOf3(relativePath, "template");
    if (state.kind !== "directory" || visited.has(state.actual)) return;
    visited.add(state.actual);
    let names2;
    try {
      names2 = (await readdir5(state.actual)).filter((name3) => !ignoredName(name3)).sort();
    } catch (error) {
      if (isMissing(error)) return;
      throw error;
    }
    for (const name3 of names2) await walk(join14(relativePath, name3));
  };
  await walk("template");
  return {
    project,
    photos,
    contentDigests,
    files,
    revision: await computeBookStateRevision({ project, photos, contentDigests }),
    // The same state as a merge commit of 1.0.0-beta.32 named it in its header, which some still do on the remote.
    legacyRevision: await computeLegacyMergeRevision({ project, photos, contentDigests })
  };
}

// desktop/sync-pull.ts
var sha2563 = z14.string().regex(/^[a-f0-9]{64}$/);
var syncedSchema = z14.object({
  commitId: z14.uuid(),
  bookId: z14.uuid().optional(),
  bookStateRevision: sha2563,
  stateDigest: sha2563,
  photoDigests: z14.record(z14.string(), sha2563),
  localDigests: z14.record(z14.string(), sha2563).optional(),
  localKeys: z14.record(z14.string(), sha2563).optional(),
  localProps: z14.record(z14.string(), sha2563).optional()
}).strict();
var syncStateSchema = z14.object({
  version: z14.literal(1),
  // Where a book syncs is no longer its own (ADR 0012): the Mac has one backend (`AppSettings.sync`). A record keeps
  // only the identity of the remote it last synced with, which `lastSynced` belongs to, and whether it syncs on this
  // Mac: `enabled: false` after Stop Syncing or declining to start again on another remote.
  remoteId: z14.uuid().optional(),
  enabled: z14.boolean().optional(),
  lastSynced: syncedSchema.optional(),
  // The set-up of sync (`AppSettings.syncSetup`) this book was made under: it starts syncing by itself while that set-up
  // lasts (#307). Its first sync replaces it with `remoteId`; another set-up does not know it, and starts nothing.
  startWith: z14.uuid().optional(),
  // The book this one is a copy of (Duplicate, Save a Copy; #285), on the remote `remoteId`, with the originals that
  // book's last synced snapshot named, by photo: the copy's first push names them for photos without a file here, and
  // its background upload copies each inside the store from the source book instead of uploading it
  // (`recordCopySource`, `pendingUploads`). Used only while the copy syncs with that same remote.
  copiedFrom: z14.object({
    bookId: z14.uuid(),
    remoteId: z14.uuid(),
    originals: z14.record(z14.string(), z14.object({ digest: sha2563, ext: z14.string().regex(/^\.[a-z0-9]{1,10}$/) }).strict())
  }).strict().optional(),
  // A pull that started touching the book. `staleOriginals` are owned originals here that the snapshot replaced and
  // that go (by path, with their stale digest), so the photo shows its new proxy until its new original is downloaded.
  // `keepLocal` are the photos whose original here changed since the last sync, so their local fact wins;
  // `localDigests` the originals' digests after the pull, `localKeys` what this Mac's providers showed of photos
  // without a file (`SyncedCommit.localKeys`), and `localProps` of their marks (`SyncedCommit.localProps`, kept in
  // `marksFile`). `conflictCopy` is the copy Keep Both made before it.
  // Owned originals never pass through a pull: they are downloaded after it, beside their target (`downloadOriginals`).
  pull: z14.object({
    targetCommit: z14.uuid(),
    previousCommit: z14.uuid().optional(),
    stateDigest: sha2563,
    bookStateRevision: sha2563,
    templateChanged: z14.boolean(),
    staleOriginals: z14.record(z14.string(), sha2563).default({}),
    keepLocal: z14.array(z14.string()).default([]),
    localDigests: z14.record(z14.string(), sha2563).default({}),
    localKeys: z14.record(z14.string(), sha2563).default({}),
    localProps: z14.record(z14.string(), sha2563).default({}),
    conflictCopy: z14.string().max(4096).optional()
  }).strict().optional(),
  // A marked pull that could not be finished and was given up (`abandonPull`): what it pulled, why it failed, the
  // revision the half-pulled book had then (absent when it did not load), the copy Keep Both made before it, and
  // whether it failed when the book opened, which the editor then tells the user about once.
  abandoned: z14.object({
    targetCommit: z14.uuid(),
    error: z14.string().max(2e3),
    at: z14.iso.datetime(),
    bookStateRevision: sha2563.optional(),
    conflictCopy: z14.string().max(4096).optional(),
    atOpen: z14.literal(true).optional()
  }).strict().optional()
}).strict();
var storedSyncStateSchema = z14.preprocess((value) => {
  if (!value || typeof value !== "object" || Array.isArray(value) || !("folder" in value) && !("networkReview" in value)) return value;
  const { folder: _, networkReview: __, ...rest } = value;
  return rest;
}, syncStateSchema);
var digest2 = (bytes) => createHash8("sha256").update(bytes).digest("hex");
async function syncFolder(folder, create) {
  const state = await bookStateFolder(folder, create);
  if (!state) return void 0;
  const path = join15(state, "sync");
  if (create) await mkdir8(path, { recursive: true, mode: 448 });
  const info = await lstat5(path).catch(() => void 0);
  if (!info) return void 0;
  if (!info.isDirectory() || info.isSymbolicLink()) throw new Error(path + " must be a real directory.");
  return path;
}
async function stagingFolder(folder, fresh = false) {
  const path = join15(await syncFolder(folder, true), "staged");
  if (fresh) await rm11(path, { recursive: true, force: true });
  await mkdir8(path, { recursive: true, mode: 448 });
  return path;
}
var marksFile = "sync-marks.json";
var marksSchema = z14.object({
  version: z14.literal(1),
  record: sha2563,
  lastSynced: z14.record(z14.string(), sha2563).optional(),
  pull: z14.record(z14.string(), sha2563).optional()
}).strict();
async function readMarks(path, text3) {
  try {
    const parsed = marksSchema.safeParse(JSON.parse(await readFile6(join15(path, marksFile), "utf8")));
    return parsed.success && parsed.data.record === digest2(Buffer.from(text3, "utf8")) ? parsed.data : void 0;
  } catch {
    return void 0;
  }
}
var coverSchema = z14.object({ version: z14.literal(1), digest: sha2563, revision: sha2563 }).strict();
function unreadableSyncRecord(path, issues2, value) {
  const version = value && typeof value === "object" ? value.version : void 0;
  const newer2 = typeof version === "number" && version > 1;
  if (newer2 || issues2.length && issues2.every(({ code: code2 }) => code2 === "unrecognized_keys")) {
    return new Error("This book was synced by a newer version of ImageFlow than this one. Update ImageFlow to open it. If an older copy of ImageFlow opened instead of the current one, quit it and open the current one.");
  }
  return new Error("This book\u2019s sync record is damaged. Keep a copy of " + path + ", then remove it to sync the book again from scratch.");
}
async function readSyncState(folder) {
  const path = await syncFolder(folder, false);
  if (!path) return { version: 1 };
  let text3;
  try {
    text3 = await readFile6(join15(path, "sync.json"), "utf8");
  } catch (error) {
    if (error.code === "ENOENT") return { version: 1 };
    throw error;
  }
  const value = JSON.parse(text3);
  const parsed = storedSyncStateSchema.safeParse(value);
  if (!parsed.success) throw unreadableSyncRecord(join15(path, "sync.json"), parsed.error.issues, value);
  const state = parsed.data;
  const marks2 = (state.lastSynced || state.pull) && await readMarks(path, text3);
  if (!marks2) return state;
  return {
    ...state,
    ...state.lastSynced && marks2.lastSynced ? { lastSynced: { ...state.lastSynced, localProps: marks2.lastSynced } } : {},
    ...state.pull && marks2.pull ? { pull: { ...state.pull, localProps: marks2.pull } } : {}
  };
}
async function writeAtomically(path, name3, bytes) {
  const staging = join15(path, "sync-" + randomUUID7() + ".tmp");
  try {
    const handle = await open6(staging, constants7.O_WRONLY | constants7.O_CREAT | constants7.O_EXCL | constants7.O_NOFOLLOW, 384);
    try {
      await handle.writeFile(bytes);
      await handle.sync();
    } finally {
      await handle.close();
    }
    await rename7(staging, join15(path, name3));
  } finally {
    await rm11(staging, { force: true });
  }
}
async function writeSyncState(folder, state) {
  const path = await syncFolder(folder, true);
  const parsed = syncStateSchema.parse(state);
  const { localProps: synced, ...lastSynced } = parsed.lastSynced ?? {};
  const { localProps: pulling, ...pull } = parsed.pull ?? {};
  const bytes = JSON.stringify({ ...parsed, ...parsed.lastSynced ? { lastSynced } : {}, ...parsed.pull ? { pull } : {} }) + "\n";
  await writeAtomically(path, "sync.json", bytes);
  const marks2 = { ...parsed.lastSynced && synced && Object.keys(synced).length ? { lastSynced: synced } : {}, ...parsed.pull && pulling && Object.keys(pulling).length ? { pull: pulling } : {} };
  if (Object.keys(marks2).length) await writeAtomically(path, marksFile, JSON.stringify(marksSchema.parse({ version: 1, record: digest2(Buffer.from(bytes, "utf8")), ...marks2 })) + "\n");
  else await rm11(join15(path, marksFile), { force: true });
}
var syncStateWrites = /* @__PURE__ */ new Map();
async function updateSyncState(folder, change) {
  const key = await realpath10(folder).catch(() => folder);
  const previous = syncStateWrites.get(key) ?? Promise.resolve();
  const task = previous.catch(() => {
  }).then(async () => {
    const state = await readSyncState(folder);
    const next = change(state);
    if (next !== state) await writeSyncState(folder, next);
  });
  syncStateWrites.set(key, task);
  try {
    await task;
  } finally {
    if (syncStateWrites.get(key) === task) syncStateWrites.delete(key);
  }
}
async function stagedBlob(folder, sha) {
  const bytes = await readFile6(join15(await stagingFolder(folder), sha2563.parse(sha)));
  if (digest2(bytes) !== sha) throw new Error("A staged sync blob is damaged. Sync again.");
  return bytes;
}
async function fileDigest(path) {
  const hash = createHash8("sha256");
  const handle = await open6(path, constants7.O_RDONLY | constants7.O_NOFOLLOW | constants7.O_NONBLOCK);
  try {
    for await (const chunk of handle.createReadStream()) hash.update(chunk);
  } finally {
    await handle.close();
  }
  return hash.digest("hex");
}
var digestOrUndefined = (path) => fileDigest(path).catch(() => void 0);
async function bookPath(root3, path, { checking = false } = {}) {
  const parts = path.split("/");
  if (!["texts", "files", "template", "photos"].includes(parts[0]) || parts.length < 2 || parts.some((part) => !part || part === "." || part === ".." || part.includes("\\")) || parts[0] === "template" && parts.slice(1).some(ignoredName)) {
    throw new Error("A synced path must stay inside the book: " + path);
  }
  let current = root3;
  let missing = false;
  for (const part of parts.slice(0, -1)) {
    current = join15(current, part);
    let info2 = missing ? void 0 : await lstat5(current).catch(() => void 0);
    if (!info2) {
      if (checking || await mkdir8(current).then(() => true, (error) => {
        if (error.code !== "EEXIST") throw error;
        return false;
      })) {
        missing = true;
        continue;
      }
      missing = false;
      info2 = await lstat5(current);
    }
    if (!info2.isDirectory() || info2.isSymbolicLink()) throw new Error("A synced file would go through a file or link here: " + path);
  }
  const target = join15(current, parts.at(-1));
  const info = await lstat5(target).catch(() => void 0);
  if (info && !info.isFile()) throw new Error("A synced file would replace a folder or link: " + path);
  return target;
}
async function place(root3, path, sha, bytes) {
  const target = await bookPath(root3, path);
  if (await digestOrUndefined(target) === sha) return false;
  const staging = join15(dirname9(target), ".imageflow-write-" + randomUUID7() + ".tmp");
  try {
    const handle = await open6(staging, constants7.O_WRONLY | constants7.O_CREAT | constants7.O_EXCL | constants7.O_NOFOLLOW, 420);
    try {
      await handle.writeFile(await bytes());
      await handle.sync();
    } finally {
      await handle.close();
    }
    await rename7(staging, target);
  } finally {
    await rm11(staging, { force: true });
  }
  return true;
}
async function pruneTemplate(root3, keep) {
  const removed = [];
  const walk = async (path) => {
    const absolute = join15(root3, path);
    const info = await lstat5(absolute).catch(() => void 0);
    if (!info) return true;
    if (!info.isDirectory() || info.isSymbolicLink()) {
      if (keep.has(path)) return false;
      await rm11(absolute, { force: true });
      removed.push(path);
      return true;
    }
    let empty = true;
    for (const name3 of await readdir6(absolute)) {
      if (ignoredName(name3)) {
        empty = false;
        continue;
      }
      if (!await walk(path + "/" + name3)) empty = false;
    }
    if (empty && path !== "template") {
      await rmdir(absolute).catch(() => {
      });
      return true;
    }
    return false;
  };
  await walk("template");
  return removed;
}
function mergePulledFacts(photos, local, remote, keepLocal) {
  const merged = {};
  for (const id2 of Object.keys(photos)) {
    const fact = local[id2] && keepLocal.has(id2) ? local[id2] : remote[id2] ? withCaptureOf(remote[id2], local[id2]) : local[id2];
    if (fact) merged[id2] = fact;
  }
  return merged;
}
var manifestJson = (value) => JSON.stringify(value, null, 2) + "\n";
var manifests2 = async (root3) => ({ "project.json": await readFile6(join15(root3, "project.json")), "photos.json": await readFile6(join15(root3, "photos.json")) });
function projectedManifests(blob, before) {
  const parse2 = (bytes, schema) => {
    try {
      return schema.safeParse(JSON.parse(bytes.toString("utf8"))).data;
    } catch {
      return void 0;
    }
  };
  const local = { project: parse2(before["project.json"], projectSchema), photos: parse2(before["photos.json"], photoIndexSchema) };
  const projected = projectManifests(blob, local);
  const photos = parseDocument(photoIndexSchema, projected.photos, "photos.json");
  const project = withBookFormat(parseDocument(projectSchema, projected.project, "project.json"), photos);
  return { project, photos, after: { "project.json": Buffer.from(manifestJson(project)), "photos.json": Buffer.from(manifestJson(photos)) } };
}
var readStaged = async (root3, marker) => stateBlobSchema.parse(JSON.parse(Buffer.from(await stagedBlob(root3, marker.stateDigest)).toString("utf8")));
async function abandonPull(folder, marker, error, { atOpen = false } = {}) {
  const bookStateRevision = await captureBookStateRevision(folder).catch(() => void 0);
  const message2 = (error instanceof Error ? error.message : String(error)).slice(0, 2e3) || "The pull could not be finished.";
  await updateSyncState(folder, ({ pull: _, lastSynced: __, ...state }) => ({
    ...state,
    abandoned: {
      targetCommit: marker.targetCommit,
      error: message2,
      at: (/* @__PURE__ */ new Date()).toISOString(),
      ...bookStateRevision ? { bookStateRevision } : {},
      ...marker.conflictCopy ? { conflictCopy: marker.conflictCopy } : {},
      ...atOpen ? { atOpen: true } : {}
    }
  }));
  await rm11(await stagingFolder(folder), { recursive: true, force: true }).catch(() => {
  });
}
async function finishPull(folder, marker, options2 = {}) {
  try {
    return await applyStagedPull(folder, marker, options2);
  } catch (error) {
    await abandonPull(folder, marker, error, options2).catch(() => {
    });
    throw error;
  }
}
async function applyStagedPull(folder, marker, options2 = {}) {
  const root3 = await realpath10(folder);
  const blob = await readStaged(root3, marker);
  const files = [];
  files.push(...await pruneTemplate(root3, new Set(Object.keys(blob.content).filter((path) => path.startsWith("template/")))));
  for (const [path, sha] of Object.entries(blob.content)) if (await place(root3, path, sha, () => stagedBlob(root3, sha))) files.push(path);
  let removedStale = false;
  for (const [path, stale] of Object.entries(marker.staleOriginals)) {
    const target = await bookPath(root3, path);
    if (await digestOrUndefined(target) === stale) {
      await rm11(target, { force: true });
      removedStale = true;
    }
  }
  const before = await manifests2(root3);
  const { project, photos, after } = projectedManifests(blob, before);
  const wrote = files.length > 0 || !after["project.json"].equals(before["project.json"]) || !after["photos.json"].equals(before["photos.json"]) || removedStale;
  if (files.length || !after["project.json"].equals(before["project.json"]) || !after["photos.json"].equals(before["photos.json"])) {
    const pull = pullChanges(parseDocument(projectSchema, JSON.parse(before["project.json"].toString("utf8")), "project.json"), project, files);
    await persistProjectManifests(root3, before, after, { origin: "app", label: options2.label ? options2.label(pull) : pullLabel(pull), pull });
  }
  const facts = mergePulledFacts(photos, await readAssetFacts(root3), blob.assetsMeta.assets, new Set(marker.keepLocal));
  await AssetFacts.adoptSynced(root3, facts);
  const captured = await captureBookState(root3);
  const kept = new Set(missingOwnedContent(captured.project, blob.content));
  const asPulled = kept.size ? await computeBookStateRevision({
    project: captured.project,
    photos: captured.photos,
    contentDigests: Object.fromEntries(Object.entries(captured.contentDigests).filter(([path]) => !kept.has(path)))
  }) : captured.revision;
  if (asPulled !== marker.bookStateRevision) {
    throw new Error("The pulled book does not match its snapshot. It is kept as pulled so far; the next sync keeps it as a separate copy and pulls again.");
  }
  const photoDigests = Object.fromEntries(Object.entries(blob.assetsMeta.assets).filter(([id2]) => photos[id2]).map(([id2, fact]) => [id2, fact.digest]));
  await updateSyncState(root3, ({ abandoned: _, ...state }) => ({
    ...state,
    pull: void 0,
    lastSynced: {
      commitId: marker.targetCommit,
      ...project.bookId ? { bookId: project.bookId } : {},
      bookStateRevision: marker.bookStateRevision,
      stateDigest: marker.stateDigest,
      photoDigests,
      localDigests: Object.fromEntries(Object.entries(marker.localDigests).filter(([id2]) => photos[id2])),
      localKeys: Object.fromEntries(Object.entries(marker.localKeys).filter(([id2]) => photos[id2])),
      localProps: Object.fromEntries(Object.entries(marker.localProps).filter(([id2]) => photos[id2]))
    }
  }));
  await rm11(await stagingFolder(root3), { recursive: true, force: true });
  return { blob, project, photos, wrote };
}
async function resumeSyncPull(folder, { readOnly = false } = {}) {
  const state = await readSyncState(folder);
  if (!state.pull) return false;
  if (readOnly) throw new Error("This book has an interrupted sync. Open it as a writable book to finish it before checking or previewing it.");
  try {
    await finishPull(folder, state.pull, { atOpen: true });
  } catch (error) {
    console.warn("ImageFlow could not finish an interrupted sync; the next sync keeps both versions", error);
    return false;
  }
  return true;
}
var keptOriginalProblem = "Original still uploading from another Mac";
async function keptOriginals(folder) {
  const synced = (await readSyncState(folder).catch(() => void 0))?.lastSynced;
  const kept = /* @__PURE__ */ new Map();
  for (const [id2, digest3] of Object.entries(synced?.localDigests ?? {})) {
    const current = synced.photoDigests[id2];
    if (current !== void 0 && current !== digest3) kept.set(id2, { kept: digest3, current });
  }
  return kept;
}

// src/source-diagnostics.ts
var unavailable = /* @__PURE__ */ new Set(["source-unavailable", "photo-missing", "text-source-missing", "file-unreadable", "file-missing"]);
var isUnavailableSource = (issue) => unavailable.has(issue.code ?? "");

// src/away-originals.ts
function awayOriginal(status, synced) {
  if (status.kind !== "photo" || !status.cached) return void 0;
  const { id: id2, locator, state, digest: digest3 } = status;
  if (locator.provider === "linked") return state === "unapproved" && isUnlocatedPath(locator.path ?? "") ? "other-mac" : void 0;
  if (locator.provider === "lightroom") return state === "offline" ? "catalog" : void 0;
  if (locator.provider === "photos") return state === "offline" || state === "missing" || state === "denied" ? "photos" : void 0;
  if (locator.provider !== "package" || state !== "missing") return void 0;
  const named2 = synced?.photoDigests[id2];
  return named2 !== void 0 && synced?.localDigests && synced.localDigests[id2] === void 0 && digest3 !== named2 ? "not-downloaded" : void 0;
}
var awayProblem = (away, problem) => away === "other-mac" ? "Original on another Mac" : away === "not-downloaded" ? "Original not downloaded yet" : problem;
var order = ["other-mac", "catalog", "photos", "not-downloaded", "uploading", "mirror"];
function mirrorCopies(issues2) {
  const kinds = /* @__PURE__ */ new Map();
  for (const { source, sourceKind } of issues2) if (source) kinds.set(sourceKind + ":" + source, sourceKind ?? "");
  const read = issues2.flatMap(({ details }) => typeof details?.mirrored === "string" ? [details.mirrored] : []).sort();
  const files = [...kinds.values()].filter((kind) => kind === "file").length;
  return { texts: kinds.size - files, files, ...read.length ? { oldest: read[0] } : {} };
}
function takeAway({ errors, warnings }) {
  const away = [...errors, ...warnings].filter((issue) => issue.away);
  return {
    errors: errors.filter((issue) => !issue.away),
    warnings: warnings.filter((issue) => !issue.away),
    notes: order.flatMap((reason) => {
      const own6 = away.filter((issue) => issue.away === reason);
      return own6.length ? [{
        away: reason,
        sources: [...new Set(own6.flatMap(({ source }) => source ?? []))],
        placed: own6.filter((issue) => issue.spread || issue.cover),
        ...reason === "mirror" ? { copies: mirrorCopies(own6) } : {}
      }] : [];
    })
  };
}
function awayText({ away, sources, copies }) {
  if (away === "mirror") return mirrorText(copies ?? { texts: sources.length, files: 0 });
  const one = sources.length === 1;
  const subject = sources.length + (one ? " original is " : " originals are ");
  return subject + {
    "other-mac": "on another Mac",
    catalog: "in a Lightroom catalog that can\u2019t be reached now",
    photos: "in Photos, but can\u2019t be read on this Mac now",
    "not-downloaded": "not downloaded yet",
    uploading: "still uploading from another Mac"
  }[away] + ". Needed for printing.";
}
function mirrorText({ texts, files, oldest }) {
  const counted = (n, word) => n ? [n + " " + word + (n === 1 ? "" : "s")] : [];
  const one = texts + files === 1;
  const day = mirrorDay(oldest);
  return [...counted(texts, "text"), ...counted(files, "file")].join(" and ") + (one ? " is" : " are") + " shown and printed from " + (one ? "its copy" : "their copies") + " in this book" + (day ? one ? ", read on " + day : ", the oldest read on " + day : "") + ". " + (one ? "Its original" : "Their originals") + " can\u2019t be read on this Mac now.";
}
var suggestions = {
  "other-mac": "Nothing needs to be done to edit the book. Print it on the Mac that has the originals, or have the user choose Locate Folder\u2026 in Book check if they are here too.",
  catalog: "Nothing needs to be done to edit the book. To print it, have the user open the photos\u2019 catalog in Lightroom Classic with the ImageFlow plugin connected.",
  photos: "Nothing needs to be done to edit the book. To print it, use a Mac whose Photos library has the photos (the same iCloud Photos library), with ImageFlow allowed to read it in Settings \u2192 Sources and iCloud reachable.",
  "not-downloaded": "Nothing needs to be done to edit the book. To print it, have the user choose File \u2192 Sync \u2192 Download Originals.",
  uploading: "Nothing needs to be done to edit the book. Print it once the other Mac has uploaded the originals.",
  mirror: "Nothing needs to be done: the copy in the book is the whole text or file as it was last read. If the original may have changed since, have the user reconnect its location or choose Locate\u2026 for it, or Copy into Book to edit it here."
};
var notInPhotosHere = "Not in this Mac\u2019s Photos library.";
function awayDiagnostics(notes) {
  return notes.map((note) => {
    if (note.away === "mirror") return mirrorDiagnostic(note);
    const occurrences = note.placed.map(({ spread, cover, page: page2, box: box3, source, where: where2 }) => ({
      ...spread ? { spread } : {},
      ...cover ? { cover } : {},
      ...page2 ? { page: page2 } : {},
      ...box3 ? { box: box3 } : {},
      ...source ? { source } : {},
      ...where2 ? { where: where2 } : {}
    }));
    const placed = new Set(note.placed.map(({ source }) => source)).size;
    return {
      code: occurrences.length ? "source-unavailable" : "project-input",
      stage: "render",
      severity: "warning",
      message: awayText(note) + (occurrences.length ? " Pages with " + (placed === 1 ? "1 of these photos" : placed + " of these photos") + " are drawn from previews and can only be exported as marked proofs." : " None of them is in a photo box of the checked pages."),
      details: { reason: note.away, originals: note.sources.length, placed },
      ...occurrences.length ? { occurrences } : {},
      suggestion: suggestions[note.away]
    };
  });
}
var occurrencesOf = (placed) => placed.map(({ spread, cover, page: page2, box: box3, source, where: where2 }) => ({
  ...spread ? { spread } : {},
  ...cover ? { cover } : {},
  ...page2 ? { page: page2 } : {},
  ...box3 ? { box: box3 } : {},
  ...source ? { source } : {},
  ...where2 ? { where: where2 } : {}
}));
function mirrorDiagnostic(note) {
  const occurrences = occurrencesOf(note.placed);
  const copies = note.copies ?? { texts: note.sources.length, files: 0 };
  return {
    code: "source-mirrored",
    stage: "render",
    severity: "warning",
    message: awayText(note),
    details: { reason: note.away, texts: copies.texts, files: copies.files, ...copies.oldest ? { oldest: copies.oldest } : {} },
    ...occurrences.length ? { occurrences } : {},
    suggestion: suggestions.mirror
  };
}

// desktop/host-surfaces.ts
var without2 = [];
var setHostWithout = (surfaces) => {
  without2 = [...surfaces];
};
var hostWithout = () => without2;

// desktop/template-hash.mjs
import { createHash as createHash9 } from "node:crypto";
import { lstat as lstat6, readdir as readdir7, readFile as readFile7 } from "node:fs/promises";
import { join as join16, relative as relative5, sep as sep5 } from "node:path";
var TemplateFilesError = class extends Error {
  constructor(message2) {
    super(message2);
    this.name = "TemplateFilesError";
  }
};
var skipped = /* @__PURE__ */ new Set(["node_modules"]);
async function listTemplateFiles(folder) {
  const files = [];
  const walk = async (directory2) => {
    for (const entry of await readdir7(directory2, { withFileTypes: true })) {
      if (entry.name.startsWith(".") || skipped.has(entry.name)) continue;
      const path = join16(directory2, entry.name);
      if (entry.isSymbolicLink()) throw new TemplateFilesError(relative5(folder, path) + " is a symbolic link. Templates must contain their files.");
      if (entry.isDirectory()) await walk(path);
      else if (entry.isFile()) files.push(relative5(folder, path).split(sep5).join("/"));
    }
  };
  const root3 = await lstat6(folder).catch(() => void 0);
  if (!root3?.isDirectory()) throw new TemplateFilesError("The template folder could not be read.");
  await walk(folder);
  return files.sort();
}
async function hashTemplateFiles(folder, files, signal) {
  signal?.throwIfAborted();
  const hash = createHash9("sha256");
  for (const file of files) {
    signal?.throwIfAborted();
    const bytes = await readFile7(join16(folder, ...file.split("/")), { signal });
    hash.update(file + "\0" + bytes.length + "\0");
    hash.update(bytes);
  }
  signal?.throwIfAborted();
  return hash.digest("hex");
}

// desktop/template-archive.ts
var maxBytes = 512 * 1024 * 1024;
var dosDate = 0 << 9 | 1 << 5 | 1;
var utf8 = new TextDecoder("utf-8", { fatal: true });

// desktop/template-preview-file.ts
import { lstat as lstat7, realpath as realpath11 } from "node:fs/promises";
import { join as join17, relative as relative6, isAbsolute as isAbsolute6, sep as sep6 } from "node:path";

// src/template-preview.ts
var previewTypes = { ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp" };
var previewMaxBytes = 2 * 1024 * 1024;
function previewPath(value) {
  if (value.length > 200 || value.includes("\\") || value.includes("\0") || value.startsWith("/")) return void 0;
  const parts = value.replace(/^\.\//, "").split("/");
  if (parts.some((part) => !part || part.startsWith(".") || part === "node_modules")) return void 0;
  const path = parts.join("/");
  const dot = path.lastIndexOf(".");
  return dot > 0 && previewTypes[path.slice(dot).toLowerCase()] ? path : void 0;
}

// desktop/template-preview-file.ts
var formats2 = { png: "image/png", jpeg: "image/jpeg", webp: "image/webp" };
var maximumPixels = 4e7;
async function decodes(file) {
  try {
    await sharp_runtime_default(file, { limitInputPixels: maximumPixels, failOn: "error" }).resize(32, 32, { fit: "inside" }).raw().toBuffer();
    return true;
  } catch {
    return false;
  }
}
async function readTemplatePreview(folder, declared) {
  const path = previewPath(declared);
  if (!path) return { problem: "The preview " + declared + " is not a PNG, JPEG or WebP file inside the template folder." };
  const shown2 = "./" + path;
  try {
    let current = folder;
    for (const part of path.split("/")) {
      current = join17(current, part);
      const entry = await lstat7(current);
      if (entry.isSymbolicLink()) return { problem: "The preview " + shown2 + " is a symbolic link. Templates must contain their files." };
    }
    const [root3, file] = await Promise.all([realpath11(folder), realpath11(current)]);
    const inside = relative6(root3, file);
    if (!inside || inside.startsWith(".." + sep6) || inside === ".." || isAbsolute6(inside)) return { problem: "The preview " + shown2 + " is outside the template folder." };
    const stats = await lstat7(file);
    if (!stats.isFile()) return { problem: "The preview " + shown2 + " is not a file." };
    if (stats.size > previewMaxBytes) {
      return { problem: "The preview " + shown2 + " is " + (stats.size / 1024 / 1024).toFixed(1) + " MB. Use an image of at most " + previewMaxBytes / 1024 / 1024 + " MB; about 1200 pixels on the long edge is plenty." };
    }
    const metadata = await sharp_runtime_default(file, { limitInputPixels: maximumPixels }).metadata();
    const type = metadata.format ? formats2[metadata.format] : void 0;
    if (!type || !metadata.width || !metadata.height) return { problem: "The preview " + shown2 + " is not a PNG, JPEG or WebP image." };
    const declaredType = previewTypes[path.slice(path.lastIndexOf(".")).toLowerCase()];
    if (type !== declaredType) return { problem: "The preview " + shown2 + " contains a " + type.slice("image/".length).toUpperCase() + " image. Give it a matching file extension." };
    if (!await decodes(file)) return { problem: "The preview " + shown2 + " is damaged: its pixels cannot be decoded." };
    const turned = (metadata.orientation ?? 1) >= 5;
    return { width: turned ? metadata.height : metadata.width, height: turned ? metadata.width : metadata.height, type, bytes: stats.size, file };
  } catch (error) {
    if (error.code === "ENOENT") return { problem: "The preview " + shown2 + " does not exist in the template folder." };
    return { problem: "The preview " + shown2 + " could not be read: " + (error instanceof Error ? error.message : String(error)) };
  }
}

// desktop/template-library.ts
var TemplateImportError = class extends Error {
  constructor(message2, details = []) {
    super(message2);
    this.details = details;
    this.name = "TemplateImportError";
  }
  details;
};
async function templateFiles(folder) {
  const files = await listTemplateFiles(folder).catch((error) => {
    throw error instanceof TemplateFilesError ? new TemplateImportError(error.message) : error;
  });
  if (!files.includes("index.tsx")) throw new TemplateImportError("This folder is not an ImageFlow template: it has no index.tsx.");
  return files;
}
async function templateHash(folder, files, signal) {
  signal?.throwIfAborted();
  return hashTemplateFiles(folder, files ?? await templateFiles(folder), signal);
}

// desktop/picture-scopes.ts
import { createHash as createHash10 } from "node:crypto";
var scopedRuntimePrefix = "imageflow?";
var leftOut = (path) => path.endsWith(".css") || path.startsWith("imageflow-host:");
async function pictureScopes(metafile, content) {
  const inputs = metafile.inputs;
  const hashes = /* @__PURE__ */ new Map();
  const hashOf = async (input) => {
    if (!hashes.has(input)) {
      const bytes = await content(input);
      hashes.set(input, createHash10("sha256").update(bytes ?? "\0missing").digest("hex"));
    }
    return hashes.get(input);
  };
  const scopes = {};
  for (const [input, { imports }] of Object.entries(inputs)) {
    if (!imports.some(({ path }) => path === "imageflow-host:" + scopedRuntimePrefix + input)) continue;
    const reached = /* @__PURE__ */ new Set();
    const visit = (path) => {
      if (reached.has(path) || leftOut(path) || !inputs[path]) return;
      reached.add(path);
      for (const next of inputs[path].imports) visit(next.path);
    };
    visit(input);
    const hash = createHash10("sha256").update("imageflow-picture-scope-1\n");
    for (const path of [...reached].sort()) hash.update(JSON.stringify([path, await hashOf(path)]) + "\n");
    scopes[input] = hash.digest("hex");
  }
  return scopes;
}

// desktop/project.ts
var assetTypes = {
  ".js": "text/javascript",
  ".css": "text/css",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".png": "image/png",
  ".svg": "image/svg+xml",
  ".webp": "image/webp",
  ".woff2": "font/woff2",
  ".woff": "font/woff",
  ".ttf": "font/ttf",
  ".otf": "font/otf"
};
function isInside2(directory2, path) {
  const rel = relative7(directory2, path);
  return rel !== "" && rel !== ".." && !rel.startsWith(".." + sep7) && !isAbsolute7(rel);
}
async function containedPath(root3, path, folder) {
  const base = folder ? resolve4(root3, folder) : root3;
  const candidate = resolve4(root3, path);
  if (isAbsolute7(path) || !isInside2(base, candidate)) {
    throw new Error(path + " must be inside " + (folder ?? "the book folder") + ".");
  }
  let actual;
  try {
    actual = await realpath12(candidate);
  } catch {
    throw new Error("Missing book file: " + path);
  }
  if (!isInside2(base, actual)) throw new Error(path + " points outside " + (folder ?? "the book folder") + ".");
  return actual;
}
async function readProjectManifest(root3, name3) {
  return readFile8(await containedPath(root3, name3));
}
function parseJson(source, name3) {
  try {
    return JSON.parse(source.toString("utf8"));
  } catch {
    throw new Error(name3 + " contains invalid JSON.");
  }
}
async function readProjectDocument(root3, name3) {
  const source = await readProjectManifest(root3, name3);
  const value = parseJson(source, name3);
  const unsupported = name3 === "project.json" ? unsupportedBookMessage(value) : void 0;
  if (unsupported) throw new Error(unsupported);
  const document = name3 === "project.json" ? parseDocument(projectSchema, value, name3) : parseDocument(photoIndexSchema, value, name3);
  return { document, source };
}
var hostModules = /* @__PURE__ */ new Map([
  ["imageflow", "export const { " + runtimeExports.join(", ") + " } = globalThis.ImageFlowRuntime;"],
  // All of React's named exports, so bundled dependencies that use hooks share the app's React.
  ["react", "export default globalThis.ImageFlowReact; export const { " + Object.keys(ReactExports).filter((name3) => /^[A-Za-z_$][\w$]*$/.test(name3) && name3 !== "default").join(", ") + " } = globalThis.ImageFlowReact;"],
  ["react/jsx-runtime", "export const { jsx, jsxs, Fragment } = globalThis.ImageFlowJSX;"]
]);
function scopedRuntime(file) {
  const others = runtimeExports.filter((name3) => name3 !== "RenderedImage");
  return "export const { " + others.join(", ") + " } = globalThis.ImageFlowRuntime;\nconst placed = globalThis.ImageFlowRuntime.RenderedImage;\nexport const RenderedImage = (props) => globalThis.ImageFlowReact.createElement(placed, { ...props, pictureModule: " + JSON.stringify(file) + " });\n";
}
var TemplateCompileError = class extends Error {
  constructor(message2, diagnostics) {
    super(message2);
    this.diagnostics = diagnostics;
    this.name = "TemplateCompileError";
  }
  diagnostics;
};
async function bundleTemplate(folder) {
  const entry = await containedPath(folder, "template/index.tsx", "template");
  const root3 = resolve4(folder, "template");
  const loader = Object.fromEntries(
    Object.keys(assetTypes).filter((ext) => ext !== ".js" && ext !== ".css").map((ext) => [ext, "file"])
  );
  const manifest2 = await readDependencyManifest(root3).catch((error) => {
    throw new TemplateCompileError(error.message, [{ code: "template-compile-error", stage: "template", severity: "error", message: error.message }]);
  });
  const dependencies = await dependencyWarning(root3, manifest2);
  try {
    const { outputFiles, metafile } = await esbuildBuild({
      entryPoints: [entry],
      outfile: resolve4(root3, "template.js"),
      assetNames: "asset-[name]-[hash]",
      metafile: true,
      // Kept beside the bundle so checks can map runtime errors back to template source lines; never linked from it.
      sourcemap: "external",
      sourcesContent: false,
      absWorkingDir: root3,
      bundle: true,
      write: false,
      format: "esm",
      jsx: "automatic",
      // The template's tsconfig.json is for code editors; bundling must not depend on it.
      tsconfigRaw: {},
      loader,
      logLevel: "silent",
      plugins: [{
        name: "project-template",
        setup(builder) {
          builder.onResolve({ filter: /.*/ }, async (args) => {
            if (args.kind === "entry-point" || args.pluginData) return;
            if (args.path === "imageflow" && args.namespace === "file" && isInside2(root3, args.importer)) {
              return { path: scopedRuntimePrefix + relative7(root3, args.importer).split(sep7).join("/"), namespace: "imageflow-host" };
            }
            if (hostModules.has(args.path)) return { path: args.path, namespace: "imageflow-host" };
            if (isBareImport(args.path)) {
              if (vendoredModule(root3, manifest2, args.path) === void 0) return { errors: [{ text: missingDependency(args.path) }] };
              return { path: args.path, namespace: "imageflow-vendor" };
            }
            if (args.kind === "url-token" && args.path.startsWith("data:")) return { path: args.path, external: true };
            if (!args.path.startsWith("./") && !args.path.startsWith("../")) {
              return { errors: [{ text: "Use a relative template import instead of " + args.path + "." }] };
            }
            const result2 = await builder.resolve(args.path, {
              kind: args.kind,
              importer: args.importer,
              resolveDir: args.resolveDir,
              pluginData: true
            });
            if (result2.errors.length) return { errors: result2.errors };
            const path = await realpath12(result2.path);
            if (!isInside2(root3, path)) return { errors: [{ text: args.path + " points outside template/." }] };
            const excluded = relative7(root3, path).split(sep7).find((part) => part === "node_modules" || part.startsWith("."));
            if (excluded) return { errors: [{ text: args.path + (excluded === "node_modules" ? " is an installed package file. Import the package by name, which resolves through the saved dependency bundle (the template dependency rebuild script)." : " is inside " + excluded + ", which templates leave out of their hash and copies. Move it to a folder without a leading dot.") }] };
            return { path };
          });
          builder.onLoad({ filter: /.*/, namespace: "imageflow-host" }, (args) => ({
            contents: args.path.startsWith(scopedRuntimePrefix) ? scopedRuntime(args.path.slice(scopedRuntimePrefix.length)) : hostModules.get(args.path)
          }));
          builder.onLoad({ filter: /.*/, namespace: "imageflow-vendor" }, (args) => ({
            contents: vendoredModule(root3, manifest2, args.path),
            resolveDir: root3,
            loader: "js"
          }));
        }
      }]
    });
    const urls = Object.fromEntries(Object.entries(metafile.outputs).filter(([, output]) => Object.keys(output.inputs).length === 1).map(([out, output]) => [Object.keys(output.inputs)[0], basename3(out)]).filter(([input, out]) => input.startsWith("assets/") && out.startsWith("asset-")));
    const files = new Map(outputFiles.map((file) => [basename3(file.path), file.contents]));
    const assetEntries = await readdir8(join18(root3, "assets"), { recursive: true, withFileTypes: true }).catch((error) => {
      if (error.code !== "ENOENT") throw error;
      return [];
    });
    for (const entry2 of assetEntries) {
      if (!entry2.isFile() || !assetTypes[extname9(entry2.name).toLowerCase()]) continue;
      const path = relative7(root3, join18(entry2.parentPath, entry2.name));
      if (urls[path]) continue;
      const source = await containedPath(root3, path, "assets");
      const name3 = "asset-extra-" + Object.keys(urls).length + extname9(source);
      files.set(name3, await readFile8(source));
      urls[path] = name3;
    }
    const scopes = await pictureScopes(metafile, async (input) => input.startsWith("imageflow-vendor:") ? vendoredModule(root3, manifest2, input.slice("imageflow-vendor:".length)) : readFile8(resolve4(root3, input)).catch(() => void 0));
    return { files, urls, pictureScopes: scopes, ...dependencies ? { warnings: [dependencies] } : {} };
  } catch (error) {
    const message2 = "Template could not be bundled. " + (error instanceof Error ? error.message : String(error));
    const errors = error?.errors;
    const missingHelper = (text3) => /No matching export in "imageflow-host:imageflow(?:\?[^"]*)?" for import "([^"]+)"/.exec(text3)?.[1];
    const diagnostics = Array.isArray(errors) ? errors.slice(0, 50).map(({ text: text3, location }) => ({
      code: "template-compile-error",
      stage: "template",
      severity: "error",
      message: text3,
      ...missingHelper(text3) ? { suggestion: "This version of ImageFlow does not provide " + missingHelper(text3) + ". Update ImageFlow, or use only the exports it lists: " + runtimeExports.join(", ") + "." } : {},
      ...location ? { location: {
        path: relative7(folder, resolve4(root3, location.file)),
        line: location.line,
        column: location.column + 1
      } } : {}
    })) : [{ code: "template-compile-error", stage: "template", severity: "error", message: message2 }];
    throw new TemplateCompileError(message2, diagnostics);
  }
}
var maximumFileSize = 20 * 1024 * 1024;
var fileName = (path) => basename3(path).replace(/^fl-[0-9a-f-]{12}-/, "");
async function loadProject(path, fallback, readOnly = false, pinSources = false, options2 = {}) {
  const folder = await realpath12(path);
  await recoverProjectSave(folder, { readOnly });
  await resumeSyncPull(folder, { readOnly });
  const [{ document: project, source: projectFile }, { document: photoIndex, source: photoFile2 }] = await Promise.all([
    readProjectDocument(folder, "project.json"),
    readProjectDocument(folder, "photos.json")
  ]);
  const hash = await templateHash(join18(folder, "template")).catch(() => void 0);
  const assets = await bundleTemplate(folder);
  const cache = fallback;
  return readContent({ folder, viewKey: createHash11("sha256").update(await sourceBookKey(folder)).digest("hex"), assets, cache, readOnly, project: withBookFormat(project, photoIndex), photoIndex, ...hash ? { templateHash: hash } : {}, manifests: { "project.json": projectFile, "photos.json": photoFile2 } }, pinSources, options2);
}
async function readContent(book, pinSources = false, options2 = {}) {
  const photos = /* @__PURE__ */ new Map();
  const texts = {};
  const files = {};
  const sources = {};
  const entries = sourceEntries(book);
  const writable = !book.readOnly && !pinSources;
  const facts = writable ? await AssetFacts.forBook(book.folder) : await AssetFacts.readOnly(book.folder);
  if (!entries.length) {
    if (writable) facts.prune([]);
    if (writable) await updateMirror(book.folder, [], /* @__PURE__ */ new Set());
    return { ...book, photos, texts, files, sources };
  }
  const store = await SourceStore.forBook(book.folder, book.cache);
  const mirror = await readMirror(book.folder);
  const mirrorRead = [];
  if (writable) store.onDigest = (key, observation2, digest3) => {
    if (key.startsWith("photo:")) facts.digest(key.slice("photo:".length), observation2, digest3);
  };
  const unavailablePhotos = {};
  const kept = await keptOriginals(book.folder);
  const signal = options2.previews === "none" ? options2.signal : void 0;
  const observed = await observePhotos2(book.folder, entries, store, facts, signal);
  signal?.throwIfAborted();
  const provided = await refreshPhotos(book, observed, facts, options2.previews ?? (writable ? "background" : "held"));
  signal?.throwIfAborted();
  const originals = pinSources ? await pinnedOriginals(book, entries, provided, store, options2) : /* @__PURE__ */ new Map();
  for (let i = 0; i < entries.length; i += 8) {
    await Promise.all(entries.slice(i, i + 8).map(async (source) => {
      if (source.kind === "photo" && provided.has(source.id)) {
        const { status: status2, loaded: loaded3 } = await loadProvidedPhoto(book, source, provided.get(source.id), store, pinSources, originals.get(source.id));
        sources[source.key] = status2;
        if (loaded3?.photo) photos.set(source.id, loaded3.photo);
        if (loaded3?.fact) unavailablePhotos[source.id] = loaded3.fact;
        return;
      }
      const { status, stored } = await store.resolve(book.folder, source, { pin: pinSources, cache: book.cache, observed: source.kind === "photo" ? observed.get(source.id)?.observed : void 0 });
      sources[source.key] = status;
      const older = source.kind === "photo" ? kept.get(source.id) : void 0;
      if (older && status.state === "available" && (status.digest ?? stored?.digest ?? older.kept) === older.kept) {
        const fact = facts.get(source.id);
        const photo = fact?.digest === older.current ? await proxyPhoto(book, source.id, fact, keptOriginalProblem) : void 0;
        sources[source.key] = { ...status, state: "missing", problem: keptOriginalProblem, repairs: [], ...photo ? { cached: true, away: "uploading" } : {} };
        if (photo) photos.set(source.id, photo);
        else if (fact) unavailablePhotos[source.id] = fact;
        return;
      }
      if (source.kind === "photo") {
        const loaded3 = await loadPhoto(book, source, { status, stored }, facts, writable);
        if (loaded3?.photo) photos.set(source.id, loaded3.photo);
        if (loaded3?.standIn) sources[source.key] = { ...status, cached: true };
        if (loaded3?.fact) unavailablePhotos[source.id] = loaded3.fact;
      } else {
        const ext = source.linked ? mirrorExtension(source.kind, source.path) : void 0;
        const copy = source.linked && status.state !== "available" ? await mirrored(book.folder, mirror, source.key) : void 0;
        const kept2 = stored && status.state !== "available" && !copy ? await stat9(stored.snapshot).then((info) => info.mtime.toISOString(), () => void 0) : void 0;
        if (ext !== void 0 && stored?.digest && !copy && (status.state === "available" || kept2)) mirrorRead.push({ key: source.key, ext, digest: stored.digest, snapshot: stored.snapshot, ...kept2 ? { observed: kept2 } : {} });
        if (copy) sources[source.key] = { ...status, cached: true, away: "mirror", mirrored: copy.entry.observed };
        const text3 = copy ? copy.bytes.toString("utf8") : stored ? await readFile8(stored.snapshot, "utf8") : void 0;
        if (source.kind === "markdown") {
          if (text3 !== void 0) texts[source.id] = text3;
          const app = source.linked && status.state === "available" ? await fileAppFor(source.path) : void 0;
          if (app) sources[source.key] = { ...status, openIn: { id: app.id, label: app.label } };
        } else {
          files[source.id] = {
            name: fileName(source.path),
            extension: extname9(source.path).toLowerCase(),
            ...text3 !== void 0 ? { text: text3 } : {},
            ...status.problem && !copy ? { problem: status.problem } : {}
          };
        }
      }
    }));
  }
  const synced = (await readSyncState(book.folder).catch(() => void 0))?.lastSynced;
  for (const [key, status] of Object.entries(sources)) {
    const away = status.away ?? awayOriginal(status, synced);
    if (away) sources[key] = { ...status, away, problem: awayProblem(away, status.problem) };
  }
  await store.settled();
  if (writable) facts.prune(Object.keys(book.photoIndex));
  if (writable) {
    await updateMirror(book.folder, mirrorRead, new Set(entries.flatMap((source) => source.kind !== "photo" && source.linked ? [source.key] : [])));
    const seeded = mirrorRead.filter(({ key }) => sources[key]?.state !== "available" && !sources[key]?.away);
    const now = seeded.length ? await readMirror(book.folder) : void 0;
    for (const { key } of seeded) {
      const copy = await mirrored(book.folder, now, key);
      if (!copy) continue;
      sources[key] = { ...sources[key], cached: true, away: "mirror", mirrored: copy.entry.observed };
      const id2 = sources[key].id;
      if (sources[key].kind === "file" && files[id2]) {
        const { problem: _problem, ...file } = files[id2];
        files[id2] = file;
      }
    }
  }
  return {
    ...book,
    photos,
    texts,
    files,
    sources,
    ...Object.keys(unavailablePhotos).length ? { unavailablePhotos } : {},
    ...originals.size ? { materialized: Object.fromEntries([...originals].map(([id2, { revision }]) => [id2, revision])) } : {}
  };
}
async function observePhotos2(folder, entries, store, facts, signal) {
  const photos = entries.filter((entry) => entry.kind === "photo");
  const result2 = /* @__PURE__ */ new Map();
  await Promise.all([...new Set(photos.map(({ locator }) => locator.provider))].map(async (name3) => {
    const refs = photos.filter(({ locator }) => locator.provider === name3).map((entry) => {
      const stamp = isFileLocator(entry.locator) ? store.observed(entry.key) : void 0;
      const known = stamp ? { revision: stamp } : facts.get(entry.id)?.revisions;
      return { id: entry.id, locator: entry.locator, ...known ? { known: { ...known } } : {} };
    });
    let answers;
    try {
      answers = await providerOf(refs[0].locator).observe(folder, refs, { signal });
      if (answers.length !== refs.length) throw new Error("The source answered for " + answers.length + " of " + refs.length + " photos.");
    } catch (error) {
      const problem = "Original unavailable: " + (error instanceof Error ? error.message : String(error));
      answers = refs.map(() => ({ state: "unreadable", problem }));
    }
    refs.forEach((ref, index) => result2.set(ref.id, { ref, observed: answers[index] }));
  }));
  return result2;
}
async function refreshPhotos(book, observed, facts, previews) {
  const reported = [...observed.values()].filter(({ observed: observed2 }) => observed2.state === "available" && observed2.facts);
  const outcomes = /* @__PURE__ */ new Map();
  for (const name3 of new Set(reported.map(({ ref }) => ref.locator.provider))) {
    const group = reported.filter(({ ref }) => ref.locator.provider === name3);
    const results2 = await refreshProvided(
      book.folder,
      providerOf(group[0].ref.locator),
      group.map(({ ref }) => ref),
      group.map(({ observed: observed2 }) => observed2),
      facts,
      { staging: join18(book.cache, "provider-staging"), previews }
    );
    for (const [id2, outcome] of results2) outcomes.set(id2, outcome);
  }
  return outcomes;
}
async function pinnedOriginals(book, entries, provided, store, options2) {
  const placed = options2.surface === "cover" ? coverPhotos(book) : placedPhotos(book);
  const requests = entries.flatMap((entry) => {
    const outcome = entry.kind === "photo" && placed.has(entry.id) ? provided.get(entry.id) : void 0;
    return entry.kind === "photo" && outcome?.state === "available" && outcome.fact.revisions ? [{ source: entry, revisions: outcome.fact.revisions }] : [];
  });
  const originals = /* @__PURE__ */ new Map();
  if (!requests.length) return originals;
  for (const [id2, result2] of await materializePhotos(book.folder, store, requests, options2)) {
    if (result2.state !== "available" || options2.signal?.aborted) continue;
    try {
      originals.set(id2, { pinned: await store.pinMaterialized(result2.stored, book.cache), stored: result2.stored, revision: result2.revision });
    } catch {
    }
  }
  return originals;
}
function photoMetadata(entry, provided) {
  return Object.fromEntries(providedFieldNames.flatMap((field) => {
    const value = Object.hasOwn(entry, field) ? entry[field] : provided?.[field];
    return value === void 0 ? [] : [[field, value]];
  }));
}
async function loadProvidedPhoto(book, source, outcome, store, pinned, original) {
  if (original && outcome.state === "available") {
    const photo2 = await originalPhoto(book, source.id, outcome.fact, original).catch(() => void 0);
    if (photo2) return { status: { ...source, state: "available", digest: outcome.fact.digest }, loaded: { photo: photo2 } };
  }
  const failed = async (failure2) => (await store.resolve(book.folder, source, { observed: failure2 })).status;
  if (outcome.state === "pending") return { status: { ...source, state: "unreadable", pending: true, problem: "The preview is still loading.", repairs: [] }, loaded: { fact: outcome.fact } };
  if (outcome.state !== "available" && !("fact" in outcome)) return { status: await failed(outcome) };
  const fact = outcome.fact;
  const status = outcome.state === "available" ? { ...source, state: "available", ...pinned ? { previewOnly: true } : outcome.outOfDate ? { outOfDate: true } : {}, digest: outcome.fact.digest } : await failed(outcome);
  if (!fact) return { status };
  const photo = await proxyPhoto(book, source.id, fact, outcome.state === "available" ? void 0 : outcome.problem);
  if (!photo) return { status, loaded: { fact } };
  return { status: outcome.state === "available" ? status : { ...status, cached: true }, loaded: { photo } };
}
async function originalPhoto(book, id2, fact, { pinned, stored }) {
  const { captured: _captured, location: _location, camera: _camera, ...details } = await photoDetails(pinned, null);
  const capture2 = Object.fromEntries(captureFields.flatMap((field) => fact[field] ? [[field, fact[field]]] : []));
  return {
    ...photoMetadata(book.photoIndex[id2], fact.provided),
    ...details,
    ...capture2,
    estimatedCapture: void 0,
    ...fact.provided ? { provided: fact.provided } : {},
    ...fact.extra ? { extra: fact.extra } : {},
    width: stored.width ?? details.width,
    height: stored.height ?? details.height,
    original: pinned,
    key: digestBytes(Buffer.from(stored.digest + ":rendition-3")),
    cache: renditionCacheFor(book.cache)
  };
}
async function proxyPhoto(book, id2, fact, problem) {
  const proxy = await (await proxyStore())?.path(fact.digest);
  const details = proxy ? await photoDetails(proxy, null).catch(() => void 0) : void 0;
  if (!proxy || !details) return void 0;
  const { captured: _captured, location: _location, camera: _camera, ...rendition } = details;
  const capture2 = Object.fromEntries(captureFields.flatMap((field) => fact[field] ? [[field, fact[field]]] : []));
  const identity = details.observation.split(":").slice(0, 2).join(":");
  return {
    ...photoMetadata(book.photoIndex[id2], fact.provided),
    ...rendition,
    ...capture2,
    estimatedCapture: void 0,
    observation: void 0,
    ...fact.provided ? { provided: fact.provided } : {},
    ...fact.extra ? { extra: fact.extra } : {},
    width: fact.width,
    height: fact.height,
    original: proxy,
    key: digestBytes(Buffer.from(fact.digest + ":proxy-v1:" + identity)),
    cache: renditionCacheFor(book.cache),
    ...problem ? { problem } : {}
  };
}
async function loadPhoto(book, source, { status, stored }, facts, writable) {
  const entry = book.photoIndex[source.id];
  const cache = renditionCacheFor(book.cache);
  if (stored) {
    const details = await photoDetails(stored.snapshot, null);
    const present = status.state === "available" && !status.problem;
    const remembered2 = present ? void 0 : facts.get(source.id);
    const capture2 = remembered2 ? Object.fromEntries(captureFields.flatMap((field) => remembered2[field] ? [[field, remembered2[field]]] : [])) : {};
    const estimate = details.captured || remembered2?.captured ? void 0 : stored.modified ?? details.estimatedCapture;
    if (present && writable) facts.note(source.id, stored.observation, details, status.digest ?? stored.digest);
    return { photo: {
      ...photoMetadata(entry),
      ...details,
      ...capture2,
      estimatedCapture: estimate,
      observation: stored.direct && status.state === "available" ? stored.observation : details.observation,
      width: stored.width,
      height: stored.height,
      original: stored.snapshot,
      key: stored.direct ? status.problem ? digestBytes(Buffer.from(stored.key + ":stale")) : stored.key : digestBytes(Buffer.from(stored.digest + ":rendition-3")),
      cache,
      ...status.problem ? { problem: status.problem } : {}
    } };
  }
  const fact = facts.get(source.id);
  if (!fact) return void 0;
  if (!standInStates.has(status.state) && !(providerStandInStates.has(status.state) && source.kind === "photo" && !isFileLocator(source.locator))) return { fact };
  const photo = await proxyPhoto(book, source.id, fact, status.problem ?? "Original unavailable");
  return photo ? { standIn: true, photo } : { fact };
}
var standInStates = /* @__PURE__ */ new Set(["missing", "unapproved", "offline", "needs-sign-in"]);
var providerStandInStates = /* @__PURE__ */ new Set(["denied", "unreadable"]);
function projectJson(value) {
  return JSON.stringify(value, null, 2) + "\n";
}
async function updateProject(book, files, reloadContent = false, checkpoint = { origin: "app", label: "Book edit" }) {
  if (book.readOnly) throw new Error("Use File \u2192 New Book\u2026 to make an editable copy of the sample.");
  const photoIndex = parseDocument(photoIndexSchema, files.photoIndex, "photos.json");
  let project = withBookFormat(parseDocument(projectSchema, { ...files.project, ...book.project.bookId ? { bookId: book.project.bookId } : {} }, "project.json"), photoIndex);
  const unchanged = projectJson(book.project) === projectJson(project);
  if (!project.bookId && !unchanged) project = withBookFormat(parseDocument(projectSchema, { ...project, bookId: randomUUID8() }, "project.json"), photoIndex);
  const projectSource = projectJson(project);
  const indexSource = projectJson(photoIndex);
  const projectChanged = !unchanged || project.bookId !== book.project.bookId;
  const indexChanged = projectJson(book.photoIndex) !== indexSource;
  if (!projectChanged && !indexChanged) return book;
  const [projectFile, photoFile2] = await Promise.all([readProjectManifest(book.folder, "project.json"), readProjectManifest(book.folder, "photos.json")]);
  const currentIndex = parseDocument(photoIndexSchema, parseJson(photoFile2, "photos.json"), "photos.json");
  const currentProject = withBookFormat(parseDocument(projectSchema, parseJson(projectFile, "project.json"), "project.json"), currentIndex);
  if (projectJson(currentProject) !== projectJson(book.project) || projectJson(currentIndex) !== projectJson(book.photoIndex)) {
    throw new Error("The book changed on disk. Reload before making more edits.");
  }
  const manifests3 = {
    "project.json": projectChanged ? Buffer.from(projectSource) : projectFile,
    "photos.json": indexChanged ? Buffer.from(indexSource) : photoFile2
  };
  await persistProjectManifests(book.folder, { "project.json": projectFile, "photos.json": photoFile2 }, manifests3, checkpoint);
  if (reloadContent) {
    try {
      return await readContent({ ...book, project, photoIndex, manifests: manifests3 });
    } catch (error) {
      throw new CommittedProjectSaveError("The book was saved, but its content could not be reloaded. Reload the book before making more edits.", { cause: error });
    }
  }
  return { ...withProjectFiles(book, { project, photoIndex }), manifests: manifests3 };
}
function withProjectFiles(book, files) {
  const photoIndex = parseDocument(photoIndexSchema, files.photoIndex, "photos.json");
  const project = withBookFormat(parseDocument(projectSchema, files.project, "project.json"), photoIndex);
  const photos = new Map([...book.photos].flatMap(([id2, photo]) => {
    if (!photoIndex[id2]) return [];
    const { title: _title, caption: _caption, credit: _credit, altText: _altText, ...rest } = photo;
    return [[id2, { ...rest, ...photoMetadata(photoIndex[id2], photo.provided) }]];
  }));
  const kept = new Set(sourceEntries({ project, photoIndex }).map(({ key }) => key));
  const among = (records, registry2) => Object.fromEntries(Object.entries(records).filter(([id2]) => Object.hasOwn(registry2, id2)));
  return {
    ...book,
    project,
    photoIndex,
    photos,
    texts: among(book.texts, project.texts),
    files: among(book.files, project.files),
    ...book.sources ? { sources: Object.fromEntries(Object.entries(book.sources).filter(([key]) => kept.has(key))) } : {},
    ...book.unavailablePhotos ? { unavailablePhotos: among(book.unavailablePhotos, photoIndex) } : {}
  };
}
var importConcurrency = 8;
async function importIntoProject(book, request, paths, progress, checkpoint = { origin: "app", label: "Import assets" }, provided = [], layouts) {
  const project = structuredClone(book.project);
  const photoIndex = structuredClone(book.photoIndex);
  const mode = request.mode ?? book.project.importMode ?? "copy";
  if (mode !== "copy" && mode !== "link") throw new Error("Unknown import mode.");
  const imported = [];
  const copied = [];
  let staging;
  const moves = [];
  const counts = { photos: 0, texts: 0, files: 0, skipped: 0, failed: 0 };
  const createdDirectories = [];
  const prepare2 = async (folder) => {
    const destination = join18(book.folder, folder);
    try {
      await mkdir9(destination);
      createdDirectories.push(destination);
    } catch (error) {
      if (error.code !== "EEXIST") throw error;
    }
    if (await realpath12(destination) !== destination) throw new Error(folder + "/ must be a folder inside the book.");
  };
  const checked = new Array(paths.length);
  const photoTypes = importablePhotoExtensions(photoExtensions);
  let done = 0;
  let next = 0;
  progress?.({ done, total: paths.length });
  const check = async (file) => {
    const info = await stat9(file).catch(() => void 0);
    if (!info) return "failed";
    const extension3 = extname9(file).toLowerCase();
    const kind = request.kind ?? (photoTypes.has(extension3) ? "photo" : extension3 === ".md" ? "markdown" : request.accept?.includes(extension3) ? "file" : void 0);
    const extensions2 = kind === "photo" ? photoTypes : kind === "file" ? new Set(request.accept) : /* @__PURE__ */ new Set([".md"]);
    if (!info.isFile() || !kind || !extensions2.has(extension3)) return "skipped";
    try {
      if (kind === "photo") await importPhotoDetails(file);
      if (kind === "markdown" && info.size > 5 * 1024 * 1024) throw new Error("Markdown files must be smaller than 5 MB.");
      if (kind === "file" && info.size > maximumFileSize) throw new Error(basename3(file) + " is larger than 20 MB.");
      await access3(file, constants8.R_OK);
    } catch {
      return "failed";
    }
    return { file, kind, info };
  };
  await Promise.all(Array.from({ length: Math.min(importConcurrency, paths.length) }, async () => {
    while (next < paths.length) {
      const index = next++;
      checked[index] = await check(paths[index]);
      progress?.({ done: ++done, total: paths.length });
    }
  }));
  const approvals = [];
  const held2 = [
    // Only a photo that is a file can be held by path or bytes; one from another provider is imported through it.
    ...sourceEntries({ project, photoIndex }).filter(({ kind }) => kind === "photo").flatMap((entry) => {
      const file = fileSourceOf(entry);
      return file ? [{ kind: "photo", id: entry.id, linked: file.linked, path: file.linked ? file.path : join18(book.folder, file.path) }] : [];
    }),
    ...Object.entries(project.texts).map(([id2, ref]) => ({ kind: "markdown", id: id2, linked: sourceLinked(ref), path: sourceLinked(ref) ? sourcePath(ref) : join18(book.folder, sourcePath(ref)) })),
    ...Object.entries(project.files).map(([id2, ref]) => ({ kind: "file", id: id2, linked: sourceLinked(ref), path: sourceLinked(ref) ? sourcePath(ref) : join18(book.folder, sourcePath(ref)) }))
  ];
  const sizes2 = /* @__PURE__ */ new Map();
  const digests = /* @__PURE__ */ new Map();
  const sizeOf = (path) => sizes2.get(path) ?? sizes2.set(path, stat9(path).then((info) => info.isFile() ? info.size : void 0, () => void 0)).get(path);
  const digestOf3 = (path) => digests.get(path) ?? digests.set(path, readFile8(path).then(digestBytes, () => void 0)).get(path);
  async function alreadyHeld(kind, file, original, size) {
    const same5 = held2.filter((entry) => entry.kind === kind && (!request.mode || entry.linked === (mode === "link") || isInside2(book.folder, file)));
    const byPath = same5.find(({ path }) => path === file || path === original);
    if (byPath) return byPath.id;
    const copyName = storedFileName(basename3(file));
    for (const entry of same5) {
      if (kind !== "photo" && (entry.linked || readableFileName(entry.path) !== copyName)) continue;
      if (await sizeOf(entry.path) !== size) continue;
      const digest3 = await digestOf3(original);
      if (digest3 && await digestOf3(entry.path) === digest3) return entry.id;
    }
  }
  try {
    addProvided({ project, photoIndex }, provided, counts, imported);
    for (const [index, entry] of checked.entries()) {
      if (entry === "skipped" || entry === "failed") {
        counts[entry]++;
        if (entry === "skipped" && isHeic(paths[index])) counts.heic = (counts.heic ?? 0) + 1;
        continue;
      }
      const { file, kind, info } = entry;
      const folder = kind === "photo" ? "photos" : kind === "file" ? "files" : "texts";
      const registry2 = kind === "file" ? project.files : project.texts;
      const previous = await alreadyHeld(kind, file, await realpath12(file), info.size);
      if (previous) {
        counts.existing = (counts.existing ?? 0) + 1;
        imported.push(previous);
        continue;
      }
      const id2 = newSourceId(kind);
      const name3 = storedFileName(basename3(file));
      const relativePath = folder + "/" + id2 + "-" + name3;
      const path = join18(book.folder, relativePath);
      const original = await realpath12(file);
      const linked = mode === "link" && !isInside2(book.folder, original);
      if (linked) approvals.push({ key: kind + ":" + id2, kind, path: original, linked });
      const stagedName = id2 + "-" + name3;
      if (!linked) staging ??= await beginImport(book.folder);
      const staged = linked ? path : staging.path(stagedName);
      if (!linked) {
        await copyFile4(original, staged, constants8.COPYFILE_EXCL);
        await utimes(staged, info.atime, info.mtime).catch(() => {
        });
        moves.push({ from: stagedName, to: relativePath });
        copied.push(path);
      }
      if (kind === "photo") photoIndex[id2] = { path: linked ? original : relativePath, ...linked ? { linked: true } : {}, title: basename3(file, extname9(file)) };
      else {
        const dialect = kind === "markdown" && !isInside2(book.folder, original) ? (await fileAppFor(original))?.dialect : void 0;
        registry2[id2] = linked ? { path: original, linked: true, ...dialect ? { dialect } : {} } : dialect ? { path: relativePath, dialect } : relativePath;
      }
      if (kind === "photo") counts.photos++;
      else if (kind === "markdown") counts.texts++;
      else counts.files++;
      imported.push(id2);
      held2.push({ kind, id: id2, linked, path: linked ? original : staged });
    }
    await approveSources(book.folder, approvals, request.accept);
    for (const folder of new Set(moves.map(({ to }) => to.split("/")[0]))) await prepare2(folder);
    await staging?.moveIn(moves);
    const next2 = await finishImport(book, { project, photoIndex }, { imported, counts }, request, progress, checkpoint, layouts);
    await staging?.finish();
    return { book: next2, imported, copied, createdDirectories, counts };
  } catch (error) {
    if (error instanceof CommittedProjectSaveError) staging?.release();
    else {
      await staging?.abort().catch(() => {
      });
      for (const folder of [...createdDirectories].reverse()) await rmdir2(folder).catch(() => {
      });
    }
    throw error;
  }
}
function addProvided({ project, photoIndex }, locators, counts, imported) {
  if (!locators.length) return;
  const keyOf = (locator) => locator.provider + "\0" + locatorKindOf(locator).key(locator);
  const held2 = new Map(sourceEntries({ project, photoIndex }).flatMap((entry) => entry.kind === "photo" ? [[keyOf(entry.locator), entry.id]] : []));
  for (const locator of locators) {
    if (isFileLocator(locator)) {
      counts.skipped++;
      continue;
    }
    const key = keyOf(locator);
    const previous = held2.get(key);
    if (previous) {
      counts.existing = (counts.existing ?? 0) + 1;
      imported.push(previous);
      continue;
    }
    const id2 = newSourceId("photo");
    photoIndex[id2] = locatorKindOf(locator).write(locator);
    held2.set(key, id2);
    imported.push(id2);
    counts.photos++;
  }
}
var newSourceId = (kind) => ({ photo: "ph-", markdown: "tx-", file: "fl-" })[kind] + randomUUID8().slice(0, 12);
async function finishImport(book, { project, photoIndex }, { imported, counts }, request, progress, checkpoint, layouts) {
  if (!imported.length || !request.target && !(counts.photos + counts.texts + counts.files)) return book;
  if (request.target && request.kind && request.kind !== "file") {
    const sheet2 = sheetIn(project, request.target.spread);
    const placed = sheet2 && placeImported(sheet2, request.target.page, request.target.box, request.kind, imported, layouts);
    if (!placed) throw new Error(request.target.spread === coverInstance ? "The cover has no layout to place this in." : "The selected spread no longer exists.");
  }
  progress?.({ done: imported.length, total: imported.length, saving: true });
  if (checkpoint.mcp) checkpoint.mcp.sources = [...imported];
  return updateProject(book, { project, photoIndex }, true, checkpoint);
}
async function importProvidedPhotos(book, locators, { target, progress, checkpoint = { origin: "app", label: "Import assets" } } = {}) {
  const project = structuredClone(book.project);
  const photoIndex = structuredClone(book.photoIndex);
  const counts = { photos: 0, texts: 0, files: 0, skipped: 0, failed: 0 };
  const imported = [];
  addProvided({ project, photoIndex }, locators, counts, imported);
  const next = await finishImport(book, { project, photoIndex }, { imported, counts }, { target, kind: "photo" }, progress, checkpoint);
  return { book: next, imported, counts };
}
function projectSummary(book, id2, photoRoute) {
  return {
    id: id2,
    folder: basename3(book.folder),
    viewKey: book.viewKey ?? createHash11("sha256").update(book.folder).digest("hex"),
    project: book.project,
    photoIndex: book.photoIndex,
    photos: Object.fromEntries([...book.photos].map(([photoId, photo]) => [photoId, editorThumbUrl(id2, photoId, photo.key, photoRoute)])),
    photoRevisions: Object.fromEntries([...book.photos].map(([id3, photo]) => [id3, photo.key])),
    photoDates: Object.fromEntries([...Object.entries(book.unavailablePhotos ?? {}), ...book.photos].flatMap(([id3, photo]) => {
      const date2 = photoDate(photo);
      return date2 ? [[id3, date2]] : [];
    })),
    photoSizes: Object.fromEntries([...Object.entries(book.unavailablePhotos ?? {}), ...book.photos].map(([photo, { width, height }]) => [photo, { width, height }])),
    ...(() => {
      const provided = Object.fromEntries([...Object.entries(book.unavailablePhotos ?? {}), ...book.photos].flatMap(([photo, { provided: provided2 }]) => provided2 ? [[photo, provided2]] : []));
      return Object.keys(provided).length ? { photoProvided: provided } : {};
    })(),
    ...(() => {
      const extra = Object.fromEntries([...Object.entries(book.unavailablePhotos ?? {}), ...book.photos].flatMap(([photo, { extra: extra2 }]) => {
        const entry = extra2 && book.photoIndex[photo];
        const declared = entry ? declaredExtra(readLocator(entry)?.provider, extra2) : {};
        return Object.keys(declared).length ? [[photo, declared]] : [];
      }));
      return Object.keys(extra).length ? { photoExtra: extra } : {};
    })(),
    texts: book.texts,
    sources: book.sources,
    ...book.templateHash ? { templateHash: book.templateHash } : {}
  };
}
function renderData(book, id2, mode, network, origin2 = renderOrigin, photoRoute) {
  const base = origin2 + "/render/" + id2;
  const templateBase = (book.templateHash ? origin2 + "/render/" + book.templateHash : base) + "/template/";
  return {
    project: book.project,
    mode,
    ...hostWithout().length ? { without: [...hostWithout()] } : {},
    ...network ? { network: [...network] } : {},
    photos: Object.fromEntries([...book.photos].map(([photoId, photo]) => {
      const { width, height, caption, title, credit, altText, captured, location, camera } = photo;
      const src = photoRoute ? editorPhotoUrl(id2, photoId, photo.key, photoRoute, "photo") : base + "/photo/" + photoId;
      return [photoId, {
        width,
        height,
        caption,
        title,
        credit,
        altText,
        ...captured ? { captured } : {},
        ...location ? { location } : {},
        ...camera ? { camera } : {},
        src
      }];
    })),
    texts: book.texts,
    files: book.files,
    sources: book.sources,
    ...book.fixture ? { fixture: book.fixture } : {},
    template: {
      script: templateBase + "template.js",
      css: book.assets.files.has("template.css") ? templateBase + "template.css" : void 0,
      assets: Object.fromEntries(Object.entries(book.assets.urls).map(([path, name3]) => [path, templateBase + name3])),
      ...book.assets.warnings ? { warnings: book.assets.warnings } : {},
      // What each bundled font can set, for `fonts` and the Book check's font coverage.
      fonts: bundledFontCoverage(book.assets.files),
      ...book.templateHash ? { hash: book.templateHash } : {},
      // The scope of the pictures each template file places (picture-scopes.ts).
      pictureScopes: book.assets.pictureScopes
    }
  };
}

// desktop/csp.ts
function renderPolicy(policy2, origins) {
  const list = origins.length ? " " + origins.join(" ") : "";
  const images = policy2.replace("img-src 'self' data:", "img-src 'self' data: blob:" + list);
  if (!origins.length) return images;
  return images.replace("connect-src 'self'", "connect-src 'self'" + list).replace("font-src 'self'", "font-src 'self'" + list) + "; worker-src 'self' blob:; child-src blob:";
}

// src/cover.ts
import { z as z15 } from "zod";

// src/geometry.ts
function inset(rect, by) {
  const { top = 0, right = 0, bottom = 0, left = 0 } = typeof by === "number" ? { top: by, right: by, bottom: by, left: by } : by;
  return { x: rect.x + left, y: rect.y + top, width: rect.width - left - right, height: rect.height - top - bottom };
}

// src/cover.ts
var positive = lengthSchema.refine(({ value }) => value > 0, "Use a length greater than zero.");
var edges = z15.strictObject({ top: lengthSchema, right: lengthSchema, bottom: lengthSchema, left: lengthSchema });
var widths = z15.strictObject({
  spine: positive,
  flaps: z15.strictObject({ back: positive, front: positive }).optional()
});
var band = z15.strictObject({ from: z15.int().positive(), to: z15.int().positive(), value: widths }).refine(({ from, to }) => from <= to, "The end of a page-count band must be at least its start.");
var coverFormatSchema = z15.strictObject({
  kind: z15.literal("wrap"),
  height: positive,
  panels: z15.strictObject({ back: positive, front: positive }),
  widths: z15.discriminatedUnion("kind", [
    z15.strictObject({ kind: z15.literal("fixed"), value: widths }),
    z15.strictObject({ kind: z15.literal("page-bands"), bands: z15.array(band).min(1) })
  ]),
  outer: z15.strictObject({ kind: z15.enum(["bleed", "wrap"]), insets: edges }),
  safe: z15.strictObject({ back: edges, spine: edges, front: edges }),
  flaps: z15.strictObject({ safe: z15.strictObject({ back: edges, front: edges }) }).optional(),
  foldAvoidance: z15.strictObject({ back: lengthSchema, front: lengthSchema }).optional(),
  output: printOutputSchema.strict()
});
function geometry2(format, widths2) {
  const height = toMillimeters(format.height);
  const outer = resolveSides(format.outer.insets);
  let x = 0;
  const folds = [];
  const safe = {};
  function panel(region, width, margins) {
    if (x > 0) folds.push(x);
    const rect = { x, y: 0, width: toMillimeters(width), height };
    x += rect.width;
    const inner = inset(rect, resolveSides(margins));
    safe[region] = inner.width > 1e-9 && inner.height > 1e-9 ? inner : null;
    return rect;
  }
  const regions = {
    ...format.flaps && widths2.flaps ? { backFlap: panel("backFlap", widths2.flaps.back, format.flaps.safe.back) } : {},
    back: panel("back", format.panels.back, format.safe.back),
    spine: panel("spine", widths2.spine, format.safe.spine),
    front: panel("front", format.panels.front, format.safe.front),
    ...format.flaps && widths2.flaps ? { frontFlap: panel("frontFlap", widths2.flaps.front, format.flaps.safe.front) } : {}
  };
  const trim = { x: 0, y: 0, width: x, height };
  const sheet2 = {
    x: -outer.left,
    y: -outer.top,
    width: trim.width + outer.left + outer.right,
    height: trim.height + outer.top + outer.bottom
  };
  const avoid = [];
  if (format.foldAvoidance) {
    const back = toMillimeters(format.foldAvoidance.back);
    const front = toMillimeters(format.foldAvoidance.front);
    if (back > 0) avoid.push({ x: regions.spine.x - back, y: 0, width: back, height });
    if (front > 0) avoid.push({ x: regions.front.x, y: 0, width: front, height });
  }
  return { outerKind: format.outer.kind, sheet: sheet2, trim, regions, safe, folds, avoid, output: format.output };
}
function bandProblem(bands, { min, max, step }) {
  let next = 0;
  let previousEnd = 0;
  for (const { from, to } of [...bands].sort((a, b) => a.from - b.from)) {
    if (from <= previousEnd) return "Cover page-count bands overlap.";
    const first = Math.ceil((from - min) / step);
    const last = Math.floor((to - min) / step);
    if (from < min || to > max || first > last) {
      return "Each cover band must be within the interior range and contain a permitted page count.";
    }
    if (first !== next) return "Cover bands must account for every permitted interior page count.";
    next = last + 1;
    previousEnd = to;
  }
  if (next !== Math.floor((max - min) / step) + 1) {
    return "Cover bands must account for every permitted interior page count.";
  }
}
var printSpecificationSchema = z15.strictObject({
  interior: formatSchema,
  cover: coverFormatSchema.optional()
}).superRefine(({ interior, cover }, context) => {
  if (!cover) return;
  const report = (message2, ...path) => {
    context.addIssue({ code: "custom", path: ["cover", ...path], message: message2 });
  };
  if (cover.foldAvoidance) {
    for (const side of ["back", "front"]) {
      if (toMillimeters(cover.foldAvoidance[side]) > toMillimeters(cover.panels[side])) {
        report("Fold avoidance extends beyond its cover panel.", "foldAvoidance", side);
      }
    }
  }
  const schedule = cover.widths;
  const checkSheet = (widths2, path) => {
    if (!!cover.flaps !== !!widths2.flaps) {
      report("Each cover width must specify both flap widths when the cover declares flaps.", ...path, "flaps");
      return;
    }
    const { sheet: sheet2 } = geometry2(cover, widths2);
    const problem = pdfSizeProblem(sheet2.width, sheet2.height);
    if (problem) report(problem, ...path);
  };
  if (schedule.kind === "fixed") checkSheet(schedule.value, ["widths", "value"]);
  else {
    const problem = bandProblem(schedule.bands, interior.structure.pageCount);
    if (problem) report(problem, "widths", "bands");
    schedule.bands.forEach(({ value }, index) => checkSheet(value, ["widths", "bands", index, "value"]));
  }
});
function coverLayoutsFor(layouts, format) {
  return Object.fromEntries(Object.entries(layouts ?? {}).filter(([, layout2]) => !layout2.formats || layout2.formats.includes(format)));
}
function resolveCover({ interior, cover }, interiorPages) {
  if (!cover) return { status: "unavailable" };
  const pageCount2 = interior.structure.pageCount;
  const ready = isAllowedPageCount(interiorPages, pageCount2);
  const previewPages = ready ? interiorPages : pageCount2.min;
  const schedule = cover.widths;
  const widths2 = schedule.kind === "fixed" ? schedule.value : schedule.bands.find(({ from, to }) => from <= previewPages && previewPages <= to)?.value;
  if (!widths2) throw new Error("Invalid cover specification: no cover size for " + previewPages + " interior pages.");
  const resolved = geometry2(cover, widths2);
  return ready ? { status: "ready", interiorPages, geometry: resolved } : { status: "provisional", interiorPages, previewPages, geometry: resolved };
}
function coverTrimBox({ geometry: { sheet: sheet2, trim } }) {
  return { x: trim.x - sheet2.x, y: sheet2.y + sheet2.height - trim.y - trim.height, width: trim.width, height: trim.height };
}

// mac/service/template-reader.ts
init_pages();
var TemplateError = class extends Error {
};
function templateFault(error) {
  return error instanceof TemplateError || error instanceof TemplateTimeout;
}
var origin = "https://render";
var policy = renderPolicy("default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data:", []) + "; frame-ancestors 'none'; base-uri 'self'; form-action 'none'";
var maxReply = 8 * 1024 * 1024;
var name = z16.string();
var parameters = z16.record(identifier, parameterSchema);
var controls = { controls: controlsSchema, bar: barSchema };
var element = z16.looseObject({
  label: name,
  parameters,
  ...controls,
  editor: z16.looseObject({
    label: name.optional(),
    parameters: z16.array(identifier),
    spread: z16.array(identifier).optional(),
    presentation: z16.enum(["dialog", "inline"])
  }).optional()
});
var box2 = z16.looseObject({
  type: z16.enum(["photo", "markdown", "photoSet"]),
  label: name,
  parameters,
  ...controls,
  flowOrder: z16.number().optional(),
  composition: identifier.optional(),
  min: z16.number().optional(),
  max: z16.number().optional()
});
var layout = { label: name, parameters, controls: controlsSchema, boxes: z16.record(identifier, box2), elements: z16.record(identifier, element) };
var options = z16.record(z16.string(), name);
var infoSchema = z16.looseObject({
  id: identifier,
  version: name,
  label: name.optional(),
  description: name.optional(),
  preview: name.optional(),
  basedOn: z16.looseObject({ id: identifier, version: name }).optional(),
  parameters,
  controls: controlsSchema,
  spreads: z16.record(identifier, z16.looseObject({
    ...layout,
    span: z16.enum(["spread", "page"]),
    sides: z16.array(z16.enum(["left", "right"])).optional(),
    declaresAnchors: z16.boolean().optional(),
    declaresCredits: z16.boolean().optional(),
    family: identifier.optional(),
    variant: z16.record(identifier, z16.union([z16.string(), z16.number(), z16.boolean()])).optional()
  })),
  coverLayouts: z16.record(identifier, z16.looseObject({ ...layout, formats: z16.array(identifier).optional() })).optional(),
  coverFormats: z16.record(identifier, coverFormatSchema).optional(),
  editors: z16.record(identifier, z16.looseObject({
    label: name.optional(),
    parameters: z16.array(identifier),
    presentation: z16.enum(["dialog", "inline"]).optional()
  })).optional(),
  layoutFamilies: z16.record(identifier, z16.looseObject({ label: name, picker: z16.looseObject({
    label: name.optional(),
    component: z16.literal(true).optional(),
    choice: z16.looseObject({ tag: identifier, options }).optional(),
    choices: z16.array(z16.looseObject({ tag: identifier, label: name, options })).optional()
  }).optional() })).optional(),
  openingSpreads: z16.array(z16.looseObject({})).optional(),
  // These become part of a Content-Security-Policy header: the declaration's own rule for them (templateSchema).
  network: z16.array(z16.string().regex(/^https:\/\/(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)+(:\d{1,5})?$/)).max(20).optional(),
  format: formatSchema,
  formatId: identifier,
  formats: z16.record(identifier, name),
  structures: z16.record(identifier, z16.looseObject({})).optional(),
  printFormats: z16.record(identifier, formatSchema).optional()
});
var replySchema = z16.union([
  z16.strictObject({ error: z16.string(), issue: z16.looseObject({ path: z16.string(), message: z16.string() }).optional() }),
  z16.strictObject({ info: z16.unknown() })
]);
var titlesSchema = z16.record(z16.string(), z16.string());
function parse(json2) {
  if (json2.length > maxReply) throw new Error("The template reported more than the service reads.");
  return JSON.parse(json2, (key, value) => {
    if (key === "__proto__") throw new Error("The template reported an invalid name.");
    return value;
  });
}
function readDeclarations(json2) {
  const reply = replySchema.parse(parse(json2));
  if ("error" in reply) {
    const { error, issue } = reply;
    throw new TemplateError(issue?.path && issue.message === error ? "Template \u2192 " + issue.path.split(".").join(" \u2192 ") + ": " + error : error);
  }
  const checked = infoSchema.safeParse(reply.info);
  if (!checked.success) {
    const [issue] = checked.error.issues;
    throw new TemplateError("Template" + (issue.path.length ? " \u2192 " + issue.path.map(String).join(" \u2192 ") : "") + ": " + issue.message);
  }
  return reply.info;
}
function readTitles(json2, book) {
  const titles = titlesSchema.parse(parse(json2));
  return Object.fromEntries(book.project.spreads.filter(({ id: id2 }) => Object.hasOwn(titles, id2)).map(({ id: id2 }) => [id2, titles[id2].slice(0, 1e3)]));
}
function createTemplateReader({ frames: browser, dist }) {
  const frames = /* @__PURE__ */ new Map();
  const maxFrames = 3;
  const infos = /* @__PURE__ */ new Map();
  const byBook = /* @__PURE__ */ new WeakMap();
  const keyOf = (book) => book.templateHash === void 0 ? void 0 : book.templateHash + "\0" + (book.project.format ?? "");
  async function open9(book) {
    if (!book.assets.files.has("template.js")) throw new TemplateError("The template has no compiled template.js.");
    const id2 = randomUUID9();
    const serve = async (url) => {
      const answer = (type, headers = {}) => ({ status: 200, headers: { "content-type": type, "x-content-type-options": "nosniff", ...headers } });
      const reply = (body, type) => ({ ...answer(type), body: Buffer.from(body) });
      const file = async (path2, type, headers) => await stat10(path2).then((found) => found.isFile(), () => false) ? { ...answer(type, headers), path: path2 } : void 0;
      if (url.origin !== origin) return void 0;
      if (url.pathname === "/render/" + id2) {
        return await file(join19(dist, "index.html"), "text/html; charset=utf-8", { "content-security-policy": policy });
      }
      const asset = /^\/assets\/([A-Za-z0-9_-][A-Za-z0-9._-]*)$/.exec(url.pathname);
      if (asset) {
        return await file(
          join19(dist, "assets", asset[1]),
          assetTypes[extname10(asset[1]).toLowerCase()] ?? (asset[1].endsWith(".js") ? "text/javascript" : "text/css")
        );
      }
      if (url.pathname === "/render/" + id2 + "/data") {
        return reply(JSON.stringify(renderData(book, id2, "edit", [], origin)), "application/json; charset=utf-8");
      }
      const template = /^\/render\/([^/]+)\/template\/(.+)$/.exec(url.pathname);
      if (!template || template[1] !== id2 && template[1] !== book.templateHash) return void 0;
      let path;
      try {
        path = decodeURIComponent(template[2]);
      } catch {
        return void 0;
      }
      const bytes = book.assets.files.get(path);
      return bytes && reply(Buffer.from(bytes), assetTypes[extname10(path).toLowerCase()] ?? "application/octet-stream");
    };
    const page2 = await browser.openDeclarations(origin + "/render/" + id2 + "?view=declarations", serve);
    try {
      return { id: id2, page: page2, info: readDeclarations(page2.declarations) };
    } catch (error) {
      await page2.close();
      throw error;
    }
  }
  function frame(key, book) {
    let found = frames.get(key);
    frames.delete(key);
    if (!found) {
      found = open9(book);
      found.catch(() => {
        if (frames.get(key) === found) frames.delete(key);
      });
    }
    frames.set(key, found);
    for (const [oldest, evicted] of frames) {
      if (frames.size <= maxFrames) break;
      frames.delete(oldest);
      void evicted.then(({ page: page2 }) => page2.close(), () => {
      });
    }
    return found;
  }
  async function withFrame(book, use) {
    const key = keyOf(book);
    if (key === void 0) {
      const own6 = await open9(book);
      try {
        return await use(own6);
      } finally {
        await own6.page.close();
      }
    }
    const kept = frame(key, book);
    const found = await kept;
    try {
      return await use(found);
    } catch (error) {
      if (!found.page.alive() && frames.get(key) === kept) frames.delete(key);
      throw error;
    }
  }
  return {
    info(book) {
      let known = byBook.get(book);
      if (!known) {
        const key = keyOf(book);
        known = key === void 0 ? void 0 : infos.get(key);
        if (!known) {
          const loading = withFrame(book, async ({ info }) => info);
          known = loading;
          if (key !== void 0) {
            infos.set(key, loading);
            loading.catch(() => {
              if (infos.get(key) === loading) infos.delete(key);
            });
          }
        }
        byBook.set(book, known);
        known.catch((error) => {
          if (!templateFault(error)) byBook.delete(book);
        });
      }
      return known;
    },
    titles(book) {
      return withFrame(book, async ({ id: id2, page: page2 }) => readTitles(await page2.titles(renderData(book, id2, "edit", [], origin)), book));
    },
    async close() {
      const kept = [...frames.values()];
      frames.clear();
      await Promise.all(kept.map((frame2) => frame2.then(({ page: page2 }) => page2.close(), () => {
      })));
    }
  };
}

// mac/service/app-frames.ts
var graceMs = 1e4;
var inlineBody = 64 * 1024;
var maxPageFiles = 1024 * 1024 * 1024;
var folderPrefix = "imageflow-pages-";
var maxUpload = 64 * 1024 * 1024;
async function removeAbandonedFolders() {
  for (const name3 of await readdir9(tmpdir2()).catch(() => [])) {
    const pid = Number(/^imageflow-pages-(\d+)-/.exec(name3)?.[1]);
    if (!pid || pid === process.pid) continue;
    try {
      process.kill(pid, 0);
    } catch (error) {
      if (error.code === "ESRCH") await rm13(join20(tmpdir2(), name3), { recursive: true, force: true }).catch(() => {
      });
    }
  }
}
var renderPollMs = 5e3;
var printTimeoutMs = 3e5;
var renderRequests = 1e5;
var maxStatus = 32 * 1024 * 1024;
var pageOrigin = "https://render";
var loadScript = "new Promise((done) => { const look = () => window.imageflowSheetTitles || window.imageflowRenderStatus ? done((" + reportDeclarations + ")()) : setTimeout(look, 20); look(); })";
var statusScript = "new Promise((done) => { const start = Date.now(); const look = () => { const status = window.imageflowRenderStatus; if (status) done(JSON.stringify({ status })); else if (Date.now() - start >= " + renderPollMs + ") done(JSON.stringify({ quiet: Date.now() - (window.imageflowRenderActivity || 0) })); else setTimeout(look, 50); }; look(); })";
var closedError = () => new Error("The service renderer is closed.");
function createAppFrames(ask) {
  const serving = /* @__PURE__ */ new Map();
  const files = /* @__PURE__ */ new Map();
  let made;
  let disposed = false;
  function folder() {
    if (disposed) return Promise.reject(closedError());
    return made ??= removeAbandonedFolders().then(() => mkdtemp6(join20(tmpdir2(), folderPrefix + process.pid + "-"))).then((path) => realpath13(path));
  }
  const previews = /* @__PURE__ */ new Set();
  async function uploaded(path) {
    const refused = new Error("There is no such upload.");
    if (dirname10(path) !== await folder() || !/^[A-Za-z0-9-]+\.upload$/.test(basename4(path))) throw refused;
    const info = await lstat8(path);
    if (!info.isFile() || info.size > maxUpload) throw refused;
    return await readFile9(path);
  }
  function pages() {
    const open9 = /* @__PURE__ */ new Map();
    let closed = false;
    return {
      get closed() {
        return closed;
      },
      add(serve) {
        if (closed || disposed) throw closedError();
        const page2 = randomUUID10();
        let alive = true;
        let lose;
        const lost = new Promise((_, reject) => {
          lose = reject;
        });
        lost.catch(() => {
        });
        const close = async () => {
          if (!open9.delete(page2)) return;
          alive = false;
          serving.delete(page2);
          files.delete(page2);
          lose(closedError());
          void ask("closeHiddenPage", { page: page2 }).catch(() => {
          });
          if (made) await made.then((path) => rm13(join20(path, page2), { recursive: true, force: true })).catch(() => {
          });
        };
        open9.set(page2, close);
        serving.set(page2, serve);
        return {
          id: page2,
          alive: () => alive,
          close,
          /** The value of one job, or an error of the kind Playwright's pages throw (chromium.ts). */
          async job(reply, timeoutMs, failures) {
            const unanswered = new Error("The app did not answer about the page.");
            const { value, failure: failure2, message: message2 } = await within(Promise.race([reply, lost]), timeoutMs + graceMs, unanswered).catch((error) => {
              void close();
              throw error;
            });
            if (failure2 === void 0 && value !== void 0) return value;
            if (failure2 === "timeout" || failure2 === "crashed" || failure2 === "closed") void close();
            if (failure2 === "timeout") throw failures.timedOut();
            if (failure2 === "too-large") throw new Error(failures.tooLarge);
            if (failure2 === "crashed" && failures.crashed) throw new Error(failures.crashed);
            throw new Error(message2 || failures.failed);
          }
        };
      },
      async close() {
        closed = true;
        await Promise.all([...open9.values()].map((close) => close()));
      }
    };
  }
  return {
    folder,
    /** Answers a page the app opened itself, for its previews, with `serve` until `release`. */
    preview(page2, serve) {
      if (disposed) throw closedError();
      if (serving.has(page2) && !previews.has(page2)) throw new Error("A page of this name is open.");
      serving.set(page2, serve);
      previews.add(page2);
    },
    /** The app closed a preview's page. */
    async release(page2) {
      if (!previews.delete(page2)) return;
      serving.delete(page2);
      files.delete(page2);
      if (made) await made.then((path) => rm13(join20(path, page2), { recursive: true, force: true })).catch(() => {
      });
    },
    /** For the app's `pageResource` request. `upload` is the file of what the page sends, which only a preview's may. */
    async resource(page2, url, upload) {
      const serve = serving.get(page2);
      if (upload && !previews.has(page2)) throw new Error("The page sends nothing.");
      const found = await serve?.(new URL(url), upload && { body: await uploaded(upload.path), type: upload.type });
      if (!found) throw new Error("The page has no such resource.");
      const { status, headers } = found;
      if ("path" in found) return { status, headers, path: found.path };
      if (found.body.length <= inlineBody) return { status, headers, body: found.body.toString("base64") };
      const spill = join20(await folder(), page2);
      let written = files.get(page2);
      if (!written) files.set(page2, written = { bytes: 0, byDigest: /* @__PURE__ */ new Map() });
      const digest3 = createHash12("sha256").update(found.body).digest("hex");
      let writing = written.byDigest.get(digest3);
      if (!writing) {
        if (written.bytes + found.body.length > maxPageFiles) throw new Error("The page asked for more than it may be given.");
        written.bytes += found.body.length;
        const { body } = found;
        writing = mkdir10(spill, { recursive: true }).then(async () => {
          const path2 = join20(spill, randomUUID10());
          await writeFile7(path2, body, { mode: 384 });
          return path2;
        });
        written.byDigest.set(digest3, writing);
      }
      const path = await writing;
      if (!serving.has(page2)) {
        await rm13(spill, { recursive: true, force: true });
        throw new Error("The page has no such resource.");
      }
      return { status, headers, path };
    },
    /** The frames that read one book's template. */
    frames() {
      const set = pages();
      return {
        async openDeclarations(url, serve) {
          const page2 = set.add(serve);
          const limits = { page: page2.id, maxLength: maxReply };
          const failures = {
            tooLarge: "The template reported more than the service reads.",
            failed: "The template\u2019s page gave no answer."
          };
          try {
            const declarations = await page2.job(ask("openHiddenPage", {
              ...limits,
              url,
              script: loadScript,
              timeoutMs: declarationsLoadMs
            }), declarationsLoadMs, { ...failures, timedOut: declarationsTimeout });
            return {
              declarations,
              alive: page2.alive,
              close: page2.close,
              async titles(data) {
                if (!page2.alive()) throw closedError();
                const script = "JSON.stringify(window.imageflowSheetTitles(JSON.parse(" + JSON.stringify(JSON.stringify(data)) + ")))";
                return await page2.job(
                  ask("evaluateHiddenPage", { ...limits, script, timeoutMs: titlesMs }),
                  titlesMs,
                  { ...failures, timedOut: () => new Error("Timed out naming the sheets.") }
                );
              }
            };
          } catch (error) {
            await page2.close();
            throw error;
          }
        },
        close: set.close
      };
    },
    /** Where one book's Book check and PDF export render. */
    renderer() {
      const set = pages();
      async function withRender(job, signal, print, use) {
        signal?.throwIfAborted();
        const url = pageOrigin + job.path;
        const page2 = set.add(job.serve);
        const cancel = () => {
          void page2.close();
        };
        signal?.addEventListener("abort", cancel, { once: true });
        try {
          const idleMs = renderIdleMs(job.budget);
          const limits = { page: page2.id, maxLength: maxStatus, script: statusScript };
          const failures = {
            timedOut: () => new Error(renderTimedOut(idleMs)),
            tooLarge: "The book\u2019s render reported more than the service reads.",
            failed: "The book did not render.",
            crashed: "The book did not render: the renderer process of its page ended."
          };
          const started = Date.now();
          let timeoutMs = idleMs + 3e4;
          let reply = ask("openHiddenPage", {
            ...limits,
            url,
            timeoutMs,
            print,
            network: [...job.network],
            maxRequests: renderRequests
          });
          for (; ; ) {
            const { status, quiet } = JSON.parse(await page2.job(reply, timeoutMs, failures));
            signal?.throwIfAborted();
            if (status) return await use(status, page2);
            const now = Date.now();
            if (now - Math.max(started, now - (quiet ?? 0)) > idleMs) {
              return await use({ state: "error", message: renderTimedOut(idleMs) }, page2);
            }
            timeoutMs = idleMs + renderPollMs;
            reply = ask("evaluateHiddenPage", { ...limits, timeoutMs });
          }
        } catch (error) {
          signal?.throwIfAborted();
          throw error;
        } finally {
          signal?.removeEventListener("abort", cancel);
          await page2.close();
        }
      }
      return {
        async renderStatus(job, signal) {
          return await withRender(job, signal, false, async (status) => status);
        },
        async printPdf(job, signal, targetFor) {
          let path;
          try {
            const status = await withRender(job, signal, true, async (rendered2, page2) => {
              const ready = readyToPrint(rendered2);
              const target = targetFor(ready);
              signal?.throwIfAborted();
              path = join20(await folder(), page2.id + ".pdf");
              await page2.job(
                ask("printHiddenPage", {
                  page: page2.id,
                  path,
                  timeoutMs: printTimeoutMs,
                  ...printSettings,
                  paperWidthInches: paperInches(target.outputWidth),
                  paperHeightInches: paperInches(target.height)
                }),
                printTimeoutMs,
                {
                  timedOut: () => new Error("Timed out printing the PDF."),
                  tooLarge: "The PDF could not be printed.",
                  failed: "The PDF could not be printed.",
                  crashed: "The PDF could not be printed: the renderer process of its page ended."
                }
              );
              return ready;
            });
            return { status, bytes: await readFile9(path) };
          } finally {
            if (path) await rm13(path, { force: true }).catch(() => {
            });
          }
        },
        close: set.close
      };
    },
    /** Closes what is exchanged as files, with the service. */
    async dispose() {
      disposed = true;
      if (made) await made.then((path) => rm13(path, { recursive: true, force: true })).catch(() => {
      });
    }
  };
}

// mac/service/channel.ts
var errorMessage = (error) => error instanceof Error ? error.message : String(error);
var issues = (error) => error.issues.slice(0, 3).map((issue) => (issue.path.join(".") || "the value") + ": " + issue.message).join("; ");
function createChannel(write, handlers, log = (message2) => console.error("ImageFlow document service: " + message2)) {
  const answering = /* @__PURE__ */ new Map();
  const waiting2 = /* @__PURE__ */ new Map();
  let lastID = 0;
  let closed = false;
  const send = (message2) => write(JSON.stringify(message2) + "\n");
  const fail = (id2, message2) => send({ kind: "response", id: id2, error: { message: message2 } });
  function respond(id2, operation, result2) {
    const checked = serviceOperations[operation].result.safeParse(result2);
    if (checked.success) {
      try {
        send({ kind: "response", id: id2, result: result2 });
        return;
      } catch (error) {
        log(operation + ": " + errorMessage(error));
      }
    } else {
      log(operation + " made a reply that does not match the protocol: " + issues(checked.error));
    }
    fail(id2, "The document service made a reply that does not match the protocol (" + operation + ").");
  }
  function request(id2, operation, book, params) {
    if (answering.has(id2)) return log("dropped a request under the ID of one still in flight: " + id2);
    if (!Object.hasOwn(serviceOperations, operation)) return fail(id2, "Unknown operation: " + operation + ".");
    const name3 = operation;
    const { params: schema, book: concernsBook } = serviceOperations[name3];
    const checked = schema.safeParse(params);
    if (!checked.success) return fail(id2, "Invalid " + name3 + " request: " + issues(checked.error));
    if (concernsBook && book === void 0) return fail(id2, "The " + name3 + " request names no book.");
    const controller = new AbortController();
    answering.set(id2, controller);
    const handle = handlers[name3];
    void (async () => {
      try {
        const result2 = await handle(checked.data, { signal: controller.signal, ...book !== void 0 ? { book } : {} });
        answering.delete(id2);
        respond(id2, name3, result2);
      } catch (error) {
        answering.delete(id2);
        fail(id2, errorMessage(error));
      }
    })();
  }
  function answered(id2, result2, error) {
    const asked = waiting2.get(id2);
    if (!asked) return log("dropped a reply to no request: " + id2);
    waiting2.delete(id2);
    if (error) return asked.reject(new Error(error.message));
    const checked = appOperations[asked.operation].result.safeParse(result2);
    if (checked.success) asked.resolve(checked.data);
    else asked.reject(new Error("The app answered " + asked.operation + " with a reply that does not match the protocol: " + issues(checked.error)));
  }
  return {
    /** Takes one line from the app. A line that cannot be read fails its own request, or none. */
    receive(line) {
      if (!line.trim()) return;
      let value;
      try {
        value = JSON.parse(line);
      } catch (error) {
        return log("dropped a line that is not JSON: " + errorMessage(error));
      }
      const read = envelope.safeParse(value);
      if (!read.success) {
        const { kind, id: id2 } = value ?? {};
        const reason = "a message that does not match the protocol: " + issues(read.error);
        if (typeof id2 !== "number" || !Number.isSafeInteger(id2) || id2 < 1) return log("dropped " + reason);
        if (kind === "request" && !answering.has(id2)) return fail(id2, "The document service received " + reason);
        if (kind === "response" && waiting2.has(id2)) return answered(id2, void 0, { message: "The app sent " + reason });
        return log("dropped " + reason);
      }
      const message2 = read.data;
      if (message2.kind === "request") request(message2.id, message2.op, message2.book, message2.params);
      else if (message2.kind === "response") answered(message2.id, message2.result, message2.error);
      else if (message2.kind === "cancel") answering.get(message2.id)?.abort();
      else log("dropped an event from the app: " + message2.event);
    },
    /** Tells the app something unasked, about the book with this handle. */
    event(event, book, data) {
      const checked = serviceEvents[event].safeParse(data);
      if (!checked.success) return log("dropped a " + event + " event that does not match the protocol: " + issues(checked.error));
      send({ kind: "event", event, book, data });
    },
    /** Asks the app and waits for its answer. */
    request(operation, params, { signal } = {}) {
      const id2 = ++lastID;
      return new Promise((resolve10, reject) => {
        if (signal?.aborted) return reject(new Error("Cancelled."));
        if (closed) return reject(new Error("The app closed the channel."));
        const cancel = () => send({ kind: "cancel", id: id2 });
        const settled = () => signal?.removeEventListener("abort", cancel);
        waiting2.set(id2, {
          operation,
          resolve: (result2) => {
            settled();
            resolve10(result2);
          },
          reject: (error) => {
            settled();
            reject(error);
          }
        });
        signal?.addEventListener("abort", cancel, { once: true });
        send({ kind: "request", id: id2, op: operation, params });
      });
    },
    /** The app is gone: nothing more will be answered in either direction. */
    close() {
      closed = true;
      for (const controller of answering.values()) controller.abort();
      for (const asked of waiting2.values()) asked.reject(new Error("The app closed the channel."));
      waiting2.clear();
    }
  };
}
function readLines(stream, line) {
  stream.setEncoding("utf8");
  let buffered = "";
  stream.on("data", (chunk) => {
    let start = 0;
    for (let end = chunk.indexOf("\n"); end >= 0; end = chunk.indexOf("\n", start)) {
      line(buffered + chunk.slice(start, end));
      buffered = "";
      start = end + 1;
    }
    buffered += chunk.slice(start);
  });
  return new Promise((resolve10) => {
    const ended = () => {
      if (buffered) line(buffered);
      buffered = "";
      resolve10();
    };
    stream.once("end", ended);
    stream.once("error", ended);
  });
}

// mac/service/backend.ts
import { mkdtemp as mkdtemp11, readdir as readdir12, readFile as readFile14, rm as rm21, rmdir as rmdir4, stat as stat17, writeFile as writeFile12 } from "node:fs/promises";
import { tmpdir as tmpdir3 } from "node:os";
import { basename as basename9, extname as extname12, join as join32, resolve as resolve9 } from "node:path";
import { fileURLToPath as fileURLToPath2 } from "node:url";
import { randomUUID as randomUUID17 } from "node:crypto";
import sharp2 from "sharp";

// desktop/project-session.ts
import { randomUUID as randomUUID11 } from "node:crypto";

// desktop/check-cache.ts
import fs2, { lstat as lstat9, readdir as readdir10, realpath as realpath14, rm as rm14, unlink as unlink2 } from "node:fs/promises";
import { join as join21 } from "node:path";
var renditionName = /^([a-f0-9]{64})-(?:thumb|preview|export(?:-[1-9]\d{0,5})?)\.(?:jpg|png)$/;
async function privateFolder(path) {
  const info = await lstat9(path);
  if (!info.isDirectory() || info.isSymbolicLink()) return void 0;
  return realpath14(path);
}
function sameRendition(before, after) {
  return after.isFile() && !after.isSymbolicLink() && before.dev === after.dev && before.ino === after.ino && before.size === after.size && before.mtimeNs === after.mtimeNs;
}
var discard = (folder) => folder ? rm14(folder, { recursive: true, force: true }).catch(() => {
}) : Promise.resolve();
var CheckRenditionCache = class {
  maxFiles;
  maxBytes;
  retained;
  pending = Promise.resolve();
  closed = false;
  closing;
  constructor({ maxFiles = 2048, maxBytes: maxBytes2 = 512 * 1024 * 1024 } = {}) {
    if (!Number.isSafeInteger(maxFiles) || maxFiles < 0 || !Number.isSafeInteger(maxBytes2) || maxBytes2 < 0) {
      throw new RangeError("Rendition cache limits must be nonnegative safe integers.");
    }
    this.maxFiles = maxFiles;
    this.maxBytes = maxBytes2;
  }
  enqueue(task, fallback) {
    const result2 = this.pending.then(task).catch(() => fallback);
    this.pending = result2.then(() => {
    });
    return result2;
  }
  seed(targetFolder, keys) {
    if (this.closed) return Promise.resolve();
    const wanted = new Set(keys);
    return this.enqueue(async () => {
      if (this.closed || !this.retained) return;
      const target = await privateFolder(targetFolder);
      if (!target || target === this.retained.folder) return;
      for (const [name3, original] of this.retained.files) {
        if (this.closed) return;
        const match = renditionName.exec(name3);
        if (!match || !wanted.has(match[1])) continue;
        const source = join21(this.retained.folder, name3);
        const destination = join21(target, name3);
        let linked = false;
        try {
          if (!sameRendition(original, await lstat9(source, { bigint: true }))) continue;
          await fs2.link(source, destination);
          linked = true;
          if (!sameRendition(original, await lstat9(destination, { bigint: true }))) await unlink2(destination);
        } catch {
          if (linked) await unlink2(destination).catch(() => {
          });
        }
      }
    }, void 0);
  }
  retain(validatedFolder, keys) {
    if (this.closed) return Promise.resolve(false);
    const wanted = new Set(keys);
    return this.enqueue(async () => {
      if (this.closed) return false;
      const folder = await privateFolder(validatedFolder);
      if (!folder) return false;
      const files = /* @__PURE__ */ new Map();
      let bytes = 0;
      for (const name3 of (await readdir10(folder)).sort()) {
        if (this.closed) return false;
        const path = join21(folder, name3);
        const match = renditionName.exec(name3);
        const info = await lstat9(path, { bigint: true });
        if (match && wanted.has(match[1]) && info.isFile() && !info.isSymbolicLink() && files.size < this.maxFiles && info.size <= BigInt(this.maxBytes - bytes)) {
          files.set(name3, info);
          bytes += Number(info.size);
        } else {
          await fs2.rm(path, { recursive: true, force: true });
        }
      }
      if (this.closed) return false;
      const previous = this.retained;
      this.retained = { folder, files };
      if (previous?.folder !== folder) await discard(previous?.folder);
      return !this.closed && this.retained?.folder === folder;
    }, false);
  }
  close() {
    if (this.closing) return this.closing;
    this.closed = true;
    const owned = this.retained;
    this.retained = void 0;
    this.closing = this.pending.then(() => discard(owned?.folder)).catch(() => {
    });
    return this.closing;
  }
};

// desktop/project-session.ts
var textsAt = (then, now) => ({
  ...then,
  ...Object.fromEntries(Object.entries(now).map(([id2, reference2]) => [id2, Object.hasOwn(then, id2) ? withTextDialect(reference2, textDialectId(then[id2])) : reference2]))
});
var changedKeys = (before, after) => [.../* @__PURE__ */ new Set([...Object.keys(before), ...Object.keys(after)])].filter((id2) => Object.hasOwn(before, id2) !== Object.hasOwn(after, id2));
var filesOf = (book) => structuredClone({ project: book.project, photoIndex: book.photoIndex });
var same2 = (a, b) => JSON.stringify(a.project) === JSON.stringify(b.project) && JSON.stringify(a.photoIndex) === JSON.stringify(b.photoIndex);
var ProjectSession = class {
  constructor(book) {
    this.book = book;
    this.inputs = new ProjectInputIndex(book.folder);
    this.opened = filesOf(book);
  }
  book;
  handle = randomUUID11();
  inputs;
  renditions = new CheckRenditionCache();
  past = [];
  opened;
  future = [];
  /** Why the history was cleared, while nothing was recorded since (`HistoryState.reset`). */
  resetBy;
  receipts = /* @__PURE__ */ new Map();
  relocate(folder) {
    this.inputs.close();
    this.inputs = new ProjectInputIndex(folder);
  }
  close() {
    this.inputs.close();
    return this.renditions.close();
  }
  invalidateManifests(book) {
    if (JSON.stringify(this.book.project) !== JSON.stringify(book.project)) this.inputs.invalidate("project.json");
    if (JSON.stringify(this.book.photoIndex) !== JSON.stringify(book.photoIndex)) this.inputs.invalidate("photos.json");
  }
  /** Every state this session can bring back: the book's own, and those of Undo, Redo and Revert to Last Opened. */
  get states() {
    return [filesOf(this.book), this.opened, ...this.past.map(({ files }) => files), ...this.future.map(({ files }) => files)];
  }
  get history() {
    return {
      undo: this.past.at(-1)?.label,
      redo: this.future.at(-1)?.label,
      ...this.resetBy && !this.past.length && !this.future.length ? { reset: this.resetBy } : {}
    };
  }
  /**
   * Takes a book changed outside this history: a sync pull, or files changed on disk. Undo and Redo start over, since
   * each step restores a whole snapshot of the book, which would revert that change too (LOG-089); `history.reset` says
   * so when there were steps.
   */
  adoptExternal(book, reason = "outside-change") {
    if (!same2(this.book, book)) {
      this.invalidateManifests(book);
      if (this.past.length || this.future.length) this.resetBy = reason;
      this.past = [];
      this.future = [];
    }
    this.book = book;
  }
  record(book, label4, undoable = true, preserveSources = true) {
    if (undoable && !same2(this.book, book)) {
      const membership = preserveSources ? void 0 : {
        photos: changedKeys(this.book.photoIndex, book.photoIndex),
        texts: changedKeys(this.book.project.texts, book.project.texts),
        files: changedKeys(this.book.project.files, book.project.files)
      };
      this.past.push({ files: filesOf(this.book), membership, label: label4.slice(0, 160) || "Book edit" });
      if (this.past.length > 100) this.past.shift();
      this.future = [];
      this.resetBy = void 0;
    }
    this.invalidateManifests(book);
    this.book = book;
  }
  /** `removes`: the save takes sources out of the book, which Undo brings back and Redo takes out again. */
  async save(files, label4, base = this.book, checkpoint = { origin: "app", label: label4 }, removes = false) {
    const next = await updateProject(base, files, removes, checkpoint);
    this.adoptExternal(base);
    this.record(next, label4, true, !removes);
    return next;
  }
  async revertOpened() {
    const files = filesOf(this.opened);
    files.project.texts = textsAt(files.project.texts, this.book.project.texts);
    files.project.files = { ...files.project.files, ...this.book.project.files };
    files.photoIndex = { ...this.book.photoIndex, ...files.photoIndex };
    for (const [id2, current] of Object.entries(this.book.photoIndex)) {
      if (!files.photoIndex[id2]) continue;
      files.photoIndex[id2] = relocatedEntry(files.photoIndex[id2], locatorOf(current));
    }
    const next = await updateProject(this.book, files, true, { origin: "app", label: "Revert to Last Opened" });
    this.record(next, "Revert to Last Opened");
    return next;
  }
  async undo(direction) {
    const [source, destination] = direction === "undo" ? [this.past, this.future] : [this.future, this.past];
    const entry = source.at(-1);
    if (!entry) return this.book;
    const files = filesOf(entry.files);
    files.project.texts = textsAt(files.project.texts, this.book.project.texts);
    files.project.files = { ...files.project.files, ...this.book.project.files };
    files.photoIndex = { ...this.book.photoIndex, ...files.photoIndex };
    for (const [id2, current] of Object.entries(this.book.photoIndex)) {
      if (!files.photoIndex[id2]) continue;
      files.photoIndex[id2] = relocatedEntry(files.photoIndex[id2], locatorOf(current));
    }
    for (const id2 of entry.membership?.photos ?? []) if (!Object.hasOwn(entry.files.photoIndex, id2)) delete files.photoIndex[id2];
    for (const kind of ["texts", "files"]) for (const id2 of entry.membership?.[kind] ?? []) {
      if (!Object.hasOwn(entry.files.project[kind], id2)) delete files.project[kind][id2];
    }
    const next = await updateProject(this.book, files, true, { origin: "app", label: (direction === "undo" ? "Undo " : "Redo ") + entry.label });
    source.pop();
    destination.push({ files: filesOf(this.book), label: entry.label, membership: entry.membership });
    this.invalidateManifests(next);
    this.book = next;
    return next;
  }
};

// desktop/project-watch.ts
import { watch } from "node:fs";
import { stat as stat11 } from "node:fs/promises";
import { join as join22, relative as relative8 } from "node:path";

// desktop/import-receipts.ts
var ImportReceipts = class {
  constructor(limit = 2048, lifetimeMs = 6e4, now = Date.now, pendingLifetimeMs = 5 * 6e4) {
    this.limit = limit;
    this.lifetimeMs = lifetimeMs;
    this.now = now;
    this.pendingLifetimeMs = pendingLifetimeMs;
  }
  limit;
  lifetimeMs;
  now;
  pendingLifetimeMs;
  entries = /* @__PURE__ */ new Map();
  prune() {
    const now = this.now();
    for (const [path, receipt] of this.entries) {
      if (!receipt.observed && (receipt.expires ?? receipt.pendingUntil) <= now) this.entries.delete(path);
    }
  }
  set(path, fingerprint2, observed = false) {
    this.prune();
    this.entries.delete(path);
    this.entries.set(path, { fingerprint: fingerprint2, pendingUntil: this.now() + this.pendingLifetimeMs, observed });
    while (this.entries.size > this.limit) this.entries.delete(this.entries.keys().next().value);
  }
  get(path) {
    this.prune();
    return this.entries.get(path)?.fingerprint;
  }
  observe(path) {
    this.prune();
    const receipt = this.entries.get(path);
    if (receipt) receipt.observed = true;
  }
  consume(path, fingerprint2) {
    this.prune();
    const receipt = this.entries.get(path);
    if (!receipt || receipt.fingerprint !== fingerprint2) return false;
    receipt.observed = false;
    receipt.expires ??= this.now() + this.lifetimeMs;
    this.prune();
    return true;
  }
  delete(path) {
    this.entries.delete(path);
  }
  clear() {
    this.entries.clear();
  }
  get size() {
    this.prune();
    return this.entries.size;
  }
};

// desktop/project-watch.ts
var watchRecursively = (folder, changed) => watch(folder, { recursive: true }, (_event, file) => changed(file));
function errorMessage2(error) {
  return error instanceof Error ? error.message : "ImageFlow could not complete the request.";
}
async function fingerprint(path) {
  try {
    const info = await stat11(path, { bigint: true });
    return [info.ino, info.size, info.mtimeNs, info.ctimeNs].join(":");
  } catch {
    return "";
  }
}
var ProjectWatcher = class {
  constructor(host, watchFolder = watchRecursively) {
    this.host = host;
    this.watchFolder = watchFolder;
  }
  host;
  watchFolder;
  watcher;
  reloadTimer;
  // Changes the folder watcher saw that no reload has read yet. They outlast a pause of the watcher, such as a sync's.
  observedChanges = /* @__PURE__ */ new Set();
  // The editor was told that the book is building after its files changed, and waits for that reload's book or error.
  reloadAnnounced = false;
  importedWrites = new ImportReceipts();
  get watching() {
    return !!this.watcher;
  }
  /** A revision was published: any book published ends the reload the editor was told of, which adopts this one. */
  published() {
    this.reloadAnnounced = false;
  }
  /** The app wrote `file` into the book at `folder`, as an import does, or removed it, as a rename removes the old
   *  name: its events are not an outside change. */
  async recordWrite(folder, file) {
    const path = relative8(folder, file);
    this.importedWrites.set(path, await fingerprint(file), this.observedChanges.has(path));
  }
  /**
   * The book changed from outside while nothing watched it, in a way only the caller could tell: the next `watch`
   * loads it again, as a change the watcher could not name.
   */
  changedUnseen() {
    this.host.inputs()?.invalidate();
    this.observedChanges.add("template");
  }
  /** What was seen belongs to a folder that is no longer the book, such as the original of a moved one. */
  forgetChanges() {
    this.observedChanges.clear();
  }
  /**
   * Stops the folder watcher. What it saw and no reload has read yet is kept, with the receipts of the app's own
   * imports among it, as is a reload the editor waits for: the next `watch`, after a pause such as a sync's,
   * reads them (#414). A book loaded during the pause takes them in (`loadedInPause`). Changes made during the pause
   * itself are not seen.
   */
  stop() {
    clearTimeout(this.reloadTimer);
    this.watcher?.close();
    this.watcher = void 0;
  }
  /** Stops and forgets everything, for a book that closes. */
  discard() {
    this.stop();
    this.observedChanges.clear();
    this.importedWrites.clear();
  }
  /**
   * The book as it is on disk now, loaded while the watcher is paused: every change it saw before the pause is in
   * it, so none is read again once it watches again.
   */
  async loadedInPause(folder) {
    const book = await this.host.load(folder);
    this.observedChanges.clear();
    return book;
  }
  watch(folder) {
    this.stop();
    const host = this.host;
    const inputs = host.inputs();
    let checkingChanges = false;
    let reloadFailed = false;
    const scheduleReload = (delay = 220) => {
      clearTimeout(this.reloadTimer);
      this.reloadTimer = setTimeout(reload, delay);
    };
    const reload = () => {
      if (!host.revision() && !host.closing()) {
        scheduleReload(250);
        return;
      }
      const current = host.revision();
      if (current?.book.folder !== folder || !this.observedChanges.size && !this.reloadAnnounced) return;
      if (host.busy() || checkingChanges) {
        scheduleReload(250);
        return;
      }
      const runningWatcher = this.watcher;
      const watching = () => !host.gone() && this.watcher === runningWatcher;
      const notify = (change) => {
        if (watching()) host.notify(change);
      };
      const files = [...this.observedChanges];
      this.observedChanges.clear();
      checkingChanges = true;
      void (async () => {
        const external = await Promise.all(files.map(async (file) => {
          if (file === "project.json" || file === "photos.json") {
            const source = await readProjectManifest(folder, file).catch(() => void 0);
            return !source || !current.book.manifests[file].equals(source);
          }
          const imported = this.importedWrites.get(file);
          return imported === void 0 || await fingerprint(join22(folder, file)) !== imported;
        }));
        if (!watching()) {
          for (const file of files) this.observedChanges.add(file);
          return;
        }
        if (host.busy() || host.revision() !== current) {
          for (const file of files) this.observedChanges.add(file);
          scheduleReload(250);
          return;
        }
        for (const [i, file] of files.entries()) {
          if (!external[i]) {
            const receipt = this.importedWrites.get(file);
            if (receipt !== void 0) {
              this.importedWrites.consume(file, receipt);
              if (this.observedChanges.has(file)) this.importedWrites.observe(file);
            }
          }
        }
        if (!external.some(Boolean) && !reloadFailed && !this.reloadAnnounced) return;
        const release = host.claim();
        try {
          const quiet = !reloadFailed && files.every((file, i) => !external[i] || quietReloadPath(file));
          notify({ building: true, ...quiet ? { quiet } : {} });
          this.reloadAnnounced = true;
          const next = await host.load(folder).then((book) => ({ book }), (error) => ({ error: errorMessage2(error) }));
          if (!watching()) {
            for (const [i, file] of files.entries()) if (external[i]) this.observedChanges.add(file);
            return;
          }
          if (host.revision() !== current || this.observedChanges.size) {
            for (const [i, file] of files.entries()) if (external[i]) this.observedChanges.add(file);
            scheduleReload(250);
            return;
          }
          for (const [i, file] of files.entries()) if (external[i]) this.importedWrites.delete(file);
          reloadFailed = "error" in next;
          if ("error" in next) this.reloadAnnounced = false;
          notify("error" in next ? { error: next.error } : { value: host.adopt(next.book) });
          if (!("error" in next) && files.some((file, i) => external[i] && (file === "template" || file.startsWith("template/")))) {
            host.templateChanged?.();
          }
        } finally {
          release();
        }
      })().catch((error) => {
        this.reloadAnnounced = false;
        notify({ error: errorMessage2(error) });
      }).finally(() => {
        checkingChanges = false;
      });
    };
    try {
      const installed = this.watchFolder(folder, (file) => {
        if (this.watcher !== installed || host.inputs() !== inputs) return;
        if (!file) {
          inputs?.invalidate();
          this.observedChanges.add("template");
          scheduleReload();
          return;
        }
        if (!isProjectInputPath(file)) return;
        inputs?.invalidate(file);
        this.importedWrites.observe(file);
        this.observedChanges.add(file);
        scheduleReload();
      });
      this.watcher = installed;
      if (this.observedChanges.size || this.reloadAnnounced) scheduleReload();
      installed.on("error", (error) => {
        if (this.watcher !== installed) return;
        inputs?.invalidate();
        host.notify({ error: "Book watcher stopped. " + error.message });
        this.stop();
      });
    } catch (error) {
      inputs?.invalidate();
      host.notify({ error: "Book watcher could not start. " + errorMessage2(error) });
    }
  }
};

// desktop/source-actions.ts
import { constants as constants9 } from "node:fs";
import { randomUUID as randomUUID12 } from "node:crypto";
import { copyFile as copyFile5, cp as cp3, lstat as lstat10, mkdir as mkdir12, opendir, readFile as readFile11, realpath as realpath16, rename as rename9, rm as rm16, stat as stat13, writeFile as writeFile9 } from "node:fs/promises";
import { basename as basename5, dirname as dirname11, extname as extname11, join as join23, posix } from "node:path";

// desktop/documents.ts
import { cp as cp2, mkdir as mkdir11, readFile as readFile10, realpath as realpath15, rename as rename8, rm as rm15, rmdir as rmdir3, stat as stat12, writeFile as writeFile8 } from "node:fs/promises";
import { z as z17 } from "zod";
async function documentIdentity(path) {
  const folder = await realpath15(path);
  const info = await stat12(folder, { bigint: true });
  if (!info.isDirectory()) throw new Error("Choose an ImageFlow document.");
  return { folder, identity: [info.dev, info.ino].join(":") };
}
var maximumCoverLength = 3e5;
var recentEntrySchema = z17.object({
  id: z17.string().uuid(),
  path: z17.string(),
  identity: z17.string(),
  title: z17.string(),
  openedAt: z17.string(),
  cover: z17.string().max(maximumCoverLength).optional(),
  // The book state revision the cover was made from: a push records only a cover of the book it sends (#283).
  coverRevision: z17.string().max(200).optional(),
  // The book's lineage (`project.json` `bookId`), which the library matches books on the remote by (#283).
  bookId: z17.string().uuid().optional(),
  // The book syncs on this Mac: it stays tracked beyond the cap, so the library never lists it as only on the remote.
  syncs: z17.literal(true).optional()
});

// src/source-removal.ts
function storedLayouts({ cover, spreads }) {
  return cover ? [...spreads, { ...cover, id: coverInstance }] : spreads;
}
function removeFromBook(files, sources) {
  const layouts = storedLayouts(files.project);
  clearFileAssignments(files.project, sources.filter(({ kind }) => kind === "file").map(({ id: id2 }) => id2));
  const gone3 = { photo: /* @__PURE__ */ new Set(), markdown: /* @__PURE__ */ new Set(), file: /* @__PURE__ */ new Set() };
  for (const { kind, id: id2 } of sources) {
    gone3[kind].add(id2);
    if (kind === "photo") delete files.photoIndex[id2];
    else delete files.project[kind === "markdown" ? "texts" : "files"][id2];
  }
  if (!gone3.photo.size && !gone3.markdown.size) return;
  for (const layout2 of layouts) {
    for (const { state } of storedStates(layout2)) for (const [key, box3] of Object.entries(state.boxes)) {
      if (box3.photo && gone3.photo.has(box3.photo)) removeSetItem(state, key);
    }
    for (const { state } of storedBoxes(layout2)) {
      if (state.photo && gone3.photo.has(state.photo)) {
        delete state.photo;
        delete state.crops;
        delete state.focus;
        delete state.rotation;
        delete state.mirror;
      }
      if (state.text && gone3.markdown.has(state.text)) delete state.text;
    }
    if (layout2.displaced) {
      layout2.displaced = layout2.displaced.filter(({ state }) => state.photo || state.text);
      if (!layout2.displaced.length) delete layout2.displaced;
    }
  }
}

// desktop/source-actions.ts
var filesOf2 = (book) => structuredClone({ project: book.project, photoIndex: book.photoIndex });
function reference(files, source, path, linked) {
  if (source.kind === "photo") {
    files.photoIndex[source.id] = relocatedEntry(files.photoIndex[source.id], { provider: linked ? "linked" : "package", path });
  } else {
    const registry2 = files.project[source.kind === "markdown" ? "texts" : "files"];
    registry2[source.id] = relocatedReference(registry2[source.id], path, linked);
  }
}
async function managedCopy(folder, source, snapshot, copied) {
  const directory2 = join23(folder, sourceFolder(source.kind));
  await mkdir12(directory2, { recursive: true });
  if (await realpath16(directory2) !== directory2) throw new Error("Asset folder must be inside the book.");
  const name3 = storedFileName(basename5(source.path));
  const relativeFolder = sourceFolder(source.kind) + "/" + source.id + "-" + randomUUID12().slice(0, 8);
  await mkdir12(join23(folder, relativeFolder));
  const path = relativeFolder + "/" + name3.replace(storedPrefix, "");
  if (typeof snapshot === "string") await copyFile5(snapshot, join23(folder, path), constants9.COPYFILE_EXCL);
  else await writeFile9(join23(folder, path), snapshot, { flag: "wx" });
  copied.push(join23(folder, path));
  return path;
}
async function copyContent(book, source, { status, stored }) {
  if (status.state === "available") return stored?.snapshot;
  if (source.kind === "photo" || !source.linked) return void 0;
  return (await mirrored(book.folder, await readMirror(book.folder), source.key))?.bytes;
}
var storedPrefix = /^(?:ph|tx|fl)-[a-f0-9-]{12}-/;
async function renameSource(book, key, requested, checkpoint = { origin: "app", label: "Rename asset" }) {
  const source = sourceEntries(book).find((entry) => entry.key === key);
  if (!source) throw new Error("This asset is no longer in the book.");
  if (source.kind === "photo") throw new Error("A photo is named by its title. Change the title in the Inspector.");
  if (source.linked) throw new Error("A linked file keeps the name of its original. Copy it into the book to rename it.");
  if (typeof requested !== "string") throw new Error("Enter a name.");
  const stored = posix.basename(source.path);
  const prefix = stored.match(storedPrefix)?.[0] ?? "";
  const current = stored.slice(prefix.length);
  const extension3 = extname11(current);
  let name3 = storedFileName(requested.trim()).replace(/^[.\s]+/, "");
  if (extension3 && extname11(name3).toLowerCase() !== extension3.toLowerCase()) name3 += extension3;
  if (!name3 || name3 === extension3) throw new Error("Enter a name.");
  if (name3.length > 200) throw new Error("Choose a shorter name.");
  if (name3 === current) return book;
  const relative10 = posix.join(posix.dirname(source.path), prefix + name3);
  const resolved = await originalPath(book.folder, source);
  const root3 = await realpath16(join23(book.folder, sourceFolder(source.kind)));
  const folder = await realpath16(join23(book.folder, posix.dirname(source.path)));
  if (folder !== dirname11(resolved) || folder !== root3 && !within2(root3, folder)) throw new Error("This asset is not stored in the book\u2019s own folder.");
  const from = join23(folder, posix.basename(source.path));
  if (!(await lstat10(from)).isFile() || await realpath16(from) !== resolved) throw new Error("This asset is a link; it cannot be renamed here.");
  const to = join23(folder, prefix + name3);
  if (!within2(root3, to)) throw new Error("Choose another name.");
  const [own6, existing] = await Promise.all([stat13(from), stat13(to).catch(() => void 0)]);
  if (existing && (existing.ino !== own6.ino || existing.dev !== own6.dev)) throw new Error("Another asset already has this name.");
  await rename9(from, to);
  const files = filesOf2(book);
  reference(files, source, relative10, false);
  try {
    return await updateProject(book, files, true, checkpoint);
  } catch (error) {
    if (!(error instanceof CommittedProjectSaveError)) await rename9(to, from).catch(() => {
    });
    throw error;
  }
}
async function relocateSource(book, key, selection, copy = false, accept) {
  const source = sourceEntries(book).find((source2) => source2.key === key);
  if (!source) throw new Error("This source is no longer registered.");
  const own6 = fileSourceOf(source) ?? (selection ? { key: source.key, kind: source.kind, id: source.id, path: "", linked: true } : void 0);
  if (!own6) throw new Error("This photo is not a file. Choose the file to use for it.");
  const file = selection ? { ...own6, path: await realpath16(selection), linked: true } : own6;
  const chosen = source.kind === "photo" ? { ...source, locator: { provider: file.linked ? "linked" : "package", path: file.path } } : { ...source, path: file.path, linked: file.linked };
  if (selection) await approveSource(book.folder, file, accept ?? await approvedExtensions(book.folder, key));
  const store = await SourceStore.forBook(book.folder, book.cache);
  const resolved = await store.resolve(book.folder, chosen);
  const content = copy && !selection ? await copyContent(book, chosen, resolved) : resolved.status.state === "available" ? resolved.stored?.snapshot : void 0;
  if (content === void 0) throw new Error(resolved.status.problem ?? "The selected source is unavailable.");
  const files = filesOf2(book);
  const copied = [];
  try {
    const linked = !copy && file.linked;
    const path = linked ? file.path : await managedCopy(book.folder, file, content, copied);
    reference(files, source, path, linked);
    const next = await updateProject(book, files, true, { origin: "app", label: "Locate source" });
    await store.settled();
    return next === book ? await loadProject(book.folder, book.cache, book.readOnly) : next;
  } catch (error) {
    if (!(error instanceof CommittedProjectSaveError)) await Promise.all(copied.map((path) => rm16(path, { force: true })));
    throw error;
  }
}
async function filesNamed(root3, names2, limit = Infinity) {
  const found = [];
  let seen = 0;
  for (const folders = [root3]; folders.length; ) {
    const folder = folders.pop();
    try {
      for await (const entry of await opendir(folder)) {
        if (++seen > limit) return void 0;
        if (entry.isDirectory()) folders.push(join23(folder, entry.name));
        else if (entry.isFile() && names2.has(entry.name)) found.push(join23(folder, entry.name));
      }
    } catch {
    }
  }
  return found;
}
async function relinkFolder(book, directory2, keys, { automatic = false } = {}) {
  const roots = [...new Set(await Promise.all((typeof directory2 === "string" ? [directory2] : directory2).map((path) => realpath16(path))))];
  if (!automatic) for (const root3 of roots) await rememberChosenFolder(book.folder, root3);
  const store = await SourceStore.forBook(book.folder, book.cache);
  const wanted = [];
  for (const source of sourceEntries(book).filter(({ key }) => !keys || keys.includes(key))) {
    const file = fileSourceOf(source);
    if (!file) continue;
    const state = await store.resolve(book.folder, source);
    if (state.status.state !== "available") wanted.push({ source, file, state });
  }
  if (!wanted.length) return { book, repaired: 0, ambiguous: [] };
  const names2 = new Set(wanted.map(({ file }) => basename5(file.path)));
  const found = await Promise.all(roots.map((root3) => filesNamed(root3, names2, automatic ? chosenFolderEntries : void 0)));
  if (automatic) {
    for (const [index, files] of found.entries()) if (!files) await forgetChosenFolder(book.folder, roots[index]);
  }
  const candidates = found.every((files) => files) ? found.flatMap((files) => files) : void 0;
  const inside = (path) => roots.some((root3) => within2(root3, path));
  const facts = readAssetFacts(book.folder);
  const mirror = readMirror(book.folder);
  let next = book;
  const ambiguous = [];
  let repaired = 0;
  for (const { source, file, state } of wanted) {
    if (!automatic && state.status.state === "unapproved" && file.linked && inside(file.path) && await lstat10(file.path).then((info) => info.isFile(), () => false) && await realpath16(file.path).then((actual) => actual === file.path, () => false)) {
      const own6 = source.kind === "file" && !await approvedExtensions(next.folder, source.key) ? [extname11(file.path).toLowerCase()] : void 0;
      next = await relocateSource(next, source.key, file.path, false, own6);
      repaired++;
      continue;
    }
    if (!candidates) continue;
    const digests = new Set([
      state.status.digest,
      state.stored?.digest,
      source.kind === "photo" ? (await facts)[source.id]?.digest : (await mirror).entries[source.key]?.digest
    ].filter((digest3) => !!digest3));
    if (!digests.size) continue;
    const matches = /* @__PURE__ */ new Set();
    for (const path of candidates) {
      if (basename5(path) !== basename5(file.path)) continue;
      const actual = await realpath16(path).catch(() => void 0);
      const bytes = !actual || matches.has(actual) || !inside(actual) ? void 0 : await stat13(actual).then((info) => info.size > 50 * 1024 * 1024 ? void 0 : readFile11(actual)).catch(() => void 0);
      if (actual && bytes && digests.has(digestBytes(bytes))) matches.add(actual);
    }
    const accept = source.kind === "file" && !await approvedExtensions(next.folder, source.key) ? [extname11(file.path).toLowerCase()] : void 0;
    if (matches.size === 1) {
      next = await relocateSource(next, source.key, [...matches][0], false, accept);
      repaired++;
    } else if (matches.size > 1) ambiguous.push(source.key);
  }
  return { book: next, repaired, ambiguous };
}
var chosenFolderEntries = 2e5;
async function removeSources(book, keys) {
  const sources = sourceEntries(book).filter(({ key }) => keys.includes(key));
  if (sources.length !== new Set(keys).size) throw new Error("An asset changed. Select it again.");
  const files = filesOf2(book);
  removeFromBook(files, sources);
  return updateProject(book, files, true, { origin: "app", label: "Remove assets" });
}
async function createMarkdownSource(book, title) {
  if (book.readOnly) throw new Error("Create an editable book before adding text.");
  const name3 = title.trim().replace(/\.md$/i, "");
  if (!name3 || name3.length > 100 || /[\/\\\x00-\x1f]/.test(name3) || name3 === "." || name3 === "..") throw new Error("Choose a text name of 1\u2013100 characters without slashes.");
  const directory2 = join23(book.folder, "texts");
  await mkdir12(directory2, { recursive: true });
  if (await realpath16(directory2) !== directory2) throw new Error("Texts must be a real folder inside the book.");
  const id2 = "tx-" + randomUUID12().slice(0, 12);
  const path = "texts/" + id2 + "-" + name3 + ".md";
  const files = filesOf2(book);
  files.project.texts[id2] = path;
  await writeFile9(join23(book.folder, path), "", { flag: "wx" });
  try {
    return { id: id2, book: await updateProject(book, files, true, { origin: "app", label: "New text" }) };
  } catch (error) {
    if (!(error instanceof CommittedProjectSaveError)) await rm16(join23(book.folder, path), { force: true });
    throw error;
  }
}

// desktop/photos-drop.ts
import { resolve as resolve5 } from "node:path";
var same3 = (a, b) => resolve5(a).normalize("NFC") === resolve5(b).normalize("NFC");
function matchDragged(paths, dragged) {
  return paths.map((path) => dragged.find(({ file }) => !!file && same3(file, path)));
}
var PhotosDropError = class extends Error {
  constructor(message2) {
    super(message2);
    this.name = "PhotosDropError";
  }
};
var exportHint = " To use them anyway, export them from Photos (File \u2192 Export) and import the files.";
async function photosDrop(paths, library, allow) {
  const fromPhotos = paths.filter((path) => photosLibraryOf(path));
  const rest = paths.filter((path) => !photosLibraryOf(path));
  if (!fromPhotos.length) return { locators: [], rest };
  const noun = fromPhotos.length === 1 ? "This photo comes" : "These photos come";
  const status = library?.status();
  if (!library || status === "unsupported-build") throw new PhotosDropError(noun + " from the Photos library, which this build of ImageFlow cannot read." + exportHint);
  if (status === "unsupported-system") throw new PhotosDropError(noun + " from the Photos library. Linking photos from Photos needs macOS 15.2 or later." + exportHint);
  const matched = matchDragged(fromPhotos, library.dragged().items);
  if (matched.some((item) => !item)) {
    throw new PhotosDropError(noun + " from inside the Photos library, as small copies Photos keeps for itself. Drag " + (fromPhotos.length === 1 ? "it" : "them") + " from the Photos app instead.");
  }
  await requireAccess(library, allow, fromPhotos.length === 1 ? "this photo" : "these photos");
  const locators = await photosLocators(library, matched.map((item) => item.localIdentifier));
  if (locators.length < new Set(matched.map((item) => item.localIdentifier)).size) {
    const elsewhere = matched.some((item) => item.mediaType === 1) && !locators.length;
    if (elsewhere) throw new PhotosDropError(noun + " from a Photos library other than the System Photo Library, which ImageFlow cannot read. Open the System Photo Library in Photos, or export the photos (File \u2192 Export) and import the files.");
    if (!locators.length) throw new PhotosDropError((fromPhotos.length === 1 ? "This item" : "These items") + " from Photos cannot be linked: only still photos can.");
  }
  return { locators, rest };
}
async function requireAccess(library, allow, what) {
  const status = library.status();
  const access5 = status === "notDetermined" ? await library.requestAccess() : status;
  if (access5 !== "authorized" && await allow(access5) !== "granted") {
    throw new PhotosDropError("ImageFlow may not read the Photos library, so it cannot link " + what + ". Allow it in System Settings \u2192 Privacy & Security \u2192 Photos.");
  }
}
async function photosLocators(library, localIds) {
  const locals = [...new Set(localIds)];
  const [clouds, facts] = await Promise.all([library.cloudIdentifiers(locals), library.facts(locals)]);
  return locals.flatMap((local, index) => {
    const cloud = clouds[index];
    if (!facts[index] || !cloud || !isPhotosIdentifier(cloud)) return [];
    const name3 = facts[index].filename;
    return [{ provider: "photos", cloud, ...isPhotosIdentifier(local) ? { local } : {}, ...name3 ? { name: name3 } : {} }];
  });
}

// desktop/lightroom/launch.ts
import { execFile as execFile2 } from "node:child_process";
var run2 = (file, args) => new Promise((resolve10, reject) => {
  execFile2(file, [...args], { timeout: 3e4 }, (error) => {
    if (error) reject(error);
    else resolve10();
  });
});
var lightroomApplication = "Adobe Lightroom Classic";
async function launchLightroom(runner = run2) {
  try {
    await runner("/usr/bin/open", ["-a", lightroomApplication]);
  } catch {
    throw new Error("Lightroom Classic was not found on this Mac. Open it yourself, with the ImageFlow plugin installed.");
  }
}

// desktop/lightroom/show.ts
import { gte, valid as valid2 } from "semver";

// desktop/lightroom/protocol.ts
import { lt, valid } from "semver";
import { z as z18 } from "zod";
var identifier2 = z18.string().refine(isLightroomIdentifier, "Not a Lightroom identifier.");
var token = z18.string().min(1).max(300);
var text2 = z18.string().max(1e4).optional();
var dimension = z18.number().int().positive().max(1e6);
var photoRowSchema = z18.object({
  uuid: identifier2,
  /** `uuid : lastEditTime : editCount : croppedWidth x croppedHeight`, made by the plugin; opaque here. */
  revision: token,
  /** The hash of `getDevelopSettings()`, present when it was read (the revision moved, or none was known). */
  developHash: token.optional(),
  /** `croppedDimensions`: the size after Lightroom's crop. */
  width: dimension,
  height: dimension,
  orientation: z18.string().max(4).optional(),
  /** `dateTimeOriginalISO8601`. */
  captured: z18.string().max(40).optional(),
  gps: z18.object({ latitude: z18.number().min(-90).max(90), longitude: z18.number().min(-180).max(180) }).optional(),
  cameraMake: z18.string().max(200).optional(),
  cameraModel: z18.string().max(200).optional(),
  title: text2,
  caption: text2,
  copyright: text2,
  creator: text2,
  altText: text2,
  fileName: z18.string().max(255).optional(),
  // The marks (plugin 1.3.0) only decorate a photo and reach no render, so one ImageFlow cannot read is dropped by
  // itself instead of failing the job for every photo in it.
  rating: z18.number().int().min(1).max(5).optional().catch(void 0),
  pickStatus: z18.union([z18.literal(1), z18.literal(-1)]).optional().catch(void 0),
  colorNameForLabel: z18.string().min(1).max(40).optional().catch(void 0),
  label: z18.string().min(1).max(200).optional().catch(void 0)
});
var metadataResultSchema = z18.object({ photos: z18.array(photoRowSchema).max(1e4), missing: z18.array(z18.string()).max(1e4).optional() });
var renderState = z18.object({ revision: token, developHash: token.optional() });
var renderResultSchema = z18.object({
  renders: z18.array(z18.object({ uuid: identifier2, file: z18.string().min(1).max(4096), before: renderState, after: renderState })).max(100),
  missing: z18.array(z18.string()).max(100).optional(),
  failed: z18.array(z18.object({ uuid: z18.string(), error: z18.string().max(1e3) })).max(100).optional()
});
var thumbnailsResultSchema = z18.object({
  thumbnails: z18.array(z18.object({ uuid: identifier2, file: z18.string().min(1).max(4096), before: renderState, after: renderState })).max(1e3),
  missing: z18.array(z18.string()).max(1e3).optional(),
  refused: z18.array(z18.object({ uuid: z18.string(), error: z18.string().max(1e3) })).max(1e3).optional()
});
var thumbnailsSince = "1.1.0";
var sizedThumbnailsSince = "1.3.1";
var selectionResultSchema = z18.object({
  catalog: identifier2,
  photos: z18.array(z18.object({ uuid: identifier2, name: z18.string().max(255).optional() })).max(5e3)
});
var showResultSchema = z18.object({ shown: z18.number().int().min(0).max(1e3), missing: z18.array(z18.string()).max(1e3).optional() });
var showSince = "1.2.0";
function parseResult(schema, value, job) {
  const parsed = schema.safeParse(value);
  if (!parsed.success) throw new Error("The Lightroom plugin answered the " + job + " job with something ImageFlow cannot read.");
  return parsed.data;
}

// desktop/lightroom/show.ts
var photosOf = (count) => count === 1 ? "the photo" : count + " photos";
var hiddenBy = "A filter or a collapsed stack in Lightroom may hide ";
async function showInLightroom(bridge, locators, front = launchLightroom) {
  if (!locators.length) throw new Error("Choose photos from Lightroom Classic.");
  const { connection } = bridge;
  if (!connection) throw new Error("Lightroom Classic is not running, or its ImageFlow plugin is not connected.");
  const uuids = locators.filter(({ catalog }) => catalog === connection.catalog.id).map(({ uuid: uuid2 }) => uuid2);
  if (!uuids.length) throw new Error("Another Lightroom catalog is open" + (connection.catalog.name ? " (" + connection.catalog.name + ")" : "") + ".");
  const version = valid2(connection.plugin.version);
  if (!version || !gte(version, showSince)) {
    throw new Error("The ImageFlow plugin in Lightroom Classic is too old to show photos (" + connection.plugin.version + "). Choose Update Plugin in Settings \u2192 Sources, then quit and reopen Lightroom Classic.");
  }
  const { shown: shown2, missing = [] } = parseResult(showResultSchema, await bridge.request("show", { uuids }, { timeout: 3e4 }), "show");
  const known = uuids.length - missing.length;
  if (known <= 0) throw new Error(uuids.length === 1 ? "The photo is no longer in the Lightroom catalog." : "The photos are no longer in the Lightroom catalog.");
  if (!shown2) throw new Error("Lightroom Classic could not select " + photosOf(known) + ". " + hiddenBy + (known === 1 ? "it." : "them."));
  await front();
  if (shown2 === locators.length) return void 0;
  const elsewhere = locators.length - uuids.length, hidden = known - shown2;
  return "Showing " + shown2 + " of " + locators.length + " photos in Lightroom Classic." + (hidden > 0 ? " " + hiddenBy + (hidden === 1 ? "the other one." : "the others.") : "") + (missing.length ? " " + missing.length + (missing.length === 1 ? " is" : " are") + " no longer in the catalog." : "") + (elsewhere ? " " + elsewhere + (elsewhere === 1 ? " is" : " are") + " in another catalog." : "");
}

// desktop/preview-picture-cache.ts
import { createHash as createHash13 } from "node:crypto";
import { totalmem } from "node:os";
var MiB = 1024 * 1024;
function previewPictureBudget(memory2 = totalmem()) {
  return Math.min(4096 * MiB, Math.max(1024 * MiB, Math.floor(memory2 / 8)));
}
var PreviewPictureCache = class {
  constructor(limit = previewPictureBudget(), maxPicture = 64 * MiB, maxEntries = 16384) {
    this.limit = limit;
    this.maxPicture = maxPicture;
    this.maxEntries = maxEntries;
  }
  limit;
  maxPicture;
  maxEntries;
  // In least recently used order: the first key is the next to go.
  entries = /* @__PURE__ */ new Map();
  pictures = /* @__PURE__ */ new Map();
  bytes = 0;
  /** The memory the stored pictures take now, each counted once. */
  get size() {
    return this.bytes;
  }
  /** The cache as one book window uses it; `clear` releases only what that window stored. */
  view(owner2) {
    return {
      respond: (request, scope, digest3) => this.respond(request, scope, digest3, owner2),
      clear: () => this.release(owner2)
    };
  }
  clear() {
    this.entries.clear();
    this.pictures.clear();
    this.bytes = 0;
  }
  release(owner2) {
    for (const [key, entry] of this.entries) {
      entry.owners.delete(owner2);
      if (!entry.owners.size) this.remove(key);
    }
  }
  remove(key) {
    const entry = this.entries.get(key);
    if (!entry) return;
    this.entries.delete(key);
    if (--entry.stored.keys > 0) return;
    this.pictures.delete(entry.hash);
    this.bytes -= entry.stored.bytes.byteLength;
  }
  async respond(request, scope, digest3, owner2 = "") {
    const key = JSON.stringify([scope, digest3]);
    const headers = { "Cache-Control": "no-store" };
    if (request.method === "GET") {
      const found = this.entries.get(key);
      if (!found) return new Response(null, { status: 404, headers });
      this.entries.delete(key);
      this.entries.set(key, found);
      found.owners.add(owner2);
      return new Response(new Uint8Array(found.stored.bytes), { headers: { ...headers, "Content-Type": found.stored.type } });
    }
    if (request.method !== "PUT") return new Response(null, { status: 405 });
    const type = request.headers.get("Content-Type") ?? "";
    if (!/^image\/[a-z0-9.+-]+$/i.test(type)) return new Response(null, { status: 415 });
    const reader2 = request.body?.getReader();
    if (!reader2) return new Response(null, { status: 400 });
    const chunks = [];
    let size = 0;
    const maximum = Math.min(this.maxPicture, this.limit);
    while (true) {
      const { done, value } = await reader2.read();
      if (done) break;
      size += value.byteLength;
      if (size > maximum) {
        await reader2.cancel();
        return new Response(null, { status: 413 });
      }
      chunks.push(value);
    }
    if (!size) return new Response(null, { status: 400 });
    const hashing = createHash13("sha256").update(type + "\0");
    for (const chunk of chunks) hashing.update(chunk);
    const hash = hashing.digest("hex");
    const owners = /* @__PURE__ */ new Set([...this.entries.get(key)?.owners ?? [], owner2]);
    this.remove(key);
    let stored = this.pictures.get(hash);
    if (!stored) {
      while (this.entries.size && (this.bytes + size > this.limit || this.entries.size >= this.maxEntries)) {
        this.remove(this.entries.keys().next().value);
      }
      const bytes = new Uint8Array(size);
      let offset = 0;
      for (const chunk of chunks) {
        bytes.set(chunk, offset);
        offset += chunk.byteLength;
      }
      stored = { bytes, type, keys: 1 };
      this.pictures.set(hash, stored);
      this.bytes += size;
    } else {
      stored.keys++;
      while (this.entries.size >= this.maxEntries) this.remove(this.entries.keys().next().value);
    }
    this.entries.set(key, { stored, hash, owners });
    return new Response(null, { status: 204 });
  }
};
var previewPictures = new PreviewPictureCache();
function previewPictureScope(network = []) {
  return JSON.stringify(["pictures-2", network]);
}
function ensurePreviewPictureScope(session) {
  return session.pictureScope ??= previewPictureScope(session.network?.() ?? []);
}
async function respondPreviewPicture(session, request, kind, hash) {
  if (!session?.pictures || !session.book.templateHash) return new Response(null, { status: 404 });
  const origins = session.network?.() ?? [];
  const scope = previewPictureScope(origins);
  if (session.pictureScope !== scope) return new Response(null, { status: 404 });
  return session.pictures.respond(request, kind === "place" ? JSON.stringify(["place", origins]) : scope, hash);
}

// desktop/check.ts
import { mkdtemp as mkdtemp7, rm as rm17 } from "node:fs/promises";
import { join as join24 } from "node:path";

// src/authoring-check.ts
import { z as z21 } from "zod";

// src/preview.ts
import { z as z19 } from "zod";
var maxPreviewEdge = 1600;
var owner = identifier.refine((id2) => id2.length <= 256);
var paddingMm = z19.number().min(0).max(20).default(2).describe("Margin around the box or element, in millimetres.");
var makePreviewRequestSchema = (spread) => {
  const spreadId = spread.describe("Spread ID or its unique start (6+ characters), or a $ref of a spread inserted by the draft.");
  return z19.strictObject({
    target: z19.union([
      z19.strictObject({ spread: spreadId, side: z19.enum(["left", "right", "page"]).optional().describe("One page of a facing spread (left, right), or page in a format without facing pages. Omit for the whole spread.") }).describe("A spread or one of its pages."),
      z19.strictObject({ page: z19.int().positive().describe("Page number as printed in the book.") }).describe("The spread that holds this page. Requires expectedRevision."),
      z19.strictObject({
        cover: z19.literal(true),
        box: owner.optional().describe("Cover box ID."),
        element: owner.optional().describe("Cover element ID."),
        paddingMm: paddingMm.optional()
      }).refine(({ box: box3, element: element2 }) => !(box3 && element2), "Choose either a cover box or a cover element.").describe("The exterior cover. Name a box or element for a close-up."),
      z19.strictObject({ spread: spreadId, page: z19.enum(["left", "right"]).optional().describe("Facing page of a split sheet."), box: owner.describe("Box ID."), paddingMm }).describe("A close-up of one box."),
      z19.strictObject({ spread: spreadId, page: z19.enum(["left", "right"]).optional().describe("Facing page of a split sheet."), element: owner.describe("Element ID."), paddingMm }).describe("A close-up of one element."),
      z19.strictObject({
        spread: spreadId,
        page: z19.enum(["left", "right"]).optional().describe("Facing page of a split sheet."),
        picker: z19.literal(true),
        family: owner.optional().describe("Layout family; by default the shown layout's."),
        current: owner.optional().describe("Variant to show as chosen; by default the saved layout."),
        choose: z19.string().min(1).max(200).optional().describe("Click the picker control with this label and report the variant chosen.")
      }).describe("A layout family's picker, as the settings show it. Nothing is saved."),
      z19.strictObject({
        spreads: z19.array(spreadId).min(1).max(12).describe("Up to 12 spreads, in order."),
        columns: z19.int().min(1).max(4).default(3).describe("Spreads per row.")
      }).describe("A labelled contact sheet of several spreads.")
    ]).describe("Spread, page, cover, close-up, picker or contact sheet."),
    bounds: z19.enum(["trim", "bleed"]).default("trim").describe("Crop to the trimmed page, or include the bleed."),
    maxEdge: z19.int().min(1).max(maxPreviewEdge).default(1e3).describe("Longest image edge in pixels. Contact sheets need at least 128."),
    format: z19.enum(["png", "jpeg"]).default("png").describe("Image encoding. JPEG is smaller for photo-heavy spreads."),
    guides: z19.boolean().default(false).describe("Draw trim (magenta) and safe-area (cyan, dashed) guides over the artwork."),
    labels: z19.boolean().default(false).describe("Outline every box and element and label it with its ID.")
  }).refine(
    (request) => !("spreads" in request.target) || request.maxEdge >= 128,
    "Contact sheets require maxEdge of at least 128 pixels."
  );
};
var previewRequestSchema = makePreviewRequestSchema(identifier.refine((id2) => id2.length <= 256));
var PreviewError = class extends Error {
  constructor(code2, message2, options2) {
    super(message2, options2);
    this.code = code2;
    this.name = "PreviewError";
    if (options2?.template) this.template = options2.template;
    const { layoutFailures, declarationIssues, stack } = options2?.failure ?? {};
    if (layoutFailures?.length || declarationIssues?.length || stack) {
      this.failure = { ...layoutFailures?.length ? { layoutFailures } : {}, ...declarationIssues?.length ? { declarationIssues } : {}, ...stack ? { stack } : {} };
    }
  }
  code;
  // Declarations of a template that loaded before the book failed to render, when available.
  template;
  // Where the render failed: spreads, declarations or a stack, as the renderer reported them.
  failure;
};
function spreadByPrefix(ids, id2) {
  if (ids.includes(id2)) return id2;
  const matches = id2.length >= 6 ? ids.filter((candidate) => candidate.startsWith(id2)) : [];
  if (matches.length === 1) return matches[0];
  throw new PreviewError("spread-not-found", matches.length ? "Several spreads start with " + id2 + ": " + matches.slice(0, 5).join(", ") + "." : "Spread " + id2 + " does not exist in this book. List spreads with inspect_book view spreads.");
}

// src/inspection.ts
import { z as z20 } from "zod";
var id = identifier.refine((value) => value.length <= 256);
var makeInspectionSchema = (spread) => z20.strictObject({
  spread: spread.optional().describe("Spread to measure: ID or its unique start (6+ characters), or a $ref of a spread inserted by the draft."),
  cover: z20.literal(true).optional().describe("Measure the cover. Omit spread and page."),
  page: z20.enum(["left", "right"]).optional().describe("Restrict measurements to one facing page of a split sheet."),
  box: id.optional().describe("Measure just this box."),
  element: id.optional().describe("Measure just this element."),
  offset: z20.int().min(0).default(0).describe("Index of the first item to return, for paging."),
  limit: z20.int().min(1).max(100).default(30).describe("Number of items to return. Continue from nextOffset.")
}).refine(({ box: box3, element: element2 }) => !(box3 && element2), "Choose either a box or an element.").refine(
  ({ cover, spread: spread2, page: page2 }) => cover ? spread2 === void 0 && page2 === void 0 : spread2 !== void 0,
  "Choose a spread or the cover."
);
var inspectionSchema = makeInspectionSchema(id);

// src/authoring-check.ts
var authoringCheckSchema = z21.strictObject({
  expectedRevision: z21.string().regex(/^[a-f0-9]{64}$/, "Expected a SHA-256 input revision.").optional(),
  cover: z21.literal(true).optional(),
  preview: previewRequestSchema.optional(),
  inspect: inspectionSchema.optional(),
  typescript: z21.boolean().optional()
});

// desktop/source-location.ts
import { SourceMap } from "node:module";
import { posix as posix2 } from "node:path";
function templateLocation(stack, book) {
  const map = book?.assets.files.get("template.js.map");
  if (!stack || !map) return void 0;
  let sourceMap;
  try {
    sourceMap = new SourceMap(JSON.parse(Buffer.from(map).toString("utf8")));
  } catch {
    return void 0;
  }
  for (const frame of stack.matchAll(/\/template\/template\.js:(\d+):(\d+)/g)) {
    const entry = sourceMap.findEntry(Number(frame[1]) - 1, Number(frame[2]) - 1);
    if (!entry.originalSource || entry.originalLine === void 0 || entry.originalColumn === void 0) continue;
    const source = entry.originalSource.replace(/^file:\/\//, "");
    if (source.includes(":") || posix2.isAbsolute(source)) continue;
    const path = posix2.normalize(posix2.join("template", source));
    if (!path.startsWith("template/")) continue;
    return { path, line: entry.originalLine + 1, column: entry.originalColumn + 1 };
  }
  return void 0;
}

// desktop/check.ts
var loadAttempts = 3;
function diagnostic(issue, severity) {
  const { message: message2, code: code2, spread, cover, where: where2, box: box3, element: element2, page: page2, source, parameter: parameter2, details, suggestion } = issue;
  const location = Object.fromEntries(Object.entries({ spread, cover, box: box3, element: element2, page: page2, source, parameter: parameter2, where: where2 }).filter(([, value]) => value !== void 0 && value !== ""));
  return {
    code: code2 ?? (severity === "error" ? "layout-error" : "layout-warning"),
    stage: "render",
    severity,
    message: message2,
    ...Object.keys(location).length ? { location } : {},
    ...details && Object.keys(details).length ? { details } : {},
    ...suggestion ? { suggestion } : {}
  };
}
function emptyBoxes(diagnostics) {
  const empty = diagnostics.filter(({ code: code2 }) => code2 === "photo-box-empty");
  if (empty.length < 2) return diagnostics;
  const occurrences = empty.map(({ location }) => Object.fromEntries(Object.entries(location ?? {}).filter(([key]) => ["spread", "page", "box", "where"].includes(key))));
  const merged = {
    code: "photo-box-empty",
    stage: "render",
    severity: "warning",
    message: empty.length + " photo boxes are empty, so they print nothing.",
    occurrences,
    suggestion: "Place photos in them, or choose layouts without those boxes."
  };
  const first = diagnostics.indexOf(empty[0]);
  return diagnostics.flatMap((item, index) => index === first ? [merged] : item.code === "photo-box-empty" ? [] : [item]);
}
function loadingPreviews(book) {
  const photos = [...placedPhotos(book)].filter((id2) => book.sources?.["photo:" + id2]?.pending);
  if (!photos.length) return [];
  return [{
    code: "photo-preview-loading",
    stage: "render",
    severity: "warning",
    message: photos.length === 1 ? "The preview of a placed photo is still loading. It is drawn as an empty frame of its size." : "The previews of " + photos.length + " placed photos are still loading. They are drawn as empty frames of their size.",
    details: { photos: photos.length },
    suggestion: "The layout is checked, the resolution of these photos is not. Check again once ImageFlow has loaded them."
  }];
}
async function checkProject(source, fallbackCache, request, render2, signal, index, renditions, draft, typecheck) {
  const result2 = {
    state: "error",
    revision: null,
    diagnostics: [],
    checks: { bundle: "not-run", declarations: "not-run", layout: "not-run", typescript: "not-run", fixtures: "not-run", print: "not-run" }
  };
  const parsed = authoringCheckSchema.safeParse(request);
  if (!parsed.success) {
    result2.diagnostics.push({
      code: "invalid-check-request",
      stage: "project",
      severity: "error",
      message: parsed.error.issues.map((issue) => issue.path.join(".") + ": " + issue.message).join("\n")
    });
    return result2;
  }
  let phase = "project";
  let privateCache;
  let retainedCache = false;
  let inputs;
  let types2;
  let draftError;
  let loaded3;
  const capture2 = () => index ? index.capture({ signal }) : captureProjectInputs(source.folder, { signal });
  const inputsMatch = async () => {
    const current = await capture2();
    return inputs && current.revision === inputs.revision && current.observation === inputs.observation;
  };
  const filesMatch = async () => (await capture2()).files === inputs?.files;
  const stillDrawn = async () => {
    const current = await capture2();
    if (!inputs || current.files !== inputs.files) return false;
    if (current.revision !== inputs.revision) result2.superseded = { revision: current.revision };
    return true;
  };
  try {
    signal.throwIfAborted();
    inputs = await capture2();
    result2.revision = inputs.revision;
    const expected = parsed.data.expectedRevision;
    const target = parsed.data.preview?.target;
    const exact = !!target && "page" in target && !("spread" in target);
    const expectedBook = (revision) => !expected || (exact ? expected === revision : sameBook(expected, revision));
    if (!expectedBook(result2.revision)) {
      result2.diagnostics.push({
        code: "revision-conflict",
        stage: "project",
        severity: "error",
        message: "The book inputs changed. Inspect the current revision before requesting an exact-revision check."
      });
      return result2;
    }
    if (parsed.data.typescript) {
      if (!typecheck) throw new Error("The installed template type checker is unavailable.");
      types2 = await typecheck(source.folder, signal);
      result2.checks.typescript = types2.diagnostics.length ? "failed" : "passed";
      const { diagnostics: _diagnostics, ...coverage } = types2;
      result2.typecheck = coverage;
      if (!await filesMatch()) throw new ProjectRevisionError("source-changed");
    }
    phase = "template";
    privateCache = await mkdtemp7(join24(fallbackCache, "check-"));
    let book;
    for (let attempt = 1; ; attempt++) {
      book = await loadProject(source.folder, privateCache, true, false, { previews: "none", signal });
      const current = await capture2();
      if (current.content === inputs.content) break;
      if (attempt === loadAttempts || !expectedBook(current.revision) || expected && exact || current.files !== inputs.files) {
        throw new ProjectRevisionError("source-changed");
      }
      inputs = current;
      result2.revision = current.revision;
    }
    loaded3 = book;
    const photoKeys = new Set([...book.photos.values()].map((photo) => photo.key));
    await renditions?.seed(privateCache, photoKeys);
    result2.checks.bundle = "passed";
    phase = "render";
    let rendered2 = book;
    let preview2 = parsed.data.preview;
    let inspect2 = parsed.data.inspect;
    let fixture = false;
    if (draft) {
      let planned;
      try {
        planned = draft(book);
      } catch (error) {
        draftError = error;
        throw error;
      }
      rendered2 = planned.book;
      preview2 = planned.preview;
      inspect2 = planned.inspect ? { offset: 0, limit: 30, ...planned.inspect } : void 0;
      if (planned.summary) result2.draft = planned.summary;
      fixture = !!planned.fixture;
    }
    const spreadIds = rendered2.project.spreads.map(({ id: id2 }) => id2);
    if (preview2 && "spread" in preview2.target) preview2 = { ...preview2, target: { ...preview2.target, spread: spreadByPrefix(spreadIds, preview2.target.spread) } };
    if (preview2 && "spreads" in preview2.target) preview2 = { ...preview2, target: { ...preview2.target, spreads: preview2.target.spreads.map((id2) => spreadByPrefix(spreadIds, id2)) } };
    if (inspect2?.spread) inspect2 = { ...inspect2, spread: spreadByPrefix(spreadIds, inspect2.spread) };
    const checked = await render2(rendered2, preview2, signal, inspect2, parsed.data.cover);
    if (!await stillDrawn()) {
      throw new ProjectRevisionError("source-changed");
    }
    signal.throwIfAborted();
    result2.state = "ready";
    result2.render = checked.status;
    result2.checks.declarations = "passed";
    result2.checks.layout = "completed";
    const found = takeAway(checked.status);
    result2.diagnostics = [
      ...types2?.diagnostics ?? [],
      // Originals that are elsewhere are one finding with its places, not one per photo and box (#308); `render` keeps each.
      ...found.errors.map((issue) => diagnostic(issue, "error")),
      ...emptyBoxes(found.warnings.map((issue) => diagnostic(issue, "warning"))),
      ...awayDiagnostics(found.notes),
      ...loadingPreviews(rendered2)
    ];
    if (checked.preview) {
      const { bytes, mimeType, status: _status, ...metadata } = checked.preview;
      result2.image = { ...metadata, mimeType, data: Buffer.from(bytes).toString("base64"), ...fixture ? { fixture: true } : draft ? { draft: true } : {} };
    }
    retainedCache = await renditions?.retain(privateCache, photoKeys) ?? false;
    return result2;
  } catch (error) {
    if (signal.aborted || draftError !== void 0 && error === draftError) throw error;
    if (error instanceof TemplateCompileError) {
      result2.checks.bundle = "failed";
      result2.diagnostics = error.diagnostics;
    } else {
      const previewFailure = error instanceof PreviewError && ["invalid-preview-request", "spread-not-found", "preview-target-not-found", "preview-capture-failed", "cover-unavailable"].includes(error.code);
      if (phase === "render" && !(error instanceof ProjectRevisionError)) {
        result2.checks.layout = previewFailure ? error.code === "preview-capture-failed" ? "completed" : "not-run" : "failed";
      }
      if (error instanceof PreviewError && error.template) {
        result2.template = error.template;
        result2.checks.declarations = "passed";
      }
      const failure2 = error instanceof PreviewError ? error.failure : void 0;
      if (failure2?.layoutFailures) {
        result2.diagnostics = failure2.layoutFailures.map(({ spread, page: page2, message: message2, stack }) => {
          const at = templateLocation(stack, loaded3);
          return {
            code: "layout-render-failed",
            stage: "render",
            severity: "error",
            message: message2,
            location: { spread, ...page2 ? { page: page2 } : {}, ...at },
            suggestion: "Fix the layout code" + (at ? " at " + at.path + ":" + at.line : "") + " so it renders one <Spread> for this content; guard empty, long or malformed inputs, or change the spread's parameters or layout."
          };
        });
      } else if (failure2?.declarationIssues) {
        result2.checks.declarations = "failed";
        result2.diagnostics = failure2.declarationIssues.map(({ path, message: message2 }) => ({
          code: path === "id" ? "template-id-mismatch" : "template-declaration-invalid",
          stage: "template",
          severity: "error",
          message: (path ? path + ": " : "") + message2,
          location: { path: "template/index.tsx", ...path ? { declaration: path } : {} },
          suggestion: path === "id" ? "Use the template ID that project.json names, or, for a fork with an ID of its own, name that template as basedOn: { id, version }." : "Change the declaration at " + (path || "the template root") + " in the default export of template/index.tsx so it satisfies the template API."
        }));
      } else {
        const at = templateLocation(failure2?.stack, loaded3);
        result2.diagnostics = [{
          code: error instanceof ProjectRevisionError || error instanceof PreviewError ? error.code : "authoring-check-failed",
          stage: error instanceof ProjectRevisionError ? "project" : previewFailure ? "preview" : phase === "template" ? "project" : phase,
          severity: "error",
          message: error instanceof Error ? error.message : String(error),
          ...error instanceof ProjectRevisionError && error.path ? { location: { path: error.path } } : at ? { location: at } : {}
        }];
      }
    }
    if (result2.revision) {
      try {
        if (loaded3 ? !await stillDrawn() : !await inputsMatch()) {
          delete result2.template;
          result2.diagnostics = [{
            code: "source-changed",
            stage: "project",
            severity: "error",
            message: "Book inputs changed during this check. Run it again for current diagnostics."
          }];
        }
      } catch (captureError) {
        if (signal.aborted) throw error;
        delete result2.template;
        result2.diagnostics = [{
          code: "source-changed",
          stage: "project",
          severity: "error",
          message: "Book inputs could not be verified after the check: " + (captureError instanceof Error ? captureError.message : String(captureError))
        }];
      }
    }
    if (result2.diagnostics.some(({ code: code2 }) => code2 === "source-changed")) {
      delete result2.typecheck;
      result2.checks.typescript = "not-run";
    } else if (types2) result2.diagnostics.unshift(...types2.diagnostics);
    return result2;
  } finally {
    if (privateCache && !retainedCache) await rm17(privateCache, { recursive: true, force: true }).catch(() => {
    });
  }
}

// desktop/export-pdf.ts
import { mkdtemp as mkdtemp8, rename as rename10, rm as rm18, writeFile as writeFile10 } from "node:fs/promises";
import { dirname as dirname12, join as join25 } from "node:path";
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFRawStream, rgb } from "pdf-lib";
var name2 = PDFName.of;
function preflightPage(page2, resources, fontNames, forbidTransparency) {
  const visited = /* @__PURE__ */ new Set();
  const errors = /* @__PURE__ */ new Set();
  function walk(object4) {
    if (!object4 || visited.has(object4)) return;
    visited.add(object4);
    if (object4 instanceof PDFArray) {
      for (let i = 0; i < object4.size(); i++) walk(object4.lookup(i));
      return;
    }
    const dict = object4 instanceof PDFRawStream ? object4.dict : object4;
    if (!(dict instanceof PDFDict)) return;
    const value = (key) => dict.get(name2(key));
    if (value("Type") === name2("Font")) {
      const font = (value("BaseFont")?.toString() ?? "/unnamed").slice(1).replace(/^[A-Z]{6}\+/, "");
      if (value("Subtype") === name2("Type3")) errors.add("Type 3 font " + font);
      else if (!fontNames.includes(font)) errors.add("font outside the template bundle: " + font);
      const descriptor = dict.lookup(name2("FontDescriptor"));
      if (value("Subtype") !== name2("Type0") && value("Subtype") !== name2("Type3") && (!(descriptor instanceof PDFDict) || !["FontFile", "FontFile2", "FontFile3"].some((key) => descriptor.has(name2(key))))) {
        errors.add("unembedded font " + font);
      }
    }
    if (forbidTransparency && (value("S") === name2("Transparency") || value("SMask") !== void 0 && value("SMask") !== name2("None") || value("BM") !== void 0 && value("BM") !== name2("Normal") && value("BM") !== name2("Compatible") || ["CA", "ca"].some((key) => {
      const alpha = value(key);
      return alpha instanceof PDFNumber && alpha.asNumber() < 1;
    }))) errors.add("transparency is forbidden by the format");
    for (const key of dict.keys()) walk(dict.lookup(key));
  }
  walk(resources);
  walk(page2.lookup(name2("Group")));
  return [...errors];
}
function printTarget(status, surface) {
  const format = parseDocument(formatSchema, status.template.format, "Print format");
  const resolved = resolveFormat(format);
  const cover = surface === "cover" ? resolveCover(parseDocument(
    printSpecificationSchema,
    { interior: format, cover: status.template.coverFormats?.[status.template.formatId] },
    "Cover print specification"
  ), status.pages) : void 0;
  if (cover && cover.status !== "ready") throw new Error("The cover dimensions cannot be resolved for export.");
  if (!cover && !status.units.length) throw new Error("The book has no spreads yet. Add a spread before exporting.");
  return {
    format,
    resolved,
    cover,
    outputWidth: cover ? cover.geometry.sheet.width : resolved.outputWidth,
    height: cover ? cover.geometry.sheet.height : resolved.height,
    output: cover?.geometry.output ?? format.output
  };
}
async function finishBookPdf(status, target, printed3, fontNames, progress) {
  const { cover, resolved, outputWidth, height, output } = target;
  progress("Checking PDF\u2026");
  const pdf = await PDFDocument.load(printed3, { updateMetadata: false });
  if (pdf.getPageCount() !== (cover ? 1 : status.units.length)) throw new Error("Chromium did not produce the expected number of PDF pages.");
  const widthPt = pdfPoints(outputWidth);
  const heightPt = pdfPoints(height);
  const issues2 = /* @__PURE__ */ new Set();
  for (const [index, page2] of pdf.getPages().entries()) {
    const where2 = cover ? "Cover" : status.units[index].where;
    const actual = page2.getMediaBox();
    if (Math.abs(actual.width - widthPt) > 0.5 || Math.abs(actual.height - heightPt) > 0.5) {
      throw new Error("Chromium produced an unexpected size on PDF page " + (index + 1) + ".");
    }
    const box3 = cover ? coverTrimBox(cover) : trimBox(resolved, status.units[index].side);
    page2.setMediaBox(0, 0, widthPt, heightPt);
    page2.setCropBox(0, 0, widthPt, heightPt);
    page2.setBleedBox(0, 0, widthPt, heightPt);
    page2.setTrimBox(pdfPoints(box3.x), pdfPoints(box3.y), pdfPoints(box3.width), pdfPoints(box3.height));
    for (const issue of preflightPage(page2.node, page2.node.Resources(), fontNames, output.transparency === "forbid")) {
      issues2.add(where2 + " \xB7 " + issue[0].toUpperCase() + issue.slice(1) + ".");
    }
    if (status.errors.some((issue) => isUnavailableSource(issue) && (cover ? issue.cover : !issue.spread || issue.spread === status.units[index].spread))) {
      page2.drawRectangle({ x: 0, y: 0, width: widthPt, height: 22, color: rgb(1, 0.91, 0.86), opacity: 0.96 });
      page2.drawText("ORIGINAL UNAVAILABLE - cached content or placeholder", { x: 8, y: 7, size: 8, color: rgb(0.65, 0.08, 0.05) });
    }
  }
  const errors = [...status.errors, ...[...issues2].map((message2) => ({ message: message2, code: "pdf-resource" }))];
  const bytes = await pdf.save();
  const limit = (cover ? cover.geometry.output : output).maxFileSize;
  if (limit && bytes.length > limit) {
    errors.push({ code: "pdf-file-size", message: "The PDF is " + Math.ceil(bytes.length / 1e6) + " MB; the format allows " + Math.floor(limit / 1e6) + " MB." });
  }
  return { bytes, warnings: status.warnings, errors };
}
async function savePdf(path, bytes, signal) {
  const staging = await mkdtemp8(join25(dirname12(path), ".imageflow-"));
  try {
    const file = join25(staging, "book.pdf");
    await writeFile10(file, bytes, { signal });
    signal.throwIfAborted();
    await rename10(file, path);
  } finally {
    await rm18(staging, { recursive: true, force: true });
  }
}

// mac/service/context.ts
import { randomUUID as randomUUID15 } from "node:crypto";
import { realpathSync } from "node:fs";
import { homedir as homedir2 } from "node:os";
import { basename as basename6, dirname as dirname14, join as join29, resolve as resolve6 } from "node:path";

// desktop/providers/lightroom.ts
import { lstat as lstat11, mkdtemp as mkdtemp9, realpath as realpath17 } from "node:fs/promises";
import { isAbsolute as isAbsolute8, join as join26 } from "node:path";
import { gte as gte2, valid as valid3 } from "semver";

// desktop/place-zones.ts
var zones = /* @__PURE__ */ new Map();
var failurePause = 5 * 6e4;
var failedAt = -Infinity;
var cell = (latitude, longitude) => Math.round(latitude * 10) / 10 + "," + Math.round(longitude * 10) / 10;
function addonZone() {
  const library = photosLibrary();
  return library && typeof library.zoneAt === "function" ? (latitude, longitude) => library.zoneAt(latitude, longitude) : void 0;
}
var twoDigits = (value) => String(value).padStart(2, "0");
var formatted = (minutes) => (minutes < 0 ? "-" : "+") + twoDigits(Math.floor(Math.abs(minutes) / 60)) + ":" + twoDigits(Math.abs(minutes) % 60);
function minutesAt(zone, instant) {
  const fixed = /^GMT([+-])(\d\d)(\d\d)$/.exec(zone);
  if (fixed) return (fixed[1] === "-" ? -1 : 1) * (Number(fixed[2]) * 60 + Number(fixed[3]));
  try {
    const name3 = new Intl.DateTimeFormat("en-US", { timeZone: zone, timeZoneName: "longOffset" }).formatToParts(instant).find(({ type }) => type === "timeZoneName")?.value;
    const match = name3 && /^GMT(?:([+-])(\d\d):(\d\d))?$/.exec(name3);
    if (!match) return void 0;
    return match[1] ? (match[1] === "-" ? -1 : 1) * (Number(match[2]) * 60 + Number(match[3])) : 0;
  } catch {
    return void 0;
  }
}
function offsetAtWallTime(zone, dateTime) {
  const wall = Date.parse(dateTime + "Z");
  if (!Number.isFinite(wall)) return void 0;
  const first = minutesAt(zone, wall);
  if (first === void 0) return void 0;
  const second = minutesAt(zone, wall - first * 6e4);
  return second === void 0 ? void 0 : formatted(second);
}
async function zoneOf(lookup, latitude, longitude, now) {
  const key = cell(latitude, longitude);
  if (zones.has(key)) return zones.get(key);
  if (now() - failedAt < failurePause) return void 0;
  const zone = await lookup(latitude, longitude).catch(() => void 0);
  if (zone !== void 0) zones.set(key, zone);
  else failedAt = now();
  return zone;
}
async function withPlaceOffset(facts, lookup = addonZone(), { signal, now = Date.now } = {}) {
  const { captured, location } = facts;
  if (!lookup || !captured || captured.offset || !location || signal?.aborted) return facts;
  const zone = await zoneOf(lookup, location.latitude, location.longitude, now);
  const offset = zone ? offsetAtWallTime(zone, captured.dateTime) : void 0;
  return offset ? { ...facts, captured: { ...captured, offset } } : facts;
}

// desktop/lightroom/bridge.ts
import { createHash as createHash14, randomBytes as randomBytes2, randomUUID as randomUUID13, timingSafeEqual as timingSafeEqual2 } from "node:crypto";
import { createServer } from "node:http";
import { mkdir as mkdir13, open as open7, readFile as readFile12, rename as rename11, rm as rm19, stat as stat14 } from "node:fs/promises";
import { dirname as dirname13 } from "node:path";
var LightroomOffline = class extends Error {
  constructor(message2 = "Lightroom Classic is not running, or the ImageFlow plugin is not connected.") {
    super(message2);
    this.name = "LightroomOffline";
  }
};
var json = (response, status, body) => {
  if (response.writableEnded || response.destroyed) return;
  const text3 = JSON.stringify(body);
  response.writeHead(status, { "content-type": "application/json; charset=utf-8", "content-length": Buffer.byteLength(text3), "cache-control": "no-store" });
  response.end(text3);
};
var sameToken = (sent, token2) => timingSafeEqual2(createHash14("sha256").update(sent).digest(), createHash14("sha256").update(token2).digest());
var isRecord2 = (value) => !!value && typeof value === "object" && !Array.isArray(value);
var shortText = (value, length = 200) => typeof value === "string" && value.length <= length && !/[\x00-\x1f]/.test(value) ? value : void 0;
async function writeBridgeFile(file, contents) {
  await mkdir13(dirname13(file), { recursive: true, mode: 448 });
  const temporary = file + "." + randomUUID13() + ".tmp";
  const handle = await open7(temporary, "wx", 384);
  try {
    await handle.chmod(384);
    await handle.writeFile(JSON.stringify(contents) + "\n");
    await handle.sync();
  } finally {
    await handle.close();
  }
  try {
    await rename11(temporary, file);
  } catch (error) {
    await rm19(temporary, { force: true });
    throw error;
  }
  if (((await stat14(file)).mode & 63) !== 0) throw new Error("The Lightroom bridge file is readable by others.");
}
var LightroomBridge = class {
  constructor(options2) {
    this.options = options2;
    this.hold = options2.hold ?? 25e3;
    this.grace = options2.grace ?? 1e4;
    this.closeGrace = options2.closeGrace ?? 3e3;
    this.maximumBody = options2.maximumBody ?? 4 * 1024 * 1024;
  }
  options;
  server;
  token = "";
  port = 0;
  session;
  current;
  poll;
  // Until when the plugin counts as connected without another request; Infinity while a poll is held.
  deadline = 0;
  checker;
  queue = [];
  taken = /* @__PURE__ */ new Map();
  tracked = /* @__PURE__ */ new Map();
  trackedSet = [];
  connectionListeners = /* @__PURE__ */ new Set();
  changeListeners = /* @__PURE__ */ new Set();
  sendListeners = /* @__PURE__ */ new Set();
  hold;
  grace;
  closeGrace;
  maximumBody;
  /** The address the plugin reaches, once started. */
  get address() {
    return this.server ? { host: "127.0.0.1", port: this.port } : void 0;
  }
  /** Whether a poll of the plugin's is held now, waiting for a job. */
  get holding() {
    return !!this.poll;
  }
  /** The connected plugin and the catalog it has open, or undefined while none is connected. */
  get connection() {
    return this.current;
  }
  /** Starts listening on an ephemeral loopback port and writes the bridge file with a new token. */
  async start() {
    if (this.server) return;
    this.token = randomBytes2(32).toString("base64url");
    const server = createServer((request, response) => void this.handle(request, response).catch(() => json(response, 500, { error: "The request failed." })));
    server.requestTimeout = this.hold + 3e4;
    server.headersTimeout = 1e4;
    server.maxHeadersCount = 50;
    await new Promise((resolve10, reject) => {
      server.once("error", reject);
      server.listen({ host: "127.0.0.1", port: 0, exclusive: true }, () => {
        server.off("error", reject);
        resolve10();
      });
    });
    this.server = server;
    this.port = server.address().port;
    try {
      await writeBridgeFile(this.options.file, { port: this.port, token: this.token, pid: process.pid, version: this.options.version });
    } catch (error) {
      await this.stop();
      throw error;
    }
    this.checker = setInterval(() => this.checkAlive(), 1e3);
    this.checker.unref();
  }
  /** Stops the server, ends the connection and removes the bridge file if it is still this run's. */
  async stop() {
    clearInterval(this.checker);
    this.checker = void 0;
    this.disconnect(new LightroomOffline("ImageFlow is closing."));
    const server = this.server;
    this.server = void 0;
    if (server) await new Promise((resolve10) => {
      server.close(() => resolve10());
      server.closeAllConnections();
    });
    const written = await readFile12(this.options.file, "utf8").then((text3) => JSON.parse(text3), () => void 0);
    if (written?.token === this.token) await rm19(this.options.file, { force: true });
    this.token = "";
  }
  onConnection(listener) {
    this.connectionListeners.add(listener);
    return () => {
      this.connectionListeners.delete(listener);
    };
  }
  onChanges(listener) {
    this.changeListeners.add(listener);
    return () => {
      this.changeListeners.delete(listener);
    };
  }
  onSend(listener) {
    this.sendListeners.add(listener);
    return () => {
      this.sendListeners.delete(listener);
    };
  }
  /** Resolves true once a plugin is connected, or false after `timeout` ms. */
  waitForConnection(timeout) {
    if (this.current) return Promise.resolve(true);
    return new Promise((resolve10) => {
      const timer2 = setTimeout(() => {
        stop();
        resolve10(false);
      }, timeout);
      timer2.unref();
      const stop = this.onConnection(() => {
        if (!this.current) return;
        clearTimeout(timer2);
        stop();
        resolve10(true);
      });
    });
  }
  /**
   * Asks the plugin to run a job and resolves with its result. Rejects with `LightroomOffline` when no plugin is connected
   * or it goes away before answering, and with an error after `timeout` ms or when `signal` aborts.
   */
  request(type, payload, { timeout = 6e4, signal } = {}) {
    if (!this.current) return Promise.reject(new LightroomOffline());
    if (signal?.aborted) return Promise.reject(new Error("Cancelled."));
    return new Promise((resolve10, reject) => {
      const job = { id: randomUUID13(), type, payload, resolve: resolve10, reject };
      const settle = () => {
        clearTimeout(job.timer);
        this.taken.delete(job.id);
        this.queue = this.queue.filter((queued) => queued !== job);
        signal?.removeEventListener("abort", aborted);
      };
      const aborted = () => {
        settle();
        reject(new Error("Cancelled."));
      };
      job.resolve = (value) => {
        settle();
        resolve10(value);
      };
      job.reject = (error) => {
        settle();
        reject(error);
      };
      job.timer = setTimeout(() => job.reject(new Error("Lightroom Classic did not answer in time.")), timeout);
      job.timer.unref();
      signal?.addEventListener("abort", aborted, { once: true });
      this.queue.push(job);
      this.deliver();
    });
  }
  /**
   * The photos an owner (one open book) wants the plugin to poll for changes; returns a function that stops. The plugin
   * polls the union of all owners' photos, and nothing while there are none (ADR 0011, §3.6).
   */
  track(owner2, uuids) {
    this.tracked.set(owner2, uuids.filter(isLightroomIdentifier));
    this.retrack();
    return () => {
      if (this.tracked.delete(owner2)) this.retrack();
    };
  }
  /** The photos the plugin is asked to poll. */
  get trackedPhotos() {
    return this.trackedSet;
  }
  retrack() {
    const next = [...new Set([...this.tracked.values()].flat())].sort();
    if (next.join() === this.trackedSet.join()) return;
    this.trackedSet = next;
    for (const job of this.queue.filter(({ type }) => type === "watch")) job.resolve(void 0);
    if (this.current) void this.request("watch", { uuids: next }, { timeout: 3e4 }).catch(() => {
    });
  }
  emitConnection() {
    for (const listener of [...this.connectionListeners]) listener();
  }
  disconnect(error) {
    const was = this.current;
    this.current = void 0;
    this.session = void 0;
    if (this.poll) {
      clearTimeout(this.poll.timer);
      json(this.poll.response, 200, { jobs: [] });
      this.poll = void 0;
    }
    for (const job of [...this.queue, ...this.taken.values()]) job.reject(error);
    if (was) this.emitConnection();
  }
  checkAlive() {
    if (this.current && Date.now() > this.deadline) this.disconnect(new LightroomOffline("Lightroom Classic stopped responding."));
  }
  // Hands queued jobs to the poll that is held, if any.
  deliver() {
    const poll = this.poll;
    if (!poll || !this.queue.length || poll.session !== this.session) return;
    this.poll = void 0;
    clearTimeout(poll.timer);
    const jobs = this.queue.splice(0);
    for (const job of jobs) {
      job.session = poll.session;
      this.taken.set(job.id, job);
    }
    this.deadline = Date.now() + this.grace;
    json(poll.response, 200, { jobs: jobs.map(({ id: id2, type, payload }) => ({ ...payload, id: id2, type })) });
  }
  async body(request) {
    const declared = Number(request.headers["content-length"] ?? 0);
    if (declared > this.maximumBody) throw Object.assign(new Error("Too large."), { status: 413 });
    const chunks = [];
    let size = 0;
    for await (const chunk of request) {
      size += chunk.length;
      if (size > this.maximumBody) throw Object.assign(new Error("Too large."), { status: 413 });
      chunks.push(chunk);
    }
    if (!size) return {};
    try {
      return JSON.parse(Buffer.concat(chunks).toString("utf8"));
    } catch {
      throw Object.assign(new Error("Invalid JSON."), { status: 400 });
    }
  }
  async handle(request, response) {
    if (request.headers.host !== "127.0.0.1:" + this.port) {
      request.resume();
      return json(response, 421, { error: "Wrong host." });
    }
    const authorization = request.headers.authorization;
    if (typeof authorization !== "string" || !authorization.startsWith("Bearer ") || !this.token || !sameToken(authorization.slice(7), this.token)) {
      request.resume();
      return json(response, 401, { error: "Unauthorized." });
    }
    const url = new URL(request.url ?? "/", "http://127.0.0.1");
    const route = request.method + " " + url.pathname;
    let body;
    try {
      body = request.method === "POST" ? await this.body(request) : (request.resume(), {});
    } catch (error) {
      return json(response, error.status ?? 400, { error: error.message });
    }
    if (!isRecord2(body)) return json(response, 400, { error: "Expected an object." });
    if (route === "POST /lightroom/hello") return this.hello(body, response);
    const session = request.method === "GET" ? url.searchParams.get("session") : body.session;
    if (!this.session || session !== this.session) return json(response, 409, { error: "Say hello first." });
    this.deadline = Math.max(this.deadline, Date.now() + this.grace);
    if (route === "GET /lightroom/jobs") return this.jobs(response);
    if (route === "POST /lightroom/results") return this.result(body, response);
    if (route === "POST /lightroom/changes") return this.changes(body, response);
    if (route === "POST /lightroom/send") return this.send(body, response);
    if (route === "POST /lightroom/bye") {
      this.disconnect(new LightroomOffline("Lightroom Classic quit."));
      return json(response, 200, {});
    }
    return json(response, 404, { error: "Not found." });
  }
  hello(body, response) {
    const catalog = isRecord2(body.catalog) ? body.catalog : void 0;
    const plugin = isRecord2(body.plugin) ? body.plugin : void 0;
    const version = shortText(plugin?.version, 40);
    if (!catalog || !isLightroomIdentifier(catalog.id) || !version) return json(response, 400, { error: "A hello names the catalog and the plugin version." });
    const name3 = shortText(catalog.name, 255);
    const lightroom = shortText(body.lightroom, 80);
    const before = this.current;
    for (const job of this.taken.values()) job.reject(new LightroomOffline("Lightroom Classic restarted the ImageFlow plugin."));
    if (this.poll) {
      clearTimeout(this.poll.timer);
      json(this.poll.response, 200, { jobs: [] });
      this.poll = void 0;
    }
    this.session = randomUUID13();
    this.current = { catalog: { id: catalog.id, ...name3 ? { name: name3 } : {} }, plugin: { version }, ...lightroom ? { lightroom } : {} };
    this.deadline = Date.now() + this.grace;
    json(response, 200, { session: this.session, hold: Math.round(this.hold / 1e3), watch: this.trackedSet, imageflow: this.options.version });
    if (!before || before.catalog.id !== catalog.id || before.plugin.version !== version) this.emitConnection();
  }
  jobs(response) {
    const session = this.session;
    if (this.poll) {
      clearTimeout(this.poll.timer);
      json(this.poll.response, 200, { jobs: [] });
    }
    const timer2 = setTimeout(() => {
      if (this.poll?.response !== response) return;
      this.poll = void 0;
      this.deadline = Date.now() + this.grace;
      json(response, 200, { jobs: [] });
    }, this.hold);
    timer2.unref();
    this.poll = { session, response, timer: timer2 };
    this.deadline = Infinity;
    response.on("close", () => {
      if (this.poll?.response !== response) return;
      clearTimeout(timer2);
      this.poll = void 0;
      if (!response.writableEnded) this.deadline = Date.now() + this.closeGrace;
    });
    this.deliver();
  }
  result(body, response) {
    const job = typeof body.job === "string" ? this.taken.get(body.job) : void 0;
    if (!job || job.session !== this.session) return json(response, 200, { ignored: true });
    if (body.ok === true) job.resolve(body.result);
    else job.reject(new Error("Lightroom Classic: " + (shortText(body.error, 500) ?? "the job failed.")));
    json(response, 200, {});
  }
  changes(body, response) {
    const uuids = Array.isArray(body.uuids) ? body.uuids.filter(isLightroomIdentifier).slice(0, 1e4) : [];
    json(response, 200, {});
    if (uuids.length) for (const listener of [...this.changeListeners]) listener(uuids);
  }
  send(body, response) {
    const catalog = body.catalog;
    const photos = Array.isArray(body.photos) ? body.photos.flatMap((photo) => {
      if (!isRecord2(photo) || !isLightroomIdentifier(photo.uuid)) return [];
      const name3 = shortText(photo.name, 255);
      return [{ uuid: photo.uuid, ...name3 ? { name: name3 } : {} }];
    }).slice(0, 5e3) : [];
    if (!isLightroomIdentifier(catalog) || catalog !== this.current?.catalog.id || !photos.length) return json(response, 400, { error: "Send names the open catalog and its photos." });
    json(response, 202, { accepted: photos.length });
    for (const listener of [...this.sendListeners]) listener({ catalog, photos });
  }
};

// desktop/providers/lightroom.ts
var sessionSize = 5;
var previewSessionSize = 20;
var thumbnailChunk = 24;
var metadataChunk = 500;
var offline = (problem) => ({ state: "offline", problem });
function unreachable(locator, connection) {
  if (!connection) return offline("Lightroom Classic is not running, or its ImageFlow plugin is not connected.");
  if (connection.catalog.id !== locator.catalog) return offline("Another Lightroom catalog is open" + (connection.catalog.name ? " (" + connection.catalog.name + ")" : "") + ".");
}
var failure = (error) => error instanceof LightroomOffline ? offline(error.message) : { state: "unreadable", problem: "Original unavailable: " + (error instanceof Error ? error.message : String(error)) };
var gone = { state: "missing", problem: "No longer in the Lightroom catalog." };
var uuidKey = (uuid2) => uuid2.toLowerCase();
function captureTime2(value) {
  const match = value && /^(\d{4}-\d\d-\d\d)T(\d\d:\d\d)(?::(\d\d))?(?:\.\d+)?(Z|[+-]\d\d:?\d\d)?$/.exec(value.trim());
  if (!match) return void 0;
  const [, date2, time, seconds = "00", zone] = match;
  const offset = !zone ? null : zone === "Z" ? "+00:00" : zone.slice(0, 3) + ":" + zone.slice(-2);
  return { dateTime: date2 + "T" + time + ":" + seconds, offset };
}
var nonEmpty = (value) => value?.trim() ? value : void 0;
var flags = { 1: "pick", [-1]: "reject" };
function lightroomMarks(row) {
  const color2 = sourceColors.find((name3) => name3 === row.colorNameForLabel), label4 = nonEmpty(row.label);
  return {
    ...row.rating ? { rating: row.rating } : {},
    ...row.pickStatus ? { flag: flags[row.pickStatus] } : {},
    ...color2 ? { color: color2, ...label4 ? { colorLabel: label4 } : {} } : {}
  };
}
function lightroomFacts(row) {
  const captured = captureTime2(row.captured);
  const make = nonEmpty(row.cameraMake), model = nonEmpty(row.cameraModel);
  const provided = Object.fromEntries(Object.entries({
    title: nonEmpty(row.title),
    caption: nonEmpty(row.caption),
    credit: nonEmpty(row.copyright) ?? nonEmpty(row.creator),
    altText: nonEmpty(row.altText)
  }).filter(([, value]) => value !== void 0));
  return {
    width: row.width,
    height: row.height,
    ...captured ? { captured } : {},
    ...row.gps ? { location: row.gps } : {},
    ...make || model ? { camera: { ...make ? { make } : {}, ...model ? { model } : {} } } : {},
    ...Object.keys(provided).length ? { provided } : {},
    extra: { ...row.orientation ? { orientation: row.orientation } : {}, ...row.fileName ? { fileName: row.fileName } : {}, ...lightroomMarks(row) }
  };
}
function revisionsOf(row, known) {
  const contentRevision = row.developHash ?? (known?.revision === row.revision ? known.contentRevision : void 0);
  return { revision: row.revision, ...contentRevision ? { contentRevision } : {} };
}
var rendered = (state) => ({ revision: state.revision, ...state.developHash ? { contentRevision: state.developHash } : {} });
async function writtenFile(folder, file) {
  if (!isAbsolute8(file)) return void 0;
  try {
    const actual = await realpath17(file);
    const info = await lstat11(actual);
    return within2(folder, actual) && info.isFile() ? actual : void 0;
  } catch {
    return void 0;
  }
}
async function runBatch(bridge, refs, staging, job) {
  const connection = bridge.connection;
  const down = new Map(refs.map(({ id: id2, locator }) => [id2, unreachable(locator, connection)]));
  const reachable = refs.filter(({ id: id2 }) => !down.get(id2));
  if (!reachable.length) return { refs, down, folder: "" };
  try {
    const folder = await mkdtemp9(join26(await realpath17(staging), "lightroom-"));
    try {
      return { refs, down, folder, answer: await job(reachable, folder) };
    } catch (error) {
      return { refs, down, folder, failure: failure(error) };
    }
  } catch (error) {
    return { refs, down, folder: "", failure: failure(error) };
  }
}
async function* batches(all, size, signal, ahead, run3) {
  let next;
  for (let start = 0; start < all.length; start += size) {
    if (signal.aborted) return;
    const batch = await (next ?? run3(all.slice(start, start + size)));
    next = ahead && start + size < all.length && !signal.aborted ? run3(all.slice(start + size, start + 2 * size)) : void 0;
    yield batch;
  }
}
async function* results(batch, absent2) {
  for (const { id: id2, locator } of batch.refs) {
    const unavailable2 = batch.down.get(id2) ?? batch.failure;
    if (unavailable2) {
      yield { id: id2, ...unavailable2 };
      continue;
    }
    const { made: files, missing, failed } = batch.answer;
    const key = uuidKey(locator.uuid);
    const made = files.get(key);
    if (!made) {
      yield missing.has(key) ? { id: id2, ...gone } : { id: id2, state: "unreadable", problem: "Original unavailable: " + (failed.get(key) ?? absent2) };
      continue;
    }
    const file = await writtenFile(batch.folder, made.file);
    if (!file) {
      yield { id: id2, state: "unreadable", problem: "Original unavailable: The Lightroom plugin wrote its picture outside the folder ImageFlow named." };
      continue;
    }
    yield { id: id2, file, before: rendered(made.before), after: rendered(made.after) };
  }
}
async function* render(bridge, refs, size, { staging, signal }) {
  const run3 = (batch) => runBatch(bridge, batch, staging, async (reachable, folder) => {
    const answer = parseResult(renderResultSchema, await bridge.request(
      "render",
      { uuids: reachable.map(({ locator }) => locator.uuid), size, folder },
      // Full-resolution renders take about 1.5 s each, and Lightroom may be busy with the user's own export.
      { timeout: 6e4 + reachable.length * (size === "full" ? 3e4 : 1e4) }
    ), "render");
    return {
      made: new Map(answer.renders.map(({ uuid: uuid2, ...made }) => [uuidKey(uuid2), made])),
      missing: new Set((answer.missing ?? []).map(uuidKey)),
      failed: new Map((answer.failed ?? []).map(({ uuid: uuid2, error }) => [uuidKey(uuid2), error]))
    };
  });
  for await (const batch of batches(refs, size === "full" ? sessionSize : previewSessionSize, signal, size === "preview", run3)) {
    yield* results(batch, "Lightroom Classic rendered nothing for this photo.");
  }
}
var pluginSince = (connection, since) => {
  const version = connection && valid3(connection.plugin.version);
  return !!version && gte2(version, since);
};
var keepsThumbnails = (connection) => pluginSince(connection, thumbnailsSince);
async function* preview(bridge, refs, options2) {
  const { staging, signal, rendering = "fallback" } = options2;
  if (rendering === "always" || !keepsThumbnails(bridge.connection)) {
    yield* render(bridge, refs, "preview", options2);
    return;
  }
  const sized = pluginSince(bridge.connection, sizedThumbnailsSince);
  const refused = [];
  const run3 = (batch) => runBatch(bridge, batch, staging, async (reachable, folder) => {
    const answer = parseResult(thumbnailsResultSchema, await bridge.request(
      "thumbnails",
      { photos: reachable.map(({ locator, known }) => ({ uuid: locator.uuid, ...known?.contentRevision ? { known: known.revision } : {} })), folder },
      { timeout: 18e4 }
    ), "thumbnails");
    const knownOf = new Map(reachable.map(({ locator, known }) => [uuidKey(locator.uuid), known]));
    const made = new Map(answer.thumbnails.map(({ uuid: uuid2, file, before, after }) => {
      const known = knownOf.get(uuidKey(uuid2));
      const state = ({ revision, developHash = known?.revision === revision ? known.contentRevision : void 0 }) => ({ revision, ...developHash ? { developHash } : {} });
      const now = state(after);
      return [uuidKey(uuid2), { file, before: before.revision === after.revision ? now : state(before), after: now }];
    }));
    return { made, missing: new Set((answer.missing ?? []).map(uuidKey)), failed: new Map((answer.refused ?? []).map(({ uuid: uuid2, error }) => [uuidKey(uuid2), error])) };
  });
  for await (const batch of batches(refs, thumbnailChunk, signal, true, run3)) {
    const turned = new Set(batch.refs.filter(({ id: id2, locator }) => !batch.down.get(id2) && (batch.answer ? batch.answer.failed.has(uuidKey(locator.uuid)) : batch.failure?.state === "unreadable")));
    for (const ref of turned) {
      if (rendering === "never") yield { id: ref.id, deferred: true };
      else refused.push(ref);
    }
    for await (const result2 of results({ ...batch, refs: batch.refs.filter((ref) => !turned.has(ref)) }, "Lightroom Classic has no preview of this photo.")) {
      yield "file" in result2 ? { ...result2, kept: true, ...sized ? { sized: true } : {} } : result2;
    }
  }
  if (refused.length) yield* render(bridge, refused, "preview", options2);
}
function lightroomProvider(bridge, { placeZone } = {}) {
  const observedWith = /* @__PURE__ */ new Map();
  const hashes = /* @__PURE__ */ new Map();
  const catalogKey = () => JSON.stringify(bridge.connection?.catalog.id ?? null);
  return {
    provider: "lightroom",
    async observe(book, refs, { signal } = {}) {
      const connection = bridge.connection;
      observedWith.set(book, catalogKey());
      const results2 = refs.map(({ locator }) => unreachable(locator, connection));
      const open9 = refs.flatMap((ref, index) => results2[index] ? [] : [{ ref, index }]);
      const hashKey2 = ({ catalog, uuid: uuid2 }) => catalog + ":" + uuidKey(uuid2);
      const known = ({ locator, known: stored }) => stored?.contentRevision ? stored : hashes.get(hashKey2(locator));
      for (let start = 0; start < open9.length; start += metadataChunk) {
        const chunk = open9.slice(start, start + metadataChunk);
        try {
          const answer = parseResult(metadataResultSchema, await bridge.request("metadata", { photos: chunk.map(({ ref }) => {
            const revision = known(ref)?.revision;
            return { uuid: ref.locator.uuid, ...revision ? { known: revision } : {} };
          }) }, { timeout: 6e4, signal }), "metadata");
          const rows = new Map(answer.photos.map((row) => [uuidKey(row.uuid), row]));
          for (const { ref, index } of chunk) {
            const row = rows.get(uuidKey(ref.locator.uuid));
            if (!row) {
              results2[index] = gone;
              continue;
            }
            const revisions = revisionsOf(row, known(ref));
            if (revisions.contentRevision) hashes.set(hashKey2(ref.locator), revisions);
            results2[index] = { state: "available", revisions, facts: await withPlaceOffset(lightroomFacts(row), placeZone, { signal }) };
          }
        } catch (error) {
          for (const { index } of chunk) results2[index] = failure(error);
        }
      }
      return results2;
    },
    preview: (_book, refs, options2) => preview(bridge, refs, options2),
    materialize: (_book, refs, options2) => render(bridge, refs, "full", options2),
    watch(book, refs, changed) {
      const ids = /* @__PURE__ */ new Map();
      for (const { id: id2, locator } of refs) ids.set(uuidKey(locator.uuid), [...ids.get(uuidKey(locator.uuid)) ?? [], id2]);
      const owner2 = {};
      let seen = observedWith.get(book) ?? catalogKey();
      let pending2;
      if (seen !== catalogKey()) {
        seen = catalogKey();
        pending2 = setImmediate(() => changed(refs.map(({ id: id2 }) => id2)));
      }
      const stops = [
        bridge.track(owner2, [...new Set(refs.map(({ locator }) => locator.uuid))]),
        bridge.onChanges((uuids) => {
          const moved = [...new Set(uuids.flatMap((uuid2) => ids.get(uuidKey(uuid2)) ?? []))];
          if (moved.length) changed(moved);
        }),
        bridge.onConnection(() => {
          const now = catalogKey();
          if (now === seen) return;
          seen = now;
          changed(refs.map(({ id: id2 }) => id2));
        })
      ];
      return () => {
        if (pending2) clearImmediate(pending2);
        stops.forEach((stop) => stop());
      };
    },
    // Retry is always offered; an offline photo can also have Lightroom launched for it. A missing one cannot be helped.
    repairs: (state) => state === "offline" ? ["launch"] : []
  };
}

// desktop/providers/photos.ts
import { createHash as createHash15, randomUUID as randomUUID14 } from "node:crypto";
import { mkdir as mkdir14, realpath as realpath18 } from "node:fs/promises";
import { join as join27 } from "node:path";
var previewsAtOnce = 4;
var originalsAtOnce = 2;
var recheckMs = 5 * 6e4;
var denied = { state: "denied", problem: "ImageFlow may not read the Photos library. Allow it in System Settings \u2192 Privacy & Security \u2192 Photos." };
var gone2 = { state: "missing", problem: "No longer in the Photos library." };
var notHere = { state: "missing", problem: notInPhotosHere };
var absent = (locator) => locator.local ? gone2 : notHere;
function accessProblem(access5) {
  if (access5 === "authorized") return void 0;
  if (access5 === "unsupported-system") return { state: "unreadable", problem: "Photos from Apple Photos need macOS 15.2 or later." };
  if (access5 === void 0 || access5 === "unsupported-build") return { state: "unreadable", problem: "This build of ImageFlow cannot read the Photos library." };
  return denied;
}
function photosFailure(error) {
  const code2 = error?.code;
  if (typeof error?.underlying === "string") return { state: "offline", problem: "Not downloaded from iCloud, and iCloud cannot be reached now." };
  const message2 = error instanceof Error ? error.message : String(error);
  switch (code2) {
    case "PHPhotosErrorDomain:3164":
    case "PHPhotosErrorDomain:3169":
      return { state: "offline", problem: "Not downloaded from iCloud, and iCloud cannot be reached now." };
    case "PHPhotosErrorDomain:3114":
      return { state: "offline", problem: "The Photos library is on a disk that is not connected." };
    case "PHPhotosErrorDomain:3142":
    case "PHPhotosErrorDomain:3143":
      return { state: "offline", problem: "The Photos library was moved or another one was chosen in Photos." };
    case "PHPhotosErrorDomain:3201":
    case "PHPhotosErrorDomain:3303":
      return gone2;
    case "PHPhotosErrorDomain:3310":
    case "PHPhotosErrorDomain:3311":
    case "ImageFlowPhotos:3311":
      return denied;
    // The whole library failed to answer, with no reason given (27 Nov, after an update): it answered again once
    // ImageFlow was opened anew. Its photos are drawn from their previews meanwhile.
    case "NSCocoaErrorDomain:-1":
      return { state: "unreadable", problem: "Photos did not answer (" + message2 + "). Its photos are shown from their previews; quitting and opening ImageFlow again may help." };
    default:
      return { state: "unreadable", problem: "Original unavailable: " + message2 };
  }
}
var twoDigits2 = (value) => String(Math.floor(value)).padStart(2, "0");
function capturedAt(created, offsetMinutes) {
  if (created === void 0 || !Number.isFinite(created)) return void 0;
  const offset = Number.isFinite(offsetMinutes) ? offsetMinutes : 0;
  const local = new Date(created + offset * 6e4);
  if (Number.isNaN(local.getTime())) return void 0;
  const sign = offset < 0 ? "-" : "+";
  return { dateTime: local.toISOString().slice(0, 19), offset: sign + twoDigits2(Math.abs(offset) / 60) + ":" + twoDigits2(Math.abs(offset) % 60) };
}
function photosRevisions(facts) {
  const contentRevision = [facts.adjusted ?? "none", facts.width + "x" + facts.height, facts.base ?? "compressed"].join(":");
  const caption = facts.caption ? ":" + createHash15("sha256").update(facts.caption).digest("hex").slice(0, 16) : "";
  return { revision: contentRevision + caption, contentRevision };
}
function photosFacts(facts) {
  const captured = capturedAt(facts.created, facts.offsetMinutes);
  const caption = facts.caption?.trim() ? facts.caption : void 0;
  const keywords = facts.keywords?.filter((word) => typeof word === "string" && word.trim());
  return {
    width: facts.width,
    height: facts.height,
    ...captured ? { captured } : {},
    ...Number.isFinite(facts.latitude) && Number.isFinite(facts.longitude) ? { location: { latitude: facts.latitude, longitude: facts.longitude } } : {},
    ...caption ? { provided: { caption } } : {},
    extra: {
      ...facts.type ? { type: facts.type } : {},
      ...facts.filename ? { fileName: facts.filename } : {},
      ...facts.favorite === true ? { favorite: true } : {},
      ...keywords?.length ? { keywords: keywords.map((word) => word.trim()) } : {},
      // The offset of `captured` is this Mac's, not the photo's own: not known yet, or the original records none.
      ...captured && facts.offsetGuessed === true ? { offsetGuessed: true } : {}
    }
  };
}
var requestIds = 0;
var every = (run3, ms) => {
  const timer2 = setInterval(run3, ms);
  timer2.unref?.();
  return () => clearInterval(timer2);
};
function photosProvider(library, { recheck = recheckMs, repeat = every } = {}) {
  const locals = /* @__PURE__ */ new Map();
  const watchers = /* @__PURE__ */ new Map();
  let listening = false;
  const recent = /* @__PURE__ */ new Map();
  const recentLimit = 1e4, recentFor = 10 * 6e4;
  const listen = () => {
    if (listening || !library) return;
    listening = true;
    library.onChanges((changedLocals) => {
      const everything = changedLocals.includes("*");
      for (const { ids, changed: report } of watchers.values()) {
        const moved = everything ? [...ids.values()].flat() : [...new Set(changedLocals.flatMap((local) => ids.get(local) ?? []))];
        if (moved.length) report(moved);
      }
      if (everything) return;
      const now = Date.now();
      for (const [local, at] of recent) if (now - at > recentFor) recent.delete(local);
      for (const local of changedLocals) {
        recent.delete(local);
        recent.set(local, now);
        if (recent.size > recentLimit) recent.delete(recent.keys().next().value);
      }
    });
  };
  const retrack = () => library?.track([...new Set([...watchers.values()].flatMap(({ ids }) => [...ids.keys()]))]);
  async function resolve10(refs) {
    listen();
    const localOf = refs.map(({ locator }) => locals.get(locator.cloud) ?? locator.local);
    const facts = await library.facts(localOf.map((local) => local ?? ""));
    const ask = refs.flatMap((_, index) => facts[index] ? [] : [index]);
    if (ask.length) {
      const found = await library.localIdentifiers(ask.map((index) => refs[index].locator.cloud));
      const again = await library.facts(found.map((local) => local ?? ""));
      ask.forEach((index, at) => {
        localOf[index] = found[at] && again[at] ? found[at] : void 0;
        facts[index] = localOf[index] ? again[at] : null;
        if (localOf[index]) locals.set(refs[index].locator.cloud, localOf[index]);
      });
    }
    return { localOf, facts };
  }
  async function observe(refs) {
    const blocked = accessProblem(library?.status());
    if (blocked) return { results: refs.map(() => blocked), localOf: refs.map(() => void 0) };
    try {
      const { localOf, facts } = await resolve10(refs);
      return { localOf, results: facts.map((row, index) => row ? { state: "available", revisions: photosRevisions(row), facts: photosFacts(row) } : absent(refs[index].locator)) };
    } catch (error) {
      const problem = photosFailure(error);
      return { results: refs.map(() => problem), localOf: refs.map(() => void 0) };
    }
  }
  async function* pictures(refs, full, { staging, signal }) {
    const { results: before, localOf } = await observe(refs);
    const folder = join27(await realpath18(staging), "photos-" + randomUUID14());
    await mkdir14(folder);
    const queue = refs.map((ref, index) => ({ ref, index }));
    const running = /* @__PURE__ */ new Map();
    const inFlight = /* @__PURE__ */ new Set();
    const stop = () => {
      for (const id2 of inFlight) library.cancel(id2);
    };
    signal.addEventListener("abort", stop);
    let key = 0;
    const start = ({ ref, index }) => {
      const mine = key++;
      const observed = before[index];
      const local = localOf[index];
      const work = (async () => {
        if (observed.state !== "available" || !local) return { id: ref.id, ...observed };
        const id2 = ++requestIds;
        inFlight.add(id2);
        const file = join27(folder, ref.id + (full ? "-original" : "-preview") + ".jpg");
        try {
          await library.image(local, { file, full, id: id2 });
        } catch (error) {
          return { id: ref.id, ...photosFailure(error) };
        } finally {
          inFlight.delete(id2);
        }
        const [after] = (await observe([ref])).results;
        if (after.state !== "available") return { id: ref.id, ...after };
        return { id: ref.id, file, before: observed.revisions, after: after.revisions };
      })();
      running.set(mine, work.then((result2) => ({ key: mine, result: result2 })));
    };
    try {
      const atOnce = full ? originalsAtOnce : previewsAtOnce;
      while (queue.length || running.size) {
        while (!signal.aborted && queue.length && running.size < atOnce) start(queue.shift());
        if (!running.size) return;
        const { key: done, result: result2 } = await Promise.race(running.values());
        running.delete(done);
        if (signal.aborted && !("file" in result2)) continue;
        yield result2;
      }
    } finally {
      signal.removeEventListener("abort", stop);
      stop();
    }
  }
  return {
    provider: "photos",
    async observe(_book, refs) {
      return (await observe(refs)).results;
    },
    preview: (_book, refs, options2) => pictures(refs, false, options2),
    materialize: (_book, refs, options2) => pictures(refs, true, options2),
    watch(_book, refs, changed) {
      const owner2 = {};
      if (!library) return () => {
      };
      listen();
      const ids = /* @__PURE__ */ new Map();
      const track2 = (local, id2) => ids.set(local, [...ids.get(local) ?? [], id2]);
      const absentRefs = /* @__PURE__ */ new Map();
      let stopTimer;
      let looking = false;
      const lookAgain = async () => {
        if (looking || !watchers.has(owner2) || library.status() !== "authorized") return;
        looking = true;
        try {
          const clouds = [...absentRefs.keys()];
          const found = await library.localIdentifiers(clouds);
          if (!watchers.has(owner2)) return;
          const arrived = clouds.flatMap((cloud, at) => {
            const local = found[at];
            if (!local) return [];
            locals.set(cloud, local);
            const own6 = absentRefs.get(cloud);
            absentRefs.delete(cloud);
            for (const id2 of own6) track2(local, id2);
            return own6;
          });
          if (!absentRefs.size) {
            stopTimer?.();
            stopTimer = void 0;
          }
          if (arrived.length) {
            retrack();
            changed(arrived);
          }
        } catch {
        } finally {
          looking = false;
        }
      };
      void resolve10(refs).catch(() => ({ localOf: refs.map(() => void 0) })).then(({ localOf }) => {
        if (!watchers.has(owner2)) return;
        localOf.forEach((local, index) => {
          if (local) track2(local, refs[index].id);
          else absentRefs.set(refs[index].locator.cloud, [...absentRefs.get(refs[index].locator.cloud) ?? [], refs[index].id]);
        });
        retrack();
        const since = Date.now() - recentFor;
        const missed = [...ids.keys()].filter((local) => (recent.get(local) ?? 0) > since).flatMap((local) => ids.get(local));
        if (missed.length) changed(missed);
        if (absentRefs.size) stopTimer = repeat(() => void lookAgain(), recheck);
      }).catch(() => {
      });
      watchers.set(owner2, { ids, changed });
      return () => {
        stopTimer?.();
        stopTimer = void 0;
        watchers.delete(owner2);
        retrack();
      };
    },
    // Access is given in System Settings, or by answering the question that asks for it.
    repairs: (state) => state === "denied" ? ["allow"] : []
  };
}

// mac/service/context.ts
var errorMessage3 = (error) => error instanceof Error ? error.message : String(error);
function electronUserData() {
  return join29(homedir2(), "Library", "Application Support", "ImageFlow");
}
function canonicalFolder(path) {
  const absolute = resolve6(path);
  try {
    return realpathSync.native(absolute);
  } catch {
    const parent = dirname14(absolute);
    return parent === absolute ? absolute : join29(canonicalFolder(parent), basename6(absolute));
  }
}
var unregisterProviders = [];
function registerSourceProviders(userData) {
  for (const unregister of unregisterProviders) unregister();
  const lightroom = new LightroomBridge({ file: join29(userData, "lightroom-bridge.json"), version: "native" });
  unregisterProviders = [registerProvider(lightroomProvider(lightroom)), registerProvider(photosProvider(photosLibrary()))];
  return lightroom;
}
var bridgeWork = Promise.resolve();
var stateFolder2;
function holdStateFolder(path) {
  if (stateFolder2 && stateFolder2.path !== path) {
    throw new Error("The document service keeps its state in " + stateFolder2.path + " while a write there is still running, and cannot use " + path + " too.");
  }
  const held2 = stateFolder2 ??= { path, holds: 0 };
  held2.holds++;
  return () => {
    if (!--held2.holds && stateFolder2 === held2) stateFolder2 = void 0;
  };
}
var photoTurns = [];
var decoding = false;
function nextPhotoTurn() {
  if (decoding || !photoTurns.length) return;
  const index = photoTurns.reduce((best, turn, i) => turn.priority < photoTurns[best].priority ? i : best, 0);
  decoding = true;
  photoTurns.splice(index, 1)[0].start();
}
async function inPhotoTurn(priority, work) {
  await new Promise((start) => {
    photoTurns.push({ priority, start });
    nextPhotoTurn();
  });
  try {
    return await work();
  } finally {
    decoding = false;
    nextPhotoTurn();
  }
}
var openContext;
function serviceContext(open9, { userData = electronUserData(), closeWhenEmpty = false } = {}) {
  const folder = canonicalFolder(userData);
  if (openContext) {
    throw new Error(openContext.folder === folder ? "This process already has a document service context: open the book from it." : "The document service keeps its state in " + openContext.folder + " while " + (openContext.busy() ? "a book is open" : "its context is open") + ", and cannot use " + folder + " too.");
  }
  const releaseStateFolder = holdStateFolder(folder);
  setHostWithout(["picker-components"]);
  const lightroom = registerSourceProviders(resolve6(userData));
  let playwright;
  const books4 = /* @__PURE__ */ new Map();
  const opening = /* @__PURE__ */ new Set();
  let joined = 0;
  let serving = 0;
  let closing;
  openContext = { folder, busy: () => joined > 0 };
  function bridge(action) {
    bridgeWork = bridgeWork.then(() => lightroom[action]()).catch((error) => console.error("ImageFlow document service could not " + action + " the Lightroom bridge:", errorMessage3(error)));
    return bridgeWork;
  }
  function host(handle) {
    return {
      lightroom,
      playwright: () => playwright ??= Promise.resolve().then(() => (init_chromium(), chromium_exports)).then(({ playwrightPages: playwrightPages2 }) => playwrightPages2()),
      join() {
        if (!joined) {
          configurePersistence(join29(resolve6(userData), "persistence"));
          configureSourceAccess(join29(resolve6(userData), "source-access"));
        }
        joined++;
        serving++;
        let stopped;
        let gone3 = false;
        const bookClosing = () => stopped ??= --serving ? Promise.resolve() : bridge("stop");
        return {
          startBridge: () => bridge("start"),
          closing: bookClosing,
          async left(unfinished) {
            await bookClosing();
            if (gone3) return;
            gone3 = true;
            joined--;
            if (unfinished) void unfinished.finally(holdStateFolder(folder));
            if (books4.delete(handle)) await closeIfEmpty();
          }
        };
      }
    };
  }
  async function closeIfEmpty() {
    if (closeWhenEmpty && !closing && !books4.size && !opening.size) await close();
  }
  function close() {
    return closing ??= (async () => {
      if (books4.size || opening.size) {
        await Promise.allSettled([...opening]);
        for (const closed of await Promise.allSettled([...books4.values()].map((book) => book.close()))) {
          if (closed.status === "rejected") console.error("ImageFlow document service could not close a book:", errorMessage3(closed.reason));
        }
      }
      openContext = void 0;
      releaseStateFolder();
      await playwright?.then((pages) => pages.close()).catch(() => {
      });
    })();
  }
  return {
    /** Opens one book. It leaves the context's list as its own `close` ends. */
    async openBook(options2) {
      if (closing) throw new Error("The document service is closing.");
      const handle = randomUUID15();
      const opened = (async () => {
        const book2 = Object.assign(await open9(host(handle), options2), { handle });
        books4.set(handle, book2);
        return book2;
      })();
      opening.add(opened);
      let book;
      try {
        book = await opened;
      } catch (error) {
        opening.delete(opened);
        await closeIfEmpty();
        throw error;
      }
      opening.delete(opened);
      if (closing) {
        await closing;
        throw new Error("The document service is closing.");
      }
      return book;
    },
    /** The open books, also one that is still closing, each with the handle it keeps until it has closed. */
    books: () => [...books4.values()],
    /** Whether a call that would make a context closing with its last book can use this one. */
    shares: (other = electronUserData()) => closeWhenEmpty && !closing && canonicalFolder(other) === folder,
    close
  };
}

// mac/service/backend.ts
init_pages();

// mac/service/render-rewrite.mjs
function rewriteText(text3, { editorOrigin, renderOrigin: renderOrigin2 }) {
  return text3.replaceAll("imageflow://editor/", editorOrigin + "/").replaceAll("imageflow://editor", editorOrigin).replaceAll("imageflow://render", renderOrigin2);
}
function rewriteJsonUrls(value, origins, depth = 0) {
  if (typeof value === "string") return value.startsWith("imageflow://") ? rewriteText(value, origins) : value;
  if (!value || typeof value !== "object" || depth > 64) return value;
  if (Array.isArray(value)) return value.map((item) => rewriteJsonUrls(item, origins, depth + 1));
  const out = {};
  for (const [key, item] of Object.entries(value)) out[key] = rewriteJsonUrls(item, origins, depth + 1);
  return out;
}
function rewriteRenderBody(pathname, contentType, body, origins) {
  const type = contentType.toLowerCase();
  const textual = type.startsWith("text/") || type.includes("json") || type.includes("javascript") || type.includes("xml") || /\/data$/.test(pathname) || /\.(js|css|json|html|svg)$/i.test(pathname);
  if (!textual || !body.length) return body;
  if (type.includes("json")) {
    try {
      return Buffer.from(JSON.stringify(rewriteJsonUrls(JSON.parse(body.toString("utf8")), origins)), "utf8");
    } catch {
      return Buffer.from(rewriteText(body.toString("utf8"), origins), "utf8");
    }
  }
  return Buffer.from(rewriteText(body.toString("utf8"), origins), "utf8");
}
function rewriteBundle(source, { editorOrigin, renderOrigin: renderOrigin2 }) {
  let output = source;
  output = output.replaceAll('"imageflow://render"', JSON.stringify(renderOrigin2));
  output = output.replaceAll("'imageflow://render'", JSON.stringify(renderOrigin2));
  output = output.replaceAll('"imageflow://editor/"', JSON.stringify(editorOrigin + "/"));
  output = output.replaceAll("'imageflow://editor/'", JSON.stringify(editorOrigin + "/"));
  output = output.replace(/[A-Za-z_$][\w$]*\+"[:]\/\/render"/g, JSON.stringify(renderOrigin2));
  output = output.replace(/[A-Za-z_$][\w$]*\+"[:]\/\/editor\/"/g, JSON.stringify(editorOrigin + "/"));
  output = output.replace(/(?:window\.)?location\.hostname\s*===\s*["']render["']/g, "window.location.origin===" + JSON.stringify(renderOrigin2));
  return output;
}

// mac/service/workspace.ts
import { randomUUID as randomUUID16 } from "node:crypto";
import { constants as constants10 } from "node:fs";
import { cp as cp5, lstat as lstat12, mkdir as mkdir16, mkdtemp as mkdtemp10, open as open8, realpath as realpath19, rm as rm20, stat as stat16, writeFile as writeFile11 } from "node:fs/promises";
import { basename as basename8, dirname as dirname16, isAbsolute as isAbsolute9, join as join31, relative as relative9, resolve as resolve8, sep as sep9 } from "node:path";
import { fileURLToPath } from "node:url";

// desktop/sample-book.mjs
import { copyFile as copyFile6, cp as cp4, mkdir as mkdir15, readFile as readFile13, stat as stat15 } from "node:fs/promises";
import { basename as basename7, dirname as dirname15, join as join30, resolve as resolve7, sep as sep8 } from "node:path";
var exists = (path) => stat15(path).then(() => true, () => false);
async function copySample(folder, destination, { shared = join30(dirname15(folder), "shared") } = {}) {
  await cp4(folder, destination, { recursive: true, filter: (path) => ![".imageflow", "node_modules"].includes(basename7(path)) });
  const index = JSON.parse(await readFile13(join30(destination, "photos.json"), "utf8").catch(() => "{}"));
  const root3 = resolve7(destination);
  for (const { path } of Object.values(index)) {
    if (typeof path !== "string") continue;
    const target = resolve7(root3, path);
    if (!target.startsWith(root3 + sep8) || await exists(target)) continue;
    await mkdir15(dirname15(target), { recursive: true });
    await copyFile6(join30(shared, path), target);
  }
}

// mac/service/workspace.ts
var workspaceMarker = ".imageflow-workspace.json";
var markerVersion = 1;
var maximumMarkerBytes = 4096;
var defaultStarterFolder = fileURLToPath(new URL("../../sample/starter", import.meta.url));
var disposableMarkerKeys = "bookName,mode,ownsBook,token,version,workRoot";
var persistentMarkerKeys = "bookFolder,mode,ownsBook,token,version,workRoot";
var pendingCleanups = /* @__PURE__ */ new WeakMap();
function errorCode2(error) {
  return error?.code;
}
function isInside3(parent, child) {
  const rel = relative9(parent, child);
  return rel !== "" && rel !== ".." && !rel.startsWith(".." + sep9) && !isAbsolute9(rel);
}
var isSameOrInside = (parent, child) => parent === child || isInside3(parent, child);
var pathsOverlap = (a, b) => isSameOrInside(a, b) || isSameOrInside(b, a);
function canonicalPath(value, label4) {
  if (typeof value !== "string" || !value.trim()) throw new Error(label4 + " is required.");
  const resolved = resolve8(value);
  if (resolved !== value || !isAbsolute9(value)) throw new Error("Refusing a non-canonical " + label4 + ": " + value);
  return value;
}
function disposableBookName(raw) {
  const cleaned = raw.replace(/[\\/\0]/g, " ").replace(/[\u0000-\u001f\u007f]/g, " ").replace(/^\.+/, "").trim();
  const name3 = cleaned || "Untitled";
  return name3.toLowerCase().endsWith(".imageflow") ? name3 : name3 + ".imageflow";
}
function workspacePaths(root3) {
  return {
    cache: join31(root3, "cache"),
    persistence: join31(root3, "persistence"),
    sourceCache: join31(root3, "source-cache")
  };
}
async function resolvePotentialPath(path) {
  const absolute = resolve8(path);
  const missing = [];
  let current = absolute;
  for (; ; ) {
    try {
      const existing = await realpath19(current);
      return join31(existing, ...missing.reverse());
    } catch (error) {
      if (errorCode2(error) !== "ENOENT" && errorCode2(error) !== "ENOTDIR") throw error;
      const parent = dirname16(current);
      if (parent === current) return absolute;
      missing.push(basename8(current));
      current = parent;
    }
  }
}
async function ensureWorkRoot(workRoot) {
  if (typeof workRoot !== "string" || !workRoot.trim()) throw new Error("A service work folder is required.");
  const input = resolve8(workRoot);
  try {
    await mkdir16(input, { recursive: true, mode: 448 });
  } catch (error) {
    if (errorCode2(error) === "EEXIST" || errorCode2(error) === "ENOTDIR") {
      throw new Error("The service work folder is not a directory: " + workRoot, { cause: error });
    }
    throw error;
  }
  const canonical = await realpath19(input);
  const info = await stat16(canonical);
  if (!info.isDirectory()) throw new Error("The service work folder is not a directory: " + workRoot);
  return canonical;
}
async function createWorkspaceRoot(workRoot) {
  const workspaces = join31(workRoot, "workspaces");
  await mkdir16(workspaces, { recursive: true, mode: 448 });
  const info = await lstat12(workspaces);
  if (!info.isDirectory() || info.isSymbolicLink() || await realpath19(workspaces) !== workspaces) {
    throw new Error("The service workspaces folder must be a real directory inside the work folder: " + workspaces);
  }
  const created = await mkdtemp10(join31(workspaces, "workspace-"));
  const root3 = await realpath19(created);
  if (dirname16(root3) !== workspaces || !isInside3(workRoot, root3)) {
    throw new Error("The service created a workspace outside its work folder: " + created);
  }
  return root3;
}
async function createWorkspaceDirectories(paths) {
  await Promise.all([
    mkdir16(paths.cache, { mode: 448 }),
    mkdir16(paths.persistence, { mode: 448 }),
    mkdir16(paths.sourceCache, { mode: 448 })
  ]);
}
async function writeMarker(root3, marker) {
  await writeFile11(join31(root3, workspaceMarker), JSON.stringify(marker) + "\n", { flag: "wx", mode: 384 });
}
async function readMarker(root3) {
  const path = join31(root3, workspaceMarker);
  let info;
  try {
    info = await lstat12(path);
  } catch (error) {
    if (errorCode2(error) === "ENOENT") {
      throw new Error("Refusing to clean " + root3 + ": it has no ImageFlow workspace marker.");
    }
    throw error;
  }
  if (!info.isFile() || info.isSymbolicLink()) {
    throw new Error("Refusing to clean " + root3 + ": its workspace marker is not a regular file.");
  }
  const handle = await open8(path, constants10.O_RDONLY | constants10.O_NOFOLLOW);
  try {
    const opened = await handle.stat();
    if (!opened.isFile() || opened.size > maximumMarkerBytes) {
      throw new Error("Refusing to clean " + root3 + ": its workspace marker is invalid.");
    }
    const bytes = await handle.readFile();
    let value;
    try {
      value = JSON.parse(bytes.toString("utf8"));
    } catch {
      throw new Error("Refusing to clean " + root3 + ": its workspace marker is not valid JSON.");
    }
    return validateMarker(value, root3);
  } finally {
    await handle.close();
  }
}
function validateMarker(value, root3) {
  const refuse = (why) => {
    throw new Error("Refusing to clean " + root3 + ": " + why);
  };
  if (!value || typeof value !== "object" || Array.isArray(value)) refuse("its workspace marker is invalid.");
  const record = value;
  const keys = Object.keys(record).sort().join(",");
  if (record.version !== markerVersion) refuse("its workspace marker has an unsupported version.");
  if (typeof record.token !== "string" || !record.token) refuse("its workspace marker has no token.");
  if (typeof record.workRoot !== "string" || !isAbsolute9(record.workRoot) || resolve8(record.workRoot) !== record.workRoot) {
    refuse("its workspace marker has an invalid work folder.");
  }
  if (record.mode === "disposable") {
    if (keys !== disposableMarkerKeys) refuse("its disposable workspace marker has unexpected fields.");
    if (record.ownsBook !== true) refuse("its disposable workspace marker does not own its book.");
    const name3 = record.bookName;
    if (typeof name3 !== "string" || !name3 || name3.includes("/") || name3.includes("\\") || name3 === "." || name3 === ".." || !name3.toLowerCase().endsWith(".imageflow")) {
      refuse("its disposable workspace marker has an invalid book name.");
    }
    return record;
  }
  if (record.mode === "persistent") {
    if (keys !== persistentMarkerKeys) refuse("its persistent workspace marker has unexpected fields.");
    if (record.ownsBook !== false) refuse("a persistent workspace marker cannot own a book.");
    const folder = record.bookFolder;
    if (typeof folder !== "string" || !folder || !isAbsolute9(folder) || resolve8(folder) !== folder) {
      refuse("its persistent workspace marker has an invalid book folder.");
    }
    return record;
  }
  return refuse("its workspace marker has an unknown mode.");
}
async function validateStarter(starterFolder) {
  const input = resolve8(starterFolder);
  let folder;
  try {
    folder = await realpath19(input);
  } catch (error) {
    throw new Error("The starter book folder could not be read: " + starterFolder, { cause: error });
  }
  const info = await stat16(folder);
  if (!info.isDirectory()) throw new Error("The starter book path is not a folder: " + starterFolder);
  const { document: project } = await readProjectDocument(folder, "project.json");
  await readProjectDocument(folder, "photos.json");
  return { folder, project };
}
async function validatePersistentProject(projectFolder) {
  if (typeof projectFolder !== "string" || !projectFolder.trim()) throw new Error("Choose a book folder to open.");
  let folder;
  try {
    folder = (await documentIdentity(projectFolder)).folder;
  } catch (error) {
    throw new Error("Could not open the book folder: " + projectFolder, { cause: error });
  }
  await Promise.all([
    readProjectDocument(folder, "project.json"),
    readProjectDocument(folder, "photos.json")
  ]);
  return folder;
}
async function canonicalIfPresent(path) {
  const input = resolve8(path);
  try {
    return await realpath19(input);
  } catch {
    return input;
  }
}
async function createProjectWorkspace(options2) {
  if (typeof options2.workRoot !== "string" || !options2.workRoot.trim()) throw new Error("A service work folder is required.");
  const starterSource = await canonicalIfPresent(options2.starterFolder ?? defaultStarterFolder);
  const workCandidate = await resolvePotentialPath(options2.workRoot);
  if (options2.projectFolder !== void 0) {
    const bookFolder = await validatePersistentProject(options2.projectFolder);
    const rejectOverlap = (candidate) => {
      if (!pathsOverlap(candidate, bookFolder)) return;
      if (isSameOrInside(candidate, bookFolder)) {
        throw new Error("The chosen book is inside the disposable service work folder and could be removed when the app closes. Open it from its own folder instead.");
      }
      throw new Error("The service work folder must be outside the book folder; a workspace is never created inside a book.");
    };
    rejectOverlap(workCandidate);
    if (pathsOverlap(bookFolder, starterSource) || options2.starterFolder !== void 0 && pathsOverlap(bookFolder, await canonicalIfPresent(defaultStarterFolder))) {
      throw new Error("The built-in starter source is not a persistent book. Open a disposable copy of the starter instead.");
    }
    const workRoot2 = await ensureWorkRoot(options2.workRoot);
    rejectOverlap(workRoot2);
    const root4 = await createWorkspaceRoot(workRoot2);
    try {
      const paths = workspacePaths(root4);
      await createWorkspaceDirectories(paths);
      const token2 = randomUUID16();
      const marker = {
        version: markerVersion,
        token: token2,
        mode: "persistent",
        workRoot: workRoot2,
        ownsBook: false,
        bookFolder
      };
      await writeMarker(root4, marker);
      const workspace = {
        mode: "persistent",
        workRoot: workRoot2,
        root: root4,
        bookFolder,
        ...paths,
        ownsBook: false,
        token: token2,
        cleanup: () => cleanupProjectWorkspace(workspace)
      };
      return workspace;
    } catch (error) {
      await rm20(root4, { recursive: true, force: true }).catch(() => {
      });
      throw error;
    }
  }
  const copying = options2.copyFolder !== void 0;
  const starter = await validateStarter(options2.copyFolder ?? options2.starterFolder ?? defaultStarterFolder);
  const overlapError = "The service work folder and the " + (copying ? "book to copy" : "starter source") + " must be separate folders; the work folder is disposable and copying would overlap the source.";
  if (pathsOverlap(workCandidate, starter.folder)) throw new Error(overlapError);
  const workRoot = await ensureWorkRoot(options2.workRoot);
  if (pathsOverlap(workRoot, starter.folder)) throw new Error(overlapError);
  const root3 = await createWorkspaceRoot(workRoot);
  try {
    const paths = workspacePaths(root3);
    await createWorkspaceDirectories(paths);
    const title = options2.bookName ?? (copying ? basename8(starter.folder) : starter.project.title);
    const bookName = disposableBookName(title);
    const bookFolder = join31(root3, bookName);
    if (copying) {
      await cp5(starter.folder, bookFolder, {
        recursive: true,
        filter: (path) => ![".imageflow", "node_modules"].includes(basename8(path))
      });
    } else await copySample(starter.folder, bookFolder);
    const token2 = randomUUID16();
    const marker = {
      version: markerVersion,
      token: token2,
      mode: "disposable",
      workRoot,
      ownsBook: true,
      bookName
    };
    await writeMarker(root3, marker);
    const workspace = {
      mode: "disposable",
      workRoot,
      root: root3,
      bookFolder,
      ...paths,
      ownsBook: true,
      token: token2,
      cleanup: () => cleanupProjectWorkspace(workspace)
    };
    return workspace;
  } catch (error) {
    await rm20(root3, { recursive: true, force: true }).catch(() => {
    });
    throw error;
  }
}
async function performCleanup(workspace) {
  if (!workspace || typeof workspace !== "object") throw new Error("Refusing to clean an invalid project workspace.");
  const { mode, token: token2, ownsBook } = workspace;
  if (mode !== "disposable" && mode !== "persistent") throw new Error("Refusing to clean an unknown project workspace mode.");
  if (typeof token2 !== "string" || !token2) throw new Error("Refusing to clean a project workspace without a token.");
  if (typeof ownsBook !== "boolean" || ownsBook !== (mode === "disposable")) {
    throw new Error("Refusing to clean a project workspace whose ownership does not match its mode.");
  }
  const root3 = canonicalPath(workspace.root, "workspace root");
  const workRoot = canonicalPath(workspace.workRoot, "work folder");
  const bookFolder = canonicalPath(workspace.bookFolder, "book folder");
  let rootInfo;
  try {
    rootInfo = await lstat12(root3);
  } catch (error) {
    if (errorCode2(error) === "ENOENT") return;
    throw error;
  }
  if (!rootInfo.isDirectory() || rootInfo.isSymbolicLink()) {
    throw new Error("Refusing to clean " + root3 + ": the workspace root is not a real directory.");
  }
  const canonicalWorkRoot = await realpath19(workRoot).catch(() => {
    throw new Error("Refusing to clean " + root3 + ": its work folder cannot be resolved.");
  });
  if (canonicalWorkRoot !== workRoot) throw new Error("Refusing to clean " + root3 + ": its work folder moved or is not canonical.");
  const canonicalRoot = await realpath19(root3);
  const workspaces = join31(canonicalWorkRoot, "workspaces");
  if (canonicalRoot !== root3 || dirname16(canonicalRoot) !== workspaces || !isInside3(canonicalWorkRoot, canonicalRoot)) {
    throw new Error("Refusing to clean " + root3 + ": it is not a workspace directly inside the work folder.");
  }
  const marker = await readMarker(canonicalRoot);
  if (marker.token !== token2) throw new Error("Refusing to clean " + root3 + ": the workspace marker token does not match.");
  if (marker.workRoot !== canonicalWorkRoot) throw new Error("Refusing to clean " + root3 + ": the workspace marker names another work folder.");
  if (marker.mode !== mode || marker.ownsBook !== ownsBook) {
    throw new Error("Refusing to clean " + root3 + ": the workspace marker mode does not match.");
  }
  for (const manifest2 of ["project.json", "photos.json"]) {
    const present = await lstat12(join31(canonicalRoot, manifest2)).then(() => true, (error) => {
      if (errorCode2(error) === "ENOENT") return false;
      throw error;
    });
    if (present) throw new Error("Refusing to clean " + root3 + ": it directly contains " + manifest2 + ", so it may be a book.");
  }
  if (mode === "disposable") {
    const disposable = marker;
    const expectedBook = join31(canonicalRoot, disposable.bookName);
    if (bookFolder !== expectedBook || dirname16(bookFolder) !== canonicalRoot || !isInside3(canonicalRoot, bookFolder)) {
      throw new Error("Refusing to clean " + root3 + ": the disposable book path does not match the workspace marker.");
    }
  } else {
    const persistent = marker;
    if (persistent.bookFolder !== bookFolder) {
      throw new Error("Refusing to clean " + root3 + ": the persistent book path does not match the workspace marker.");
    }
    if (pathsOverlap(canonicalRoot, bookFolder)) {
      throw new Error("Refusing to clean " + root3 + ": the workspace and the persistent book overlap.");
    }
  }
  await rm20(canonicalRoot, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
}
function cleanupProjectWorkspace(workspace) {
  const pending2 = pendingCleanups.get(workspace);
  if (pending2) return pending2;
  const task = performCleanup(workspace).catch((error) => {
    pendingCleanups.delete(workspace);
    throw error;
  });
  pendingCleanups.set(workspace, task);
  return task;
}

// src/editor-session.ts
var editorOwnedDocument = (template) => Object.values(template.editors ?? {}).flatMap(({ parameters: parameters2 }) => parameters2);

// src/cover-sheet.ts
function coverTemplate(template) {
  const layouts = coverLayoutsFor(template.coverLayouts, template.formatId);
  return { ...template, spreads: Object.fromEntries(Object.entries(layouts).map(([id2, { formats: _formats, ...layout2 }]) => [id2, { ...layout2, span: "spread" }])) };
}
var coverTemplates = /* @__PURE__ */ new WeakMap();
function sheetTemplate(template, id2) {
  if (id2 !== coverInstance) return template;
  let cover = coverTemplates.get(template);
  if (!cover) coverTemplates.set(template, cover = coverTemplate(template));
  return cover;
}

// src/default-cover.ts
function formatOf(project, template) {
  if (!Object.keys(template.formats).length) return template.formatId;
  if (project.format === void 0) return template.formatId;
  return Object.hasOwn(template.formats, project.format) ? project.format : void 0;
}
function coverLayoutsOffered(project, template) {
  const format = formatOf(project, template);
  if (format === void 0 || !template.coverFormats || !Object.hasOwn(template.coverFormats, format)) return {};
  return coverLayoutsFor(template.coverLayouts, format);
}
var blankCover = (definition) => ({ definition, params: {}, boxes: {}, elements: {} });
function withDefaultCover(project, template) {
  const layouts = coverLayoutsOffered(project, template);
  const [definition] = Object.keys(layouts);
  if (definition === void 0 || project.cover && Object.hasOwn(layouts, project.cover.definition)) return project;
  return { ...project, cover: project.cover ? { ...project.cover, definition } : blankCover(definition) };
}
function same4(a, b) {
  if (a === b) return true;
  if (typeof a !== "object" || typeof b !== "object" || !a || !b || Array.isArray(a) !== Array.isArray(b)) return false;
  const left = Object.entries(a), right = Object.entries(b);
  return left.length === right.length && left.every(([key, value]) => Object.hasOwn(b, key) && same4(value, b[key]));
}
function storedCover(result2, saved, template) {
  if (!same4(result2.cover, withDefaultCover({ ...saved, format: result2.format }, template).cover) && !same4(result2.cover, withDefaultCover(saved, template).cover)) return result2;
  if (saved.cover !== void 0) return { ...result2, cover: saved.cover };
  if (!Object.hasOwn(result2, "cover")) return result2;
  const { cover: _completed, ...rest } = result2;
  return rest;
}

// src/inspector-model.ts
var own5 = (record, key) => record && Object.hasOwn(record, key) ? record[key] : void 0;
var editorSpreadSettings = (definition) => Object.values(definition?.elements ?? {}).flatMap(({ editor }) => editor?.spread ?? []);
var ownerPrefix = (type, id2) => (type === "element" ? "elements." : "boxes.") + id2 + ".";
var ownerEditPaths = (type, id2, parameters2) => Object.keys(parameters2).map((key) => ownerPrefix(type, id2) + key);
var editorOwns = (elements, target) => target.scope === "element" && !!own5(elements, target.owner)?.editor?.parameters.includes(target.key);
function blocksOf(targets, template, spread) {
  const layout2 = template.spreads[spread.definition];
  const blocks = [];
  const done = /* @__PURE__ */ new Set();
  for (const target of targets) {
    if (done.has(target.path)) continue;
    const declaration = target.scope === "box" ? boxDeclaration(layout2, spread, target.owner, { beyondMax: true }) : target.scope === "element" ? layout2?.elements[target.owner] : void 0;
    if (!declaration) {
      done.add(target.path);
      blocks.push({ kind: "bare", target });
      continue;
    }
    const same5 = targets.filter((item) => item.scope === target.scope && item.owner === target.owner);
    for (const item of same5) done.add(item.path);
    const saved = (target.scope === "box" ? spread.boxes : spread.elements)[target.owner]?.params ?? {};
    blocks.push({
      kind: "owner",
      scope: target.scope,
      owner: target.owner,
      label: declaration.label,
      targets: same5,
      values: resolveParams(declaration.parameters, saved),
      tree: controlTree(declaration.parameters, declaration.controls),
      ...declaration.bar ? { bar: declaration.bar } : {}
    });
  }
  return blocks;
}
function mapTree(tree, leaf, group) {
  return tree.flatMap((node) => {
    if (node.kind === "field") {
      const mapped = leaf(node);
      return mapped === void 0 ? [] : [mapped];
    }
    const children = mapTree(node.children, leaf, group);
    return children.length ? [group(node, children)] : [];
  });
}
function parameterAddress(sheet2, target) {
  if (target.scope === "document") return { scope: "document", key: target.key };
  const where2 = sheet2.cover ? { cover: true } : { spread: sheet2.id, ...sheet2.page ? { page: sheet2.page } : {} };
  if (target.scope === "spread") return sheet2.cover ? { scope: "cover", key: target.key } : { scope: "spread", ...where2, key: target.key };
  return { scope: target.scope, ...where2, owner: target.owner, key: target.key };
}
var fieldOf = (target, param, value, more = {}) => ({
  kind: "field",
  target,
  param,
  label: more.label ?? param.label,
  ...more.description ? { description: more.description } : {},
  value,
  ...more.when ? { when: more.when } : {},
  compact: compactParameter(param),
  ...more.bar !== void 0 ? { bar: more.bar } : {}
});
function nodesOf(tree, address, values2, bar) {
  return mapTree(tree, (node) => {
    const target = address(node.key);
    const place2 = bar?.indexOf(node.key);
    return target && fieldOf(target, node.param, values2[node.key], { ...node, ...place2 === void 0 ? {} : { bar: place2 < 0 ? false : place2 } });
  }, (node, children) => ({ kind: "group", label: node.label, ...node.description ? { description: node.description } : {}, ...node.when ? { when: node.when } : {}, children }));
}
function plainFields(owned) {
  return owned.map(({ target, param, value }) => fieldOf(target, param, value));
}
function inspectorModel(info, saved, selection, options2 = {}) {
  const project = withDefaultCover(saved, info);
  const cover = selection.sheet === coverInstance;
  const sheetState = sheetIn(project, selection.sheet);
  const split = !!sheetState?.split;
  const sheet2 = { id: selection.sheet, ...selection.page && !cover ? { page: selection.page } : {}, cover };
  const template = sheetTemplate(info, selection.sheet);
  const layouts = template.spreads;
  const state = !sheetState ? void 0 : cover ? sheetState : split && !selection.page ? void 0 : !split && selection.page ? void 0 : scopeSpread(sheetState, selection.page);
  const definition = state?.definition ? state.definition : void 0;
  const layout2 = definition === void 0 ? void 0 : own5(layouts, definition);
  const problem = !sheetState ? cover ? "no-layout" : "missing-sheet" : !cover && split && !selection.page ? "page-required" : !cover && !split && selection.page ? "no-such-page" : !state || definition === void 0 ? "no-layout" : !layout2 ? "unknown-layout" : void 0;
  const model = {
    sheet: { id: sheet2.id, ...sheet2.page ? { page: sheet2.page } : {}, cover, split, ...definition !== void 0 ? { layout: definition } : {}, ...problem ? { problem } : {} },
    readOnly: !!options2.readOnly,
    sections: []
  };
  const sections = model.sections;
  if (state && layout2 && definition !== void 0) {
    const familyId = cover ? void 0 : pickerFamily(layouts, definition, info.layoutFamilies);
    const declared = familyId === void 0 ? void 0 : info.layoutFamilies[familyId];
    if (familyId !== void 0 && declared) {
      const axes = pickerAxes(declared);
      const tagOf = (id2, tag) => String(layouts[id2]?.variant?.[tag]);
      model.family = { id: familyId, label: declared.label, component: !!declared.picker?.component, axes: axes.map((axis) => {
        const { options: choices, shown: shown2 } = axisOptions(layouts, familyId, definition, axis, axes);
        return {
          family: familyId,
          label: axis.label,
          tag: axis.tag,
          ...shown2 !== void 0 && layouts[shown2]?.variant?.[axis.tag] !== void 0 ? { current: tagOf(shown2, axis.tag) } : {},
          options: choices.map(({ value, label: label4 }) => ({ value: tagOf(value, axis.tag), label: label4, definition: value }))
        };
      }) };
    }
    const exclude = [...options2.onPage ?? [], ...editorSpreadSettings(layout2)];
    const values2 = resolveParams(layout2.parameters, state.params);
    const nodes = nodesOf(controlTree(layout2.parameters, layout2.controls, exclude), (key) => parameterAddress(sheet2, { scope: "spread", key }), values2);
    if (nodes.length) sections.push({ id: "layout", kind: cover ? "cover" : "layout", title: cover ? "Cover settings" : sheet2.page ? "Page settings" : "Spread settings", nodes, values: values2 });
    const owner2 = selection.owner;
    const declaredOwner = !owner2 ? void 0 : owner2.type === "element" ? own5(layout2.elements, owner2.id) : boxDeclaration(layout2, state, owner2.id, { beyondMax: true });
    const paths = selection.edits ?? (owner2 && declaredOwner ? ownerEditPaths(owner2.type, owner2.id, declaredOwner.parameters) : []);
    const targets = paths.map((path) => resolveEditPath(template, definition, path, sheet2.page, state)).filter((target) => !!target && !editorOwns(layout2.elements, target));
    const marked = [];
    for (const block of blocksOf(targets, template, state)) {
      if (block.kind === "bare") {
        const { target } = block;
        marked.push(fieldOf(parameterAddress(sheet2, target), target.param, readEdit(project, sheetState, target)));
        continue;
      }
      const byKey = new Map(block.targets.map((item) => [item.key, item]));
      const owned = nodesOf(block.tree, (key) => byKey.has(key) ? parameterAddress(sheet2, byKey.get(key)) : void 0, block.values, block.bar);
      if (owned.length) sections.push({ id: block.scope + ":" + block.owner, kind: block.scope, title: block.label, nodes: owned, values: block.values });
    }
    if (marked.length) sections.push({ id: "marked", kind: "marked", title: "On the page", nodes: marked, values: {} });
  }
  const documentValues = resolveParams(info.parameters, project.params);
  const documentNodes = nodesOf(controlTree(info.parameters, info.controls, editorOwnedDocument(info)), (key) => ({ scope: "document", key }), documentValues);
  if (documentNodes.length) sections.push({ id: "document", kind: "document", title: "Book settings", nodes: documentNodes, values: documentValues });
  for (const [id2, editor] of Object.entries(info.editors ?? {})) {
    const owned = [...new Set(editor.parameters)].filter((key) => Object.hasOwn(info.parameters, key)).map((key) => ({ param: info.parameters[key], target: { scope: "document", key }, value: documentValues[key] }));
    if (owned.length) sections.push({ id: "document-editor:" + id2, kind: "editor-fallback", title: editor.label ?? id2, nodes: plainFields(owned), values: documentValues, editor: { kind: "document", id: id2 } });
  }
  const element2 = state && layout2 && selection.owner?.type === "element" ? own5(layout2.elements, selection.owner.id) : void 0;
  if (state && layout2 && element2?.editor) {
    const id2 = selection.owner.id;
    const values2 = resolveParams(element2.parameters, state.elements[id2]?.params ?? {});
    const layoutValues = resolveParams(layout2.parameters, state.params);
    const owned = [
      ...[...new Set(element2.editor.parameters)].filter((key) => Object.hasOwn(element2.parameters, key)).map((key) => ({ param: element2.parameters[key], target: parameterAddress(sheet2, { scope: "element", owner: id2, key }), value: values2[key] })),
      ...[...new Set(element2.editor.spread ?? [])].filter((key) => Object.hasOwn(layout2.parameters, key)).map((key) => ({ param: layout2.parameters[key], target: parameterAddress(sheet2, { scope: "spread", key }), value: layoutValues[key] }))
    ];
    if (owned.length) sections.push({
      id: "element-editor:" + id2,
      kind: "editor-fallback",
      title: element2.editor.label ?? element2.label,
      nodes: plainFields(owned),
      // The values of both scopes the fields are of, the element's own first in line where a key is in both.
      values: { ...Object.fromEntries((element2.editor.spread ?? []).filter((key) => Object.hasOwn(layoutValues, key)).map((key) => [key, layoutValues[key]])), ...values2 },
      editor: { kind: "element", id: id2 }
    });
  }
  return model;
}

// src/frontmatter.ts
import { parseDocument as parseDocument3 } from "yaml";
var OPEN = /^\uFEFF?---[ \t]*$/;
var CLOSE = /^(?:---|\.\.\.)[ \t]*$/;
var LOOKS_LIKE_YAML = /^\s*(?:[A-Za-z0-9_"'][^:\n]*:(?:\s|$)|-\s)/;
var blank = (text3) => text3.replace(/[^\r\n]/g, " ");
function splitFrontmatter(source) {
  const lines = source.split("\n");
  if (!OPEN.test(lines[0].replace(/\r$/, ""))) return { body: source, meta: null };
  const close = lines.findIndex((line, i) => i > 0 && CLOSE.test(line.replace(/\r$/, "")));
  if (close < 0) return { body: source, meta: null };
  const yaml = lines.slice(1, close).map((line) => line.replace(/\r$/, "")).join("\n");
  const end = lines.slice(0, close + 1).join("\n").length;
  const body = blank(source.slice(0, end)) + source.slice(end);
  const intended = yaml.split("\n").find((line) => line.trim())?.match(LOOKS_LIKE_YAML) != null || !yaml.trim();
  const document = parseDocument3(yaml, { schema: "core", version: "1.2", uniqueKeys: true });
  const problem = document.errors[0];
  if (problem) {
    if (!intended) return { body: source, meta: null };
    const line = (problem.linePos?.[0].line ?? 1) + 1;
    return { body, meta: null, error: { message: problem.message.split("\n")[0].replace(/ at line \d+, column \d+:?$/, ""), line } };
  }
  let value;
  try {
    value = document.toJS({ maxAliasCount: 50 });
  } catch (error) {
    return { body, meta: null, error: { message: error instanceof Error ? error.message : String(error), line: 2 } };
  }
  if (value == null) return { body, meta: {} };
  if (typeof value !== "object" || Array.isArray(value)) {
    if (!intended) return { body: source, meta: null };
    return { body, meta: null, error: { message: "The header must be a list of `key: value` fields.", line: 2 } };
  }
  return { body, meta: plain2(value) };
}
function plain2(value) {
  if (value === null || typeof value === "string" || typeof value === "boolean") return value;
  if (typeof value === "number") return Number.isFinite(value) ? value : null;
  if (Array.isArray(value)) return value.map(plain2);
  if (value instanceof Date) return value.toISOString();
  if (typeof value === "object") return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, plain2(item)]));
  return String(value);
}

// src/layout-preview.ts
function layoutPreviewKey(summary, template, spread) {
  const placed = (item) => shownLayoutStates(item).flatMap(({ page: page2, state }) => Object.entries(state.boxes).flatMap(([box3, { photo, rotation, mirror }]) => photo ? [[page2, box3, photo, rotation, mirror]] : []));
  const selectedStates = storedStates(spread);
  const photos = [.../* @__PURE__ */ new Set([
    ...selectedStates.flatMap(({ state }) => Object.values(state.boxes).flatMap(({ photo }) => photo ? [photo] : [])),
    ...summary.project.spreads.flatMap((item) => placed(item).map(([, , photo]) => photo))
  ])].sort();
  const texts = [...new Set(selectedStates.flatMap(({ state }) => Object.values(state.boxes).flatMap((box3) => box3.text ? [box3.text] : [])))].sort();
  return JSON.stringify([
    summary.folder,
    summary.templateHash ?? summary.id,
    summary.network ?? [],
    template.format,
    spread,
    summary.project.params,
    summary.project.spreads.map((item) => {
      return [item.id, !!item.split, layoutFootprint(item, template.spreads), shownLayoutStates(item).map(({ page: page2, state }) => {
        const layout2 = template.spreads[state.definition];
        return [
          page2,
          state.definition,
          layout2?.span,
          layout2?.declaresAnchors || layout2?.declaresCredits ? state.params : null,
          layout2?.declaresCredits ? [state.elements, state.boxes] : null,
          ...state.sets ? [state.sets] : []
        ];
      }), placed(item), shownLayoutStates(item).flatMap(({ page: page2, state }) => Object.entries(state.boxes).flatMap(([box3, { text: text3 }]) => text3 ? [[page2, box3, text3]] : []))];
    }),
    photos.map((id2) => {
      const photo = summary.photoIndex[id2];
      const source = summary.sources?.["photo:" + id2];
      return [
        id2,
        !!summary.photos[id2],
        summary.photoSizes[id2],
        photo?.title,
        photo?.caption,
        photo?.credit,
        photo?.altText,
        summary.photoRevisions?.[id2] ?? source?.digest ?? summary.id,
        source?.state
      ];
    }),
    texts.map((id2) => [id2, summary.texts[id2]]),
    [...new Set(summary.project.spreads.flatMap((item) => shownLayoutStates(item).flatMap(({ state }) => Object.values(state.boxes).flatMap(({ text: text3 }) => text3 ? [text3] : []))))].sort().map((id2) => [id2, summary.texts[id2] === void 0 ? null : splitFrontmatter(summary.texts[id2]).meta]),
    // file(id) can read any registered file, including one not assigned to the current layout.
    Object.entries(summary.project.files).map(([id2, file]) => [id2, file, summary.sources?.["file:" + id2]?.digest ?? summary.id])
  ]);
}

// src/capture-sentinel.ts
var sentinelStrip = { cellWidth: 8, height: 4, cells: 3 };
var sentinelWidth = sentinelStrip.cellWidth * sentinelStrip.cells;
var hex2 = (rgb2) => rgb2.map((value) => value.toString(16).padStart(2, "0")).join("");
function makeSentinel(random = Math.random) {
  const channel = () => {
    const value = 40 + Math.floor(random() * 60);
    return random() < 0.5 ? value : 255 - value;
  };
  const first = [channel(), channel(), channel()];
  return { first, second: first.map((value) => 255 - value) };
}
var formatSentinel = ({ first, second }) => hex2(first) + "-" + hex2(second);

// src/page-editor.ts
function canSwapPages(sheet2, layouts) {
  if (!sheet2.split) return false;
  return ["left", "right"].every((side) => {
    const definition = sheet2.pages?.[side]?.definition;
    if (!definition) return true;
    const layout2 = Object.hasOwn(layouts, definition) ? layouts[definition] : void 0;
    const opposite2 = side === "left" ? "right" : "left";
    return !!layout2 && layout2.span === "page" && (!layout2.sides || layout2.sides.includes(opposite2));
  });
}

// src/spread-order.ts
function insertionProblem(spreads, position, span, template, sides) {
  if (!hasSingleEnds(template.format)) return void 0;
  const spanOf = (spread, side) => {
    if (!spread) return void 0;
    const { span: span2 } = layoutFootprint(spread, template.spreads);
    return span2 === "page" ? side : span2;
  };
  const first = spanOf(spreads[0], "right"), last = spanOf(spreads.at(-1), spreads.length === 1 ? "right" : "left");
  if (span === "page") {
    if (position === 0 && first !== "right" && (!sides || sides.includes("right"))) return void 0;
    if (spreads.length && position === spreads.length && last !== "left" && (!sides || sides.includes("left"))) return void 0;
    return "A page layout can only open or close this book on a side it allows.";
  }
  if (position === 0) return "The book must open on a single right page, so nothing can go before " + (first === "right" ? "it." : "its first spread.");
  if (position === spreads.length && last === "left") return "The book must close on a single left page, so nothing can go after it.";
  return void 0;
}
function spreadOrder(spreads, id2, target, template) {
  const start = spreads.findIndex((spread) => spread.id === id2);
  if (start < 0 || !Number.isInteger(target) || target < 0 || target >= spreads.length || start === target) return;
  const ordered = [...spreads];
  const [item] = ordered.splice(start, 1);
  ordered.splice(target, 0, item);
  const allowed = (spread, index) => spanAllowedAt(layoutFootprint(spread, template.spreads).span, index, spreads.length, template.format, layoutFootprint(spread, template.spreads).sides);
  const misplaced = new Set(spreads.filter((spread, index) => !allowed(spread, index)).map(({ id: id3 }) => id3));
  if (ordered.some((spread, index) => !allowed(spread, index) && !misplaced.has(spread.id))) return;
  return ordered;
}
function spreadSelectionOrder(spreads, ids, direction, template) {
  const selected = new Set(ids);
  const allowed = (spread, index) => spanAllowedAt(layoutFootprint(spread, template.spreads).span, index, spreads.length, template.format, layoutFootprint(spread, template.spreads).sides);
  const misplaced = new Set(spreads.filter((spread, i) => !allowed(spread, i)).map(({ id: id2 }) => id2));
  const valid4 = (ordered2) => !ordered2.some((spread, i) => !allowed(spread, i) && !misplaced.has(spread.id));
  let ordered = [...spreads];
  if (direction === "up") {
    for (let i = 1; i < ordered.length; i++) if (selected.has(ordered[i].id) && !selected.has(ordered[i - 1].id)) [ordered[i - 1], ordered[i]] = [ordered[i], ordered[i - 1]];
  } else if (direction === "down") {
    for (let i = ordered.length - 2; i >= 0; i--) if (selected.has(ordered[i].id) && !selected.has(ordered[i + 1].id)) [ordered[i + 1], ordered[i]] = [ordered[i], ordered[i + 1]];
  } else {
    const moving = spreads.filter(({ id: id2 }) => selected.has(id2)), remaining = spreads.filter(({ id: id2 }) => !selected.has(id2));
    const last = remaining.length;
    const positions = direction === "start" ? [0] : [last];
    if (last > 1) positions.push(direction === "start" ? 1 : last - 1);
    for (const i of positions) {
      ordered = [...remaining.slice(0, i), ...moving, ...remaining.slice(i)];
      if (valid4(ordered)) break;
    }
  }
  if (!valid4(ordered) || ordered.every((spread, i) => spread.id === spreads[i].id)) return;
  return ordered;
}

// src/spread-commands.ts
function insertionAfter(item, list, template) {
  const position = list.findIndex((entry) => entry.id === item.id);
  const closing = hasSingleEnds(template.format) && list.length > 1 && position === list.length - 1 && layoutFootprint(list[position], template.spreads).span === "page";
  return closing ? position : position + 1;
}
function canSwapPagesOf({ spreads, template, sequence }, id2) {
  const at = spreads.findIndex((item) => item.id === id2);
  return at >= 0 && !!template && hasFacingPages(template.format) && sequence?.spreads[at]?.span === "spread" && canSwapPages(spreads[at], template.spreads);
}

// src/photo-view.ts
var defaultPhotoView = { sort: "capture", group: "none", gapMinutes: 120, showTime: false, showSource: true, textSort: "import" };
var propertyCommands = ["photos-show-lightroom-rating", "photos-show-lightroom-flag", "photos-show-lightroom-color", "photos-show-photos-favorite"];
var photoViewCommands = [
  "photos-sort-capture",
  "photos-sort-name",
  "photos-sort-import",
  "photos-group-none",
  "photos-group-day",
  "photos-gap-30",
  "photos-gap-120",
  "photos-gap-360",
  "photos-gap-custom",
  "photos-show-time",
  "photos-show-source",
  ...propertyCommands
];
function photoDate2(summary, id2) {
  return summary.photoDates?.[id2];
}
function captureWallTime(captured, estimated = false) {
  if (!captured) return void 0;
  if (!estimated) return captured.slice(0, 19);
  const date2 = new Date(captured);
  if (!Number.isFinite(date2.valueOf())) return void 0;
  const pad2 = (value) => String(value).padStart(2, "0");
  return date2.getFullYear() + "-" + pad2(date2.getMonth() + 1) + "-" + pad2(date2.getDate()) + "T" + pad2(date2.getHours()) + ":" + pad2(date2.getMinutes()) + ":" + pad2(date2.getSeconds());
}
function captureMillis(captured, estimated = false) {
  const wall = captureWallTime(captured, estimated);
  const value = wall && Date.parse(wall + "Z");
  return typeof value === "number" && Number.isFinite(value) ? value : void 0;
}
function orderedPhotos(summary, view = defaultPhotoView) {
  const ids = Object.keys(summary.photoIndex);
  if (view.sort === "import") return ids;
  return ids.sort((a, b) => {
    if (view.sort === "capture") {
      const leftDate = photoDate2(summary, a), rightDate = photoDate2(summary, b);
      const left = captureMillis(leftDate?.captured, leftDate?.capturedEstimated), right = captureMillis(rightDate?.captured, rightDate?.capturedEstimated);
      if (left !== void 0 || right !== void 0) return left === void 0 ? 1 : right === void 0 ? -1 : left - right;
      return 0;
    }
    const name3 = (id2) => photoTitle(summary, id2) || summary.photoIndex[id2].path?.split("/").pop() || photoName(summary, id2);
    return name3(a).localeCompare(name3(b), void 0, { numeric: true, sensitivity: "base" });
  });
}
function photoGroups(summary, ids, view) {
  if (view.group === "none") return [{ id: "all", label: "", ids, total: ids.length }];
  const all = orderedPhotos(summary, view);
  const groups = [];
  const byDay = /* @__PURE__ */ new Map();
  const fullDate = new Intl.DateTimeFormat(void 0, { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" });
  const shortDate = new Intl.DateTimeFormat(void 0, { day: "numeric", month: "numeric", timeZone: "UTC" });
  let previous;
  let gap;
  const undated = [];
  for (const id2 of all) {
    const date2 = photoDate2(summary, id2);
    const captured = captureWallTime(date2?.captured, date2?.capturedEstimated), time = captureMillis(captured);
    if (!captured || time === void 0) {
      undated.push(id2);
      continue;
    }
    const day = captured.slice(0, 10);
    const noon = /* @__PURE__ */ new Date(day + "T12:00:00Z");
    let group;
    if (view.group === "day") {
      group = byDay.get(day) ?? { id: day, label: fullDate.format(noon), compactLabel: shortDate.format(noon), ids: [], total: 0 };
      if (!byDay.has(day)) {
        byDay.set(day, group);
        groups.push(group);
      }
    } else {
      if (!gap || previous === void 0 || Math.abs(time - previous) > view.gapMinutes * 6e4) {
        gap = { id: "gap-" + id2, label: fullDate.format(noon) + " \xB7 " + captured.slice(11, 16), compactLabel: captured.slice(11, 16), ids: [], total: 0 };
        groups.push(gap);
      }
      group = gap;
    }
    group.ids.push(id2);
    group.total++;
    previous = time;
  }
  if (undated.length) groups.push({ id: "undated", label: "No date", ids: undated, total: undated.length });
  const shown2 = new Set(ids);
  return groups.map((group) => ({ ...group, ids: group.ids.filter((id2) => shown2.has(id2)) })).filter((group) => group.ids.length > 0);
}

// src/dialects/obsidian.ts
import { fromMarkdown } from "mdast-util-from-markdown";
var tokens = /%%|==|(!?)\[\[([^[\]\n|]*)(?:\|([^[\]\n]*))?\]\]/g;
function wikilinkText(target, alias) {
  if (alias?.trim()) return alias.trim();
  const [note, ...headings] = target.split("#").map((part) => part.trim());
  return [note, ...headings.filter((heading) => heading && !heading.startsWith("^"))].filter(Boolean).join(" > ");
}
var placeholders = { "\uE000": "%", "\uE001": "=", "\uE002": "*", "\uE003": "_", "\uE004": "" };
var restore = (text3) => text3.replace(/[-]/g, (char) => placeholders[char]);
function inline(children) {
  const pieces = [];
  for (const node of children) {
    if (node.type !== "text") {
      pieces.push({ node });
      continue;
    }
    let last = 0;
    for (const match of node.value.matchAll(tokens)) {
      if (match.index > last) pieces.push({ text: restore(node.value.slice(last, match.index)) });
      last = match.index + match[0].length;
      if (match[0] === "%%" || match[0] === "==") pieces.push({ delimiter: match[0] });
      else if (!match[1]) pieces.push({ text: wikilinkText(restore(match[2]), match[3] === void 0 ? void 0 : restore(match[3])) });
    }
    if (last < node.value.length) pieces.push({ text: restore(node.value.slice(last)) });
  }
  const paired = (delimiter, list) => {
    const at = list.flatMap((piece, i) => "delimiter" in piece && piece.delimiter === delimiter ? [i] : []);
    return { at, unpaired: at.length % 2 ? at[at.length - 1] : -1 };
  };
  const comments = paired("%%", pieces);
  const kept = [];
  let inComment = false;
  pieces.forEach((piece, i) => {
    if (comments.at.includes(i) && i !== comments.unpaired) {
      inComment = !inComment;
      return;
    }
    if (inComment) return;
    kept.push(i === comments.unpaired ? { text: "%%" } : piece);
  });
  const marks2 = paired("==", kept);
  let open9 = false;
  return kept.map((piece, i) => {
    if (!("delimiter" in piece)) return piece;
    if (piece.delimiter === "%%" || i === marks2.unpaired) return { text: piece.delimiter };
    open9 = !open9;
    return open9 ? { open: "mark" } : { close: "mark" };
  });
}
function prepare(body) {
  if (!/%%|\\[%=]|\[\[/.test(body)) return body;
  const code2 = [];
  const collect = (node) => {
    if ((node.type === "code" || node.type === "inlineCode") && node.position) code2.push([node.position.start.offset, node.position.end.offset]);
    else if ("children" in node) node.children.forEach(collect);
  };
  collect(fromMarkdown(body));
  const inCode = (at2) => code2.some(([start, end]) => at2 >= start && at2 < end);
  const chars = body.split("");
  for (const match of body.matchAll(/\\+(?=%%|==)/g)) {
    const at2 = match.index + match[0].length - 1;
    if (match[0].length % 2 && !inCode(at2)) {
      chars[at2] = "\uE004";
      chars[at2 + 1] = chars[at2 + 1] === "%" ? "\uE000" : "\uE001";
    }
  }
  for (const match of chars.join("").matchAll(/!?\[\[[^[\]\n]*\]\]/g)) {
    for (let at2 = match.index; at2 < match.index + match[0].length; at2++) {
      if ((chars[at2] === "*" || chars[at2] === "_") && !inCode(at2)) chars[at2] = chars[at2] === "*" ? "\uE002" : "\uE003";
    }
  }
  const at = [...chars.join("").matchAll(/%%/g)].map((match) => match.index).filter((index) => !inCode(index));
  for (let i = 0; i + 1 < at.length; i += 2) {
    const [start, end] = [at[i], at[i + 1] + 2];
    if (chars.slice(start, end).includes("\n")) {
      for (let k = start; k < end; k++) if (chars[k] !== "\n" && chars[k] !== "\r") chars[k] = " ";
    }
  }
  return chars.join("");
}
var calloutMarker = /^\[!([^\]\s]+)\][+-]?[ \t]*/;
function quote(node) {
  const first = node.children[0];
  const lead = first?.type === "paragraph" ? first.children[0] : void 0;
  const marker = lead?.type === "text" ? calloutMarker.exec(lead.value) : null;
  if (!marker || first?.type !== "paragraph" || lead?.type !== "text") return;
  const children = [{ ...lead, value: lead.value.slice(marker[0].length) }, ...first.children.slice(1)];
  const split = children.findIndex((child) => child.type === "break" || child.type === "text" && child.value.includes("\n"));
  let title = children, body = [];
  if (split >= 0 && children[split].type === "break") {
    title = children.slice(0, split);
    body = children.slice(split + 1);
    if (body[0]?.type === "text") body[0] = { ...body[0], value: body[0].value.replace(/^\n/, "") };
  } else if (split >= 0) {
    const text3 = children[split];
    const cut = text3.value.indexOf("\n");
    title = [...children.slice(0, split), { type: "text", value: text3.value.slice(0, cut) }];
    body = [{ type: "text", value: text3.value.slice(cut + 1) }, ...children.slice(split + 1)];
  }
  const filled = (list) => list.some((child) => child.type !== "text" || child.value.trim());
  const titled = filled(title) ? { type: "paragraph", children: title, ...node.position ? { position: node.position } : {} } : void 0;
  return { attributes: { "data-callout": marker[1].toLowerCase() }, children: [
    // The title stays with the paragraph after it, as a heading does.
    ...titled ? [{ node: titled, attributes: { "data-callout-title": "", "data-keep-next": "" } }] : [],
    ...filled(body) ? [{ node: { ...first, children: body } }] : [],
    ...node.children.slice(1).map((child) => ({ node: child }))
  ] };
}
var printed = (text3) => text3.replace(/%%[\s\S]*?%%/g, " ").replace(/!\[\[[^[\]\n]*\]\]/g, " ").replace(/\[\[([^[\]\n|]*)(?:\|([^[\]\n]*))?\]\]/g, (_, target, alias) => wikilinkText(target, alias)).replace(/==([^\n]*?)==/g, "$1").replace(/^(\s*>\s*)\[![^\]\s]+\][+-]?/gm, "$1");
var obsidian2 = { id: "obsidian", label: "Obsidian", prepare, text: restore, inline, quote, printed };

// src/dialects/index.ts
var dialects = [obsidian2];
var dialectOf = (id2) => id2 === void 0 ? void 0 : dialects.find((dialect) => dialect.id === id2);
var textDialect = (texts, id2) => dialectOf(textDialectId(texts[id2]));

// src/source-items.ts
var fileName2 = (path) => sourceFileName(path);
var printed2 = (text3, dialect) => dialect?.printed?.(text3) ?? text3;
var words = (source, dialect) => printed2(splitFrontmatter(source).body, dialect).split(/\s+/).filter((word) => /[\p{L}\p{N}]/u.test(word)).length;
function excerpt(source, dialect) {
  const { body, meta } = splitFrontmatter(source);
  const lines = printed2(body, dialect).split("\n").map((line) => line.trim()).filter(Boolean);
  const title = typeof meta?.title === "string" && meta.title.trim() ? meta.title.trim() : void 0;
  const leading = /^#{1,6}\s/.test(lines[0] ?? "") ? lines[0].replace(/^#+\s*/, "") : void 0;
  const heading = leading ?? title;
  const start = (leading === void 0 ? lines : lines.slice(1)).map((line) => line.replace(/^#{1,6}\s+/, "").replace(/^(?:>\s*)+/, "")).join(" ").replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1").replace(/[*_`#]|^[-+]\s/g, "").replace(/\s+/g, " ").trim().slice(0, 4096);
  return { heading, body: start, meta };
}
function sourceList(summary, kind, view) {
  return kind === "photo" ? photoGroups(summary, orderedPhotos(summary, view), view ?? defaultPhotoView).flatMap((group) => group.ids).map((id2) => ({ id: id2, title: photoName(summary, id2), path: summary.photoIndex[id2].path ?? "" })) : orderedTexts(Object.entries(summary.project.texts).map(([id2, path]) => ({ id: id2, title: fileName2(path), path: sourcePath(path) })), view);
}
function orderedTexts(texts, view) {
  return view?.textSort === "name" ? texts.sort((a, b) => a.title.localeCompare(b.title, void 0, { numeric: true, sensitivity: "base" })) : texts;
}
function sourceTitle(summary, kind, id2) {
  if (kind === "photo") return photoName(summary, id2);
  const source = summary.texts[id2];
  return (source !== void 0 ? excerpt(source, textDialect(summary.project.texts, id2)).heading : void 0) ?? (summary.project.texts[id2] ? fileName2(summary.project.texts[id2]) : id2);
}

// src/photo-filter.ts
function stripSource(summary, kind, id2) {
  if (kind === "text") {
    const ref = summary.project.texts[id2];
    return ref === void 0 ? void 0 : sourceLinked(ref) ? "linked" : "package";
  }
  const entry = summary.photoIndex[id2];
  return entry ? readLocator(entry)?.provider : void 0;
}

// mac/service/backend.ts
var root2 = fileURLToPath2(new URL("../../", import.meta.url));
var productionCsp = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data:";
sharp2.cache(false);
sharp2.concurrency(1);
var contentTypesByExt = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".gif": "image/gif",
  ".css": "text/css; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".html": "text/html; charset=utf-8",
  ".svg": "image/svg+xml",
  ".woff": "font/woff",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
  ".otf": "font/otf"
};
var bookChanged2 = "The book changed. Try again using the current book.";
function result(status, body, headers = {}) {
  const bytes = Buffer.isBuffer(body) ? body : Buffer.from(body, "utf8");
  return { status, headers: { ...headers }, body: bytes };
}
function notFound(message2 = "Not found.") {
  return result(404, message2, { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" });
}
function createServiceContext(options2 = {}) {
  return serviceContext(openBook, options2);
}
var oneBook;
async function createNodeBackend({ userData, book = process.env.IMAGEFLOW_BOOK, edit = editFromEnvironment(), ...options2 } = {}) {
  if (!oneBook?.shares(userData)) oneBook = createServiceContext({ userData, closeWhenEmpty: true });
  return await oneBook.openBook({ book, edit, ...options2 });
}
function editFromEnvironment() {
  const edit = process.env.IMAGEFLOW_EDIT;
  if (!edit) return void 0;
  if (process.env.IMAGEFLOW_EDIT_LAUNCH === "1") return edit;
  console.error("ImageFlow document service ignores IMAGEFLOW_EDIT without `node mac/run.mjs --edit PATH`: " + edit);
  return void 0;
}
async function openBook(host, { dist = join32(root2, "dist"), book: copied, edit, templates: reader2, app }) {
  if (copied && edit) throw new Error("Choose a book to copy (IMAGEFLOW_BOOK) or to edit in place (IMAGEFLOW_EDIT), not both.");
  const source = copied ? resolve9(copied) : void 0;
  if (source && !(await stat17(source).catch(() => void 0))?.isDirectory()) throw new Error("IMAGEFLOW_BOOK is not a book folder: " + source);
  const pages = app ?? await host.playwright();
  const work = await mkdtemp11(join32(tmpdir3(), "imageflow-document-service-"));
  let workspace;
  let releaseLock;
  let shared;
  const removeWork = async () => {
    await workspace?.cleanup().catch((error) => console.error("ImageFlow document service could not clean its workspace:", errorMessage3(error)));
    await rmdir4(join32(work, "workspaces")).catch(() => {
    });
    await rmdir4(work).catch(() => {
    });
  };
  const unlock = async () => {
    const release = releaseLock;
    releaseLock = void 0;
    await release?.().catch((error) => console.error("ImageFlow document service:", errorMessage3(error)));
  };
  const templateFrames = reader2 ? void 0 : pages.frames();
  const renderer2 = pages.renderer(() => ({ origin: renderOrigin2, secret: renderSecret, cookieName: renderCookie }));
  const templates = reader2 ?? createTemplateReader({ frames: templateFrames, dist });
  let loaded3;
  let bookFolder;
  let cache;
  let leaveFolders;
  try {
    shared = host.join();
    workspace = await createProjectWorkspace({
      workRoot: work,
      ...edit ? { projectFolder: edit } : source ? { copyFolder: source } : { bookName: "Along the coast" }
    });
    ({ bookFolder, cache } = workspace);
    const persistent = workspace.mode === "persistent";
    if (persistent) releaseLock = await acquireProjectLock(bookFolder);
    leaveFolders = await keepBookIn(bookFolder, {
      sourceCache: workspace.sourceCache,
      ...persistent ? {} : { persistence: workspace.persistence, sourceAccess: join32(workspace.root, "source-access") }
    });
    await shared.startBridge();
    loaded3 = await loadProject(bookFolder, cache, false, false, { previews: "none" });
  } catch (error) {
    await templateFrames?.close().catch(() => {
    });
    await shared?.closing();
    if (leaveFolders) await SourceStore.release(bookFolder).catch(() => {
    });
    if (releaseLock) await AssetFacts.release(bookFolder).catch(() => {
    });
    await unlock();
    leaveFolders?.();
    await removeWork();
    await shared?.left();
    throw error;
  }
  const session = new ProjectSession(loaded3);
  const photoScope = randomUUID17();
  const photoEpoch = 0;
  const photoRoute = { scope: photoScope, epoch: photoEpoch };
  const photoScopes = /* @__PURE__ */ new Map();
  const previewPictures2 = new PreviewPictureCache().view(randomUUID17());
  const renders = /* @__PURE__ */ new Map();
  const network = /* @__PURE__ */ new Map();
  let activeId = "";
  let editorOrigin = "";
  let renderOrigin2 = "";
  let renderSecret = "";
  let renderCookie = "";
  let closed = false;
  let jobListener;
  photoScopes.set(photoScope, (photoId, key) => {
    const current = session.book.photos.get(photoId);
    if (current?.key === key) return current;
    for (const snapshot of renders.values()) {
      const photo = snapshot.book.photos.get(photoId);
      if (photo?.key === key) return photo;
    }
    return void 0;
  });
  const watcher = new ProjectWatcher({
    // A new object for every published revision.
    revision: () => renders.get(activeId),
    closing: () => closed,
    gone: () => closed,
    busy: () => pendingMutations > 0,
    claim,
    inputs: () => session.inputs,
    load: loadBook,
    adopt(book) {
      adoptBook(book);
      return summary();
    },
    notify: publishOutsideChange
  });
  const sinceOutsideChange = /* @__PURE__ */ new Set();
  function requireCurrentSheets(revision) {
    if (revision !== void 0 && !sinceOutsideChange.has(revision)) throw new Error(bookChanged2);
  }
  let loads = 0;
  async function loadBook(folder) {
    loads++;
    try {
      const book = await loadProject(folder, cache, false, false, { previews: "none" });
      await prepareNetwork(book);
      return book;
    } finally {
      loads--;
    }
  }
  function adoptBook(book) {
    const { manifests: manifests3 } = session.book;
    if (!book.manifests["project.json"].equals(manifests3["project.json"]) || !book.manifests["photos.json"].equals(manifests3["photos.json"])) sinceOutsideChange.clear();
    session.adoptExternal(book);
    activate(book);
  }
  function publishOutsideChange(change) {
    statusListener?.("projectChanged", change);
    jobListener?.({ kind: "bookChanged", change });
  }
  function activate(book) {
    session.book = book;
    const id2 = randomUUID17();
    activeId = id2;
    sinceOutsideChange.add(id2);
    renders.set(id2, { id: id2, book, mode: "edit", pictureSession: makePictureSession(book) });
    while (renders.size > 24) {
      const oldest = renders.keys().next().value;
      if (oldest === void 0 || oldest === id2) break;
      renders.delete(oldest);
    }
    watcher.published();
    watchLinkedSources(book);
  }
  let linkedWatch;
  let linkedGeneration = 0;
  let linkedTimer;
  const linkedChanges = /* @__PURE__ */ new Set();
  function watchLinkedSources(book) {
    const generation = ++linkedGeneration;
    void (async () => {
      const watched = sourceEntries(book).filter((source2) => book.sources?.[source2.key]?.state !== "unapproved");
      const photos = watched.filter((source2) => source2.kind === "photo" && source2.locator.provider === "linked");
      const linked = watched.filter((source2) => source2.kind !== "photo" && source2.linked);
      const store = photos.length || linked.length ? await SourceStore.forBook(book.folder, cache) : void 0;
      const known = (source2) => book.sources?.[source2.key]?.state === "available" ? store?.observed(source2.key) : void 0;
      const files = linked.map((source2) => ({ id: source2.key, source: source2, known: known(source2) }));
      const refs = photos.map((source2) => {
        const revision = known(source2);
        return { id: source2.id, locator: source2.locator, known: revision ? { revision } : void 0 };
      });
      const signature = JSON.stringify([files, refs]);
      if (closed || generation !== linkedGeneration || signature === linkedWatch?.signature) return;
      linkedWatch?.stop();
      const changed = (paths) => {
        for (const path of paths) {
          session.inputs.invalidate(path);
          linkedChanges.add(path);
        }
        scheduleLinkedReload();
      };
      const stops = [
        watchLinkedFiles(book.folder, files, (keys) => changed(keys.map((key) => "@" + key.replace(":", "/")))),
        ...refs.length ? [linkedProvider.watch(book.folder, refs, (ids) => changed(ids.map((id2) => "@photo/" + id2)))] : []
      ];
      linkedWatch = { signature, stop: () => stops.forEach((stop) => stop()) };
    })().catch((error) => publishOutsideChange({ error: errorMessage3(error) }));
  }
  function scheduleLinkedReload() {
    clearTimeout(linkedTimer);
    linkedTimer = setTimeout(() => void serializedMutation(async () => {
      if (closed || !linkedChanges.size) return;
      const quiet = [...linkedChanges].every((path) => path.startsWith("@photo/"));
      linkedChanges.clear();
      publishOutsideChange({ building: true, ...quiet ? { photos: true, quiet: true } : {} });
      try {
        adoptBook(await loadBook(bookFolder));
        publishOutsideChange({ value: summary() });
      } catch (error) {
        publishOutsideChange({ error: errorMessage3(error) });
      }
    }).catch(() => {
    }), 220);
  }
  activate(session.book);
  watcher.watch(session.book.folder);
  function originsFor(book) {
    return network.get(book.templateHash ?? "") ?? [];
  }
  function makePictureSession(book) {
    return {
      book: { templateHash: book.templateHash },
      pictures: previewPictures2,
      network: () => originsFor(book)
    };
  }
  const nativePhotos = photosLibrary();
  const imageioLoaded = !!nativePhotos && typeof nativePhotos.rendition === "function" && typeof nativePhotos.decode === "function";
  console.error("ImageFlow document service photo decoder: " + (imageioLoaded ? "ImageIO native photos addon" : "sharp (serialized decodes)"));
  let statusListener;
  async function loadTemplateInfo(book) {
    const info = await templates.info(book);
    let pages2 = 0;
    try {
      pages2 = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format).count;
    } catch {
    }
    return { info, pages: pages2 };
  }
  const completions = /* @__PURE__ */ new WeakMap();
  async function shown2(book) {
    const kept = completions.get(book);
    if (kept) return kept;
    let view = book;
    try {
      const { info } = await loadTemplateInfo(book);
      const project = withDefaultCover(book.project, info);
      if (project !== book.project) view = { ...book, project };
    } catch {
    }
    completions.set(book, view);
    return view;
  }
  async function editableFiles() {
    const book = await shown2(session.book);
    return structuredClone({ project: book.project, photoIndex: book.photoIndex });
  }
  async function saveBook(files, label4) {
    const saved = session.book.project;
    try {
      const { info } = await loadTemplateInfo(session.book);
      files = { ...files, project: storedCover(withDefaultCover(files.project, info), saved, info) };
    } catch {
    }
    if (JSON.stringify(files.project) === JSON.stringify(saved) && JSON.stringify(files.photoIndex) === JSON.stringify(session.book.photoIndex)) return session.book;
    return session.save(files, label4);
  }
  const sheetTitleCache = /* @__PURE__ */ new WeakMap();
  function sheetTitles(book) {
    let titles = sheetTitleCache.get(book);
    if (!titles) {
      const reading = templates.titles(book).catch((error) => {
        console.error("ImageFlow document service could not read the sheet titles:", errorMessage3(error));
        if (!templateFault(error) && sheetTitleCache.get(book) === reading) sheetTitleCache.delete(book);
        return {};
      });
      titles = reading;
      sheetTitleCache.set(book, titles);
    }
    return titles;
  }
  function emitBookStatus(payload) {
    statusListener?.("bookStatus", payload);
  }
  async function requestBookStatus(project) {
    if (project !== activeId) return;
    try {
      const { info, pages: pages2 } = await loadTemplateInfo(session.book);
      if (project !== activeId) return;
      const status = {
        state: "ready",
        template: info,
        pages: pages2,
        units: [],
        errors: [],
        warnings: [],
        flow: {},
        anchors: []
      };
      emitBookStatus({ project, type: "template", template: info });
      emitBookStatus({ project, type: "status", status });
      emitBookStatus({ project, type: "pictures", pending: 0, errors: [] });
    } catch (error) {
      if (project !== activeId) return;
      emitBookStatus({ project, type: "status", status: { state: "error", message: errorMessage3(error) } });
      emitBookStatus({ project, type: "pictures", pending: 0, errors: [] });
    }
  }
  function summary() {
    return {
      ...projectSummary(session.book, activeId, { scope: photoScope, epoch: photoEpoch }),
      handle: session.handle,
      history: session.history,
      network: [...originsFor(session.book)]
    };
  }
  function emitProjectChanged() {
    statusListener?.("projectChanged", { value: summary() });
  }
  function historyMetadata() {
    const history2 = session.history;
    return {
      canUndo: !!history2.undo,
      canRedo: !!history2.redo,
      ...history2.undo ? { undo: history2.undo } : {},
      ...history2.redo ? { redo: history2.redo } : {},
      ...history2.reset ? { reset: history2.reset } : {}
    };
  }
  function sidebarResult(sheet2, sidebar, changed, affectedSpreadIDs) {
    const problem = undescribed.get(sidebar);
    return {
      sheet: sheet2,
      sidebar,
      changed,
      revision: activeId,
      affectedSpreadIDs,
      history: historyMetadata(),
      ...problem === void 0 ? {} : { message: problem }
    };
  }
  function coverLayoutsOf(info) {
    return coverLayoutsFor(info.coverLayouts, info.formatId);
  }
  function coverAvailable(project, info, interiorPages) {
    if (!Object.keys(coverLayoutsOffered(project, info)).length) return false;
    try {
      const cover = info.coverFormats && Object.hasOwn(info.coverFormats, info.formatId) ? info.coverFormats[info.formatId] : void 0;
      return resolveCover({ interior: info.format, cover }, interiorPages).status !== "unavailable";
    } catch {
    }
    return false;
  }
  let coverListed = false;
  async function sheetIds(saved) {
    const book = await shown2(saved);
    let available = coverListed;
    try {
      const { info } = await loadTemplateInfo(book);
      const pages2 = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format).count;
      available = coverListed = coverAvailable(book.project, info, pages2) && !!book.project.cover;
    } catch {
    }
    return [...available ? [".cover"] : [], ...book.project.spreads.map((spread) => spread.id)];
  }
  function sidebarBook(book, info, pages2) {
    const spreads = book.project.spreads.length;
    const layouts = coverLayoutsOf(info);
    const coverLabel = book.project.cover && Object.hasOwn(layouts, book.project.cover.definition) ? layouts[book.project.cover.definition].label : null;
    const cover = coverAvailable(book.project, info, pages2) && book.project.cover ? "laid-out" : "none";
    return { title: book.project.title, pages: pages2, spreads, cover, coverLabel };
  }
  function fixedEndAt(info, sequence, at) {
    return hasSingleEnds(info.format) && ["left", "right"].includes(sequence.spreads[at]?.span ?? "");
  }
  let described;
  const undescribed = /* @__PURE__ */ new WeakMap();
  async function sidebarAsDescribed(book, last) {
    const ids = await sheetIds(book);
    const { spreads } = book.project;
    const layouts = ids.map((id2) => {
      const spread = spreads[spreadIndexById(spreads, id2)];
      return { current: (spread?.split ? scopeSpread(spread, "left")?.definition : spread?.definition) || null, choices: [] };
    });
    const labels = ids.map((id2, index) => {
      const at = last.ids.indexOf(id2);
      const name3 = at >= 0 && last.layouts?.[at]?.current === layouts[index].current ? last.labels?.[at]?.name : void 0;
      return { pages: at === index ? last.labels?.[at]?.pages ?? "" : "", name: name3 ?? layouts[index].current ?? "" };
    });
    const none = ids.map(() => false);
    const history2 = historyMetadata();
    return {
      ids,
      movable: none,
      swappable: none,
      labels,
      layouts,
      actions: ids.map(() => ({ add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false })),
      ...last.book ? { book: { ...last.book, title: book.project.title, spreads: spreads.length } } : {},
      canUndo: history2.canUndo,
      canRedo: history2.canRedo
    };
  }
  async function sidebarMetadata(required = false) {
    const book = await shown2(session.book);
    let info;
    try {
      ({ info } = await loadTemplateInfo(book));
    } catch (error) {
      if (required || !described) throw error;
      console.error("ImageFlow document service could not read the template:", errorMessage3(error));
      const state = await sidebarAsDescribed(book, described);
      undescribed.set(state, errorMessage3(error));
      return state;
    }
    const spreads = book.project.spreads;
    const ids = await sheetIds(book);
    const coverCount = ids[0] === ".cover" ? 1 : 0;
    const sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
    const movable = ids.map((id2, sheetIndex) => {
      if (sheetIndex < coverCount) return false;
      const start = spreadIndexById(spreads, id2);
      if (start < 0) return false;
      for (let target = 0; target < spreads.length; target++) {
        if (target !== start && spreadOrder(spreads, id2, target, info)) return true;
      }
      return false;
    });
    const swappable = ids.map((id2, sheetIndex) => sheetIndex >= coverCount && canSwapPagesOf({ spreads, template: info, sequence }, id2));
    const bookInfo3 = sidebarBook(book, info, sequence.count);
    const titles = await sheetTitles(book);
    const labels = ids.map((id2, sheetIndex) => {
      if (sheetIndex < coverCount) {
        return { pages: "Cover", name: bookInfo3.coverLabel ?? "" };
      }
      const spread = spreads[spreadIndexById(spreads, id2)];
      return {
        pages: pageLabel(sequence.spreads[sheetIndex - coverCount]?.page ?? {}),
        name: !spread ? "" : (Object.hasOwn(titles, id2) ? titles[id2] : void 0) ?? sheetLayoutLabel(info.spreads, spread) ?? spread.definition ?? "Spread " + (sheetIndex - coverCount + 1)
      };
    });
    const actions = ids.map((id2, sheetIndex) => {
      if (sheetIndex < coverCount) return { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false };
      const at = spreadIndexById(spreads, id2);
      if (at < 0) return { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false };
      const anchor = spreads[at];
      const add = editorLayoutsAt(
        info.spreads,
        info.format,
        { index: insertionAfter(anchor, spreads, info), count: spreads.length + 1 }
      ).length > 0;
      return {
        add,
        duplicate: !fixedEndAt(info, sequence, at),
        delete: true,
        up: !!spreadSelectionOrder(spreads, [id2], "up", info),
        down: !!spreadSelectionOrder(spreads, [id2], "down", info),
        start: !!spreadSelectionOrder(spreads, [id2], "start", info),
        end: !!spreadSelectionOrder(spreads, [id2], "end", info)
      };
    });
    const layouts = ids.map((id2, sheetIndex) => {
      const at = spreadIndexById(spreads, id2);
      const spread = spreads[at];
      if (sheetIndex < coverCount || !spread) return { current: null, choices: [] };
      const page2 = spread.split ? "left" : void 0;
      const choices = editorLayoutPreviews(info.spreads, spread, info.layoutFamilies ?? {}, info.format, { index: at, count: spreads.length }, page2).map((choice) => ({ id: choice, label: info.spreads[choice].label }));
      return { current: (spread.split ? scopeSpread(spread, "left")?.definition : spread.definition) || null, choices };
    });
    const history2 = historyMetadata();
    return described = {
      ids,
      movable,
      swappable,
      labels,
      actions,
      layouts,
      book: bookInfo3,
      canUndo: history2.canUndo,
      canRedo: history2.canRedo
    };
  }
  function spreadIndexById(spreads, id2) {
    return spreads.findIndex((spread) => spread.id === id2);
  }
  async function sidebarCommand(request) {
    if (!request || typeof request !== "object") throw new Error("Invalid sidebar request.");
    const op = request.op;
    if (op !== "move" && op !== "swap" && op !== "undo" && op !== "redo" && op !== "state" && op !== "add" && op !== "duplicate" && op !== "delete" && op !== "start" && op !== "end" && op !== "format") throw new Error("Unknown sidebar action.");
    const sheet2 = request.sheet;
    const idsBefore = await sheetIds(session.book);
    if (!Number.isInteger(sheet2) || sheet2 < 0 || sheet2 >= idsBefore.length) throw new Error("Invalid spread.");
    const sheetIndex = sheet2;
    if (op === "state") {
      return sidebarResult(sheetIndex, await sidebarMetadata(!request.saved), false, []);
    }
    if (typeof request.spread !== "string" || request.spread !== idsBefore[sheetIndex]) {
      throw new Error("The book changed. Refresh the sidebar and try again.");
    }
    const sourceId = request.spread;
    const coverCount = idsBefore[0] === ".cover" ? 1 : 0;
    if (sheetIndex < coverCount && op !== "undo" && op !== "redo" && op !== "format") {
      throw new Error("The cover is not one of the spreads.");
    }
    if (op === "format") return await changeFormatCommand(request.format, sourceId, sheetIndex, idsBefore);
    if (op === "start" || op === "end") {
      const { info } = await loadTemplateInfo(session.book);
      const files = await editableFiles();
      const ordered = spreadSelectionOrder(files.project.spreads, [sourceId], op, info);
      if (!ordered) throw new Error("This spread cannot move to the " + (op === "start" ? "start" : "end") + " of the book.");
      files.project.spreads = ordered;
      const next2 = await saveBook(files, "Spread moved");
      activate(next2);
      emitProjectChanged();
      const sidebar2 = await sidebarMetadata();
      const selected2 = sidebar2.ids.indexOf(sourceId);
      const affectedSpreadIDs = sidebar2.ids.filter((id2, index) => idsBefore[index] !== id2);
      return sidebarResult(selected2 >= 0 ? selected2 : sheetIndex, sidebar2, true, affectedSpreadIDs);
    }
    if (op === "move") {
      const target = request.target;
      if (!Number.isInteger(target) || target < coverCount || target >= idsBefore.length) {
        throw new Error("Invalid position.");
      }
      if (target === sheetIndex) {
        return sidebarResult(sheetIndex, await sidebarMetadata(), false, []);
      }
      const { info } = await loadTemplateInfo(session.book);
      const files = await editableFiles();
      const ordered = spreadOrder(files.project.spreads, sourceId, target - coverCount, info);
      if (!ordered) {
        throw new Error("This move would put a spread where " + info.format.label + " does not allow it: the book must open on a single right page and close on a single left page, with full spreads between them. Spreads cannot move into or out of those ends.");
      }
      files.project.spreads = ordered;
      const next2 = await saveBook(files, "Spread moved");
      activate(next2);
      emitProjectChanged();
      const sidebar2 = await sidebarMetadata();
      const selected2 = sidebar2.ids.indexOf(sourceId);
      const affectedSpreadIDs = sidebar2.ids.filter((id2, index) => idsBefore[index] !== id2);
      return sidebarResult(selected2 >= 0 ? selected2 : target, sidebar2, true, affectedSpreadIDs);
    }
    if (op === "swap") {
      const { info } = await loadTemplateInfo(session.book);
      const sequence = pageSequence(session.book.project.spreads.map((spread2) => layoutFootprint(spread2, info.spreads)), info.format);
      if (!canSwapPagesOf({ spreads: session.book.project.spreads, template: info, sequence }, sourceId)) {
        throw new Error("This spread has no pages to swap.");
      }
      const files = await editableFiles();
      const spread = files.project.spreads.find((item) => item.id === sourceId);
      if (!spread) throw new Error("Spread " + sourceId + " does not exist.");
      swapPages(spread);
      const next2 = await saveBook(files, "Pages swapped");
      activate(next2);
      emitProjectChanged();
      const sidebar2 = await sidebarMetadata();
      const selected2 = sidebar2.ids.indexOf(sourceId);
      return sidebarResult(selected2 >= 0 ? selected2 : sheetIndex, sidebar2, true, sidebar2.ids.includes(sourceId) ? [sourceId] : []);
    }
    if (op === "add" || op === "duplicate" || op === "delete") {
      return await spreadMutation(op, sourceId, sheetIndex, coverCount, idsBefore);
    }
    const history2 = session.history;
    if (op === "undo" && !history2.undo) throw new Error("Nothing to undo.");
    if (op === "redo" && !history2.redo) throw new Error("Nothing to redo.");
    const next = await session.undo(op);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    const reappeared = sidebar.ids.findIndex((id2) => id2 !== ".cover" && !idsBefore.includes(id2));
    const vanished = idsBefore.findIndex((id2) => id2 !== ".cover" && !sidebar.ids.includes(id2));
    const selected = reappeared >= 0 ? reappeared : vanished >= 0 ? Math.max(0, vanished - 1) : sidebar.ids.indexOf(sourceId);
    const fallback = Math.min(sheetIndex, Math.max(0, sidebar.ids.length - 1));
    return sidebarResult(selected >= 0 ? selected : fallback, sidebar, true, sidebar.ids.slice());
  }
  async function changeFormatCommand(format, sourceId, sheetIndex, idsBefore) {
    if (session.book.readOnly) throw new Error("This book is read-only.");
    const { info } = await loadTemplateInfo(session.book);
    if (typeof format !== "string" || !Object.hasOwn(info.formats, format)) throw new Error("Choose one of the template\u2019s print formats.");
    const files = await editableFiles();
    files.project.format = format;
    files.project = withDefaultCover(files.project, info);
    if (JSON.stringify(files.project) === JSON.stringify((await shown2(session.book)).project)) {
      return sidebarResult(sheetIndex, await sidebarMetadata(), false, []);
    }
    const next = await saveBook(files, "Format changed to " + info.formats[format]);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    const selected = sidebar.ids.indexOf(sourceId);
    return sidebarResult(selected >= 0 ? selected : Math.min(sheetIndex, Math.max(0, sidebar.ids.length - 1)), sidebar, true, sidebar.ids.slice());
  }
  async function spreadMutation(op, sourceId, sheetIndex, coverCount, idsBefore) {
    const spreads = session.book.project.spreads;
    const at = spreadIndexById(spreads, sourceId);
    if (at < 0) throw new Error("Spread " + sourceId + " does not exist.");
    const anchor = spreads[at];
    const { info } = await loadTemplateInfo(session.book);
    const files = await editableFiles();
    let chosenId;
    let label4;
    if (op === "add") {
      const position = { index: insertionAfter(anchor, files.project.spreads, info), count: files.project.spreads.length + 1 };
      const eligible = editorLayoutsAt(info.spreads, info.format, position);
      if (!eligible.length) throw new Error(info.format.label + " has no layout that fits there.");
      const definition = eligible.find((id2) => info.spreads[id2].span === "spread") ?? eligible[0];
      const added = continuedSpread(anchor, info.spreads, info.format, position) ?? newEditorSpread(definition, info.spreads, info.format, position);
      if (!added) throw new Error(info.spreads[definition].label + " does not fit after this spread.");
      const insert = insertionAfter(anchor, files.project.spreads, info);
      const footprint = layoutFootprint(added, info.spreads);
      const problem = insertionProblem(files.project.spreads, insert, footprint.span, info, footprint.sides);
      if (problem) throw new Error(problem);
      files.project.spreads.splice(insert, 0, added);
      chosenId = added.id;
      label4 = "Spread added";
    } else if (op === "duplicate") {
      const sequence = pageSequence(files.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
      if (fixedEndAt(info, sequence, at)) throw new Error("The opening and closing pages cannot be duplicated.");
      const copy = { ...structuredClone(anchor), id: randomUUID17() };
      files.project.spreads = files.project.spreads.flatMap((spread) => spread.id === sourceId ? [spread, copy] : [spread]);
      chosenId = copy.id;
      label4 = "Spread duplicated";
    } else {
      files.project.spreads = files.project.spreads.filter((spread) => spread.id !== sourceId);
      label4 = "Spread deleted";
    }
    const next = await saveBook(files, label4);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    let selected;
    if (chosenId !== void 0) {
      selected = sidebar.ids.indexOf(chosenId);
    } else {
      const following = Math.min(at, Math.max(0, files.project.spreads.length - 1));
      selected = sidebar.ids.length ? Math.min(coverCount + following, sidebar.ids.length - 1) : 0;
    }
    const affectedSpreadIDs = sidebar.ids.filter((id2, index) => idsBefore[index] !== id2);
    return sidebarResult(selected >= 0 ? selected : 0, sidebar, true, affectedSpreadIDs);
  }
  async function sheetAt(saved, sheetIndex) {
    const book = await shown2(saved);
    const ids = await sheetIds(book);
    if (!Number.isInteger(sheetIndex) || sheetIndex < 0 || sheetIndex >= ids.length) return void 0;
    const id2 = ids[sheetIndex];
    const spread = id2 === coverInstance ? coverSheet(book.project.cover) ?? emptyCoverSheet : book.project.spreads[sheetIndex - (ids[0] === coverInstance ? 1 : 0)];
    return spread ? { id: id2, spread } : void 0;
  }
  function coverAspectRatio(info) {
    try {
      const cover = info.coverFormats && Object.hasOwn(info.coverFormats, info.formatId) ? info.coverFormats[info.formatId] : void 0;
      const pages2 = pageSequence(session.book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format).count;
      const resolved = resolveCover({ interior: info.format, cover }, pages2);
      if (resolved.status !== "unavailable") return resolved.geometry.sheet.width / resolved.geometry.sheet.height;
    } catch {
    }
    return resolveFormat(info.format).spreadWidth / resolveFormat(info.format).height;
  }
  function layoutChoicesFor(info, spread, sheetId, page2) {
    if (sheetId === coverInstance) {
      const layouts2 = coverTemplate(info).spreads;
      const ratio = coverAspectRatio(info);
      return Object.keys(layouts2).map((id2) => ({ id: id2, label: layouts2[id2].label, allowed: true, span: "spread", consequence: "", aspectRatio: ratio }));
    }
    const spreads = session.book.project.spreads;
    const index = spreads.findIndex((item) => item.id === sheetId);
    const position = { index, count: spreads.length };
    const layouts = info.spreads;
    const families = info.layoutFamilies ?? {};
    const previews = editorLayoutPreviews(layouts, spread, families, info.format, position, page2, true).sort((a, b) => Number(layouts[b].span === "spread") - Number(layouts[a].span === "spread"));
    const allowed = new Set(editorLayoutChoices(layouts, spread, info.format, position, page2));
    const format = resolveFormat(info.format);
    const familyOf = (id2) => pickerFamily(layouts, id2, families);
    const described2 = /* @__PURE__ */ new Map();
    const consequence = (id2) => {
      if (!described2.has(id2)) {
        let text3 = "";
        try {
          text3 = describeLayoutChange(planLayoutChange(spread, editorLayoutTarget(layouts, id2, info.format, position, page2), layouts));
        } catch {
        }
        described2.set(id2, text3);
      }
      return described2.get(id2);
    };
    const choices = previews.map((id2) => ({
      id: id2,
      label: familyOf(id2) ? families[familyOf(id2)].label : layouts[id2].label,
      allowed: allowed.has(id2),
      span: layouts[id2].span,
      consequence: consequence(id2),
      aspectRatio: layouts[id2].span === "page" ? format.pageWidth / format.height : format.spreadWidth / format.height
    }));
    if (hasFacingPages(info.format) && spanRequiredAt(index, spreads.length, info.format) === "spread") {
      choices.push({
        id: "__blank__",
        label: "Blank page",
        allowed: true,
        span: "page",
        consequence: consequence(void 0),
        aspectRatio: format.pageWidth / format.height
      });
    }
    return choices;
  }
  async function layoutsState2(sheetIndex, requestedPage) {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error("Invalid spread.");
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page2 = isCover ? void 0 : requestedPage ?? (spread.split ? "left" : void 0);
    const current = isCover ? spread.definition || null : spread.split ? scopeSpread(spread, page2 ?? "left")?.definition || null : spread.definition || null;
    const query = new URLSearchParams({ view: "layouts", spread: spreadId, sentinel: formatSentinel(makeSentinel()) });
    if (page2) query.set("page", page2);
    return {
      spreadId,
      page: page2 ?? null,
      current,
      previewKey: layoutPreviewKey(summary(), info, spread),
      batchRenderURL: renderOrigin2 + "/render/" + activeId + "?" + query.toString(),
      choices: layoutChoicesFor(info, spread, spreadId, page2)
    };
  }
  async function switchLayoutCommand(sheetIndex, definition, requestedPage) {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error("Invalid spread.");
    const { id: spreadId, spread } = found;
    const isCover = spreadId === coverInstance;
    const blank2 = definition === "__blank__";
    const target = blank2 ? void 0 : definition;
    const { info } = await loadTemplateInfo(session.book);
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    if (target !== void 0 && !Object.hasOwn(layouts, target)) throw new Error("The template has no layout " + target + ".");
    if (isCover && blank2) throw new Error("The cover has no blank page. Choose one of its layouts.");
    const page2 = isCover ? void 0 : requestedPage ?? (spread.split ? "left" : void 0);
    const files = await editableFiles();
    let label4;
    if (isCover) {
      if (files.project.cover) files.project.cover.definition = target;
      else files.project.cover = { definition: target, params: {}, boxes: {}, elements: {} };
      label4 = "Cover layout changed";
    } else {
      const sheet2 = files.project.spreads.find((item) => item.id === spreadId);
      if (!sheet2) throw new Error("Spread " + spreadId + " does not exist.");
      const position = { index: files.project.spreads.indexOf(sheet2), count: files.project.spreads.length };
      const change = editorLayoutTarget(layouts, target, info.format, position, page2);
      if (target === void 0 ? !change.page : !editorLayoutChoices(layouts, sheet2, info.format, position, page2).includes(target)) {
        throw new Error(blank2 ? "The blank page is a choice only on a full facing sheet." : "Layout " + target + " is not allowed on this sheet" + (page2 ? "\u2019s " + page2 + " page" : "") + ".");
      }
      const consequence = describeLayoutChange(switchLayout(sheet2, change, layouts));
      label4 = (target ? layouts[target].label : "Blank page") + (consequence ? " \xB7 " + consequence : "");
    }
    if (JSON.stringify(files.project) === JSON.stringify((await shown2(session.book)).project) && JSON.stringify(files.photoIndex) === JSON.stringify(session.book.photoIndex)) {
      return {
        sheet: sheetIndex,
        sidebar: await sidebarMetadata(),
        changed: false,
        revision: activeId,
        affectedSpreadIDs: [],
        history: historyMetadata(),
        layouts: await layoutsState2(sheetIndex, requestedPage)
      };
    }
    const next = await saveBook(files, label4);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    const selected = sidebar.ids.indexOf(spreadId);
    const chosen = selected >= 0 ? selected : sheetIndex;
    return {
      sheet: chosen,
      sidebar,
      changed: true,
      revision: activeId,
      affectedSpreadIDs: [spreadId],
      history: historyMetadata(),
      layouts: await layoutsState2(chosen, requestedPage)
    };
  }
  async function layoutsCommand(request) {
    if (!request || typeof request !== "object") throw new Error("Invalid layouts request.");
    const op = request.op;
    if (op !== "state" && op !== "switch") throw new Error("Unknown layouts action.");
    const sheet2 = request.sheet;
    if (!Number.isInteger(sheet2) || sheet2 < 0) throw new Error("Invalid spread.");
    const page2 = request.page === "left" ? "left" : request.page === "right" ? "right" : void 0;
    if (page2 === void 0 && request.page !== void 0) throw new Error("Invalid page.");
    if (op === "state") return await layoutsState2(sheet2, page2);
    const definition = request.definition;
    if (typeof definition !== "string" || !definition) throw new Error("Choose a layout.");
    return await switchLayoutCommand(sheet2, definition, page2);
  }
  const whenOf = (condition3) => condition3 && Object.keys(condition3).length ? Object.fromEntries(Object.entries(condition3).map(([key, expected]) => [key, Array.isArray(expected) ? [...expected] : [expected]])) : null;
  function allOf(a, b) {
    if (!a || !b) return a ?? b;
    const merged = { ...a };
    for (const [key, values2] of Object.entries(b)) merged[key] = Object.hasOwn(merged, key) ? merged[key].filter((value) => values2.includes(value)) : [...values2];
    return merged;
  }
  function inspectorField(scope, key, param, label4, description2, value, when, path) {
    const kind = param.type === "integer" ? "number" : param.type === "list" || param.type === "date" ? "unsupported" : param.type;
    const scalar3 = (item) => kind !== "unsupported" && (typeof item === "string" || typeof item === "number" || typeof item === "boolean") ? item : null;
    return {
      key,
      scope,
      label: label4 ?? param.label,
      description: description2 ?? param.description ?? null,
      kind,
      value: scalar3(value),
      defaultValue: scalar3(param.default),
      ...param.type === "number" || param.type === "integer" ? {
        ...param.min !== void 0 ? { min: param.min } : {},
        ...param.max !== void 0 ? { max: param.max } : {},
        ...(param.step ?? (param.type === "integer" ? 1 : void 0)) !== void 0 ? { step: param.step ?? 1 } : {},
        ...param.unit ? { unit: param.unit } : {}
      } : {},
      ...param.type === "enum" ? { options: param.options.map((option) => ({ value: option, label: param.labels?.[option] ?? option })) } : {},
      ...param.type === "string" && param.multiline ? { multiline: true } : {},
      ...path ? { path } : {},
      when
    };
  }
  function inspectorSections(scope, parameters2, controls2, resolved, exclude, loose, pathPrefix) {
    const sections = [];
    const walk = (items, title, description2, when) => {
      let current;
      let described2 = false;
      const add = (key, detail) => {
        if (!Object.hasOwn(parameters2, key) || exclude.includes(key)) return;
        if (!current) {
          sections.push(current = { title, description: described2 ? null : description2, when, fields: [] });
          described2 = true;
        }
        current.fields.push(inspectorField(
          scope,
          key,
          parameters2[key],
          detail?.label,
          detail?.description,
          resolved[key],
          whenOf(detail?.when),
          pathPrefix ? pathPrefix + key : void 0
        ));
      };
      for (const item of items) {
        if (typeof item === "string") add(item);
        else if ("group" in item) {
          current = void 0;
          walk(item.controls, item.group, item.description ?? null, allOf(when, whenOf(item.when)));
        } else add(item.parameter, item);
      }
    };
    walk(controls2 ?? Object.keys(parameters2), loose, null, null);
    return sections;
  }
  const scalarValues = (values2) => Object.fromEntries(Object.entries(values2).filter((entry) => ["string", "number", "boolean"].includes(typeof entry[1])));
  function inspectorContents(definition, state, page2) {
    if (!definition) return [];
    const current = summary();
    const photoValue = (photo) => {
      if (!photo) return "Empty";
      const title = sourceTitle(current, "photo", photo);
      return title || (current.sources?.["photo:" + photo]?.pending ? "Loading photo\u2026" : "Missing photo");
    };
    const textValue = (text3) => {
      if (!text3) return "No text";
      const reference2 = current.project.texts[text3];
      if (!reference2) return "Missing text";
      return sourceFileName(reference2);
    };
    const items = [];
    for (const [id2, box3] of Object.entries(definition.boxes)) {
      if (box3.type === "photoSet") {
        const keys = setItemKeys(definition, state, id2, { beyondMax: true });
        const max = box3.max;
        items.push({
          id: id2,
          kind: "photoSet",
          label: box3.label,
          page: page2,
          value: keys.length ? String(keys.length) : "Drop photos on the set to add them",
          items: keys.map((key, index) => ({
            id: key,
            kind: "photo",
            label: boxDeclaration(definition, state, key, { beyondMax: true })?.label ?? key,
            value: photoValue(state?.boxes?.[key]?.photo),
            page: page2,
            ...state?.boxes?.[key]?.photo ? { source: state.boxes[key].photo } : {},
            ...max !== void 0 && index >= max ? { overLimit: true } : {}
          }))
        });
      } else if (box3.type === "photo") {
        items.push({
          id: id2,
          kind: "photo",
          label: box3.label,
          value: photoValue(state?.boxes?.[id2]?.photo),
          page: page2,
          ...state?.boxes?.[id2]?.photo ? { source: state.boxes[id2].photo } : {}
        });
      } else if (box3.type === "markdown") {
        items.push({
          id: id2,
          kind: "markdown",
          label: box3.label,
          value: textValue(state?.boxes?.[id2]?.text),
          page: page2,
          ...state?.boxes?.[id2]?.text ? { source: state.boxes[id2].text } : {}
        });
      }
    }
    for (const [id2, element2] of Object.entries(definition.elements)) {
      items.push({
        id: id2,
        kind: "element",
        label: element2.label,
        page: page2,
        value: element2.editor ? element2.editor.label ?? "Custom editor" : "Settings"
      });
    }
    return items;
  }
  function formatChoices2(info, saved) {
    const options2 = Object.entries(info.formats).map(([id2, label4]) => ({ id: id2, label: label4 }));
    const missing = options2.length > 0 && !!saved && !Object.hasOwn(info.formats, saved) ? saved : null;
    return options2.length > 1 || missing ? { current: missing ?? info.formatId, missing, options: options2 } : null;
  }
  function declaresCaptionSwitches(info) {
    return [...Object.values(info.spreads), ...Object.values(info.coverLayouts ?? {})].some((layout2) => Object.values(layout2.boxes).some((box3) => box3.type !== "markdown" && captionSwitch(box3.parameters) !== void 0));
  }
  function selectedPhotoState2(found, info, page2, state, definition, layouts, selection, documentValues) {
    if (!selection.box) return void 0;
    if (selection.spread && selection.spread !== found.id) return void 0;
    const box3 = selection.box;
    const declared = boxDeclaration(definition, state, box3, { beyondMax: true });
    if (!declared || declared.type !== "photo") return void 0;
    const boxState = state?.boxes?.[box3];
    const boxValues = resolveParams(declared.parameters, boxState?.params ?? {});
    const boxSections = inspectorSections("box", declared.parameters, declared.controls, boxValues, [], null, `boxes.${box3}.`);
    const attachedFields = [];
    const seen = /* @__PURE__ */ new Set();
    const templateForEdit = { parameters: info.parameters, editors: info.editors, spreads: layouts };
    for (const path of selection.attached ?? []) {
      if (seen.has(path) || path.startsWith(`boxes.${box3}.`)) continue;
      seen.add(path);
      if (!state?.definition) continue;
      const target = resolveEditPath(templateForEdit, state.definition, path, page2, state);
      if (!target) continue;
      const value = readEdit(session.book.project, found.spread, target);
      attachedFields.push(inspectorField("attached", target.key, target.param, void 0, void 0, value, null, path));
    }
    const attachedSections = attachedFields.length ? [{ title: null, description: null, when: null, fields: attachedFields }] : [];
    const current = summary();
    const photoId = boxState?.photo;
    const photo = photoId ? { id: photoId, name: current.photoIndex[photoId]?.title || photoId } : null;
    let caption = null;
    if (photoId && Object.hasOwn(current.photoIndex, photoId)) {
      const entry = current.photoIndex[photoId];
      const text3 = Object.hasOwn(entry, "caption") ? entry.caption ?? "" : current.photoProvided?.[photoId]?.caption ?? "";
      const printed3 = declaresCaptionSwitches(info) ? captionSwitch(declared.parameters) !== void 0 : true;
      caption = { text: text3, printed: printed3 };
    }
    return {
      spreadId: found.id,
      page: page2 ?? null,
      box: box3,
      label: declared.label ?? box3,
      readOnly: session.book.readOnly,
      photo,
      caption,
      values: scalarValues(boxValues),
      documentValues: scalarValues(documentValues),
      boxSections,
      attachedSections
    };
  }
  async function inspectorState2(sheetIndex, requestedPage, selection) {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error("Invalid spread.");
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page2 = isCover ? void 0 : requestedPage ?? (spread.split ? "left" : void 0);
    const state = isCover ? spread : scopeSpread(spread, page2);
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    const definition = state?.definition ? layouts[state.definition] : void 0;
    const familyChoices = [];
    const families = info.layoutFamilies ?? {};
    const family = !isCover && state?.definition ? pickerFamily(layouts, state.definition, families) : void 0;
    if (family !== void 0 && state?.definition) {
      const current = state.definition;
      const variant = layouts[current].variant ?? {};
      for (const axis of pickerAxes(families[family])) {
        const options2 = Object.entries(axis.options).flatMap(([value, label4]) => {
          const target = resolveVariant(layouts, family, current, axis.tag, value);
          return target ? [{ value, label: label4, definition: target }] : [];
        });
        if (options2.length && familyLayouts(layouts, family).includes(current)) {
          familyChoices.push({ family, label: axis.label, tag: axis.tag, current: String(variant[axis.tag]), options: options2 });
        }
      }
    }
    const layoutValues = definition ? resolveParams(definition.parameters, state?.params ?? {}) : {};
    const documentValues = resolveParams(info.parameters, session.book.project.params);
    const sections = [
      ...definition ? inspectorSections("spread", definition.parameters, definition.controls, layoutValues, [], null) : [],
      ...inspectorSections("document", info.parameters, info.controls, documentValues, editorOwnedDocument(info), "Book settings")
    ];
    const selectedPhoto = selection ? selectedPhotoState2(found, info, page2, state, definition, layouts, selection, documentValues) : void 0;
    return {
      spreadId,
      page: page2 ?? null,
      title: isCover ? "Cover settings" : page2 ? "Page settings" : "Spread settings",
      readOnly: session.book.readOnly,
      familyChoices,
      sections,
      documentEditors: inspectorModel(info, session.book.project, { sheet: spreadId, ...page2 ? { page: page2 } : {} }).sections.flatMap(({ editor, title }) => editor?.kind === "document" ? [{ id: editor.id, label: title }] : []),
      values: scalarValues(layoutValues),
      documentValues: scalarValues(documentValues),
      contents: inspectorContents(definition, state, page2 ?? null),
      formats: formatChoices2(info, session.book.project.format),
      contentsTitle: isCover ? "On the cover" : page2 ? "On this page" : "On this spread",
      ...selectedPhoto ? { selectedPhoto } : {}
    };
  }
  async function setParameterCommand(sheetIndex, key, value, requestedPage, scope = "spread") {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error("Invalid spread.");
    if (session.book.readOnly) throw new Error("This book is read-only.");
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page2 = isCover ? void 0 : requestedPage ?? (spread.split ? "left" : void 0);
    const files = await editableFiles();
    let parameters2;
    let params;
    if (scope === "document") {
      parameters2 = info.parameters;
      params = files.project.params;
    } else {
      const sheet2 = isCover ? coverSheet(files.project.cover) : files.project.spreads.find((item) => item.id === spreadId);
      const state = isCover ? files.project.cover : page2 ? sheet2?.pages?.[page2] : sheet2;
      if (!state || !state.definition) throw new Error("This " + (isCover ? "cover" : page2 ? "page" : "spread") + " has no layout settings.");
      const layout2 = (isCover ? coverTemplate(info).spreads : info.spreads)[state.definition];
      if (!layout2) throw new Error("The template has no layout " + state.definition + ".");
      parameters2 = layout2.parameters;
      params = state.params;
    }
    if (!Object.hasOwn(parameters2, key)) throw new Error("There is no setting " + key + (scope === "document" ? " in the book settings." : " on this layout."));
    const param = parameters2[key];
    if (param.type === "list") throw new Error(param.label + " is a list, which the Inspector does not edit yet.");
    if (!isParameterValue(param, value)) throw new Error("The value is not allowed for " + param.label + ".");
    params[key] = value;
    if (JSON.stringify(files.project) === JSON.stringify((await shown2(session.book)).project)) {
      return {
        sheet: sheetIndex,
        sidebar: await sidebarMetadata(),
        changed: false,
        revision: activeId,
        affectedSpreadIDs: [],
        history: historyMetadata(),
        layouts: await layoutsState2(sheetIndex, requestedPage),
        inspector: await inspectorState2(sheetIndex, requestedPage)
      };
    }
    const next = await saveBook(files, param.label + " updated");
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    return {
      sheet: sheetIndex,
      sidebar,
      changed: true,
      revision: activeId,
      affectedSpreadIDs: scope === "document" ? sidebar.ids.slice() : [spreadId],
      history: historyMetadata(),
      layouts: await layoutsState2(sheetIndex, requestedPage),
      inspector: await inspectorState2(sheetIndex, requestedPage)
    };
  }
  async function setSelectedParameterCommand(sheetIndex, path, value, requestedPage, selection) {
    if (!selection?.box) throw new Error("No photo is selected.");
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error("Invalid spread.");
    if (session.book.readOnly) throw new Error("This book is read-only.");
    if (selection.spread && selection.spread !== found.id) throw new Error("The selected photo is no longer on this sheet.");
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page2 = isCover ? void 0 : requestedPage ?? (spread.split ? "left" : void 0);
    const files = await editableFiles();
    const raw = isCover ? files.project.cover : files.project.spreads.find((item) => item.id === spreadId);
    if (!raw) throw new Error("The selected " + (isCover ? "cover" : "spread") + " no longer exists.");
    const scoped = isCover ? coverSheet(files.project.cover) : scopeSpread(raw, page2);
    if (!scoped?.definition) throw new Error("This " + (isCover ? "cover" : page2 ? "page" : "spread") + " has no layout settings.");
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    const layout2 = layouts[scoped.definition];
    if (!layout2) throw new Error("The template has no layout " + scoped.definition + ".");
    const allowed = path.startsWith(`boxes.${selection.box}.`) || (selection.attached ?? []).includes(path);
    if (!allowed) throw new Error("That setting is not on the selected photo.");
    const templateForEdit = { parameters: info.parameters, editors: info.editors, spreads: layouts };
    const target = resolveEditPath(templateForEdit, scoped.definition, path, page2, scoped);
    if (!target) throw new Error("That setting is no longer on this layout.");
    if (target.param.type === "list") throw new Error(target.param.label + " is a list, which the Inspector does not edit yet.");
    if (!isParameterValue(target.param, value)) throw new Error("The value is not allowed for " + target.param.label + ".");
    writeEdit(files.project, spreadId, target, value);
    if (JSON.stringify(files.project) === JSON.stringify((await shown2(session.book)).project) && JSON.stringify(files.photoIndex) === JSON.stringify(session.book.photoIndex)) {
      return {
        sheet: sheetIndex,
        sidebar: await sidebarMetadata(),
        changed: false,
        revision: activeId,
        affectedSpreadIDs: [],
        history: historyMetadata(),
        layouts: await layoutsState2(sheetIndex, requestedPage),
        inspector: await inspectorState2(sheetIndex, requestedPage, selection)
      };
    }
    const next = await saveBook(files, target.param.label + " updated");
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    return {
      sheet: sheetIndex,
      sidebar,
      changed: true,
      revision: activeId,
      affectedSpreadIDs: [spreadId],
      history: historyMetadata(),
      layouts: await layoutsState2(sheetIndex, requestedPage),
      inspector: await inspectorState2(sheetIndex, requestedPage, selection)
    };
  }
  async function replacePhotoCommand(sheetIndex, photo, requestedPage, selection) {
    if (!selection?.box) throw new Error("No photo is selected.");
    if (typeof photo !== "string" || !photo) throw new Error("Choose a photo.");
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error("Invalid spread.");
    if (session.book.readOnly) throw new Error("This book is read-only.");
    if (selection.spread && selection.spread !== found.id) throw new Error("The selected photo is no longer on this sheet.");
    if (!Object.hasOwn(session.book.photoIndex, photo) || !session.book.photos.has(photo)) throw new Error("That photo is not readable.");
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page2 = isCover ? void 0 : requestedPage ?? (spread.split ? "left" : void 0);
    const files = await editableFiles();
    const raw = isCover ? files.project.cover : files.project.spreads.find((item) => item.id === spreadId);
    if (!raw) throw new Error("The selected " + (isCover ? "cover" : "spread") + " no longer exists.");
    const scoped = isCover ? coverSheet(files.project.cover) : scopeSpread(raw, page2);
    if (!scoped?.definition) throw new Error("This " + (isCover ? "cover" : page2 ? "page" : "spread") + " has no layout settings.");
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    const layout2 = layouts[scoped.definition];
    if (!layout2) throw new Error("The template has no layout " + scoped.definition + ".");
    const box3 = selection.box;
    const declared = boxDeclaration(layout2, scoped, box3, { beyondMax: true });
    if (!declared || declared.type !== "photo") throw new Error("This box does not hold a photo.");
    const state = isCover ? files.project.cover : page2 ? raw.pages?.[page2] : raw;
    if (!state) throw new Error("This " + (isCover ? "cover" : "page") + " no longer exists.");
    const currentPhoto = state.boxes?.[box3]?.photo;
    if (currentPhoto === photo) {
      return {
        sheet: sheetIndex,
        sidebar: await sidebarMetadata(),
        changed: false,
        revision: activeId,
        affectedSpreadIDs: [],
        history: historyMetadata(),
        layouts: await layoutsState2(sheetIndex, requestedPage),
        inspector: await inspectorState2(sheetIndex, requestedPage, selection)
      };
    }
    const nextBox = { ...boxBase(state.boxes?.[box3]), photo };
    state.boxes = { ...state.boxes, [box3]: nextBox };
    const label4 = declared.label ?? box3;
    const notice2 = (session.book.photoIndex[photo]?.title || photo) + " placed in " + label4;
    const next = await saveBook(files, notice2);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    return {
      sheet: sheetIndex,
      sidebar,
      changed: true,
      revision: activeId,
      affectedSpreadIDs: [spreadId],
      history: historyMetadata(),
      layouts: await layoutsState2(sheetIndex, requestedPage),
      inspector: await inspectorState2(sheetIndex, requestedPage, selection)
    };
  }
  function selectionRequest(request) {
    if (typeof request.box !== "string" || !request.box) return void 0;
    return {
      ...typeof request.spread === "string" && request.spread ? { spread: request.spread } : {},
      box: request.box,
      attached: Array.isArray(request.attached) ? request.attached.filter((path) => typeof path === "string" && path.length > 0) : []
    };
  }
  async function inspectorCommand(request) {
    if (!request || typeof request !== "object") throw new Error("Invalid inspector request.");
    const op = request.op;
    if (op !== "state" && op !== "set" && op !== "replacePhoto") throw new Error("Unknown inspector action.");
    const sheet2 = request.sheet;
    if (!Number.isInteger(sheet2) || sheet2 < 0) throw new Error("Invalid spread.");
    const page2 = request.page === "left" ? "left" : request.page === "right" ? "right" : void 0;
    if (page2 === void 0 && request.page !== void 0 && request.page !== null) throw new Error("Invalid page.");
    const selection = selectionRequest(request);
    if (op === "state") return await inspectorState2(sheet2, page2, selection);
    if (op === "replacePhoto") return await replacePhotoCommand(sheet2, request.photo, page2, selection);
    if (typeof request.path === "string" && request.path) {
      return await setSelectedParameterCommand(sheet2, request.path, request.value, page2, selection);
    }
    if (typeof request.key !== "string" || !request.key) throw new Error("Choose a setting.");
    const scope = request.scope === void 0 || request.scope === null ? "spread" : request.scope;
    if (scope !== "spread" && scope !== "document") throw new Error("Unknown scope.");
    return await setParameterCommand(sheet2, request.key, request.value, page2, scope);
  }
  function assetsUsageLabel(places, aside) {
    if (!places?.length) return ["Not placed", asideText(aside)].filter(Boolean).join(" \xB7 ");
    const interior = places.filter(({ cover: cover2 }) => !cover2);
    const cover = interior.length < places.length;
    if (!interior.length) return "Cover";
    return (interior.length === 1 && !interior[0].pages.includes("\u2013") ? "Page " : "Pages ") + interior.map(({ pages: pages2 }) => pages2).join(", ") + (cover ? ", Cover" : "");
  }
  function sourceStatus2(book, key) {
    const status = book.sources?.[key];
    return {
      state: status ? status.state : null,
      problem: status?.problem ? status.problem : null,
      repairs: status?.repairs ? [...status.repairs] : []
    };
  }
  function photoKeywords(extra) {
    const words2 = extra?.keywords;
    if (!Array.isArray(words2) || !words2.length || words2.length > 100) return [];
    return words2.flatMap((word) => typeof word === "string" && word.trim() ? [word.trim()] : []);
  }
  async function localFilePath(path) {
    if (!path) return null;
    try {
      const info = await stat17(path);
      return info.isFile() ? path : null;
    } catch {
      return null;
    }
  }
  async function textOriginalPath(book, reference2) {
    const path = sourcePath(reference2);
    if (sourceLinked(reference2)) return await localFilePath(path);
    try {
      return await containedPath(book.folder, path);
    } catch {
      return null;
    }
  }
  async function assetsUsage(saved) {
    const book = await shown2(saved);
    let info;
    try {
      info = (await loadTemplateInfo(book)).info;
    } catch {
    }
    const coverLayouts = info ? coverLayoutsFor(info.coverLayouts, info.formatId) : {};
    const cover = book.project.cover;
    const coverBoxIds = cover && Object.hasOwn(coverLayouts, cover.definition) ? Object.keys(coverLayouts[cover.definition].boxes) : void 0;
    let pages2 = [];
    if (info) {
      try {
        const sequence = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
        pages2 = book.project.spreads.map((_, i) => pageLabel(sequence.spreads[i]?.page ?? {}));
      } catch {
      }
    }
    const labels = pages2.length === book.project.spreads.length ? pages2 : book.project.spreads.map((_, i) => "Spread " + (i + 1));
    let usage;
    try {
      usage = assetUsage(book, labels, coverBoxIds, info?.spreads);
    } catch {
      usage = assetUsage(book, labels);
    }
    return { photo: usage.photo, text: usage.text, file: "file" in usage ? usage.file : {}, ..."aside" in usage && usage.aside ? { aside: usage.aside } : {} };
  }
  function assetsPlaces(sheets, places, aside) {
    const entries = [...(places ?? []).map((place2) => ({ place: place2, suffix: "" })), ...(aside ?? []).map((place2) => ({ place: place2, suffix: " (Set Aside)" }))];
    return entries.flatMap(({ place: place2, suffix }) => {
      const sheet2 = sheets.indexOf(place2.spread);
      return sheet2 < 0 ? [] : [{ label: usageLabel(place2.pages) + suffix, sheet: sheet2 }];
    });
  }
  async function assetsState() {
    const book = session.book;
    const current = summary();
    const usage = await assetsUsage(book);
    const sheets = await sheetIds(book);
    const importOrder = new Map(Object.keys(current.photoIndex).map((id2, index) => [id2, index]));
    const photos = [];
    for (const { id: id2, title } of sourceList(current, "photo")) {
      const photo = book.photos.get(id2);
      const fact = book.unavailablePhotos?.[id2];
      const extra = photo?.extra ?? fact?.extra;
      const rating = typeof extra?.rating === "number" && Number.isFinite(extra.rating) ? extra.rating : null;
      const flag = extra?.flag === "pick" || extra?.flag === "reject" ? extra.flag : null;
      const color2 = sourceColors.includes(extra?.color) ? extra.color : null;
      const provider = stripSource(current, "photo", id2) ?? null;
      const date2 = photoDate2(current, id2);
      const size = photo ?? fact;
      let thumbnailPath = null;
      if (photo) {
        try {
          thumbnailPath = await localFilePath(await queuedPhotoFile(photo, "thumb", void 0, 1, upright));
        } catch {
        }
      }
      const places = usage.photo[id2];
      const aside = usage.aside?.photo[id2];
      const status = sourceStatus2(book, "photo:" + id2);
      photos.push({
        id: id2,
        title,
        fileName: photoSourceName(book, id2),
        thumbnailPath,
        originalPath: photo ? await localFilePath(photo.original) : null,
        rating,
        flag,
        color: color2,
        favorite: extra?.favorite === true,
        provider,
        sourceState: status.state,
        sourceProblem: status.problem,
        repairs: status.repairs,
        keywords: photoKeywords(extra),
        caption: current.photoProvided?.[id2]?.caption?.trim() || null,
        properties: (propertiesOf(provider ?? void 0)?.properties ?? []).map(({ kind }) => kind),
        captured: captureWallTime(date2?.captured, date2?.capturedEstimated) ?? null,
        capturedEstimated: date2?.capturedEstimated === true,
        importIndex: importOrder.get(id2) ?? photos.length,
        usage: assetsUsageLabel(places, aside),
        unused: !places?.length && !aside?.length,
        places: assetsPlaces(sheets, places, aside),
        aspectRatio: size && size.width > 0 && size.height > 0 ? size.width / size.height : null
      });
    }
    const texts = [];
    for (const [id2, reference2] of Object.entries(book.project.texts)) {
      const dialect = textDialect(book.project.texts, id2);
      const source2 = book.texts[id2];
      const parts = source2 === void 0 ? { heading: void 0, body: "" } : excerpt(source2, dialect);
      const places = usage.text[id2];
      const aside = usage.aside?.text[id2];
      const status = sourceStatus2(book, "markdown:" + id2);
      texts.push({
        id: id2,
        title: parts.heading ?? sourceFileName(reference2),
        fileName: sourceFileName(reference2),
        excerpt: parts.body,
        words: source2 === void 0 ? 0 : words(source2, dialect),
        originalPath: await textOriginalPath(book, reference2),
        provider: sourceLinked(reference2) ? "linked" : "package",
        sourceState: status.state,
        sourceProblem: status.problem,
        repairs: status.repairs,
        importIndex: texts.length,
        usage: assetsUsageLabel(places, aside),
        unused: !places?.length && !aside?.length,
        places: assetsPlaces(sheets, places, aside)
      });
    }
    const files = [];
    for (const [id2, reference2] of Object.entries(book.project.files)) {
      const places = usage.file?.[id2];
      const status = sourceStatus2(book, "file:" + id2);
      files.push({
        id: id2,
        fileName: sourceFileName(reference2),
        originalPath: await textOriginalPath(book, reference2),
        provider: sourceLinked(reference2) ? "linked" : "package",
        sourceState: status.state,
        sourceProblem: status.problem,
        repairs: status.repairs,
        usage: places?.length ? places.map(({ pages: pages2 }) => usageLabel(pages2)).join(", ") : "",
        unused: !places?.length,
        places: assetsPlaces(sheets, places, void 0)
      });
    }
    let fileTypes = [];
    try {
      fileTypes = fileExtensions((await loadTemplateInfo(book)).info);
    } catch {
    }
    return { book: book.project.bookId ?? book.project.title, photos, texts, files, fileTypes, importMode: book.project.importMode ?? "copy" };
  }
  function renderDataFor(book, id2, mode = "edit") {
    return renderData(book, id2, mode, originsFor(book), "imageflow://render", mode === "edit" ? photoRoute : void 0);
  }
  function currentBook(id2) {
    if (id2 !== activeId) throw new Error(bookChanged2);
    return session.book;
  }
  let mutationWork = Promise.resolve();
  let pendingMutations = 0;
  function serializedMutation(task) {
    if (closed) return Promise.reject(new Error("The book is closing."));
    pendingMutations++;
    const next = mutationWork.then(task);
    const settled = () => {
      pendingMutations--;
    };
    mutationWork = next.then(settled, settled);
    return next;
  }
  function claim() {
    let release;
    const held2 = new Promise((resolve10) => {
      release = resolve10;
    });
    void serializedMutation(() => held2).catch(() => {
    });
    return release;
  }
  function queuedPhotoFile(...args) {
    const [, , , priority = 1] = args;
    return inPhotoTurn(priority, async () => {
      if (closed) throw new Error("The book is closed.");
      return photoFile(...args);
    });
  }
  async function commitImport(before, next, imported, counts) {
    if (next === before || !imported.length) {
      return { changed: false, imported, counts, message: importFeedback(imported.length, counts) };
    }
    session.adoptExternal(before);
    session.record(next, "Import assets", true, false);
    activate(next);
    emitProjectChanged();
    return { changed: true, imported, counts, message: importFeedback(imported.length, counts) };
  }
  async function importFilesCommand(request) {
    if (request.op !== "files") throw new Error("Unknown import action.");
    const paths = request.paths;
    if (!Array.isArray(paths) || !paths.length || paths.length > 1e3 || !paths.every((path) => typeof path === "string")) {
      throw new Error("Choose files to import.");
    }
    if (request.kind !== void 0 && request.kind !== "photo" && request.kind !== "markdown" && request.kind !== "file") throw new Error("Unknown import type.");
    if (request.kind === "file" && (!Array.isArray(request.accept) || !request.accept.length || !request.accept.every((ext) => typeof ext === "string" && /^\.[a-z0-9]{1,10}$/.test(ext)))) throw new Error("Invalid file import.");
    const mode = request.mode === void 0 ? void 0 : request.mode === "copy" || request.mode === "link" ? request.mode : void 0;
    if (request.mode !== void 0 && mode === void 0) throw new Error("Unknown import mode.");
    const book = session.book;
    let accept = request.kind === "file" ? [...request.accept] : void 0;
    if (request.kind === void 0) {
      try {
        accept = fileExtensions((await loadTemplateInfo(book)).info);
      } catch {
      }
    }
    if (request.kind === "markdown" || request.kind === "file") {
      if (paths.some((path) => photosLibraryOf(path))) throw new Error("Photos from the Photos library can only be placed as photos.");
    }
    const fromPhotos = await photosDrop(paths, nativePhotos, async () => "denied");
    const files = [];
    const collect = async (folder) => {
      for (const entry of await readdir12(folder, { withFileTypes: true })) {
        if (entry.name.startsWith(".") || entry.isDirectory() && photosLibraryOf(entry.name)) continue;
        const path = join32(folder, entry.name);
        if (entry.isDirectory()) await collect(path);
        else if (entry.isFile()) files.push(path);
      }
    };
    for (const path of fromPhotos.rest) {
      if ((await stat17(path)).isDirectory()) await collect(path);
      else files.push(path);
    }
    const importRequest = {
      ...request.kind !== void 0 ? { kind: request.kind } : {},
      ...mode ? { mode } : {},
      ...accept ? { accept } : {}
    };
    const result2 = await importIntoProject(book, importRequest, [...new Set(files)], void 0, { origin: "app", label: "Import assets" }, fromPhotos.locators);
    for (const path of [...result2.createdDirectories, ...result2.copied]) await watcher.recordWrite(book.folder, path);
    return await commitImport(book, result2.book, result2.imported, result2.counts);
  }
  async function importProvidedCommand(request) {
    if (request.op !== "provided") throw new Error("Unknown import action.");
    const locators = request.locators;
    if (!Array.isArray(locators) || !locators.length || locators.length > 5e3) throw new Error("Choose photos to import.");
    const checked = [];
    for (const locator of locators) {
      if (!locator || typeof locator !== "object" || Array.isArray(locator)) throw new Error("Invalid photo locator.");
      const { provider, cloud, local, catalog, uuid: uuid2, name: name3 } = locator;
      const cleanName = (value) => typeof value === "string" && value.length <= 255 && !/[\x00-\x1f/\\]/.test(value) ? value : void 0;
      if (provider === "photos" && isPhotosIdentifier(cloud) && (local === void 0 || isPhotosIdentifier(local))) {
        const entry = { provider: "photos", cloud, ...local !== void 0 ? { local } : {}, ...cleanName(name3) ? { name: name3 } : {} };
        checked.push(entry);
      } else if (provider === "lightroom" && isLightroomIdentifier(catalog) && isLightroomIdentifier(uuid2)) {
        const entry = { provider: "lightroom", catalog, uuid: uuid2, ...cleanName(name3) ? { name: name3 } : {} };
        checked.push(entry);
      } else throw new Error("Invalid photo locator.");
    }
    const book = session.book;
    const result2 = await importProvidedPhotos(book, checked, { checkpoint: { origin: "app", label: "Import assets" } });
    return await commitImport(book, result2.book, result2.imported, result2.counts);
  }
  async function sourceCommand(request) {
    const op = request.op;
    const book = session.book;
    const keys = request.keys === void 0 ? request.key !== void 0 ? [request.key] : void 0 : request.keys;
    if (keys !== void 0 && (!Array.isArray(keys) || !keys.length || keys.length > 1e3 || !keys.every((key) => typeof key === "string"))) {
      throw new Error("Invalid asset selection.");
    }
    if (op === "lightroom-state") {
      const connection = host.lightroom.connection;
      return { changed: false, ...connection ? { connection: {
        ...connection.catalog.name ? { catalog: connection.catalog.name } : {},
        plugin: connection.plugin.version
      } } : {} };
    }
    if (op === "lightroom-selection") {
      if (!host.lightroom.connection) throw new Error("Lightroom Classic is not running, or its ImageFlow plugin is not connected.");
      const selection = parseResult(selectionResultSchema, await host.lightroom.request("selection", {}, { timeout: 3e4 }), "selection");
      return { changed: false, selection };
    }
    if (op === "show-lightroom") {
      const locators = sourceEntries({ project: book.project, photoIndex: book.photoIndex }).filter((entry) => entry.kind === "photo" && !!keys?.includes(entry.key)).flatMap((entry) => entry.locator.provider === "lightroom" ? [entry.locator] : []);
      const message2 = await showInLightroom(host.lightroom, locators);
      return { changed: false, ...message2 ? { message: message2 } : {} };
    }
    if (op === "launch") {
      await launchLightroom();
      return { changed: false, ...host.lightroom.connection ? {} : { message: "Opening Lightroom Classic. Its photos come back once the ImageFlow plugin connects." } };
    }
    if (op === "retry") {
      const next = await loadBook(bookFolder);
      const changed = next !== session.book;
      adoptBook(next);
      emitProjectChanged();
      return { changed, message: "Read the book\u2019s sources again." };
    }
    if (op === "locate") {
      if (typeof request.key !== "string" || !request.key) throw new Error("Choose one asset to locate.");
      if (typeof request.path !== "string" || !request.path) throw new Error("Choose the file to use for this asset.");
      const next = await relocateSource(book, request.key, request.path, false);
      return await commitLocation(book, next, "Located " + sourceEntries({ project: next.project, photoIndex: next.photoIndex }).find(({ key }) => key === request.key)?.name + ".");
    }
    if (op === "locate-folder") {
      if (typeof request.folder !== "string" || !request.folder) throw new Error("Choose the folder to look in.");
      const result2 = await relinkFolder(book, request.folder);
      const names2 = new Map(sourceEntries({ project: book.project, photoIndex: book.photoIndex }).map((entry) => [entry.key, entry.name]));
      const message2 = result2.repaired + (result2.repaired === 1 ? " asset located." : " assets located.") + (result2.ambiguous.length ? " Multiple matches need Locate\u2026 for: " + result2.ambiguous.map((key) => names2.get(key) ?? "an asset").join(", ") : "");
      return await commitLocation(book, result2.book, message2);
    }
    if (op === "remove") {
      if (!keys) throw new Error("Select assets first.");
      const usage = await assetsUsage(book);
      const spreads = /* @__PURE__ */ new Set();
      for (const key of keys) {
        const [kind, ...rest] = key.split(":");
        const id2 = rest.join(":");
        const list = kind === "photo" ? usage.photo[id2] : kind === "markdown" ? usage.text[id2] : usage.file[id2];
        for (const place2 of list ?? []) spreads.add(place2.spread);
      }
      const next = await removeSources(book, keys);
      if (next === book) return { changed: false };
      session.adoptExternal(book);
      session.record(next, "Remove assets", true, false);
      activate(next);
      emitProjectChanged();
      return {
        changed: true,
        message: keys.length === 1 ? "Removed from the book. Undo brings it back." : "Removed " + keys.length + " assets from the book. Undo brings them back.",
        affected: [...spreads]
      };
    }
    if (op === "rename") {
      if (typeof request.key !== "string" || !request.key) throw new Error("Choose one asset to rename.");
      const stored = (of) => sourceEntries({ project: of.project, photoIndex: of.photoIndex }).find(({ key }) => key === request.key)?.path;
      const next = await renameSource(book, request.key, request.name);
      if (next === book) return { changed: false };
      for (const path of /* @__PURE__ */ new Set([stored(book), stored(next)])) if (path) await watcher.recordWrite(book.folder, join32(book.folder, path));
      const name3 = sourceEntries({ project: next.project, photoIndex: next.photoIndex }).find(({ key }) => key === request.key)?.name;
      return await commitLocation(book, next, "Renamed to " + name3 + ".");
    }
    if (op === "new-text") {
      if (typeof request.name !== "string") throw new Error("Name the text.");
      const texts = join32(book.folder, "texts");
      const hadTexts = await stat17(texts).then(() => true, () => false);
      const created = await createMarkdownSource(book, request.name);
      if (!hadTexts) await watcher.recordWrite(book.folder, texts);
      const text3 = sourceEntries(created.book).find((entry) => entry.key === "markdown:" + created.id);
      await watcher.recordWrite(book.folder, join32(book.folder, text3.path));
      session.adoptExternal(book);
      session.record(created.book, "Create text");
      activate(created.book);
      emitProjectChanged();
      return { changed: true, message: "Created " + request.name.trim().replace(/\.md$/i, "") + ".md.", created: "markdown:" + created.id };
    }
    throw new Error("Unknown source action.");
  }
  async function commitLocation(before, next, message2) {
    if (next === before) return { changed: false, message: message2 };
    session.adoptExternal(before);
    session.record(next, "Asset location changed", false);
    activate(next);
    emitProjectChanged();
    return { changed: true, message: message2 };
  }
  const stagedExports = /* @__PURE__ */ new Map();
  let exportJob;
  const exportReport = (text3, count) => {
    jobListener?.(count ? { kind: "progress", text: text3, done: count.done, total: count.total, cancel: true } : { kind: "progress", text: text3 });
  };
  async function runExport(surface, job) {
    const token2 = randomUUID17();
    let outcome;
    try {
      job.signal.throwIfAborted();
      exportReport(surface === "cover" ? "Rendering cover\u2026" : "Preparing export\u2026");
      const privateCache = await mkdtemp11(join32(cache, "export-"));
      try {
        const revisionBefore = activeId;
        const book = await loadProject(bookFolder, privateCache, true, true, {
          ...surface ? { surface } : {},
          progress: ({ done, total }) => {
            if (total) {
              if (done < total) exportReport("Preparing originals", { done, total });
              else exportReport("Preparing export\u2026");
            }
          }
        });
        job.signal.throwIfAborted();
        const fonts = bundledFontNames(book.assets.files);
        const id2 = randomUUID17();
        renders.set(id2, { id: id2, book, mode: "export", pictureSession: makePictureSession(book) });
        try {
          exportReport(surface === "cover" ? "Rendering cover\u2026" : "Rendering spreads\u2026");
          let target;
          const { status, bytes } = await renderer2.printPdf(
            renderJob(id2, surface === "cover" ? "?view=cover" : "", "export", originsFor(book)),
            job.signal,
            (ready) => {
              target = printTarget(ready, surface);
              return target;
            }
          );
          job.signal.throwIfAborted();
          const { bytes: finished, warnings, errors } = await finishBookPdf(status, target, bytes, fonts, exportReport);
          if (activeId !== revisionBefore) throw new Error("Assets changed during export. No PDF was saved; retry after the save finishes.");
          job.signal.throwIfAborted();
          const staged = join32(cache, "export-" + token2 + ".pdf");
          await writeFile12(staged, finished, { signal: job.signal });
          stagedExports.set(token2, staged);
          outcome = { kind: "exportDone", token: token2, path: staged, warnings, errors };
        } finally {
          renders.delete(id2);
        }
      } finally {
        await rm21(privateCache, { recursive: true, force: true }).catch(() => {
        });
      }
    } catch (error) {
      outcome = job.signal.aborted ? { kind: "exportDone", token: token2, cancelled: true } : { kind: "exportDone", token: token2, error: errorMessage3(error) };
    }
    if (exportJob === job) exportJob = void 0;
    jobListener?.(outcome);
  }
  async function exportCommand(request) {
    const op = request.op;
    if (op === "render" || op === "start") {
      if (exportJob) throw new Error("An export is already running.");
      if (request.surface !== void 0 && request.surface !== null && request.surface !== "content" && request.surface !== "cover") {
        throw new Error("Unknown export surface.");
      }
      const surface = request.surface === "cover" ? "cover" : void 0;
      const job = new AbortController();
      exportJob = job;
      void runExport(surface, job);
      return { started: true };
    }
    if (op === "cancel") {
      exportJob?.abort();
      return { cancelled: !!exportJob };
    }
    if (op === "commit") {
      if (typeof request.token !== "string" || !request.token) throw new Error("The exported PDF is missing.");
      if (typeof request.path !== "string" || !request.path || request.path.length > 2048) throw new Error("Choose where to save the PDF.");
      const staged = stagedExports.get(request.token);
      if (!staged) throw new Error("Nothing to save: the exported PDF is gone. Export it again.");
      stagedExports.delete(request.token);
      try {
        await savePdf(request.path, new Uint8Array(await readFile14(staged)), new AbortController().signal);
      } finally {
        await rm21(staged, { force: true }).catch(() => {
        });
      }
      return { saved: request.path };
    }
    if (op === "discard") {
      if (typeof request.token !== "string") throw new Error("The exported PDF is missing.");
      const staged = stagedExports.get(request.token);
      if (staged) {
        stagedExports.delete(request.token);
        await rm21(staged, { force: true }).catch(() => {
        });
      }
      return { discarded: true };
    }
    throw new Error("Unknown export action.");
  }
  let checkJob;
  let checkAgain = false;
  const checkRenditions = new CheckRenditionCache();
  async function runCheck(job) {
    try {
      const book = session.book;
      const render2 = async (snapshot, _preview, signal, _inspect, _cover) => {
        const id2 = randomUUID17();
        renders.set(id2, { id: id2, book: snapshot, mode: "export", pictureSession: makePictureSession(snapshot) });
        try {
          return { status: readyToPrint(await renderer2.renderStatus(renderJob(id2, "?view=check", "check", originsFor(snapshot)), signal)) };
        } finally {
          renders.delete(id2);
        }
      };
      const result2 = await checkProject(book, cache, {}, render2, job.signal, void 0, checkRenditions);
      const { diagnostics, ...report } = result2;
      jobListener?.({ kind: "checkDone", report: { ...report, issues: diagnostics } });
    } catch (error) {
      jobListener?.({ kind: "checkDone", report: { state: "error", revision: null, issues: [{
        code: "authoring-check-failed",
        stage: "render",
        severity: "error",
        message: errorMessage3(error)
      }] } });
    } finally {
      if (checkJob === job) checkJob = void 0;
      if (checkAgain && !closed) {
        checkAgain = false;
        void startCheck();
      }
    }
  }
  function startCheck() {
    if (checkJob) {
      checkAgain = true;
      return { started: false, queued: true };
    }
    const job = new AbortController();
    checkJob = job;
    void runCheck(job);
    return { started: true };
  }
  function checkCommand(request) {
    if (request.op !== "run" && request.op !== "start") throw new Error("Unknown check action.");
    return startCheck();
  }
  async function bookInfo2() {
    const book = await shown2(session.book);
    const info = {
      title: book.project.title || basename9(book.folder),
      hasCover: !!book.project.cover,
      editsInPlace: workspace?.mode === "persistent"
    };
    try {
      const { info: template } = await loadTemplateInfo(book);
      const resolved = resolveFormat(template.format);
      info.formatLabel = template.format.label;
      info.sheetWidthMM = resolved.spreadWidth;
      info.sheetHeightMM = resolved.height;
    } catch {
    }
    return info;
  }
  async function webResponse(response) {
    const bytes = Buffer.from(await response.arrayBuffer());
    const headers = {};
    for (const name3 of ["content-type", "cache-control", "content-disposition"]) {
      const value = response.headers.get(name3);
      if (value) headers[name3] = value;
    }
    return { status: response.status, headers, body: bytes };
  }
  async function photoResponse(pathname, byPath) {
    let path;
    const keyed = await resolveKeyedPhoto(pathname, photoScopes, async (photo, rendition, priority, orientation, width) => {
      const file = await queuedPhotoFile(photo, rendition, width, priority, orientation);
      const type = contentTypesByExt[extname12(file).toLowerCase()] ?? "image/jpeg";
      if (byPath) path = file;
      const bytes = byPath ? void 0 : new Uint8Array(await readFile14(file));
      return new Response(bytes, { status: 200, headers: { "Content-Type": type } });
    });
    if (!keyed) return void 0;
    const answered = await webResponse(keyed);
    return path ? { ...answered, path } : answered;
  }
  function frameHtmlResponse(pathname, editorOriginValue) {
    const match = /^\/render\/([a-f0-9-]{36})\/?$/.exec(pathname);
    if (!match) return void 0;
    const snapshot = renders.get(match[1]);
    if (!snapshot) return notFound();
    ensurePreviewPictureScope(snapshot.pictureSession);
    const origin2 = editorOriginValue || editorOrigin || "http://127.0.0.1";
    const policy2 = renderPolicy(productionCsp, originsFor(snapshot.book)) + "; frame-ancestors " + origin2 + "; base-uri 'self'";
    return { policy: policy2, snapshot };
  }
  const renderJob = (id2, view, budget, network2) => ({ path: "/render/" + id2 + view, budget, network: network2, serve: serveRender(id2) });
  const previewScripts = /* @__PURE__ */ new Map();
  function previewScript(path) {
    let script = previewScripts.get(path);
    if (!script) {
      script = readFile14(path, "utf8").then((source2) => {
        const rewritten2 = rewriteBundle(source2, { editorOrigin, renderOrigin: pageOrigin });
        return rewritten2 === source2 ? void 0 : Buffer.from(rewritten2);
      });
      previewScripts.set(path, script);
    }
    return script;
  }
  function serveRender(id2, preview2 = false) {
    const own6 = new RegExp("^/render/" + id2 + "(?:/(?:data|template-preview|template/.+|(?:turned/\\d+m?/)?(?:photo|proof-photo|thumb)/[\\w-]+(?:/\\d+)?))?$");
    const picture = new RegExp("^/render/" + id2 + "/(?:picture|place)/[a-f0-9]{64}$");
    return async (url, upload) => {
      if (url.origin !== pageOrigin) return void 0;
      const snapshot = renders.get(id2);
      if (!snapshot) return void 0;
      const stored = preview2 && picture.test(url.pathname);
      if (upload && !stored) return void 0;
      const asset = /^\/assets\/([A-Za-z0-9_-][A-Za-z0-9._-]*)$/.exec(url.pathname);
      if (asset) {
        const path = join32(dist, "assets", asset[1]);
        if (!(await stat17(path).catch(() => void 0))?.isFile()) return void 0;
        const headers2 = {
          "x-content-type-options": "nosniff",
          "content-type": contentTypesByExt[extname12(path).toLowerCase()] ?? "application/octet-stream"
        };
        const script = preview2 && path.endsWith(".js") ? await previewScript(path) : void 0;
        return script ? { status: 200, headers: headers2, body: script } : { status: 200, path, headers: headers2 };
      }
      const hash = snapshot.book.templateHash;
      if (!stored && !(preview2 && url.pathname.startsWith("/render/photos/")) && !own6.test(url.pathname) && !(hash && url.pathname.startsWith("/render/" + hash + "/template/"))) return void 0;
      const response = await backend.fetchRender("imageflow://render" + url.pathname + url.search, {
        byPath: true,
        ...upload ? { method: "PUT", headers: { "content-type": upload.type }, body: upload.body } : {}
      });
      const headers = { ...response.headers, "x-content-type-options": "nosniff" };
      if (response.path) return { status: response.status, headers, path: response.path };
      return { status: response.status, headers, body: url.pathname === "/render/" + id2 ? response.body : rewriteRenderBody(url.pathname, headers["content-type"] ?? "", response.body, { editorOrigin, renderOrigin: pageOrigin }) };
    };
  }
  function previewPage2(target) {
    let url;
    try {
      url = new URL(target);
    } catch {
    }
    const match = url && url.origin === renderOrigin2 ? /^\/render\/([a-f0-9-]{36})$/.exec(url.pathname) : null;
    const view = url?.searchParams.get("view");
    if (!url || !match || view !== "sheet" && view !== "layouts") throw new Error("There is no preview at this address.");
    const snapshot = renders.get(match[1]);
    if (!snapshot) throw new Error(bookChanged2);
    ensurePreviewPictureScope(snapshot.pictureSession);
    return {
      url: pageOrigin + url.pathname + url.search,
      network: [...originsFor(snapshot.book)],
      serve: serveRender(match[1], true)
    };
  }
  const backend = {
    kind: "node",
    allowsPictureWrites: true,
    bookFolder,
    workDirectory: work,
    get activeId() {
      return activeId;
    },
    get renderOrigin() {
      return renderOrigin2;
    },
    hostWithout,
    previewPage: previewPage2,
    setOrigins(origins) {
      editorOrigin = origins.editorOrigin;
      renderOrigin2 = origins.renderOrigin;
      if (typeof origins.secret === "string") renderSecret = origins.secret;
      if (typeof origins.cookieName === "string") renderCookie = origins.cookieName;
    },
    async subscribe(listener) {
      statusListener = listener;
      return () => {
        if (statusListener === listener) statusListener = void 0;
      };
    },
    /** Long jobs (a print export, an authoring check) report through this one listener: the worker turns each
     *  event into a protocol line for the app. */
    setJobListener(listener) {
      jobListener = listener;
    },
    async call(method, args) {
      switch (method) {
        case "currentProject":
          return { value: { ...summary(), sheets: await sheetIds(session.book) } };
        case "renderData": {
          const [id2] = args;
          if (id2 !== activeId) return null;
          const snapshot = renders.get(id2);
          if (!snapshot) return null;
          ensurePreviewPictureScope(snapshot.pictureSession);
          return renderDataFor(snapshot.book, id2);
        }
        case "saveProject": {
          const [id2, files, label4] = args;
          try {
            const value = await serializedMutation(async () => {
              currentBook(id2);
              const next = await saveBook(files, typeof label4 === "string" ? label4 : "Book edit");
              activate(next);
              return summary();
            });
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "reload": {
          try {
            const value = await serializedMutation(async () => {
              adoptBook(await loadBook(bookFolder));
              return summary();
            });
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "history": {
          const [id2, direction] = args;
          try {
            const value = await serializedMutation(async () => {
              currentBook(id2);
              if (direction !== "undo" && direction !== "redo") throw new Error("Unknown history action.");
              const next = await session.undo(direction);
              activate(next);
              return summary();
            });
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "editorNetwork": {
          const [id2, requested] = args;
          try {
            currentBook(id2);
            const allowed = originsFor(session.book);
            const wanted = Array.isArray(requested) ? requested.filter((origin2) => typeof origin2 === "string") : [];
            return { value: { origins: wanted.filter((origin2) => allowed.includes(origin2)) } };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "requestBookStatus": {
          const [project] = args;
          await requestBookStatus(project);
          return null;
        }
        case "sidebar": {
          const [request] = args;
          try {
            const answer = async () => {
              if (request?.op !== "state") requireCurrentSheets(request?.revision);
              return sidebarCommand(request);
            };
            const value = await (request?.saved && loads ? answer() : serializedMutation(answer));
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "layouts": {
          const [request] = args;
          try {
            const value = await serializedMutation(async () => {
              if (request?.op !== "state") requireCurrentSheets(request?.revision);
              return layoutsCommand(request);
            });
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "inspector": {
          const [request] = args;
          try {
            const value = await serializedMutation(async () => {
              if (request?.op !== "state") requireCurrentSheets(request?.revision);
              return inspectorCommand(request);
            });
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "assets": {
          try {
            return { value: await assetsState() };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "import": {
          const [request] = args;
          try {
            const task = request?.op === "files" ? () => importFilesCommand(request) : request?.op === "provided" ? () => importProvidedCommand(request) : void 0;
            if (!task) throw new Error("Unknown import action.");
            const value = await serializedMutation(task);
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "source": {
          const [request] = args;
          try {
            const value = await serializedMutation(() => sourceCommand(request));
            return { value };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "export": {
          const [request] = args;
          try {
            return { value: await exportCommand(request) };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "check": {
          const [request] = args;
          try {
            return { value: checkCommand(request) };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        case "bookInfo": {
          try {
            return { value: await bookInfo2() };
          } catch (error) {
            return { error: errorMessage3(error) };
          }
        }
        default:
          throw new Error("Bridge method is not allowlisted.");
      }
    },
    async frameHtml(url, origins) {
      const found = frameHtmlResponse(url.pathname, origins.editorOrigin);
      if (!found) return void 0;
      if (!("policy" in found)) return found;
      const html = await readFile14(join32(dist, "index.html"), "utf8");
      return result(200, html, {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
        "content-security-policy": found.policy
      });
    },
    async fetchRender(target, init = {}) {
      const url = new URL(target);
      const pathname = url.pathname;
      const method = (init.method ?? "GET").toUpperCase();
      if (!pathname.startsWith("/render/")) return notFound();
      if (pathname.startsWith("/render/photos/")) {
        if (method !== "GET" && method !== "HEAD") return notFound();
        const photo = await photoResponse(pathname, init.byPath);
        return photo ?? notFound();
      }
      const picture = /^\/render\/([a-f0-9-]{36})\/(picture|place)\/([a-f0-9]{64})$/.exec(pathname);
      if (picture) {
        const [, id3, kind, hash] = picture;
        const snapshot2 = renders.get(id3);
        if (!snapshot2) return notFound();
        ensurePreviewPictureScope(snapshot2.pictureSession);
        const headers = new Headers();
        if (init.headers) {
          for (const [name3, value] of Object.entries(init.headers)) {
            if (typeof value === "string") headers.set(name3, value);
          }
        }
        const request = new Request("http://127.0.0.1" + pathname + url.search, {
          method,
          headers,
          body: (method === "PUT" || method === "POST") && init.body ? new Uint8Array(init.body) : void 0
        });
        return await webResponse(await respondPreviewPicture(snapshot2.pictureSession, request, kind, hash));
      }
      const html = frameHtmlResponse(pathname, editorOrigin);
      if (html && !("policy" in html)) return html;
      if (html && "policy" in html) {
        const index = await readFile14(join32(dist, "index.html"), "utf8");
        return result(200, index, {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "no-store",
          "content-security-policy": html.policy
        });
      }
      const template = /^\/render\/([^/]+)\/template\/(.+)$/.exec(pathname);
      if (template) {
        let id3;
        let asset;
        try {
          id3 = decodeURIComponent(template[1]);
          asset = decodeURIComponent(template[2]);
        } catch {
          return notFound();
        }
        let book = renders.get(id3)?.book;
        if (!book) {
          for (const snapshot2 of renders.values()) {
            if (snapshot2.book.templateHash === id3) {
              book = snapshot2.book;
              break;
            }
          }
        }
        if (!book && session.book.templateHash === id3) book = session.book;
        const bytes = book?.assets.files.get(asset);
        if (!bytes) return notFound();
        return result(200, Buffer.from(bytes), {
          "content-type": assetTypes[extname12(asset).toLowerCase()] ?? "application/octet-stream"
        });
      }
      const view = /^\/render\/([a-f0-9-]{36})(?:\/(.*))?$/.exec(pathname);
      if (!view) return notFound();
      const [, id2, resource = ""] = view;
      const snapshot = renders.get(id2);
      if (!snapshot) return notFound();
      if (resource === "data") {
        ensurePreviewPictureScope(snapshot.pictureSession);
        const data = renderDataFor(snapshot.book, id2, snapshot.mode);
        return result(200, JSON.stringify(data), {
          "content-type": "application/json; charset=utf-8",
          "cache-control": "no-store"
        });
      }
      const photoMatch = /^(?:turned\/(\d+m?)\/)?(photo|proof-photo|thumb)\/([\w-]+)(?:\/([1-9]\d{0,5}))?$/.exec(resource);
      if (photoMatch) {
        if (method !== "GET" && method !== "HEAD") return notFound();
        const [, turned, kind, photoId, size] = photoMatch;
        const orientation = turned === void 0 ? upright : parseOrientation(turned);
        if (!orientation) return notFound();
        const photo = snapshot.book.photos.get(photoId);
        if (!photo) return notFound();
        const rendition = kind === "thumb" ? "thumb" : kind === "proof-photo" ? "export" : snapshot.mode === "export" ? "export" : "preview";
        const width = size && rendition === "export" ? Number(size) : void 0;
        const priority = rendition === "preview" ? 0 : 1;
        const file = await queuedPhotoFile(photo, rendition, width, priority, orientation);
        const headers = { "content-type": contentTypesByExt[extname12(file).toLowerCase()] ?? "image/jpeg" };
        if (init.byPath) return { status: 200, headers, body: Buffer.alloc(0), path: file };
        return result(200, await readFile14(file), headers);
      }
      if (resource === "template-preview") {
        const declared = url.searchParams.get("path") ?? "";
        const { file: _file, ...report } = await readTemplatePreview(join32(snapshot.book.folder, "template"), declared);
        return result(200, JSON.stringify(report), {
          "content-type": "application/json; charset=utf-8",
          "cache-control": "no-store"
        });
      }
      return notFound();
    },
    /** Releases what is this book's; the process's parts stay for the other books (context.ts). A second caller waits
     *  for the same close. */
    close() {
      return closing ??= closeBook();
    }
  };
  let closing;
  async function closeBook() {
    closed = true;
    watcher.discard();
    clearTimeout(linkedTimer);
    linkedWatch?.stop();
    await shared.closing();
    exportJob?.abort();
    checkJob?.abort();
    await Promise.all([templateFrames?.close(), renderer2.close()]).catch(() => {
    });
    await templates.close().catch(() => {
    });
    const settledWithin = (work2, ms) => Promise.race([
      work2.then(() => true, () => true),
      new Promise((resolve10) => {
        const timer2 = setTimeout(() => resolve10(false), ms);
        timer2.unref?.();
      })
    ]);
    await settledWithin(checkRenditions.close(), 5e3);
    const idle = await settledWithin(mutationWork, 1e4);
    await settledWithin(SourceStore.release(bookFolder), 5e3);
    if (releaseLock) await AssetFacts.release(bookFolder).catch(() => {
    });
    await settledWithin(Promise.resolve(session.close()), 5e3);
    if (idle) await unlock();
    else console.error("ImageFlow document service closed with a write still running; its writer lock ends with the process.");
    if (idle) leaveFolders();
    else void mutationWork.then(leaveFolders);
    await removeWork();
    await shared.left(idle ? void 0 : mutationWork);
  }
  let releasedHashesPromise;
  function releasedHashes() {
    releasedHashesPromise ??= (async () => {
      try {
        const file = JSON.parse(await readFile14(join32(root2, "sample", "released-templates.json"), "utf8"));
        return new Set(Object.keys(file.templates ?? {}).filter((hash) => /^[a-f0-9]{64}$/.test(hash)));
      } catch {
        return /* @__PURE__ */ new Set();
      }
    })();
    return releasedHashesPromise;
  }
  let builtInHashesPromise;
  function builtInHashes() {
    builtInHashesPromise ??= (async () => {
      const hashes = /* @__PURE__ */ new Set();
      try {
        const list = JSON.parse(await readFile14(join32(root2, "sample", "starters.json"), "utf8"));
        for (const entry of list) {
          if (typeof entry.folder !== "string") continue;
          try {
            const folder = join32(root2, "sample", entry.folder, "template");
            hashes.add(await hashTemplateFiles(folder, await listTemplateFiles(folder)));
          } catch {
          }
        }
      } catch {
      }
      return hashes;
    })();
    return builtInHashesPromise;
  }
  async function prepareNetwork(book) {
    const hash = book.templateHash;
    let declared = [];
    try {
      declared = [...new Set((await loadTemplateInfo(book)).info.network ?? [])];
    } catch {
    }
    let origins = [];
    if (hash && declared.length) {
      const trusted = (await releasedHashes()).has(hash) || (await builtInHashes()).has(hash);
      if (trusted) origins = declared;
    }
    if (!hash) return;
    const before = network.get(hash);
    network.set(hash, origins);
    if (before?.join(" ") !== origins.join(" ")) {
      for (const snapshot of renders.values()) snapshot.pictureSession.pictureScope = void 0;
    }
  }
  try {
    await prepareNetwork(session.book);
  } catch (error) {
    await backend.close();
    throw error;
  }
  return backend;
}

// mac/service/session.ts
var errorMessage4 = (error) => error instanceof Error ? error.message : String(error);
function createSession(write, host) {
  let backend;
  let editor;
  let mounted = false;
  let active3;
  let sheets = [];
  let refreshPending = false;
  let lastRevision;
  let greeted = false;
  let hostsPages;
  const appFrames = createAppFrames((operation, params) => channel.request(operation, params));
  let appGone = false;
  let loseApp;
  const appLost = new Promise((_, reject) => {
    loseApp = () => reject(new Error("The app closed the channel."));
  });
  appLost.catch(() => {
  });
  const onPage = (shown2) => Promise.race([appLost, shown2]);
  let cleaning;
  let opening;
  let exporting;
  let turn = Promise.resolve();
  function inTurn(task) {
    const next = turn.then(task);
    turn = next.catch(() => {
    }).then(() => new Promise((resolve10) => setImmediate(resolve10)));
    return next;
  }
  async function ask(method, request) {
    const result2 = await backend.call(method, request ? [request] : []);
    if (result2.error) throw new Error(result2.error);
    return result2.value;
  }
  async function assetsForReply() {
    try {
      return await ask("assets");
    } catch (error) {
      console.error("ImageFlow document service could not read the book\u2019s assets:", error);
      return void 0;
    }
  }
  async function bookInfoForReply() {
    try {
      return await ask("bookInfo");
    } catch (error) {
      console.error("ImageFlow document service could not read the book\u2019s print sizes:", error);
      return void 0;
    }
  }
  async function currentRevision() {
    return lastRevision ?? (await ask("currentProject"))?.id;
  }
  async function previewURLs(revision) {
    const at = revision ?? (await ask("currentProject")).id;
    return sheets.map((spread) => editor.origins.render + "/render/" + at + "?view=sheet&spread=" + encodeURIComponent(spread));
  }
  function requireSheet(sheet2) {
    if (!sheets[sheet2]) throw new Error("Invalid spread");
  }
  function requireNoLiveEditor() {
    if (active3 !== void 0) throw new Error("Finish the active editor before changing the book.");
  }
  function historyOf(history2) {
    const { undo, redo, reset } = history2;
    return { canUndo: !!undo, canRedo: !!redo, ...undo ? { undo } : {}, ...redo ? { redo } : {}, ...reset ? { reset } : {} };
  }
  const withHistory = (sidebar, history2) => history2 ?? { canUndo: sidebar.canUndo, canRedo: sidebar.canRedo };
  async function committed({ sheet: sheet2, sidebar, changed, revision, affectedSpreadIDs, history: history2, message: message2, layouts, inspector }, info = false) {
    sheets = sidebar.ids;
    if (changed) refreshPending = true;
    lastRevision = revision;
    return {
      sheet: sheet2,
      previews: await previewURLs(revision),
      sidebar,
      revision,
      affectedSpreadIDs: affectedSpreadIDs ?? [],
      history: withHistory(sidebar, history2),
      assets: await assetsForReply(),
      ...message2 ? { message: message2 } : {},
      ...layouts ? { layouts } : {},
      ...inspector ? { inspector } : {},
      ...info ? { info: await bookInfoForReply() } : {}
    };
  }
  async function sourcesChanged(sheet2, { changed, message: message2, affected }) {
    const state = await ask("sidebar", { op: "state", sheet: sheet2, saved: true });
    const { sidebar, revision, history: history2 } = state;
    sheets = sidebar.ids;
    if (revision) lastRevision = revision;
    if (changed) refreshPending = true;
    return {
      sheet: sheet2,
      previews: await previewURLs(revision),
      sidebar,
      revision,
      affectedSpreadIDs: affected ?? [],
      history: withHistory(sidebar, history2),
      assets: await assetsForReply(),
      ...message2 ? { message: message2 } : {}
    };
  }
  function requireBook({ book }) {
    if (!backend || !editor) throw new Error("No book is open.");
    if (book !== backend.handle) throw new Error("The document service does not have this book open.");
  }
  const onBook2 = (run3) => async (params, context) => {
    requireBook(context);
    return await inTurn(() => run3(params, context));
  };
  const sidebarEdit = (op) => onBook2(async ({ sheet: sheet2, spread, revision, target, format }) => {
    requireSheet(sheet2);
    requireNoLiveEditor();
    const value = await ask("sidebar", { op, sheet: sheet2, target, spread, format, revision });
    return await committed(value, op === "format" || op === "undo" || op === "redo");
  });
  const inspectorEdit = (op) => onBook2(async (request) => {
    requireSheet(request.sheet);
    requireNoLiveEditor();
    return await committed(await ask("inspector", { ...request, op }));
  });
  const importing = (op) => onBook2(async ({ sheet: sheet2, ...request }) => {
    requireSheet(sheet2);
    requireNoLiveEditor();
    return await sourcesChanged(sheet2, await ask("import", { ...request, op }));
  });
  const repair = (op) => onBook2(async ({ sheet: sheet2, ...request }) => {
    requireSheet(sheet2);
    requireNoLiveEditor();
    return await sourcesChanged(sheet2, await ask("source", { ...request, op }));
  });
  const lightroom = (op, reply) => onBook2(async (request) => reply(await ask("source", { ...request, op })));
  const notice2 = ({ message: message2 }) => message2 ? { message: message2 } : {};
  async function start() {
    backend = await host.openBackend(hostsPages ? appFrames : void 0);
    forwardBackendEvents(backend);
    const current = await ask("currentProject");
    if (!current) throw new Error("Could not read the opened book.");
    sheets = current.sheets ?? [...current.project.cover ? [".cover"] : [], ...current.project.spreads.map((spread) => spread.id)];
    if (!sheets.length) throw new Error("The starter book has no sheets.");
    editor = await host.startEditor(backend);
    console.error("ImageFlow document service book: " + backend.bookFolder);
    const { sidebar, revision = current.id, history: history2 } = await ask("sidebar", { op: "state", sheet: 0 });
    sheets = sidebar.ids;
    lastRevision = revision;
    return {
      book: backend.handle,
      url: editor.url,
      cookieName: editor.cookieName,
      previews: await previewURLs(revision),
      sidebar,
      revision,
      history: withHistory(sidebar, history2),
      assets: await assetsForReply(),
      info: await bookInfoForReply()
    };
  }
  async function reportBookChange(change) {
    if (appGone || cleaning || !backend) return;
    const book = backend.handle;
    if (!("value" in change)) {
      channel.event("bookChanged", book, "error" in change ? { error: change.error } : { building: true, ...change.quiet ? { quiet: true } : {} });
      return;
    }
    try {
      const { sidebar, revision, history: history2 } = await ask("sidebar", { op: "state", sheet: 0 });
      const spread = active3 === void 0 ? void 0 : sheets[active3];
      sheets = sidebar.ids;
      if (spread !== void 0) {
        const moved = sheets.indexOf(spread);
        active3 = moved < 0 ? void 0 : moved;
      }
      lastRevision = revision;
      channel.event("bookChanged", book, {
        revision,
        previews: await previewURLs(revision),
        sidebar,
        history: history2,
        assets: await assetsForReply(),
        info: await bookInfoForReply()
      });
    } catch (error) {
      channel.event("bookChanged", book, { error: errorMessage4(error) });
    }
  }
  function forwardBackendEvents(source) {
    source.setJobListener((event) => {
      if (event.kind === "progress") {
        const { text: text3, done, total, cancel } = event;
        channel.event("exportProgress", source.handle, {
          text: text3,
          ...Number.isInteger(done) && Number.isInteger(total) ? { done, total } : {},
          ...cancel ? { cancel: true } : {}
        });
      } else if (event.kind === "exportDone") {
        const { kind: _kind, token: token2, error, cancelled: cancelled2, path, warnings, errors } = event;
        const waiter = exporting;
        exporting = void 0;
        if (!waiter) void source.call("export", [{ op: "discard", token: token2 }]);
        else if (error !== void 0) waiter.reject(new Error(error));
        else waiter.resolve(cancelled2 ? { cancelled: true } : { token: token2, path, warnings, errors });
      } else if (event.kind === "checkDone") {
        channel.event("checkFinished", source.handle, event.report);
      } else if (event.kind === "bookChanged") {
        if ("value" in event.change) lastRevision = event.change.value.id;
        void inTurn(() => reportBookChange(event.change)).catch((error) => console.error("ImageFlow document service:", error));
      }
    });
  }
  const handlers = {
    async hello({ protocolVersion: theirs, hiddenPages }) {
      greeted = theirs === protocolVersion;
      if (greeted) hostsPages ??= hiddenPages === true;
      if (!greeted) {
        throw new Error("ImageFlow and its document service do not match: the app speaks protocol version " + theirs + " and the service version " + protocolVersion + ". Install ImageFlow again, or rebuild it.");
      }
      return { protocolVersion, ...hostsPages ? { printFolder: await appFrames.folder() } : {} };
    },
    async openBook() {
      if (opening) throw new Error("The book is already open.");
      if (cleaning) throw new Error("The document service is closing.");
      const opened = inTurn(start);
      turn = turn.then(() => new Promise((resolve10) => setImmediate(resolve10)));
      opening = opened.catch(() => {
      });
      try {
        return await opened;
      } catch (error) {
        console.error(errorMessage4(error));
        host.openFailed?.();
        throw error;
      }
    },
    openSheet: onBook2(async ({ sheet: sheet2 }) => {
      requireSheet(sheet2);
      if (!mounted) {
        await onPage(editor.ready(sheet2));
        mounted = true;
        refreshPending = false;
      } else {
        if (refreshPending) {
          await onPage(editor.reload(lastRevision));
          refreshPending = false;
        }
        await onPage(editor.select(sheet2));
      }
      active3 = sheet2;
      return { sheet: sheet2 };
    }),
    // A rejected finish leaves the editor live, and keeps blocking changes until one succeeds. It cancels a close too,
    // so only a failed save rejects it: the state after a save answers without a template it cannot read.
    finishSheet: onBook2(async ({ sheet: sheet2 }) => {
      requireSheet(sheet2);
      const saved = await editor.finish();
      active3 = void 0;
      const finished = Number.isInteger(saved?.sheet) ? saved.sheet : sheet2;
      const { sidebar, revision: stateRevision, history: history2 } = await ask("sidebar", { op: "state", sheet: finished, saved: true });
      sheets = sidebar.ids;
      const revision = stateRevision ?? saved?.summary?.id;
      const affectedSpreadIDs = revision && lastRevision && revision !== lastRevision ? sidebar.ids.slice() : [];
      if (revision) lastRevision = revision;
      return {
        sheet: finished,
        preview: (await previewURLs(revision))[finished],
        sidebar,
        revision,
        affectedSpreadIDs,
        history: history2,
        assets: await assetsForReply()
      };
    }),
    reloadBook: onBook2(async () => {
      const value = await ask("reload") ?? {};
      const ids = value.project && Array.isArray(value.project.spreads) ? [...sheets[0] === ".cover" ? [".cover"] : [], ...value.project.spreads.map((spread) => spread?.id)] : void 0;
      if (ids && ids.length && ids.every((entry) => typeof entry === "string")) sheets = ids;
      const revision = typeof value.id === "string" ? value.id : void 0;
      if (revision) lastRevision = revision;
      if (mounted && active3 !== void 0) await onPage(editor.select(active3));
      else if (mounted) refreshPending = true;
      return {
        ...value.templateHash ? { templateHash: value.templateHash } : {},
        ...revision ? { revision } : {},
        ...value.history ? { history: historyOf(value.history) } : {},
        assets: await assetsForReply(),
        info: await bookInfoForReply()
      };
    }),
    getSidebar: onBook2(async ({ sheet: sheet2 }) => {
      requireSheet(sheet2);
      return await committed(await ask("sidebar", { op: "state", sheet: sheet2 }));
    }),
    moveSpread: sidebarEdit("move"),
    swapSpreadPages: sidebarEdit("swap"),
    undo: sidebarEdit("undo"),
    redo: sidebarEdit("redo"),
    addSpread: sidebarEdit("add"),
    duplicateSpread: sidebarEdit("duplicate"),
    deleteSpread: sidebarEdit("delete"),
    moveSpreadToStart: sidebarEdit("start"),
    moveSpreadToEnd: sidebarEdit("end"),
    changeFormat: sidebarEdit("format"),
    // The state queries are reads, so the picker and the Inspector can fill in while a sheet is open.
    getLayouts: onBook2(async ({ sheet: sheet2, page: page2 }) => {
      requireSheet(sheet2);
      const layouts = await ask("layouts", { op: "state", sheet: sheet2, page: page2 });
      return { sheet: sheet2, layouts, revision: await currentRevision() };
    }),
    switchLayout: onBook2(async (request) => {
      requireSheet(request.sheet);
      requireNoLiveEditor();
      return await committed(await ask("layouts", { ...request, op: "switch" }));
    }),
    getInspector: onBook2(async (request) => {
      requireSheet(request.sheet);
      const inspector = await ask("inspector", { ...request, op: "state" });
      return { sheet: request.sheet, inspector, revision: await currentRevision() };
    }),
    setParameter: inspectorEdit("set"),
    setSelectedParameter: inspectorEdit("set"),
    replacePhoto: inspectorEdit("replacePhoto"),
    getAssets: onBook2(async () => {
      const revision = await currentRevision();
      const assets = await assetsForReply();
      return { ...assets ? { assets } : {}, ...revision ? { revision } : {} };
    }),
    getBookInfo: onBook2(async () => ({ info: await bookInfoForReply() })),
    importFiles: importing("files"),
    importPhotos: importing("provided"),
    retrySources: repair("retry"),
    locateSource: repair("locate"),
    locateSourcesInFolder: repair("locate-folder"),
    removeSources: repair("remove"),
    renameSource: repair("rename"),
    createText: repair("new-text"),
    getLightroomConnection: lightroom("lightroom-state", ({ connection }) => connection ? { lightroom: connection } : {}),
    getLightroomSelection: lightroom("lightroom-selection", ({ selection }) => ({ selection })),
    showInLightroom: lightroom("show-lightroom", notice2),
    launchLightroom: lightroom("launch", notice2),
    async exportBook({ surface }, context) {
      requireBook(context);
      const { signal } = context;
      const { finished } = await inTurn(async () => {
        if (signal.aborted) return { finished: Promise.resolve({ cancelled: true }) };
        if (exporting) throw new Error("An export is already running.");
        const finished2 = new Promise((resolve10, reject) => {
          exporting = { resolve: resolve10, reject };
        });
        try {
          await ask("export", { op: "render", surface });
        } catch (error) {
          exporting = void 0;
          throw error;
        }
        const cancel = () => {
          void backend?.call("export", [{ op: "cancel" }]);
        };
        if (signal.aborted) cancel();
        else signal.addEventListener("abort", cancel, { once: true });
        return { finished: finished2 };
      });
      return await finished;
    },
    commitExport: onBook2(async (request) => await ask("export", { ...request, op: "commit" })),
    discardExport: onBook2(async (request) => await ask("export", { ...request, op: "discard" })),
    checkBook: onBook2(async () => await ask("check", { op: "run" })),
    // Not in turn: the revision a preview shows is in its URL, so a command under way does not hold it up.
    async preparePreview({ page: page2, url }, context) {
      requireBook(context);
      if (!hostsPages) throw new Error("The app hosts no hidden pages.");
      const { serve, ...preview2 } = backend.previewPage(url);
      appFrames.preview(page2, serve);
      return preview2;
    },
    async releasePreview({ page: page2 }) {
      await appFrames.release(page2);
      return {};
    },
    // Not in turn and about no book: a command in turn, `openBook` among them, may be waiting for this very page.
    pageResource: async ({ page: page2, url, upload, type }) => await appFrames.resource(page2, url, upload === void 0 ? void 0 : { path: upload, type: type ?? "" })
  };
  const guarded2 = Object.fromEntries(Object.entries(handlers).map(([operation, handle]) => [
    operation,
    operation === "hello" ? handle : async (params, context) => {
      if (!greeted) throw new Error("The document service answers nothing before a hello with its protocol version.");
      return await handle(params, context);
    }
  ]));
  const channel = createChannel(write, guarded2);
  async function closeAll() {
    await opening;
    if (editor && active3 !== void 0) {
      await Promise.race([
        editor.finish().catch((error) => console.error("ImageFlow document service could not finish the live editor:", errorMessage4(error))),
        new Promise((resolve10) => {
          setTimeout(resolve10, 3e3).unref();
        })
      ]);
    }
    if (editor) await Promise.resolve(editor.close()).catch(console.error);
    else if (backend) await Promise.resolve(backend.close()).catch(console.error);
    editor = void 0;
    backend = void 0;
    await appFrames.dispose();
  }
  return {
    channel,
    receive: (line) => channel.receive(line),
    /** stdin has ended: nobody is left to answer or to tell. A running export is cancelled. */
    disconnect() {
      appGone = true;
      loseApp();
      channel.close();
    },
    /** Settles when the commands received so far have been worked through. */
    idle: () => turn.then(() => {
    }),
    /** Saves a live editor and closes the book; a second caller waits for the same close. */
    close: () => cleaning ??= closeAll()
  };
}
export {
  createNodeBackend,
  createSession,
  readLines
};
