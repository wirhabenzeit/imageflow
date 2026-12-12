import { randomBytes, randomUUID, timingSafeEqual } from 'node:crypto';
import { constants } from 'node:fs';
import { chmod, mkdir, mkdtemp, open, readFile, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { createConnection, createServer } from 'node:net';
import type { Socket } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';
import { mcpCallSchema, mcpCancelSchema, mcpCatalog, mcpCatalogCall, mcpDescriptorSchema, mcpErrorCode, mcpFormerToolNames, mcpHelloSchema, mcpLimits, mcpReplySchema, mcpToolName, mcpToolSchemas, parseMcpArguments } from '../src/mcp-contract';
import type { McpCatalogTool, McpDescriptor, McpToolName } from '../src/mcp-contract';

type WireError = { code: string; message: string };
type Client = { name: string };
// One attached stdio bridge, usually one agent session. Its ID groups that session's saves in the book history.
export type McpClientSession = { name: string; session: string };
/** What a reply says when the bridge that asks was started by another version of ImageFlow than the one running (#232). */
export function bridgeNotice(bridge: string | undefined, app: string) {
  if (bridge === app) return undefined;
  return 'This conversation\'s ImageFlow connection was started by ' + (bridge ? 'ImageFlow ' + bridge : 'an earlier version of ImageFlow') + ', and ImageFlow ' + app +
    ' is running now. Its tools and their parameters may be listed as they were then; start a new conversation, or reconnect the ImageFlow server, to get the current ones.';
}
const droppedArguments = 'If you did send arguments, your client dropped them because it holds an older list of ImageFlow\'s tools: start a new conversation, or reconnect the ImageFlow server.';
type PendingCall = { controller: AbortController; timer: ReturnType<typeof setTimeout> };

// Codes are SCREAMING_SNAKE, as the app's own (authoring-errors.ts): an agent sees one casing on every error result.
export class McpConnectionError extends Error {
  constructor(readonly code: string, message: string) {
    super(message);
    this.name = 'McpConnectionError';
  }
}

// A call the MCP client cancelled rejects with the reason of its signal, which is not one of these errors.
export function callFailure(error: unknown, signal: AbortSignal) {
  return signal.aborted ? new McpConnectionError('CANCELLED', 'The ImageFlow request was cancelled.') : error;
}

function wireError(error: unknown): WireError {
  if (error instanceof McpConnectionError) return { code: error.code, message: error.message };
  return { code: 'APP_CALL_FAILED', message: error instanceof Error ? error.message : 'ImageFlow could not complete the request.' };
}

function send(socket: Socket, message: unknown, limit: number) {
  if (socket.destroyed) return;
  const bytes = Buffer.from(JSON.stringify(message) + '\n');
  if (bytes.length > limit || socket.writableLength + bytes.length > limit) {
    throw new McpConnectionError('PAYLOAD_TOO_LARGE', 'The ImageFlow message exceeds the connection payload limit. Request fewer results or a smaller image.');
  }
  socket.write(bytes);
}

function receive(socket: Socket, limit: number, frame: (value: unknown) => void, fail: (error: McpConnectionError) => void) {
  let buffered = Buffer.alloc(0);
  let failed = false;
  const reject = (error: McpConnectionError) => { failed = true; buffered = Buffer.alloc(0); fail(error); };
  socket.on('data', (chunk: Buffer) => {
    if (failed || socket.destroyed || socket.writableEnded) return;
    buffered = Buffer.concat([buffered, chunk]);
    let newline: number;
    while ((newline = buffered.indexOf(10)) >= 0) {
      if (newline + 1 > limit) {
        reject(new McpConnectionError('PAYLOAD_TOO_LARGE', 'The ImageFlow message exceeds the connection payload limit.'));
        return;
      }
      const line = buffered.subarray(0, newline);
      buffered = buffered.subarray(newline + 1);
      let value: unknown;
      try { value = JSON.parse(line.toString('utf8')); }
      catch {
        reject(new McpConnectionError('INVALID_MESSAGE', 'The ImageFlow connection received invalid JSON.'));
        return;
      }
      frame(value);
      if (socket.destroyed || socket.writableEnded) return;
    }
    if (buffered.length >= limit) reject(new McpConnectionError('PAYLOAD_TOO_LARGE', 'The ImageFlow message exceeds the connection payload limit.'));
  });
}

async function readDescriptor(path: string): Promise<McpDescriptor> {
  let file;
  try {
    file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
    const info = await file.stat();
    if (!info.isFile() || info.size > 4096 || (info.mode & 0o077) !== 0) {
      throw new McpConnectionError('CONNECTION_DESCRIPTOR_INVALID', 'The ImageFlow connection file must be a private regular file. In ImageFlow, turn agent access off and on again.');
    }
    const parsed = mcpDescriptorSchema.safeParse(JSON.parse(await file.readFile('utf8')));
    if (!parsed.success || !isAbsolute(parsed.data.socket)) throw new Error('Invalid connection descriptor.');
    return parsed.data;
  } catch (error) {
    if (error instanceof McpConnectionError) throw error;
    throw new McpConnectionError('CONNECTION_UNAVAILABLE', 'ImageFlow is not accepting agents: it is not running, or agent access is off. Open ImageFlow and select Allow agents to use open books in Settings → Agents (ImageFlow → Connect an Agent…).');
  } finally {
    await file?.close();
  }
}

function socketIsActive(path: string) {
  return new Promise<boolean>((resolve) => {
    const socket = createConnection(path);
    const finish = (active: boolean) => { socket.destroy(); resolve(active); };
    socket.once('connect', () => finish(true));
    socket.once('error', () => finish(false));
    socket.setTimeout(mcpLimits.handshakeMs, () => finish(true));
  });
}

export async function createMcpConnection(options: {
  descriptorPath: string;
  onCall: (name: McpToolName, args: Record<string, unknown>, signal: AbortSignal, client: McpClientSession) => Promise<Record<string, unknown>>;
  onClientsChanged?: (clients: Client[]) => void;
  /** The app's version, which the bridges' own are compared with. */
  version?: string;
}) {
  if (process.platform === 'win32') throw new McpConnectionError('CONNECTION_UNSUPPORTED', 'The local ImageFlow bridge currently requires a Unix socket.');
  const directory = await realpath(await mkdtemp(join(process.platform === 'darwin' ? '/tmp' : tmpdir(), 'if-mcp-')));
  const descriptor = { socket: join(directory, 's'), token: randomBytes(32).toString('hex') };
  const sockets = new Set<Socket>();
  const clients = new Map<Socket, Client>();
  const changed = () => options.onClientsChanged?.([...clients.values()].map((client) => ({ ...client })));
  const server = createServer((socket) => {
    if (sockets.size >= mcpLimits.clients) { socket.destroy(); return; }
    sockets.add(socket);
    socket.setNoDelay(true);
    const pending = new Map<string, PendingCall>();
    const session = randomUUID();
    // The version the bridge was built with, which it names with its first message after the handshake; one from before
    // it did never does.
    let bridge: string | undefined;
    const notice = () => options.version === undefined ? undefined : bridgeNotice(bridge, options.version);
    const handshake = setTimeout(() => socket.destroy(), mcpLimits.handshakeMs);
    const replyError = (error: WireError, id?: string) => {
      try { send(socket, { type: 'error', ...(id ? { id } : {}), error }, mcpLimits.responseBytes); }
      catch { socket.destroy(); }
    };
    const finishCall = (id: string) => {
      const call = pending.get(id);
      if (!call) return;
      clearTimeout(call.timer);
      pending.delete(id);
      return call;
    };
    receive(socket, mcpLimits.requestBytes, (message) => {
      if (!clients.has(socket)) {
        const hello = mcpHelloSchema.safeParse(message);
        const token = hello.success ? Buffer.from(hello.data.token) : Buffer.alloc(0);
        const expected = Buffer.from(descriptor.token);
        if (!hello.success || token.length !== expected.length || !timingSafeEqual(token, expected)) {
          replyError({ code: 'CONNECTION_UNAUTHORIZED', message: 'This ImageFlow connection is no longer authorized. In ImageFlow, turn agent access off and on again.' });
          socket.end();
          return;
        }
        clearTimeout(handshake);
        clients.set(socket, { name: hello.data.name });
        changed();
        send(socket, { type: 'ready' }, mcpLimits.responseBytes);
        return;
      }
      const cancelled = mcpCancelSchema.safeParse(message);
      if (cancelled.success) {
        const call = finishCall(cancelled.data.id);
        if (call) {
          call.controller.abort(new McpConnectionError('CANCELLED', 'The ImageFlow request was cancelled.'));
          replyError({ code: 'CANCELLED', message: 'The ImageFlow request was cancelled.' }, cancelled.data.id);
        }
        return;
      }
      const call = mcpCallSchema.safeParse(message);
      if (!call.success) { replyError({ code: 'INVALID_MESSAGE', message: 'The ImageFlow connection received an invalid request.' }); socket.end(); return; }
      const { id } = call.data;
      if (pending.has(id)) { replyError({ code: 'DUPLICATE_REQUEST', message: 'This request is already running.' }, id); return; }
      if (pending.size >= mcpLimits.callsPerClient) { replyError({ code: 'CONNECTION_BUSY', message: 'At most ' + mcpLimits.callsPerClient + ' ImageFlow requests run at once per connection, and ' + mcpLimits.callsPerClient + ' are running. Wait for one to finish, then send this request again.' }, id); return; }
      if (call.data.name === mcpCatalogCall) {
        const { bridge: named, formerNames } = (call.data.args ?? {}) as { bridge?: unknown; formerNames?: unknown };
        if (typeof named === 'string') bridge = named.slice(0, 60);
        // A bridge that does not resolve former tool names itself is given them as tools (mcpCatalog).
        try { send(socket, { type: 'result', id, result: { tools: mcpCatalog(formerNames !== true), formerNames: mcpFormerToolNames } }, mcpLimits.responseBytes); }
        catch (error) { replyError(wireError(error), id); }
        return;
      }
      let parsed;
      try { parsed = parseMcpArguments(call.data.name, call.data.args); }
      catch (error) {
        // No arguments at all for a tool that needs some is how an outdated tool list shows (API-018 of 25 November, evening).
        const empty = !call.data.args || typeof call.data.args !== 'object' || !Object.keys(call.data.args).length;
        replyError({ code: 'INVALID_TOOL_ARGUMENTS', message: [error instanceof Error ? error.message : 'Invalid tool arguments.',
          notice() ?? (empty && Object.hasOwn(mcpToolSchemas, mcpToolName(call.data.name)) ? droppedArguments : undefined)].filter(Boolean).join('\n') }, id);
        return;
      }
      const controller = new AbortController();
      const timer = setTimeout(() => {
        const running = finishCall(id);
        if (running) {
          running.controller.abort(new McpConnectionError('REQUEST_TIMEOUT', 'The ImageFlow request timed out.'));
          replyError({ code: 'REQUEST_TIMEOUT', message: 'The ImageFlow request timed out.' }, id);
        }
      }, mcpLimits.callMs);
      pending.set(id, { controller, timer });
      void Promise.resolve().then(() => options.onCall(parsed.name, parsed.args, controller.signal, { name: clients.get(socket)!.name, session })).then((result) => {
        if (!finishCall(id)) return;
        // Said where a conversation starts, not with every reply, and not beside an error.
        const note = (parsed.name === 'list_books' || parsed.name === 'get_authoring_context') && !result.error ? notice() : undefined;
        if (note) result = { ...result, notice: [note, result.notice].filter(Boolean).join(' ') };
        try { send(socket, { type: 'result', id, result }, mcpLimits.responseBytes); }
        catch (error) { replyError(wireError(error), id); }
      }, (error: unknown) => {
        if (finishCall(id)) replyError(wireError(error), id);
      });
    }, (error) => { replyError(wireError(error)); socket.end(); });
    socket.on('error', () => socket.destroy());
    socket.once('close', () => {
      clearTimeout(handshake);
      sockets.delete(socket);
      const wasClient = clients.delete(socket);
      for (const { controller, timer } of pending.values()) {
        clearTimeout(timer);
        controller.abort(new McpConnectionError('CONNECTION_CLOSED', 'The ImageFlow connection closed.'));
      }
      pending.clear();
      if (wasClient) changed();
    });
  });
  let published = false;
  try {
    await chmod(directory, 0o700);
    await new Promise<void>((resolve, reject) => { server.once('error', reject); server.listen(descriptor.socket, resolve); });
    await chmod(descriptor.socket, 0o600);
    await mkdir(dirname(options.descriptorPath), { recursive: true });
    try {
      const previous = await readDescriptor(options.descriptorPath);
      if (await socketIsActive(previous.socket)) throw new McpConnectionError('CONNECTION_ALREADY_ENABLED', 'An ImageFlow connection is already enabled for this setup path.');
    } catch (error) {
      if (!(error instanceof McpConnectionError) || error.code !== 'CONNECTION_UNAVAILABLE') throw error;
    }
    const staging = options.descriptorPath + '.' + randomUUID();
    try {
      await writeFile(staging, JSON.stringify(descriptor) + '\n', { mode: 0o600, flag: 'wx' });
      await rename(staging, options.descriptorPath);
    } finally {
      await rm(staging, { force: true });
    }
    published = true;
  } catch (error) {
    for (const socket of sockets) socket.destroy();
    if (server.listening) await new Promise<void>((resolve) => server.close(() => resolve()));
    await rm(directory, { recursive: true, force: true });
    throw error;
  }
  let closing: Promise<void> | undefined;
  return {
    descriptorPath: options.descriptorPath,
    close() {
      closing ??= (async () => {
        for (const socket of sockets) socket.destroy();
        await new Promise<void>((resolve) => server.close(() => resolve()));
        if (published) {
          const current = await readFile(options.descriptorPath, 'utf8').catch(() => '');
          if (current.trim() === JSON.stringify(descriptor)) await rm(options.descriptorPath, { force: true });
        }
        await rm(directory, { recursive: true, force: true });
      })();
      return closing;
    },
  };
}

type Awaiting = { resolve: (value: Record<string, unknown>) => void; reject: (error: unknown) => void };

/** One stdio client's persistent attachment to the app. Read the descriptor again on every call so revocation
 * and a newly enabled connection take effect without restarting the MCP client. */
export class McpAppClient {
  private socket?: Socket;
  private descriptor?: McpDescriptor;
  private connecting?: Promise<void>;
  private pending = new Map<string, Awaiting>();

  /**
   * `adopt` gets the tools the app serves after each new connection, such as after ImageFlow restarted or updated, and
   * the former names it accepts for them. It gets none from an app that predates the catalog (before 1.0.0-beta.10).
   */
  constructor(private readonly descriptorPath: string, private readonly clientName: () => string,
    private readonly bridge?: { version: string; adopt: (tools: McpCatalogTool[] | undefined, formerNames?: Record<string, string>) => void }) {}

  // The first message of a connection: which version this bridge is, and the tools the app serves now. An app that
  // predates the catalog answers that it knows no such tool, and the bridge keeps its own copy. The connection is
  // ready for calls once this is answered, so the first call already names its tool as this app knows it.
  private announce(socket: Socket) {
    if (!this.bridge) return Promise.resolve();
    const { version, adopt } = this.bridge;
    const id = randomUUID();
    return new Promise<void>((answered) => {
      const timer = setTimeout(() => { this.pending.delete(id); answered(); }, mcpLimits.handshakeMs);
      const done = () => { clearTimeout(timer); answered(); };
      this.pending.set(id, {
        resolve: ({ tools, formerNames }) => {
          if (Array.isArray(tools)) {
            const names = formerNames && typeof formerNames === 'object' ? Object.entries(formerNames).filter((entry): entry is [string, string] => typeof entry[1] === 'string') : undefined;
            adopt(tools as McpCatalogTool[], names && Object.fromEntries(names));
          }
          done();
        },
        reject: (error) => { if (error instanceof McpConnectionError && error.code === 'INVALID_TOOL_ARGUMENTS') adopt(undefined); done(); },
      });
      try { send(socket, { type: 'call', id, name: mcpCatalogCall, args: { bridge: version, formerNames: true } }, mcpLimits.requestBytes); }
      catch { this.pending.delete(id); done(); }
    });
  }

  async connect() {
    const descriptor = await readDescriptor(this.descriptorPath);
    if (this.socket && !this.socket.destroyed && this.descriptor?.token === descriptor.token && this.descriptor.socket === descriptor.socket) {
      await this.connecting;
      return;
    }
    this.close();
    this.descriptor = descriptor;
    const socket = createConnection(descriptor.socket);
    socket.setNoDelay(true);
    this.socket = socket;
    const connecting = new Promise<void>((resolve, reject) => {
      const fail = (error: McpConnectionError) => { reject(error); socket.destroy(); };
      const timer = setTimeout(() => fail(new McpConnectionError('CONNECTION_TIMEOUT', 'ImageFlow did not accept the local connection.')), mcpLimits.handshakeMs);
      socket.once('connect', () => {
        send(socket, { type: 'hello', token: descriptor.token, name: this.clientName().slice(0, 120) || 'MCP client' }, mcpLimits.requestBytes);
      });
      receive(socket, mcpLimits.responseBytes, (message) => {
        const parsed = mcpReplySchema.safeParse(message);
        if (!parsed.success) { fail(new McpConnectionError('INVALID_RESPONSE', 'ImageFlow returned an invalid connection message.')); return; }
        const frame = parsed.data;
        if (frame.type === 'ready') { clearTimeout(timer); void this.announce(socket).then(resolve); return; }
        if (frame.type === 'error' && !frame.id) {
          fail(new McpConnectionError(frame.error?.code ? mcpErrorCode(frame.error.code) : 'CONNECTION_CLOSED', frame.error?.message ?? 'The ImageFlow connection closed.'));
          return;
        }
        const call = frame.id && this.pending.get(frame.id);
        if (!call || !frame.id) return;
        this.pending.delete(frame.id);
        if (frame.type === 'result') call.resolve(frame.result);
        else call.reject(new McpConnectionError(mcpErrorCode(frame.error.code), frame.error.message));
      }, fail);
      socket.on('error', () => fail(new McpConnectionError('CONNECTION_UNAVAILABLE', 'ImageFlow’s agent connection closed. Open ImageFlow and turn on agent access again.')));
      socket.once('close', () => {
        clearTimeout(timer);
        reject(new McpConnectionError('CONNECTION_CLOSED', 'The ImageFlow connection closed.'));
        if (this.socket === socket) {
          this.socket = undefined;
          this.descriptor = undefined;
          for (const call of this.pending.values()) call.reject(new McpConnectionError('CONNECTION_CLOSED', 'The ImageFlow connection closed.'));
          this.pending.clear();
        }
      });
    });
    this.connecting = connecting;
    await connecting;
  }

  /** `tool` may be a function: the name is then read once the app is connected and has said which tools it serves. */
  async call(tool: string | (() => string), args: Record<string, unknown>, signal?: AbortSignal) {
    signal?.throwIfAborted();
    await this.connect();
    signal?.throwIfAborted();
    const name = typeof tool === 'function' ? tool() : tool;
    const socket = this.socket!;
    const id = randomUUID();
    let abort = () => {};
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(new McpConnectionError('REQUEST_TIMEOUT', 'The ImageFlow request timed out.')), mcpLimits.callMs);
    const runSignal = signal ? AbortSignal.any([signal, controller.signal]) : controller.signal;
    try {
      return await new Promise<Record<string, unknown>>((resolve, reject) => {
        this.pending.set(id, { resolve, reject });
        abort = () => {
          this.pending.delete(id);
          try { send(socket, { type: 'cancel', id }, mcpLimits.requestBytes); } catch { socket.destroy(); }
          reject(runSignal.reason);
        };
        runSignal.addEventListener('abort', abort, { once: true });
        try { send(socket, { type: 'call', id, name, args }, mcpLimits.requestBytes); }
        catch (error) { this.pending.delete(id); reject(error); }
      });
    } finally {
      clearTimeout(timer);
      runSignal.removeEventListener('abort', abort);
    }
  }

  close() {
    for (const call of this.pending.values()) call.reject(new McpConnectionError('CONNECTION_CLOSED', 'The ImageFlow connection closed.'));
    this.pending.clear();
    this.socket?.destroy();
    this.socket = undefined;
    this.descriptor = undefined;
    this.connecting = undefined;
  }
}
