// The app's own browser engine in place of the service's Chromium, for reading a book's template (template-reader.ts)
// and for its Book check and PDF export (backend.ts); everything above is the same with either. The app runs each job
// in a hidden page that can reach nothing: it asks for every resource the page requests (`pageResource`), which is
// answered here from what is served for that page and refused otherwise. So the service stays the only one that knows
// the book, and nothing is served over a network.
//
// Large bytes do not travel through the message channel: a body is a file the app reads, and the PDF is one the app
// writes, both in a folder of the service's own that the app is told of in the `hello` reply.
//
// Previews are the app's own job: it opens their pages, sends them from one render to the next and pictures them, so
// that no image passes through the service. The service only says what such a page is answered with (`preview`), and
// takes the pictures the render stores for the next one, by a file in the same folder.
import { createHash, randomUUID } from 'node:crypto';
import { lstat, mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import type { AppOperation, AppParams, AppResult, ServiceResult } from '../../src/service-protocol';
import type { RenderStatus } from '../../src/desktop';
import { renderIdleMs } from '../../src/render-budget';
import { declarationsLoadMs, declarationsTimeout, paperInches, printSettings, readyToPrint, renderTimedOut,
  reportDeclarations, titlesMs, within } from './chromium';
import type { BookRenderer, DeclarationFrames, RenderJob, Serve } from './chromium';
import { maxReply } from './template-reader';

export type AskApp = <K extends AppOperation>(operation: K, params: AppParams<K>) => Promise<AppResult<K>>;
export type AppFrames = ReturnType<typeof createAppFrames>;

// The app ends a job at its deadline. This is for an app that does not answer at all.
const graceMs = 10_000;
// A body up to this size is sent in the message; a larger one that exists only in memory goes by a file, so that it is
// neither one long line of base64 nor several copies of itself on the way.
export const inlineBody = 64 * 1024;
/** The most one page's larger bodies may take on disk together. A book's own template files and data are far below it. */
export const maxPageFiles = 1024 * 1024 * 1024;
const folderPrefix = 'imageflow-pages-';
// The most one picture a preview's page stores may have, as the picture cache takes it (preview-picture-cache.ts).
const maxUpload = 64 * 1024 * 1024;

// A service that was killed could not remove its folder. Each names its process, so one whose process is gone is
// nobody's, and the next service to need a folder removes it.
async function removeAbandonedFolders() {
  for (const name of await readdir(tmpdir()).catch(() => [] as string[])) {
    const pid = Number(/^imageflow-pages-(\d+)-/.exec(name)?.[1]);
    if (!pid || pid === process.pid) continue;
    try { process.kill(pid, 0); } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'ESRCH') await rm(join(tmpdir(), name), { recursive: true, force: true }).catch(() => {});
    }
  }
}
// How long one look at a render lasts before the service asks again, which is also how soon a page that loops is
// noticed once the render's idle budget has passed.
export const renderPollMs = 5000;
/** How long printing may take. A large book prints in seconds. */
export const printTimeoutMs = 300_000;
// A book's render asks once for each picture, more than any template needs to declare itself.
const renderRequests = 100_000;
// A render status lists every page and finding.
const maxStatus = 32 * 1024 * 1024;
// The render app starts on this host name (src/main.tsx). Nothing resolves it: the page's requests are answered here.
export const pageOrigin = 'https://render';
// As the service's Chromium waits for it (chromium.ts): the render app publishes the one or the other when ready.
const loadScript = 'new Promise((done) => { const look = () => window.imageflowSheetTitles || window.imageflowRenderStatus'
  + ' ? done((' + reportDeclarations + ')()) : setTimeout(look, 20); look(); })';
// The render's status, or after a while how long nothing has started or finished drawing. The service keeps the idle
// budget: a page that loops runs no timer of its own, but does not answer either.
const statusScript = 'new Promise((done) => { const start = Date.now(); const look = () => {'
  + ' const status = window.imageflowRenderStatus;'
  + ' if (status) done(JSON.stringify({ status }));'
  + ' else if (Date.now() - start >= ' + renderPollMs + ') done(JSON.stringify({ quiet: Date.now() - (window.imageflowRenderActivity || 0) }));'
  + ' else setTimeout(look, 50); }; look(); })';
const closedError = () => new Error('The service renderer is closed.');

type Reply = AppResult<'openHiddenPage'>;
/** What a job's failure is, by what the app said of it. */
type Failures = { timedOut(): Error; tooLarge: string; failed: string; crashed?: string };

export function createAppFrames(ask: AskApp) {
  // What each open page is answered from, whichever book it belongs to.
  const serving = new Map<string, Serve>();
  // The files each page's larger bodies went by, by content. Template code chooses what its page asks for and how
  // often: a body is written once however often it is asked for, and a page's files have a limit, so a page cannot
  // fill the disk.
  const files = new Map<string, { bytes: number; byDigest: Map<string, Promise<string>> }>();
  let made: Promise<string> | undefined;
  let disposed = false;
  /** The service's folder for what is exchanged as files, made when first needed. */
  function folder() {
    if (disposed) return Promise.reject(closedError());
    // Resolved: the app compares a path to print to with this.
    return made ??= removeAbandonedFolders().then(() => mkdtemp(join(tmpdir(), folderPrefix + process.pid + '-')))
      .then((path) => realpath(path));
  }

  // Which of the pages served are the app's own.
  const previews = new Set<string>();
  /** What a page sends: a new file the app wrote straight into the service's folder, and nothing else on disk. */
  async function uploaded(path: string) {
    const refused = new Error('There is no such upload.');
    if (dirname(path) !== await folder() || !/^[A-Za-z0-9-]+\.upload$/.test(basename(path))) throw refused;
    const info = await lstat(path);
    if (!info.isFile() || info.size > maxUpload) throw refused;
    return await readFile(path);
  }

  /** The pages of one book's one use; closing them closes its pages and no other's. */
  function pages() {
    const open = new Map<string, () => Promise<void>>();
    let closed = false;
    return {
      get closed() { return closed; },
      add(serve: Serve) {
        if (closed || disposed) throw closedError();
        const page = randomUUID();
        let alive = true;
        // Fails the job in flight when the page is closed under it.
        let lose!: (error: Error) => void;
        const lost = new Promise<never>((_, reject) => { lose = reject; });
        lost.catch(() => {});
        const close = async () => {
          if (!open.delete(page)) return;
          alive = false;
          serving.delete(page);
          files.delete(page);
          lose(closedError());
          // Not waited for: the app closes the page in its own time, and may be gone itself.
          void ask('closeHiddenPage', { page }).catch(() => {});
          // The files its bodies went by. One the app still reads stays readable until it lets go.
          if (made) await made.then((path) => rm(join(path, page), { recursive: true, force: true })).catch(() => {});
        };
        open.set(page, close);
        serving.set(page, serve);
        return {
          id: page,
          alive: () => alive,
          close,
          /** The value of one job, or an error of the kind the service's Chromium would have thrown. */
          async job(reply: Promise<Reply>, timeoutMs: number, failures: Failures) {
            const unanswered = new Error('The app did not answer about the page.');
            // Raced inside the limit, so that closing the page also ends its timer, which would hold the process open.
            const { value, failure, message } = await within(Promise.race([reply, lost]), timeoutMs + graceMs, unanswered)
              .catch((error) => { void close(); throw error; });
            if (failure === undefined && value !== undefined) return value;
            // The app has closed a page that failed in one of these ways.
            if (failure === 'timeout' || failure === 'crashed' || failure === 'closed') void close();
            if (failure === 'timeout') throw failures.timedOut();
            if (failure === 'too-large') throw new Error(failures.tooLarge);
            if (failure === 'crashed' && failures.crashed) throw new Error(failures.crashed);
            throw new Error(message || failures.failed);
          },
        };
      },
      async close() {
        closed = true;
        await Promise.all([...open.values()].map((close) => close()));
      },
    };
  }

  return {
    folder,

    /** Answers a page the app opened itself, for its previews, with `serve` until `release`. */
    preview(page: string, serve: Serve) {
      if (disposed) throw closedError();
      // Not one of the service's own.
      if (serving.has(page) && !previews.has(page)) throw new Error('A page of this name is open.');
      serving.set(page, serve);
      previews.add(page);
    },

    /** The app closed a preview's page. */
    async release(page: string) {
      if (!previews.delete(page)) return;
      serving.delete(page);
      files.delete(page);
      if (made) await made.then((path) => rm(join(path, page), { recursive: true, force: true })).catch(() => {});
    },

    /** For the app's `pageResource` request. `upload` is the file of what the page sends, which only a preview's may. */
    async resource(page: string, url: string, upload?: { path: string; type: string }): Promise<ServiceResult<'pageResource'>> {
      const serve = serving.get(page);
      if (upload && !previews.has(page)) throw new Error('The page sends nothing.');
      const found = await serve?.(new URL(url), upload && { body: await uploaded(upload.path), type: upload.type });
      if (!found) throw new Error('The page has no such resource.');
      const { status, headers } = found;
      if ('path' in found) return { status, headers, path: found.path };
      if (found.body.length <= inlineBody) return { status, headers, body: found.body.toString('base64') };
      const spill = join(await folder(), page);
      let written = files.get(page);
      if (!written) files.set(page, written = { bytes: 0, byDigest: new Map() });
      const digest = createHash('sha256').update(found.body).digest('hex');
      let writing = written.byDigest.get(digest);
      if (!writing) {
        if (written.bytes + found.body.length > maxPageFiles) throw new Error('The page asked for more than it may be given.');
        written.bytes += found.body.length;
        const { body } = found;
        writing = mkdir(spill, { recursive: true }).then(async () => {
          const path = join(spill, randomUUID());
          await writeFile(path, body, { mode: 0o600 });
          return path;
        });
        written.byDigest.set(digest, writing);
      }
      const path = await writing;
      // Closed meanwhile: its files have been removed already.
      if (!serving.has(page)) {
        await rm(spill, { recursive: true, force: true });
        throw new Error('The page has no such resource.');
      }
      return { status, headers, path };
    },

    /** The frames that read one book's template. */
    frames(): DeclarationFrames {
      const set = pages();
      return {
        warm() {},
        async openDeclarations(url, serve) {
          const page = set.add(serve);
          const limits = { page: page.id, maxLength: maxReply };
          const failures = {
            tooLarge: 'The template reported more than the service reads.',
            failed: 'The template’s page gave no answer.',
          };
          try {
            const declarations = await page.job(ask('openHiddenPage', { ...limits, url, script: loadScript,
              timeoutMs: declarationsLoadMs }), declarationsLoadMs, { ...failures, timedOut: declarationsTimeout });
            return {
              declarations,
              alive: page.alive,
              close: page.close,
              async titles(data) {
                if (!page.alive()) throw closedError();
                // Parsed in the page, so that no key of the book's (`__proto__`) is read as JavaScript.
                const script = 'JSON.stringify(window.imageflowSheetTitles(JSON.parse(' + JSON.stringify(JSON.stringify(data)) + ')))';
                return await page.job(ask('evaluateHiddenPage', { ...limits, script, timeoutMs: titlesMs }), titlesMs,
                  { ...failures, timedOut: () => new Error('Timed out naming the sheets.') });
              },
            };
          } catch (error) {
            await page.close();
            throw error;
          }
        },
        close: set.close,
      };
    },

    /** Where one book's Book check and PDF export render. */
    renderer(): BookRenderer {
      const set = pages();

      /** Runs `use` with the status of the render in a page of its own, which is closed with it or on cancel. */
      async function withRender<T>(job: RenderJob, signal: AbortSignal | undefined, print: boolean,
        use: (status: RenderStatus, page: ReturnType<typeof set.add>) => Promise<T>): Promise<T> {
        signal?.throwIfAborted();
        const url = pageOrigin + job.path;
        const page = set.add(job.serve);
        const cancel = () => { void page.close(); };
        signal?.addEventListener('abort', cancel, { once: true });
        try {
          const idleMs = renderIdleMs(job.budget);
          const limits = { page: page.id, maxLength: maxStatus, script: statusScript };
          const failures = {
            timedOut: () => new Error(renderTimedOut(idleMs)),
            tooLarge: 'The book’s render reported more than the service reads.',
            failed: 'The book did not render.',
            crashed: 'The book did not render: the renderer process of its page ended.',
          };
          const started = Date.now();
          // Loading the page's document gets the time `page.goto` has in the service's Chromium on top of the budget.
          let timeoutMs = idleMs + 30_000;
          let reply = ask('openHiddenPage', { ...limits, url, timeoutMs, print, network: [...job.network],
            maxRequests: renderRequests });
          for (;;) {
            const { status, quiet } = JSON.parse(await page.job(reply, timeoutMs, failures)) as
              { status?: RenderStatus; quiet?: number };
            signal?.throwIfAborted();
            if (status) return await use(status, page);
            const now = Date.now();
            if (now - Math.max(started, now - (quiet ?? 0)) > idleMs) {
              return await use({ state: 'error', message: renderTimedOut(idleMs) } as RenderStatus, page);
            }
            timeoutMs = idleMs + renderPollMs;
            reply = ask('evaluateHiddenPage', { ...limits, timeoutMs });
          }
        } catch (error) {
          // A page closed for a cancel fails as closed: say cancelled.
          signal?.throwIfAborted();
          throw error;
        } finally {
          signal?.removeEventListener('abort', cancel);
          await page.close();
        }
      }

      return {
        async renderStatus(job, signal) {
          return await withRender(job, signal, false, async (status) => status);
        },
        async printPdf(job, signal, targetFor) {
          let path: string | undefined;
          try {
            const status = await withRender(job, signal, true, async (rendered, page) => {
              const ready = readyToPrint(rendered);
              const target = targetFor(ready);
              signal?.throwIfAborted();
              path = join(await folder(), page.id + '.pdf');
              await page.job(ask('printHiddenPage', { page: page.id, path, timeoutMs: printTimeoutMs, ...printSettings,
                paperWidthInches: paperInches(target.outputWidth), paperHeightInches: paperInches(target.height) }),
              printTimeoutMs, {
                timedOut: () => new Error('Timed out printing the PDF.'),
                tooLarge: 'The PDF could not be printed.',
                failed: 'The PDF could not be printed.',
                crashed: 'The PDF could not be printed: the renderer process of its page ended.',
              });
              return ready;
            });
            // The page is closed, and its memory given back, before the whole PDF is read here.
            return { status, bytes: await readFile(path!) };
          } finally {
            // A print that was given up on may still write; the app removes that file itself.
            if (path) await rm(path, { force: true }).catch(() => {});
          }
        },
        close: set.close,
      };
    },

    /** Closes what is exchanged as files, with the service. */
    async dispose() {
      disposed = true;
      if (made) await made.then((path) => rm(path, { recursive: true, force: true })).catch(() => {});
    },
  };
}
