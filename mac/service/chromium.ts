// The document service's own headless Chromium (Playwright, the same build the app's checks drive): the render
// origin's book views print to PDF and answer authoring checks here, in plain Node — the role Electron's hidden
// BrowserWindow plays for desktop/export.ts. Launched on first use, kept for the service's lifetime.
//
// The bundle keeps npm packages external, so playwright-core resolves from the repository's node_modules at
// runtime; the browser binary comes from Playwright's cache (~/Library/Caches/ms-playwright) or
// PLAYWRIGHT_CHROMIUM_EXECUTABLE, exactly as mac/checks/service.mjs finds it.
import { access, readdir } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { chromium } from 'playwright-core';
import type { Browser, BrowserContext } from 'playwright-core';
import { renderIdleMs } from '../../src/render-budget';
import type { RenderStatus } from '../../src/desktop';

/** The Chromium the service drives, if this machine has one. */
async function chromiumExecutable(): Promise<string | undefined> {
  if (process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE) return process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE;
  const cache = join(homedir(), 'Library', 'Caches', 'ms-playwright');
  let names: string[] = [];
  try { names = await readdir(cache); } catch { /* use Playwright's default lookup */ }
  const candidates: string[] = [];
  for (const name of names.filter((entry) => /^chromium-\d+$/.test(entry)).sort((a, b) => Number(b.split('-')[1]) - Number(a.split('-')[1]))) {
    for (const arch of ['chrome-mac-arm64', 'chrome-mac-x64']) {
      candidates.push(join(cache, name, arch, 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing'));
    }
  }
  for (const candidate of candidates) {
    try { await access(candidate); return candidate; } catch { /* try next */ }
  }
  return undefined;
}

/** What one visit to a render URL needs: the session cookie the render origin requires, and the idle budget a
 *  waiting render allows before it reports its own timeout (src/render-budget.ts, by render mode). */
export type RenderSession = { secret: string; renderOrigin: string; budget: 'export' | 'check' };

export class ServiceChromium {
  private browser?: Browser;
  private launch?: Promise<Browser>;
  private closed = false;

  private async ensure(): Promise<Browser> {
    if (this.browser) return this.browser;
    if (this.closed) throw new Error('The service renderer is closed.');
    if (!this.launch) {
      this.launch = (async () => {
        const executablePath = await chromiumExecutable();
        try {
          return await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
        } catch (error) {
          throw new Error('The document service could not start its headless Chromium for rendering (install it with'
            + ' `npx playwright-core install chromium`): ' + (error instanceof Error ? error.message : String(error)));
        }
      })();
      this.launch.catch(() => { if (this.launch) this.launch = undefined; });
    }
    const browser = await this.launch;
    if (!this.browser) this.browser = browser;
    return browser;
  }

  /** One render URL through a fresh context carrying the session cookie. `use` runs while it is open. */
  private async withPage<T>(url: string, session: RenderSession, signal: AbortSignal, use: (page: Awaited<ReturnType<BrowserContext['newPage']>>) => Promise<T>): Promise<T> {
    const browser = await this.ensure();
    signal.throwIfAborted();
    const context = await browser.newContext();
    try {
      await context.addCookies([{ name: 'if_session', value: session.secret, url: session.renderOrigin }]);
      const page = await context.newPage();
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

  /** The status a render URL reports once every picture is drawn or failed: 'ready' with its units and findings,
   *  'error' with the render's message, or its own timeout error — the value renderOffscreen waits for in the
   *  Electron app, which the render view publishes as `window.imageflowRenderStatus`. */
  async renderStatus(url: string, session: RenderSession, signal?: AbortSignal): Promise<RenderStatus> {
    return await this.withPage(url, session, signal ?? new AbortController().signal, async (page) => {
      return await waitForRenderStatus(page, session, signal);
    });
  }

  /** The printed PDF of a render URL: its status once ready (an error status throws, as printBook does), the
   *  paper size the caller's `targetFor` derives from that status, then the bytes Chromium's print pipeline
   *  produced at that size. */
  async printPdf(url: string, session: RenderSession, signal: AbortSignal | undefined,
    targetFor: (status: Extract<RenderStatus, { state: 'ready' }>) => { outputWidth: number; height: number },
  ): Promise<{ status: Extract<RenderStatus, { state: 'ready' }>; bytes: Uint8Array }> {
    return await this.withPage(url, session, signal ?? new AbortController().signal, async (page) => {
      const status = await waitForRenderStatus(page, session, signal);
      if (status.state !== 'ready') throw new Error(status.state === 'error' ? status.message : 'The book did not render.');
      const target = targetFor(status);
      signal?.throwIfAborted();
      const printed = await page.pdf({
        width: target.outputWidth + 'mm',
        height: target.height + 'mm',
        preferCSSPageSize: true,
        printBackground: true,
        margin: { top: '0mm', right: '0mm', bottom: '0mm', left: '0mm' },
      });
      return { status, bytes: new Uint8Array(printed) };
    });
  }

  async close() {
    this.closed = true;
    const closing = this.launch?.then((browser) => browser.close()).catch(() => {});
    this.launch = undefined;
    this.browser = undefined;
    await closing;
  }
}

/** Waits while the book makes progress: every picture has its own timeout, so the job gives up only when nothing
 *  has started or finished for longer than one picture may take (render-budget). Cancellation ends the wait by
 *  closing the context, which rejects the in-page promise.
 */
async function waitForRenderStatus(page: Awaited<ReturnType<BrowserContext['newPage']>>, session: RenderSession,
  signal?: AbortSignal): Promise<RenderStatus> {
  const idleMs = renderIdleMs(session.budget);
  const rendering: Promise<RenderStatus> = page.evaluate(({ idleMs }) => new Promise((resolve) => {
    const start = Date.now();
    const activity = () => (window as unknown as { imageflowRenderActivity?: number }).imageflowRenderActivity || 0;
    function check() {
      if (window.imageflowRenderStatus) resolve(window.imageflowRenderStatus);
      else if (Date.now() - Math.max(start, activity()) > idleMs) {
        resolve({ state: 'error', message: 'Timed out rendering the book: nothing finished drawing for ' + Math.round(idleMs / 1000) + ' s.' });
      } else setTimeout(check, 50);
    }
    check();
  }), { idleMs });
  if (!signal) return await rendering;
  const cancelled = new Promise<RenderStatus>((_, reject) => {
    const abort = () => reject(signal.reason instanceof Error ? signal.reason : new Error('Cancelled.'));
    if (signal.aborted) abort();
    else signal.addEventListener('abort', abort, { once: true });
  });
  return await Promise.race([rendering, cancelled]);
}
