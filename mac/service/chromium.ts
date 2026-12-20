// The document service's own headless Chromium (Playwright, the same build the app's checks drive): the render
// origin's book views print to PDF and answer authoring checks here, and the book's template is read here
// (template-reader.ts), in plain Node — the role Electron's hidden BrowserWindow plays for desktop/export.ts and
// desktop/preview.ts. Kept for the service's lifetime once launched.
//
// Every page here runs the book's template: code from whoever made the book. It gets what Electron's render windows get
// and no more: the sandbox, no popups, no network beyond what a trusted template may reach (ADR 0006), and no WebRTC
// around that (desktop/network-gate.ts).
//
// The bundle keeps npm packages external, so playwright-core resolves from the repository's node_modules at
// runtime; the browser binary comes from Playwright's cache (~/Library/Caches/ms-playwright) or
// PLAYWRIGHT_CHROMIUM_EXECUTABLE, exactly as mac/checks/service.mjs finds it.
import { access, readdir } from 'node:fs/promises';
import { homedir, userInfo } from 'node:os';
import { join } from 'node:path';
import { chromium } from 'playwright-core';
import type { Browser, BrowserContext, BrowserContextOptions } from 'playwright-core';
import { renderIdleMs } from '../../src/render-budget';
import type { RenderStatus } from '../../src/desktop';
import type { RenderProject } from '../../src/project';

// A proxy that is not there (the discard port, as desktop/network-gate.ts `nowhere`): whatever a page sends to it fails.
const nowhere = 'http://127.0.0.1:9';
/** How long a template may take to load in its frame, and to name the sheets. */
export const declarationsLoadMs = 30_000;
export const titlesMs = 15_000;
// WebRTC goes through the proxy or not at all. Chromium's two builds (full and headless shell) read one spelling each.
const webrtc = ['--webrtc-ip-handling-policy=disable_non_proxied_udp', '--force-webrtc-ip-handling-policy=disable_non_proxied_udp'];

/** Playwright's two Chromium builds: the full one prints and checks, as it always has; the headless shell reads
 *  templates, since it starts faster and ends with the service even when that is killed. */
export type ChromiumBuild = 'full' | 'shell';
const builds: Record<ChromiumBuild, { folder: RegExp; paths: string[][] }> = {
  full: { folder: /^chromium-\d+$/, paths: ['chrome-mac-arm64', 'chrome-mac-x64']
    .map((arch) => [arch, 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing']) },
  shell: { folder: /^chromium_headless_shell-\d+$/, paths: ['chrome-headless-shell-mac-arm64', 'chrome-headless-shell-mac-x64']
    .map((arch) => [arch, 'chrome-headless-shell']) },
};

/** The Chromium the service drives, if this machine has one: the build asked for, else the full one. */
async function chromiumExecutable(build: ChromiumBuild): Promise<string | undefined> {
  if (process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE) return process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE;
  // The account's own home too: a check runs the service with a temporary HOME, and Chromium is installed in the real one.
  for (const { folder, paths } of build === 'shell' ? [builds.shell, builds.full] : [builds.full]) {
    for (const home of new Set([homedir(), userInfo().homedir])) {
      const cache = join(home, 'Library', 'Caches', 'ms-playwright');
      let names: string[] = [];
      try { names = await readdir(cache); } catch { continue; }
      for (const name of names.filter((entry) => folder.test(entry)).sort((a, b) => Number(b.split('-')[1]) - Number(a.split('-')[1]))) {
        for (const path of paths) {
          const candidate = join(cache, name, ...path);
          try { await access(candidate); return candidate; } catch { /* try next */ }
        }
      }
    }
  }
  // Playwright's default lookup.
  return undefined;
}

/** What one visit to a render URL needs: the session cookie the render origin requires, the idle budget a waiting
 *  render allows before it reports its own timeout (src/render-budget.ts, by render mode), and the origins the book's
 *  template may reach. */
export type RenderSession = { secret: string; cookieName: string; renderOrigin: string; budget: 'export' | 'check'; network: readonly string[] };

/** An answer to a frame's request: the bytes, or the file that holds them. */
export type FrameResponse = { status: number; headers: Record<string, string> } & ({ body: Buffer } | { path: string });
/** Answers one request of a page that no server is behind, or refuses it with undefined. `upload` is what a page
 *  sends, which only a preview's page does. */
export type Serve = (url: URL, upload?: { body: Buffer; type: string }) => Promise<FrameResponse | undefined>;

/** One render of the book: a Book check's, or a print export's. */
export type RenderJob = {
  /** `/render/<id>`, with its view. */
  path: string;
  /** The idle budget a waiting render allows (src/render-budget.ts, by render mode). */
  budget: 'export' | 'check';
  /** The origins the book's template may reach (ADR 0006). */
  network: readonly string[];
  /** What a hidden page of the app is answered from; the service's Chromium asks the render server instead. */
  serve: Serve;
};
export type ReadyStatus = Extract<RenderStatus, { state: 'ready' }>;
/** The paper a print's caller derives from the ready status, in mm. */
export type PaperSize = { outputWidth: number; height: number };

/** Where a book's Book check and PDF export render: its ServiceChromium (backend.ts), or the app's hidden pages
 *  (app-frames.ts). */
export type BookRenderer = {
  /** The status the render reports once every picture is drawn or failed: 'ready' with its units and findings,
   *  'error' with the render's message, or its own timeout error. */
  renderStatus(job: RenderJob, signal?: AbortSignal): Promise<RenderStatus>;
  /** The printed PDF of the render: its status once ready (an error status throws, as printBook does), the paper size
   *  `targetFor` derives from that status, then the bytes Chromium's print pipeline produced at that size. */
  printPdf(job: RenderJob, signal: AbortSignal | undefined, targetFor: (status: ReadyStatus) => PaperSize):
    Promise<{ status: ReadyStatus; bytes: Uint8Array }>;
  close(): Promise<void>;
};

/** How a book is printed, by both engines; the margins are zero, and there is no header, footer, outline or tag. */
export const printSettings = { preferCSSPageSize: true, printBackground: true, scale: 1 };
/** mm as Playwright's `page.pdf` turns them into inches, so that the app's engine gets the very same paper. */
export const paperInches = (mm: number) => mm * 3.78 / 96;
/** What an error status, or a ready one, is for a print. */
export function readyToPrint(status: RenderStatus): ReadyStatus {
  if (status.state !== 'ready') throw new Error(status.state === 'error' ? status.message : 'The book did not render.');
  return status;
}
export const renderTimedOut = (idleMs: number) =>
  'Timed out rendering the book: nothing finished drawing for ' + Math.round(idleMs / 1000) + ' s.';
/** A loaded `view=declarations` page. What it returns is JSON written by a page the template controls. */
export type DeclarationsFrame = {
  declarations: string;
  titles(data: RenderProject): Promise<string>;
  alive(): boolean;
  close(): Promise<void>;
};

/** Where the frames that read a template are made: a book's ServiceChromium, or the app's browser engine
 *  (app-frames.ts). Every request of a frame `serve` answers or refuses. */
export type DeclarationFrames = {
  openDeclarations(url: string, serve: Serve): Promise<DeclarationsFrame>;
  /** Starts the engine ahead of the first frame, where that takes a while. */
  warm(): void;
  close(): Promise<void>;
};

/** The template did not finish loading in time. */
export class TemplateTimeout extends Error {}
export const declarationsTimeout = () =>
  new TemplateTimeout('Timed out loading the template: it did not finish within ' + declarationsLoadMs / 1000 + ' s.');

/** Run in a declarations page once it is ready or has failed: what is read of it. Passed to the page as source. */
export const reportDeclarations = () => {
  const status = window.imageflowRenderStatus;
  return JSON.stringify(window.imageflowSheetTitles ? { info: window.imageflowTemplate }
    : status?.state === 'error' ? { error: status.message, issue: status.declarationIssues?.[0] }
      : { error: 'The template did not load.' });
};

/** `work`, unless it takes longer than `ms`: template code can loop for ever. */
export async function within<T>(work: Promise<T>, ms: number, failure: Error): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([work, new Promise<never>((_, reject) => { timer = setTimeout(() => reject(failure), ms); })]);
  } finally {
    clearTimeout(timer);
  }
}

/** One headless Chromium for every book of the process (context.ts), started on first use. A book drives it through
 *  a ServiceChromium of its own. */
export class SharedChromium {
  private browser?: Browser;
  private launch?: Promise<Browser>;
  private closed = false;

  constructor(private readonly build: ChromiumBuild = 'full') {}

  async ensure(): Promise<Browser> {
    if (this.browser?.isConnected()) return this.browser;
    if (this.closed) throw new Error('The service renderer is closed.');
    // A browser that crashed took every book's pages with it. The jobs that were running have failed; the next one
    // starts a new browser, so that the books still open do not stay without one.
    if (this.browser) { this.browser = undefined; this.launch = undefined; }
    if (!this.launch) {
      this.launch = (async () => {
        const executablePath = await chromiumExecutable(this.build);
        try {
          // Signals are the service's own (worker.mjs): Playwright's handlers would exit the process before the book's
          // writer lock is released. The browser ends with the pipe to it.
          return await chromium.launch({ headless: true, chromiumSandbox: true, args: webrtc,
            handleSIGINT: false, handleSIGTERM: false, handleSIGHUP: false, ...(executablePath ? { executablePath } : {}) });
        } catch (error) {
          throw new Error('The document service could not start its headless Chromium for rendering (install it with'
            + ' `npx playwright-core install chromium`): ' + (error instanceof Error ? error.message : String(error)));
        }
      })();
      this.launch.catch(() => { if (this.launch) this.launch = undefined; });
    }
    const browser = await this.launch;
    // Closed while it started: close() has this launch and closes its browser.
    if (this.closed) throw new Error('The service renderer is closed.');
    if (!this.browser) this.browser = browser;
    return browser;
  }

  /** Starts the browser ahead of the first page that needs it; a failure is reported by that page. */
  warm() {
    void this.ensure().catch(() => {});
  }

  async close() {
    this.closed = true;
    const closing = this.launch?.then((browser) => browser.close()).catch(() => {});
    this.launch = undefined;
    this.browser = undefined;
    await closing;
  }
}

// Not awaited past a moment: closing a page whose script never ends must not hang the service.
const closeContext = (context: BrowserContext) =>
  within(context.close(), 5000, new Error('The renderer did not close.')).catch(() => {});

/** One book's use of a shared browser. Every page lives in a browser context of its own, so books share the process
 *  and nothing else; closing this closes the book's contexts, which fails its running jobs, and leaves other books'. */
export class ServiceChromium {
  private readonly contexts = new Set<BrowserContext>();
  private closed = false;

  constructor(private readonly shared: SharedChromium) {}

  private async newContext(options: BrowserContextOptions): Promise<BrowserContext> {
    const closed = () => new Error('The service renderer is closed.');
    if (this.closed) throw closed();
    const browser = await this.shared.ensure();
    if (this.closed) throw closed();
    const context = await browser.newContext(options);
    // The book may have closed while the context was made.
    if (this.closed) {
      await closeContext(context);
      throw closed();
    }
    this.contexts.add(context);
    context.once('close', () => this.contexts.delete(context));
    return context;
  }

  /** One render URL through a fresh context carrying the session cookie. `use` runs while it is open. */
  private async withPage<T>(url: string, session: RenderSession, signal: AbortSignal, use: (page: Awaited<ReturnType<BrowserContext['newPage']>>) => Promise<T>): Promise<T> {
    // Without origins to reach, the page reaches the render origin alone, also by navigating or a socket, which its
    // policy does not govern. Playwright proxies loopback too, so the editor's origin is refused with the rest.
    const context = await this.newContext(session.network.length ? {} : { proxy: { server: nowhere, bypass: new URL(session.renderOrigin).host } });
    try {
      signal.throwIfAborted();
      // HttpOnly: the template must not read the session's secret.
      await context.addCookies([{ name: session.cookieName, value: session.secret, url: session.renderOrigin, httpOnly: true, sameSite: 'Strict' }]);
      const page = await context.newPage();
      context.on('page', (popup) => { void popup.close().catch(() => {}); });
      try {
        await page.goto(url, { waitUntil: 'commit', timeout: renderIdleMs(session.budget) + 30_000 });
      } catch (error) {
        signal.throwIfAborted();
        // A subresource can abort the load while the document is still usable; a page that never arrived is not.
        if (page.url() !== url) throw error;
      }
      return await use(page);
    } finally {
      await context.close().catch(() => {});
    }
  }

  /** The status a render URL reports (BookRenderer.renderStatus) — the value renderOffscreen waits for in the
   *  Electron app, which the render view publishes as `window.imageflowRenderStatus`. */
  async renderStatus(url: string, session: RenderSession, signal?: AbortSignal): Promise<RenderStatus> {
    return await this.withPage(url, session, signal ?? new AbortController().signal, async (page) => {
      return await waitForRenderStatus(page, session, signal);
    });
  }

  /** The printed PDF of a render URL (BookRenderer.printPdf). */
  async printPdf(url: string, session: RenderSession, signal: AbortSignal | undefined,
    targetFor: (status: ReadyStatus) => PaperSize): Promise<{ status: ReadyStatus; bytes: Uint8Array }> {
    return await this.withPage(url, session, signal ?? new AbortController().signal, async (page) => {
      const status = readyToPrint(await waitForRenderStatus(page, session, signal));
      const target = targetFor(status);
      signal?.throwIfAborted();
      const printed = await page.pdf({
        width: target.outputWidth + 'mm',
        height: target.height + 'mm',
        ...printSettings,
        margin: { top: '0mm', right: '0mm', bottom: '0mm', left: '0mm' },
      });
      return { status, bytes: new Uint8Array(printed) };
    });
  }

  /** Starts the shared browser ahead of the first page that needs it. */
  warm() {
    if (!this.closed) this.shared.warm();
  }

  /** The `view=declarations` page of one template (template-reader.ts), every request of which `serve` answers or
   *  refuses: no server, cookie or network is behind it. */
  async openDeclarations(url: string, serve: Serve): Promise<DeclarationsFrame> {
    const context = await this.newContext({ proxy: { server: nowhere }, serviceWorkers: 'block', acceptDownloads: false });
    let crashed = false;
    let closed = false;
    const close = async () => {
      closed = true;
      await closeContext(context);
    };
    try {
      await context.route('**/*', async (route) => {
        try {
          const found = await serve(new URL(route.request().url()));
          // 'aborted' leaves the page as it is when template code navigates away, where another error replaces it.
          if (found) await route.fulfill(found);
          else await route.abort('aborted');
        } catch { /* the page is closing */ }
      });
      const page = await context.newPage();
      context.on('page', (popup) => { void popup.close().catch(() => {}); });
      page.on('crash', () => { crashed = true; });
      const declarations = await within((async () => {
        await page.goto(url, { waitUntil: 'commit' });
        await page.waitForFunction(() => window.imageflowSheetTitles || window.imageflowRenderStatus, undefined, { timeout: 0, polling: 20 });
        return await page.evaluate(reportDeclarations);
      })(), declarationsLoadMs, declarationsTimeout());
      return {
        declarations,
        alive: () => !closed && !crashed && !page.isClosed(),
        close,
        async titles(data) {
          const hung = new Error('Timed out naming the sheets.');
          try {
            return await within(page.evaluate((data) => JSON.stringify(window.imageflowSheetTitles!(data)), data), titlesMs, hung);
          } catch (error) {
            if (error === hung) await close();
            throw error;
          }
        },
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
}

/** Waits while the book makes progress: every picture has its own timeout, so the job gives up only when nothing
 *  has started or finished for longer than one picture may take (render-budget). Cancellation ends the wait by
 *  closing the context, which rejects the in-page promise.
 */
async function waitForRenderStatus(page: Awaited<ReturnType<BrowserContext['newPage']>>, session: RenderSession,
  signal?: AbortSignal): Promise<RenderStatus> {
  const idleMs = renderIdleMs(session.budget);
  const rendering: Promise<RenderStatus> = page.evaluate(({ idleMs, message }) => new Promise((resolve) => {
    const start = Date.now();
    const activity = () => (window as unknown as { imageflowRenderActivity?: number }).imageflowRenderActivity || 0;
    function check() {
      if (window.imageflowRenderStatus) resolve(window.imageflowRenderStatus);
      else if (Date.now() - Math.max(start, activity()) > idleMs) {
        resolve({ state: 'error', message });
      } else setTimeout(check, 50);
    }
    check();
  }), { idleMs, message: renderTimedOut(idleMs) });
  if (!signal) return await rendering;
  const cancelled = new Promise<RenderStatus>((_, reject) => {
    const abort = () => reject(signal.reason instanceof Error ? signal.reason : new Error('Cancelled.'));
    if (signal.aborted) abort();
    else signal.addEventListener('abort', abort, { once: true });
  });
  return await Promise.race([rendering, cancelled]);
}
