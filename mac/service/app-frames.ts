// The template's frames in the app's own browser engine, in place of the service's Chromium (template-reader.ts uses
// either and is the same above them). The app runs each in a hidden page that can reach nothing: it asks for every
// resource the page requests (`pageResource`), which is answered here from what the reader serves for that page and
// refused otherwise. So the service stays the only one that knows the book, and nothing is served over a network.
import { randomUUID } from 'node:crypto';
import type { AppOperation, AppParams, AppResult, ServiceResult } from '../../src/service-protocol';
import { declarationsLoadMs, declarationsTimeout, reportDeclarations, titlesMs, within } from './chromium';
import type { DeclarationFrames, FrameResponse } from './chromium';
import { maxReply } from './template-reader';

export type AskApp = <K extends AppOperation>(operation: K, params: AppParams<K>) => Promise<AppResult<K>>;
export type AppFrames = ReturnType<typeof createAppFrames>;

type Serve = (url: URL) => Promise<FrameResponse | undefined>;

// The app ends a job at its deadline. This is for an app that does not answer at all.
const graceMs = 10_000;
// As the service's Chromium waits for it (chromium.ts): the render app publishes the one or the other when ready.
const loadScript = 'new Promise((done) => { const look = () => window.imageflowSheetTitles || window.imageflowRenderStatus'
  + ' ? done((' + reportDeclarations + ')()) : setTimeout(look, 20); look(); })';
const closedError = () => new Error('The service renderer is closed.');

export function createAppFrames(ask: AskApp) {
  // What each open page is answered from, whichever book it belongs to.
  const serving = new Map<string, Serve>();

  return {
    /** For the app's `pageResource` request. */
    async resource(page: string, url: string): Promise<ServiceResult<'pageResource'>> {
      const found = await serving.get(page)?.(new URL(url));
      if (!found) throw new Error('The page has no such resource.');
      const { status, headers } = found;
      return 'path' in found ? { status, headers, path: found.path } : { status, headers, body: found.body.toString('base64') };
    },

    /** The frames of one book; closing them closes its pages and no other's. */
    frames(): DeclarationFrames {
      const open = new Map<string, () => Promise<void>>();
      let closed = false;
      return {
        warm() {},
        async openDeclarations(url, serve) {
          if (closed) throw closedError();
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
            lose(closedError());
            // Not waited for: the app closes the page in its own time, and may be gone itself.
            void ask('closeHiddenPage', { page }).catch(() => {});
          };
          open.set(page, close);
          serving.set(page, serve);

          /** The value of one job, or an error of the kind the service's Chromium would have thrown. */
          async function job(reply: Promise<AppResult<'openHiddenPage'>>, timeoutMs: number, timedOut: () => Error) {
            const unanswered = new Error('The app did not answer about the template’s page.');
            // Raced inside the limit, so that closing the page also ends its timer, which would hold the process open.
            const { value, failure, message } = await within(Promise.race([reply, lost]), timeoutMs + graceMs, unanswered)
              .catch((error) => { void close(); throw error; });
            if (failure === undefined && value !== undefined) return value;
            // The app has closed a page that failed in one of these ways.
            if (failure === 'timeout' || failure === 'crashed' || failure === 'closed') void close();
            if (failure === 'timeout') throw timedOut();
            if (failure === 'too-large') throw new Error('The template reported more than the service reads.');
            throw new Error(message || 'The template’s page gave no answer.');
          }

          const limits = { page, maxLength: maxReply };
          try {
            const declarations = await job(ask('openHiddenPage', { ...limits, url, script: loadScript,
              timeoutMs: declarationsLoadMs }), declarationsLoadMs, declarationsTimeout);
            return {
              declarations,
              alive: () => alive,
              close,
              async titles(data) {
                if (!alive) throw closedError();
                // Parsed in the page, so that no key of the book's (`__proto__`) is read as JavaScript.
                const script = 'JSON.stringify(window.imageflowSheetTitles(JSON.parse(' + JSON.stringify(JSON.stringify(data)) + ')))';
                return await job(ask('evaluateHiddenPage', { ...limits, script, timeoutMs: titlesMs }), titlesMs,
                  () => new Error('Timed out naming the sheets.'));
              },
            };
          } catch (error) {
            await close();
            throw error;
          }
        },
        async close() {
          closed = true;
          await Promise.all([...open.values()].map((close) => close()));
        },
      };
    },
  };
}
