import { AsyncLocalStorage } from 'node:async_hooks';
import { appendFile, mkdir, rename, stat } from 'node:fs/promises';
import { join } from 'node:path';

/**
 * The sync log: how long syncs, status reads and uploads of originals take, and where the time goes, in a file on this
 * Mac (`~/Library/Logs/ImageFlow/sync.log`, Help → Show Sync Log). It is never sent anywhere.
 *
 * Every run writes one line: what ran, for which book (its lineage ID, shortened), how it ended, how long it took, how
 * many operations it asked of the remote's store, how long it waited because the remote asked it to (throttling), and the
 * time of each phase. It holds no book content. The detailed log adds a line per operation (the key it named, how long it
 * took, how it ended); betas write it, other versions only with `IMAGEFLOW_SYNC_TRACE=1`.
 *
 * An operation is one call of the store (`timedStore`), not one request on the network: a store may make several for
 * it (S3 looks before it puts, iCloud makes a book's zone before its first record, and both try again), all within the
 * operation's time.
 *
 * Runs are told apart through the asynchronous context they run in (`traced`), so operations of several books syncing at
 * once each count for their own. A run started inside another counts with that one, as a phase of it.
 */

type Request = { at: number; ms: number; op: string; key: string; outcome: string };
class Trace {
  readonly started = performance.now();
  readonly requests: Request[] = [];
  readonly phases: [string, number][] = [];
  retries = 0;
  waited = 0;
  book?: string;
  private last = this.started;
  phase(label: string) {
    const now = performance.now();
    this.phases.push([label, now - this.last]);
    this.last = now;
  }
}

const current = new AsyncLocalStorage<Trace>();
let target: { folder: string; detailed: boolean } | undefined;
/** Where the log goes, and whether it is detailed. Without this nothing is written (tests, and before the app is ready). */
export function configureSyncLog(options: { folder: string; detailed: boolean } | undefined) { target = options; }
/** The log file, when there is one. */
export const syncLogFile = () => target && join(target.folder, 'sync.log');

/** The largest log before it starts again; the one before it is kept as `sync.1.log`. */
const maximumBytes = 2_000_000;
let writing: Promise<void> = Promise.resolve();
function write(text: string) {
  const options = target;
  if (!options) return;
  writing = writing.then(async () => {
    const file = join(options.folder, 'sync.log');
    await mkdir(options.folder, { recursive: true });
    const size = (await stat(file).catch(() => undefined))?.size ?? 0;
    if (size + text.length > maximumBytes) await rename(file, join(options.folder, 'sync.1.log')).catch(() => {});
    await appendFile(file, text);
  }).catch(() => {});
}
/** Settles once every entry logged so far is in the file. */
export const syncLogWritten = () => writing;

/** Logs a single non-operation sync event (push registration, incoming push, conflict summary) without book content. */
export function syncLogEvent(kind: string, detail: string, book?: string) {
  if (!target) return;
  write(new Date().toISOString() + ' ' + kind + ' ' + (book?.slice(0, 8) ?? '-') + ' ' + detail.replace(/\s+/g, ' ').trim() + '\n');
}

const seconds = (ms: number) => (ms / 1000).toFixed(ms < 10_000 ? 2 : 1) + 's';
/** What an error says in the log: its code or name, and the start of its message. */
export function describeFailure(error: unknown) {
  const { code, name, message } = (error ?? {}) as { code?: unknown; name?: unknown; message?: unknown };
  const label = typeof code === 'string' ? code : typeof name === 'string' && name !== 'Error' ? name : 'error';
  return 'failed (' + label + (typeof message === 'string' && message ? ': ' + message.replace(/\s+/g, ' ').slice(0, 160) : '') + ')';
}

/**
 * Runs `run` as one entry of the log (`kind`: sync, sending, status, originals, download), for the book `book` names (now, or
 * later with `syncLogBook`). `outcome` says how it ended; a failure says itself. Inside another entry it is a phase of it.
 * An entry whose `outcome` is undefined and that asked nothing of the store is not written (an upload of originals with none to send).
 */
export async function traced<T>(kind: string, book: string | undefined, run: () => Promise<T>, outcome?: (result: T) => string | undefined): Promise<T> {
  const outer = current.getStore();
  if (outer || !target) {
    try { return await run(); } finally { outer?.phase(kind); }
  }
  const trace = new Trace();
  trace.book = book;
  let ended: string | undefined = 'done';
  try {
    const result = await current.run(trace, run);
    ended = outcome ? outcome(result) : 'done';
    return result;
  } catch (error) {
    ended = describeFailure(error);
    throw error;
  } finally {
    if (ended !== undefined || trace.requests.length) log(kind, trace, ended ?? 'done');
  }
}
function log(kind: string, trace: Trace, ended: string) {
  trace.phase('end');
  const total = performance.now() - trace.started;
  const phases = trace.phases.map(([label, ms]) => label + ' ' + seconds(ms)).join(', ');
  const line = new Date().toISOString() + ' ' + kind + ' ' + (trace.book?.slice(0, 8) ?? '-') + ' ' + ended + ' in ' + seconds(total) +
    ' · ' + trace.requests.length + ' operation' + (trace.requests.length === 1 ? '' : 's') +
    (trace.retries ? ', ' + trace.retries + ' retr' + (trace.retries === 1 ? 'y' : 'ies') + ' (' + seconds(trace.waited) + ' waiting)' : '') +
    (trace.phases.length > 1 ? ' · ' + phases : '') + '\n';
  const details = target?.detailed ? trace.requests.map(({ at, ms, op, key, outcome: result }) =>
    '    +' + seconds(at - trace.started).padStart(6) + ' ' + seconds(ms).padStart(6) + '  ' + op + ' ' + key + (result === 'ok' ? '' : ' → ' + result) + '\n').join('') : '';
  write(line + details);
}
/** Names the book of the entry running, once it is known. */
export function syncLogBook(book: string | undefined) { const trace = current.getStore(); if (trace && book) trace.book = book; }
/** Ends a phase of the entry running: the time since the previous one counts for `label`. */
export function syncPhase(label: string) { current.getStore()?.phase(label); }
/** A wait the remote asked for before a retry. */
export function syncRetry(seconds: number) {
  const trace = current.getStore();
  if (!trace) return;
  trace.retries++;
  trace.waited += seconds * 1000;
}

/** A key as the log names it: digests and book IDs shortened, enough to tell them apart. */
const shortKey = (key: string) => key.replace(/\b[0-9a-f]{64}\b/g, (digest) => digest.slice(0, 12) + '…')
  .replace(/\b([0-9a-f]{8})-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/g, '$1…');

/**
 * Times every call of a store (any object of asynchronous methods) for the entry running, if any: one operation each,
 * however many requests the store makes for it.
 * The first string argument is what it is about (a key, a prefix, a zone). Nothing changes outside an entry.
 */
export function timedStore<S extends object>(store: S): S {
  return new Proxy(store, {
    get(object, name, receiver) {
      const value = Reflect.get(object, name, receiver) as unknown;
      if (typeof value !== 'function' || typeof name !== 'string') return value;
      return function (this: unknown, ...args: unknown[]) {
        const trace = current.getStore();
        const result = (value as (...a: unknown[]) => unknown).apply(this === receiver ? object : this, args);
        if (!trace || !(result instanceof Promise)) return result;
        const at = performance.now();
        const key = typeof args[0] === 'string' ? shortKey(args[0]) : Array.isArray(args[0]) ? args[0].length + ' keys' : '';
        const record = (outcome: string) => trace.requests.push({ at, ms: performance.now() - at, op: name, key, outcome });
        return result.then((answer) => {
          // A store that cannot store these together says so without asking anything (`putAllIfAbsent`): no operation.
          if (answer === undefined && name === 'putAllIfAbsent') return answer;
          record((answer === undefined || answer === false) && /^(get|head|download)/.test(name) ? 'missing' : 'ok');
          return answer;
        },
          (error) => { record(describeFailure(error)); throw error; });
      };
    },
  });
}
