// The document service's end of the message channel (src/service-protocol.ts), one JSON message per line: it
// validates what comes in, answers each request under its own ID, and can ask the app in turn.
import type { z } from 'zod';
import { appOperations, envelope, serviceEvents, serviceOperations } from '../../src/service-protocol';
import type { AppOperation, AppParams, AppResult, ServiceEvent, ServiceEventData, ServiceOperation, ServiceParams, ServiceResult } from '../../src/service-protocol';

export type RequestContext = {
  /** Aborted when the app cancels the request. It is still answered, once the work has stopped. */
  signal: AbortSignal;
  /** The handle the request names its book by; absent for an operation on no book. */
  book?: string;
};
export type ServiceHandlers = {
  [K in ServiceOperation]: (params: ServiceParams<K>, context: RequestContext) => Promise<ServiceResult<K>>;
};

type Waiting = { operation: AppOperation; resolve(result: unknown): void; reject(error: Error): void };

const errorMessage = (error: unknown) => error instanceof Error ? error.message : String(error);
const issues = (error: z.ZodError) => error.issues.slice(0, 3)
  .map((issue) => (issue.path.join('.') || 'the value') + ': ' + issue.message).join('; ');

export function createChannel(write: (line: string) => void, handlers: ServiceHandlers,
  log: (message: string) => void = (message) => console.error('ImageFlow document service: ' + message)) {
  // The app's requests being worked on, and this side's requests to the app; the two number separately.
  const answering = new Map<number, AbortController>();
  const waiting = new Map<number, Waiting>();
  let lastID = 0;
  let closed = false;

  const send = (message: object) => write(JSON.stringify(message) + '\n');
  const fail = (id: number, message: string) => send({ kind: 'response', id, error: { message } });

  function respond(id: number, operation: ServiceOperation, result: unknown) {
    const checked = serviceOperations[operation].result.safeParse(result);
    if (checked.success) {
      try {
        // The value itself, not the parsed copy, which drops what the schema does not name.
        send({ kind: 'response', id, result });
        return;
      } catch (error) {
        log(operation + ': ' + errorMessage(error));
      }
    } else {
      log(operation + ' made a reply that does not match the protocol: ' + issues(checked.error));
    }
    fail(id, 'The document service made a reply that does not match the protocol (' + operation + ').');
  }

  function request(id: number, operation: string, book: string | undefined, params: unknown) {
    if (answering.has(id)) return log('dropped a request under the ID of one still in flight: ' + id);
    if (!Object.hasOwn(serviceOperations, operation)) return fail(id, 'Unknown operation: ' + operation + '.');
    const name = operation as ServiceOperation;
    const { params: schema, book: concernsBook } = serviceOperations[name];
    const checked = schema.safeParse(params);
    if (!checked.success) return fail(id, 'Invalid ' + name + ' request: ' + issues(checked.error));
    if (concernsBook && book === undefined) return fail(id, 'The ' + name + ' request names no book.');
    const controller = new AbortController();
    answering.set(id, controller);
    const handle = handlers[name] as (params: unknown, context: RequestContext) => Promise<unknown>;
    void (async () => {
      try {
        const result = await handle(checked.data, { signal: controller.signal, ...(book !== undefined ? { book } : {}) });
        answering.delete(id);
        respond(id, name, result);
      } catch (error) {
        answering.delete(id);
        fail(id, errorMessage(error));
      }
    })();
  }

  function answered(id: number, result: unknown, error: { message: string; code?: string; underlying?: string } | undefined) {
    const asked = waiting.get(id);
    if (!asked) return log('dropped a reply to no request: ' + id);
    waiting.delete(id);
    // The app's reason, with the code of the error behind it where it has one (Apple Photos' requests, `photosFailure`).
    if (error) return asked.reject(Object.assign(new Error(error.message), error.code === undefined ? {} : { code: error.code },
      error.underlying === undefined ? {} : { underlying: error.underlying }));
    const checked = appOperations[asked.operation].result.safeParse(result);
    if (checked.success) asked.resolve(checked.data);
    else asked.reject(new Error('The app answered ' + asked.operation + ' with a reply that does not match the protocol: ' + issues(checked.error)));
  }

  return {
    /** Takes one line from the app. A line that cannot be read fails its own request, or none. */
    receive(line: string) {
      if (!line.trim()) return;
      let value: unknown;
      try { value = JSON.parse(line); }
      catch (error) { return log('dropped a line that is not JSON: ' + errorMessage(error)); }
      const read = envelope.safeParse(value);
      if (!read.success) {
        const { kind, id } = (value ?? {}) as { kind?: unknown; id?: unknown };
        const reason = 'a message that does not match the protocol: ' + issues(read.error);
        if (typeof id !== 'number' || !Number.isSafeInteger(id) || id < 1) return log('dropped ' + reason);
        if (kind === 'request' && !answering.has(id)) return fail(id, 'The document service received ' + reason);
        if (kind === 'response' && waiting.has(id)) return answered(id, undefined, { message: 'The app sent ' + reason });
        return log('dropped ' + reason);
      }
      const message = read.data;
      if (message.kind === 'request') request(message.id, message.op, message.book, message.params);
      else if (message.kind === 'response') answered(message.id, message.result, message.error);
      else if (message.kind === 'cancel') answering.get(message.id)?.abort();
      else log('dropped an event from the app: ' + message.event);
    },
    /** Tells the app something unasked, about the book with this handle. */
    event<K extends ServiceEvent>(event: K, book: string, data: ServiceEventData<K>) {
      const checked = serviceEvents[event].safeParse(data);
      if (!checked.success) return log('dropped a ' + event + ' event that does not match the protocol: ' + issues(checked.error));
      send({ kind: 'event', event, book, data });
    },
    /** Asks the app and waits for its answer. */
    request<K extends AppOperation>(operation: K, params: AppParams<K>, { signal }: { signal?: AbortSignal } = {}) {
      const id = ++lastID;
      return new Promise<AppResult<K>>((resolve, reject) => {
        if (signal?.aborted) return reject(new Error('Cancelled.'));
        if (closed) return reject(new Error('The app closed the channel.'));
        const cancel = () => send({ kind: 'cancel', id });
        const settled = () => signal?.removeEventListener('abort', cancel);
        waiting.set(id, { operation,
          resolve: (result) => { settled(); resolve(result as AppResult<K>); },
          reject: (error) => { settled(); reject(error); } });
        signal?.addEventListener('abort', cancel, { once: true });
        send({ kind: 'request', id, op: operation, params });
      });
    },
    /** The app is gone: nothing more will be answered in either direction. */
    close() {
      closed = true;
      for (const controller of answering.values()) controller.abort();
      for (const asked of waiting.values()) asked.reject(new Error('The app closed the channel.'));
      waiting.clear();
    },
  };
}

/** Calls `line` for each line of `stream`. Only a newline ends one: JSON leaves U+2028 and U+2029 in its strings as
 *  they are, and node:readline would break a message apart at either. */
export function readLines(stream: NodeJS.ReadableStream, line: (text: string) => void) {
  stream.setEncoding('utf8');
  let buffered = '';
  stream.on('data', (chunk: string) => {
    let start = 0;
    for (let end = chunk.indexOf('\n'); end >= 0; end = chunk.indexOf('\n', start)) {
      line(buffered + chunk.slice(start, end));
      buffered = '';
      start = end + 1;
    }
    buffered += chunk.slice(start);
  });
  return new Promise<void>((resolve) => {
    const ended = () => {
      if (buffered) line(buffered);
      buffered = '';
      resolve();
    };
    stream.once('end', ended);
    stream.once('error', ended);
  });
}
