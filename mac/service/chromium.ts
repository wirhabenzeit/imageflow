// The pages of a host that has none of its own (pages.ts): the headless checks, the unit tests and the WebKit build. A
// headless Chromium installed outside the app, driven by Playwright, started on first use and kept for the service's
// lifetime. The book's template is read in it, and its book views print to PDF and answer authoring checks there, in
// plain Node — the role Electron's hidden BrowserWindow plays for desktop/export.ts and desktop/preview.ts. Where the
// app hosts hidden pages, this file is never loaded (context.ts).
//
// Every page here runs the book's template: code from whoever made the book. It gets what Electron's render windows get
// and no more: the sandbox, no popups, no network beyond what a trusted template may reach (ADR 0006), and no WebRTC
// around that (desktop/network-gate.ts).
//
// The bundle keeps npm packages external, so playwright-core resolves from the repository's node_modules at runtime,
// where it is imported only to launch; the browser binary comes from PLAYWRIGHT_CHROMIUM_EXECUTABLE or Playwright's
// cache (~/Library/Caches/ms-playwright), exactly as mac/checks/service.mjs finds it.
import { spawn } from 'node:child_process';
import { access, readdir } from 'node:fs/promises';
import type { Socket } from 'node:net';
import { homedir, userInfo } from 'node:os';
import { join } from 'node:path';
import type { Browser, BrowserContext, BrowserContextOptions } from 'playwright-core';
import { renderIdleMs } from '../../src/render-budget';
import type { RenderStatus } from '../../src/desktop';
import { declarationsLoadMs, declarationsTimeout, printSettings, readyToPrint, renderTimedOut, reportDeclarations,
  titlesMs, within } from './pages';
import type { BookRenderer, DeclarationFrames, DeclarationsFrame, PageHost, PaperSize, ReadyStatus, RenderJob,
  RenderServer, Serve } from './pages';

// A proxy that is not there (the discard port, as desktop/network-gate.ts `nowhere`): whatever a page sends to it fails.
const nowhere = 'http://127.0.0.1:9';
// WebRTC goes through the proxy or not at all. Chromium's two builds (full and headless shell) read one spelling each.
const webrtc = ['--webrtc-ip-handling-policy=disable_non_proxied_udp', '--force-webrtc-ip-handling-policy=disable_non_proxied_udp'];

/** Playwright's two Chromium builds: the full one prints and checks, as it always has; the headless shell reads
 *  templates, since it starts faster. */
export type ChromiumBuild = 'full' | 'shell';
const builds: Record<ChromiumBuild, { folder: RegExp; paths: string[][] }> = {
  full: { folder: /^chromium-\d+$/, paths: ['chrome-mac-arm64', 'chrome-mac-x64']
    .map((arch) => [arch, 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing']) },
  shell: { folder: /^chromium_headless_shell-\d+$/, paths: ['chrome-headless-shell-mac-arm64', 'chrome-headless-shell-mac-x64']
    .map((arch) => [arch, 'chrome-headless-shell']) },
};

/** The Chromium to drive, if this machine has one: the build asked for, else the full one. */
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

/** Ends the browser when this process ends without closing it. Chromium leaves by itself when the pipe to it closes, but
 *  not while a page is open: a service killed during a book check would leave it running for good. So a shell
 *  waits on a pipe that only this process holds, which closes however this process ends, and then ends the browser and
 *  its helpers: Playwright gives them a process group of their own. Started before the first page. */
async function endWithService(browser: Browser) {
  const session = await browser.newBrowserCDPSession();
  const { processInfo } = await session.send('SystemInfo.getProcessInfo');
  await session.detach();
  const pid = processInfo.find(({ type }) => type === 'browser')?.id;
  if (!pid || pid < 2) throw new Error('Chromium did not name its process.');
  // Of its own group too, so that what ends the service's group leaves it to do its work.
  const watcher = spawn('/bin/sh', ['-c', 'read -r _ || kill -KILL "-$1"', 'sh', String(pid)],
    { detached: true, stdio: ['pipe', 'ignore', 'ignore'] });
  watcher.on('error', (error) => console.error('ImageFlow document service cannot watch its Chromium:', error.message));
  watcher.stdin.on('error', () => {});
  watcher.unref();
  (watcher.stdin as Socket).unref();
  // A browser that has gone needs no ending, and its number may become another process's.
  const gone = () => { watcher.stdin.end('gone\n'); };
  browser.once('disconnected', gone);
  if (!browser.isConnected()) gone();
}

/** One headless Chromium of one build for every book of the process, started on first use. A book drives it through a
 *  ServiceChromium of its own. */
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
        try {
          const { chromium } = await import('playwright-core');
          const executablePath = await chromiumExecutable(this.build);
          // Signals are the service's own (worker.mjs): Playwright's handlers would exit the process before the book's
          // writer lock is released.
          const browser = await chromium.launch({ headless: true, chromiumSandbox: true, args: webrtc,
            handleSIGINT: false, handleSIGTERM: false, handleSIGHUP: false, ...(executablePath ? { executablePath } : {}) });
          try {
            await endWithService(browser);
          } catch (error) {
            await browser.close().catch(() => {});
            throw error;
          }
          return browser;
        } catch (error) {
          throw new Error('This build has no browser of its own for template code, and the document service could not'
            + ' start Playwright’s Chromium (install it with `npx playwright-core install chromium`): '
            // Its first line: the rest is Playwright's own advice, which names another command.
            + (error instanceof Error ? error.message : String(error)).split('\n')[0]);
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
export class ServiceChromium implements DeclarationFrames {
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

/** The host of a service whose app has no pages (context.ts). */
export function playwrightPages(): PageHost & { close(): Promise<void> } {
  // One pair for all books, each started when a book first needs it.
  const template = new SharedChromium('shell');
  const service = new SharedChromium();
  return {
    frames() {
      // Started while the book loads, as the first sidebar state needs its template.
      template.warm();
      return new ServiceChromium(template);
    },
    renderer(server: () => RenderServer): BookRenderer {
      const book = new ServiceChromium(service);
      // The pages ask the render server, with the session's cookie.
      const visit = ({ path, budget, network }: RenderJob) => {
        const { origin, secret, cookieName } = server();
        return { url: origin + path, session: { secret, cookieName, renderOrigin: origin, budget, network } };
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
        close: () => book.close(),
      };
    },
    async close() {
      await Promise.all([template.close(), service.close()]);
    },
  };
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
