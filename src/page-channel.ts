// The editor page's end of the message channel between the page and the native Mac app (src/page-protocol.ts names the
// messages; docs/development/native/pages-and-editor.md, "The channel between the page and the app", explains it). The app's end is
// mac/Sources/Protocol/PageChannel.swift. It knows nothing of a browser: `post` hands one text to the app and `receive`
// takes one from it. The standalone (Electron) app never makes one.
//
// Either side sends requests under IDs of its own, each answered exactly once with a reply or an error, and events.
// An event carries the *present state* of its kind: only one of a kind is on its way at a time, and a newer one replaces
// one that still waits. Whatever must arrive one by one is a request. Messages arrive in the order they were sent.
import type { AppAsks, AppEvents, PageAsks, PageErrorCode, PageEvents } from './page-protocol';

/** Raise it when a message changes in a way the other side of an older build would not understand. */
export const pageProtocolVersion = 2;
/** The most UTF-16 code units one message may have. Nothing longer is sent: its sender gets `too-large` at once. */
export const maxPageMessage = 2 * 1024 * 1024;
/** The most requests one side may have in flight. The next one fails with `busy` at once, unless it is something a person
 * did (the app's `mustGo`). So the side that answers allows twice as many. */
export const maxPageRequests = 64;
/** How long a request waits for its answer unless its sender says otherwise. */
export const pageRequestTimeoutMs = 10_000;

export class PageChannelError extends Error {
  readonly code: PageErrorCode;
  /** The other side has certainly not begun what it was asked: the request never left, or was turned away unread. Otherwise
   * the error does not say whether the work was done. */
  readonly notTaken: boolean;
  constructor(code: PageErrorCode, message: string, notTaken = false) {
    super(message);
    this.name = 'PageChannelError';
    this.code = code;
    this.notTaken = notTaken;
  }
}
/** What the other side answers to a request that it does not carry out. */
const notTakenCodes: ReadonlySet<string> = new Set<PageErrorCode>(['busy', 'refused', 'unknown-kind', 'bad-payload', 'too-large']);

/** Whether a request that failed with this may have been carried out all the same, or may be yet. An answer that refuses
 * it is none of these: the app's own codes for that are in capitals (`EditRefusal`). */
export function isOutcomeUnknown(error: unknown): boolean {
  if (error instanceof PageChannelError) return !error.notTaken;
  const code = (error as { code?: unknown } | null | undefined)?.code;
  return code === 'timeout' || code === 'unavailable' || code === 'page-gone';
}

/** What a message starts with: one line of JSON. The rest is its payload, as JSON of its own. */
export type PageMessageHeader = {
  type: 'ready' | 'hello' | 'welcome' | 'refused' | 'request' | 'reply' | 'error' | 'event' | 'taken';
  /** The page the message is from or for: every document has a name of its own. */
  page?: string;
  /** Which of the app's connections the message belongs to; `welcome` gives the page the number. The same document can be
   * connected twice, and `seq` starts anew each time. */
  connection?: number;
  /** Counts the messages of one direction since the page connected. */
  seq?: number;
  id?: number;
  kind?: string;
  nonce?: string;
  version?: number;
};

export function encodePageMessage(header: PageMessageHeader, payload?: unknown): string {
  // JSON has no raw line break, so the first one ends the header.
  return JSON.stringify(header) + '\n' + (payload === undefined ? 'null' : JSON.stringify(payload));
}

export function splitPageMessage(text: string): { header: PageMessageHeader; body: string } | undefined {
  const end = text.indexOf('\n');
  if (end < 0) return undefined;
  try {
    const header = JSON.parse(text.slice(0, end)) as PageMessageHeader | null;
    return header && typeof header === 'object' && typeof header.type === 'string' ? { header, body: text.slice(end + 1) } : undefined;
  } catch { return undefined; }
}

export type PageChannel = {
  /** This document's name in every message. */
  readonly page: string;
  readonly connected: boolean;
  /** Asks the app. Before the app has connected it waits for that, within the same time. Always settles: with the reply or
   * with a `PageChannelError`. */
  request<K extends keyof AppAsks>(kind: K, params: AppAsks[K]['params'], options?: { timeoutMs?: number }): Promise<AppAsks[K]['result']>;
  /** Tells the app the present state of `kind`. Kept until the app is there, and told again to one that connects anew. */
  event<K extends keyof PageEvents>(kind: K, state: PageEvents[K]): void;
  /** Answers the app's requests of one kind; what it throws becomes the error. */
  answer<K extends keyof PageAsks>(kind: K, handler: (params: PageAsks[K]['params']) => PageAsks[K]['result'] | Promise<PageAsks[K]['result']>): void;
  onEvent<K extends keyof AppEvents>(kind: K, listener: (state: AppEvents[K]) => void): void;
  /** Asks the app to connect, now that this document is there. Nothing happens where there is no app. */
  announce(): void;
  /** The app calls these two, in this page's main frame. `connect` introduces the page and returns its name. */
  connect(nonce: string): string;
  receive(text: string): void;
};

const messageOf = (error: unknown) => error instanceof Error ? error.message : String(error);

export function createPageChannel({ page, post, log = (message) => console.warn('ImageFlow page channel: ' + message) }: {
  page: string;
  /** Hands one text to the app; throws when there is no way to it. */
  post(text: string): void;
  log?(message: string): void;
}): PageChannel {
  type Waiting = { kind: string; body: string; sent: boolean; timer?: ReturnType<typeof setTimeout>;
    resolve(value: unknown): void; reject(error: PageChannelError): void };
  let connected = false;
  let connection: number | undefined;
  let refusedReason: string | undefined;
  let sentSeq = 0, takenSeq = 0, lastID = 0;
  const waiting = new Map<number, Waiting>();
  const answering = new Set<number>();
  const answers = new Map<string, (params: unknown) => unknown>();
  const listeners = new Map<string, (state: unknown) => void>();
  /** The last state of each kind, how many of it the app has not taken yet, and whether the last one still waits. */
  const states = new Map<string, { body: string; untaken: number; held: boolean }>();

  function transmit(header: PageMessageHeader, body: string) {
    post(JSON.stringify({ ...header, page, connection, seq: ++sentSeq }) + '\n' + body);
  }
  /** Sends a message in its place: the events held back before it go first. */
  function send(header: PageMessageHeader, body: string) {
    for (const [kind, state] of states) if (state.held) sendState(kind, state);
    transmit(header, body);
  }
  function sendState(kind: string, state: { body: string; untaken: number; held: boolean }) {
    state.held = false;
    state.untaken++;
    transmit({ type: 'event', kind }, state.body);
  }
  // The header is short; it is counted so that no message of any kind is over the limit.
  const fits = (body: string) => body.length + 512 <= maxPageMessage;
  const tooLarge = (what: string, body: string) => new PageChannelError('too-large', what + ' is ' + body.length
    + ' characters long, more than the ' + maxPageMessage + ' one message may have.', true);

  function settle(id: number): Waiting | undefined {
    const found = waiting.get(id);
    waiting.delete(id);
    if (found?.timer !== undefined) clearTimeout(found.timer);
    return found;
  }
  function transmitRequest(id: number, request: Waiting) {
    request.sent = true;
    try { send({ type: 'request', id, kind: request.kind }, request.body); }
    catch (error) { settle(id)?.reject(new PageChannelError('unavailable', messageOf(error))); }
  }

  async function respond(id: number, kind: string, body: string) {
    const asked = connection;
    const answer = (header: PageMessageHeader, payload: unknown) => {
      // The app connected anew while this was worked on: under this ID there may be another request by now.
      if (connection !== asked) return;
      answering.delete(id);
      try {
        const text = JSON.stringify(payload === undefined ? null : payload);
        if (fits(text)) return send({ ...header, id }, text);
        send({ type: 'error', id }, JSON.stringify({ code: 'too-large', message: tooLarge('The answer to ' + kind, text).message }));
      } catch (error) { log('could not answer ' + kind + ': ' + messageOf(error)); }
    };
    // The one under this ID is still to be answered, and that is the answer its sender waits for.
    if (answering.has(id)) return log('dropped a request under the ID of one still in flight: ' + id);
    if (answering.size >= 2 * maxPageRequests) {
      // Not under way, so another one under this ID may still be.
      return send({ type: 'error', id }, JSON.stringify({ code: 'busy', message: 'Too many requests are in flight.' }));
    }
    answering.add(id);
    const handler = answers.get(kind);
    if (!handler) return answer({ type: 'error' }, { code: 'unknown-kind', message: 'The page does not answer ' + kind + '.' });
    let params: unknown;
    try { params = JSON.parse(body); } catch {
      return answer({ type: 'error' }, { code: 'bad-payload', message: 'The payload of ' + kind + ' is not JSON.' });
    }
    try { answer({ type: 'reply' }, await handler(params)); }
    catch (error) {
      answer({ type: 'error' }, { code: error instanceof PageChannelError ? error.code : 'failed', message: messageOf(error) });
    }
  }

  /** A request that is not looked at gets an error all the same, unless one under its ID is still being answered. */
  function refuse(id: number | undefined, code: PageErrorCode, message: string) {
    log('refused a message: ' + message);
    if (id !== undefined && !answering.has(id)) send({ type: 'error', id }, JSON.stringify({ code, message }));
  }

  function take({ type, id, kind }: PageMessageHeader, body: string) {
    if (type === 'request') {
      if (id !== undefined && kind) return void respond(id, kind, body);
      return refuse(id, 'bad-payload', 'The request names no kind.');
    }
    if (type === 'taken' && kind) {
      const state = states.get(kind);
      if (!state) return;
      state.untaken = Math.max(0, state.untaken - 1);
      if (state.held && !state.untaken) sendState(kind, state);
      return;
    }
    if (type === 'event' && kind) {
      try { listeners.get(kind)?.(JSON.parse(body)); }
      catch (error) { log('an event could not be taken: ' + kind + ': ' + messageOf(error)); }
      return send({ type: 'taken', kind }, 'null');
    }
    const request = id === undefined ? undefined : settle(id);
    if (!request) return log('dropped a ' + type + ' to no request');
    try {
      const value = JSON.parse(body) as { code: PageErrorCode; message: string } | null;
      if (type === 'reply') request.resolve(value);
      else request.reject(new PageChannelError(value!.code, value!.message, notTakenCodes.has(value!.code)));
    } catch { request.reject(new PageChannelError('bad-payload', 'The answer to ' + request.kind + ' cannot be read.')); }
  }

  return {
    page,
    get connected() { return connected; },
    request(kind, params, { timeoutMs = pageRequestTimeoutMs } = {}) {
      return new Promise((resolve, reject) => {
        if (refusedReason) return reject(new PageChannelError('unavailable', refusedReason));
        const body = JSON.stringify(params) ?? 'null';
        if (!fits(body)) return reject(tooLarge('The request ' + kind, body));
        if (waiting.size >= maxPageRequests) return reject(new PageChannelError('busy', 'Too many requests are in flight.', true));
        const id = ++lastID;
        const request: Waiting = { kind, body, sent: false, resolve: resolve as (value: unknown) => void, reject };
        request.timer = setTimeout(() => settle(id)?.reject(new PageChannelError('timeout', 'No answer to ' + kind + ' after ' + timeoutMs + ' ms.')), timeoutMs);
        waiting.set(id, request);
        if (connected) transmitRequest(id, request);
      });
    },
    event(kind, value) {
      const body = JSON.stringify(value) ?? 'null';
      if (!fits(body)) throw tooLarge('The event ' + kind, body);
      const state = states.get(kind) ?? { body, untaken: 0, held: false };
      state.body = body;
      // To the end: what connects later is told in the order the states were last set.
      states.delete(kind);
      states.set(kind, state);
      if (!connected || state.untaken) state.held = true;
      else sendState(kind, state);
    },
    answer(kind, handler) { answers.set(kind, handler as (params: unknown) => unknown); },
    onEvent(kind, listener) { listeners.set(kind, listener as (state: unknown) => void); },
    announce() {
      try { post(encodePageMessage({ type: 'ready', page })); }
      catch { /* No way to the app yet: it introduces itself once there is one. */ }
    },
    connect(nonce) {
      // Always answered, also when connected: that is how the app learns which document the main frame shows.
      post(encodePageMessage({ type: 'hello', page, nonce, version: pageProtocolVersion }));
      return page;
    },
    receive(text) {
      const message = splitPageMessage(text);
      if (!message) return log('dropped what is not a message');
      const { header, body } = message;
      // A reply for the page that was here before this one, say: it is not this page's.
      if (header.page !== page) return log('dropped a message for another page');
      if (header.type === 'welcome') {
        // The app connected anew to a page that is still here: what it had not answered it no longer knows of.
        for (const [id, request] of [...waiting]) {
          if (request.sent) settle(id)?.reject(new PageChannelError('unavailable', 'The app connected anew before it answered ' + request.kind + '.'));
        }
        connected = true;
        connection = header.connection;
        // What an earlier connection asked is not answered to this one: the app has failed it already.
        answering.clear();
        sentSeq = takenSeq = 0;
        for (const state of states.values()) { state.untaken = 0; state.held = true; }
        for (const [kind, state] of states) sendState(kind, state);
        for (const [id, request] of [...waiting]) if (!request.sent) transmitRequest(id, request);
        return;
      }
      if (header.type === 'refused') {
        refusedReason = 'The app does not speak version ' + pageProtocolVersion + ' of the page’s messages.';
        for (const id of [...waiting.keys()]) settle(id)?.reject(new PageChannelError('unavailable', refusedReason));
        return log(refusedReason);
      }
      // The app has already failed what it asked over another connection.
      if (!connected || header.connection !== connection) return log('dropped a message of another connection');
      if (typeof header.seq !== 'number' || header.seq <= takenSeq) {
        if (header.type === 'request') return refuse(header.id, 'refused', 'The request came out of its order.');
        return log('dropped a message out of its order');
      }
      takenSeq = header.seq;
      take(header, body);
    },
  };
}
