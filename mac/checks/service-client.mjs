// The app's side of the document service's protocol (src/service-protocol.ts), for the checks that run worker.mjs
// without the app. A request resolves to its result, or to `{ error }`.

// Written out like any other client would: a service that no longer speaks it fails these checks.
const protocolVersion = 12;

export function connect(worker, { onEvent, diagnostics = () => '' } = {}) {
  const pending = new Map();
  let lastID = 0;
  let book;
  let ended;
  let buffered = '';
  worker.stdout.setEncoding('utf8');
  worker.stdout.on('data', (chunk) => {
    const lines = (buffered + chunk).split('\n');
    buffered = lines.pop();
    for (const line of lines) {
      const message = JSON.parse(line);
      if (message.kind === 'event') onEvent?.(message.event, message.data, message.book);
      else if (message.kind === 'response') pending.get(message.id)?.(message.error ? { error: message.error.message } : message.result);
    }
  });
  worker.on('exit', (code, signal) => {
    ended = 'The service exited before replying (code ' + code + ', signal ' + signal + '). ';
    for (const settle of pending.values()) settle(undefined);
  });
  worker.stdin.on('error', () => {});

  /** `signal` cancels the request, which the service still answers. */
  function request(operation, params = {}, timeoutMs = 60000, signal) {
    const id = ++lastID;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => settle(undefined), timeoutMs);
      const settle = (reply) => {
        clearTimeout(timer);
        pending.delete(id);
        if (reply) resolve(reply);
        else reject(new Error((ended ?? 'No reply to ' + operation + '. ') + diagnostics()));
      };
      pending.set(id, settle);
      worker.stdin.write(JSON.stringify({ kind: 'request', id, op: operation,
        ...(book && operation !== 'hello' && operation !== 'openBook' ? { book } : {}), params }) + '\n');
      signal?.addEventListener('abort', () => { if (pending.has(id)) worker.stdin.write(JSON.stringify({ kind: 'cancel', id }) + '\n'); }, { once: true });
    });
  }

  /** Greets the service and opens the book, resolving to `openBook`'s result, or to `{ error }`. */
  async function open(timeoutMs = 120000, params = {}) {
    const greeting = request('hello', { protocolVersion }, timeoutMs);
    const opening = request('openBook', params, timeoutMs);
    const hello = await greeting;
    if (hello.error) return hello;
    const opened = await opening;
    book = opened.book;
    return opened;
  }

  return { open, request };
}
