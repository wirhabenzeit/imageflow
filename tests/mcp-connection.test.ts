import assert from 'node:assert/strict';
import { once } from 'node:events';
import { appendFile, cp, mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { createConnection } from 'node:net';
import type { Socket } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { build } from 'esbuild';
import { Client } from '@modelcontextprotocol/client';
import { SkillsClient } from '@modelcontextprotocol/client/ext/skills';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { createMcpConnection, McpAppClient } from '../desktop/mcp-connection';
import { advertisedSchemas, mcpErrorCode, mcpLimits, mcpTools, parseMcpArguments } from '../src/mcp-contract';

type ConnectionOptions = Parameters<typeof createMcpConnection>[0];
const hash = 'a'.repeat(64);

async function fixture(t: TestContext, onCall: ConnectionOptions['onCall'] = async (_name, args) => ({ state: 'ready', args })) {
  const work = await mkdtemp(join(tmpdir(), 'if-mcp-test-'));
  t.after(() => rm(work, { recursive: true, force: true }));
  let clients: { name: string }[] = [];
  const descriptorPath = join(work, 'connection.json');
  const connection = await createMcpConnection({ descriptorPath, onCall, onClientsChanged: (next) => { clients = next; } });
  const app = new McpAppClient(descriptorPath, () => 'Transport test');
  t.after(async () => { app.close(); await connection.close(); });
  const descriptor = JSON.parse(await readFile(descriptorPath, 'utf8')) as { socket: string; token: string };
  return { work, app, connection, descriptorPath, descriptor, clients: () => clients };
}

async function eventually(condition: () => boolean) {
  for (let attempt = 0; attempt < 100; attempt++) {
    if (condition()) return;
    await delay(10);
  }
  assert.ok(condition(), 'Expected the connection lifecycle event.');
}

function nextFrame(socket: Socket) {
  return new Promise<Record<string, unknown>>((resolve, reject) => {
    let data = '';
    const receive = (chunk: Buffer) => {
      data += chunk.toString('utf8');
      if (!data.includes('\n')) return;
      socket.off('data', receive);
      socket.off('error', reject);
      resolve(JSON.parse(data.slice(0, data.indexOf('\n'))));
    };
    socket.on('data', receive);
    socket.once('error', reject);
  });
}

async function rawClient(t: TestContext, descriptor: { socket: string; token: string }, token = descriptor.token) {
  const socket = createConnection(descriptor.socket);
  t.after(() => socket.destroy());
  await once(socket, 'connect');
  const reply = nextFrame(socket);
  socket.write(JSON.stringify({ type: 'hello', name: 'Raw test', token }) + '\n');
  return { socket, ready: await reply };
}

test('local connection is private, tracks clients, multiplexes replies and removes its setup on close', async (t) => {
  const { app, clients, connection, descriptor, descriptorPath } = await fixture(t, async (_name, args) => {
    await delay(args.offset === 1 ? 20 : 1);
    return { state: 'ready', offset: args.offset };
  });
  assert.equal((await stat(dirname(descriptor.socket))).mode & 0o777, 0o700);
  assert.equal((await stat(descriptor.socket)).mode & 0o777, 0o600);
  assert.equal((await stat(descriptorPath)).mode & 0o777, 0o600);
  const results = await Promise.all([
    app.call('inspect_book', { project: 'book', view: 'summary', offset: 1 }),
    app.call('inspect_book', { project: 'book', view: 'summary', offset: 2 }),
  ]);
  assert.deepEqual(results.map(({ offset }) => offset), [1, 2]);
  assert.deepEqual(clients(), [{ name: 'Transport test' }]);
  await assert.rejects(createMcpConnection({ descriptorPath, onCall: async () => ({}) }), { code: 'CONNECTION_ALREADY_ENABLED' });
  await connection.close();
  await connection.close();
  await eventually(() => clients().length === 0);
  await assert.rejects(readFile(descriptorPath), { code: 'ENOENT' });
  await assert.rejects(stat(dirname(descriptor.socket)), { code: 'ENOENT' });
});

test('authentication and argument validation reject requests before reaching the app', async (t) => {
  let calls = 0;
  const { descriptor, clients } = await fixture(t, async () => { calls++; return {}; });
  const rejected = await rawClient(t, descriptor, '0'.repeat(64));
  assert.equal((rejected.ready.error as { code: string }).code, 'CONNECTION_UNAUTHORIZED');
  assert.deepEqual(clients(), []);
  const { socket, ready } = await rawClient(t, descriptor);
  assert.equal(ready.type, 'ready');
  const reply = nextFrame(socket);
  socket.write(JSON.stringify({ type: 'call', id: 'invalid', name: 'import_sources', args: {
    project: 'book', expectedRevision: hash, idempotencyKey: 'one', kind: 'photo', paths: ['inbox/../outside.jpg'],
  } }) + '\n');
  const invalid = await reply;
  assert.equal((invalid.error as { code: string }).code, 'INVALID_TOOL_ARGUMENTS');
  assert.equal(calls, 0);
});

test('oversized input and output are bounded and a rejected large result leaves the connection usable', async (t) => {
  const { descriptor, app } = await fixture(t, async (_name, args) => args.offset === 1
    ? { tooLarge: 'x'.repeat(mcpLimits.responseBytes) } : { state: 'ready' });
  await assert.rejects(app.call('inspect_book', { project: 'book', view: 'summary', offset: 1 }), { code: 'PAYLOAD_TOO_LARGE' });
  assert.equal((await app.call('list_projects', {})).state, 'ready');
  const { socket } = await rawClient(t, descriptor);
  const reply = nextFrame(socket);
  socket.write('x'.repeat(mcpLimits.requestBytes));
  const oversized = await reply;
  assert.equal((oversized.error as { code: string }).code, 'PAYLOAD_TOO_LARGE');
});

test('cancellation reaches the app and revocation invalidates pending calls and old credentials', async (t) => {
  let started = () => {};
  const starting = new Promise<void>((resolve) => { started = resolve; });
  let cancelled = false;
  let calls = 0;
  const { app, connection, descriptorPath, descriptor } = await fixture(t, async (_name, _args, signal) => {
    calls++;
    started();
    await new Promise<void>((_resolve, reject) => signal.addEventListener('abort', () => { cancelled = true; reject(signal.reason); }, { once: true }));
    return {};
  });
  const controller = new AbortController();
  const result = assert.rejects(app.call('list_projects', {}, controller.signal), /Stopped test/);
  await starting;
  controller.abort(new Error('Stopped test'));
  await result;
  await eventually(() => cancelled);
  const next = assert.rejects(app.call('list_projects', {}), { code: 'CONNECTION_CLOSED' });
  // Closed while this call is in the app: waiting a fixed 10 ms let a loaded machine close it before it arrived.
  await eventually(() => calls === 2);
  await connection.close();
  await next;
  await assert.rejects(app.call('list_projects', {}), { code: 'CONNECTION_UNAVAILABLE' });
  const replacement = await createMcpConnection({ descriptorPath, onCall: async () => ({ state: 'ready', reconnected: true }) });
  t.after(() => replacement.close());
  const current = JSON.parse(await readFile(descriptorPath, 'utf8'));
  assert.notEqual(current.token, descriptor.token);
  assert.equal((await app.call('list_projects', {})).reconnected, true);
});

test('tool contracts require revisions for page numbers and restrict source paths to explicit project folders', () => {
  assert.throws(() => parseMcpArguments('check_book', { project: 'book', preview: { target: { page: 2 } } }), /revision/);
  assert.throws(() => parseMcpArguments('get_authoring_context', { project: 'book', includeSource: ['project.json'] }), /project-relative/);
  assert.throws(() => parseMcpArguments('import_sources', {
    project: 'book', expectedRevision: hash, idempotencyKey: 'file', kind: 'file', paths: ['inbox/file.gpx'],
  }), /accept/);
  assert.equal(parseMcpArguments('check_book', {
    project: 'book', expectedRevision: hash, preview: { target: { page: 2 } },
  }).args.expectedRevision, hash);
});

const imageMetadata = { width: 10, height: 10, widthMm: 100, heightMm: 100, bounds: 'trim', spread: 'later', side: 'spread', page: { left: 2, right: 3 } };

test('official MCP client lists every tool and receives image content without duplicated image data', async (t) => {
  const { descriptorPath, work } = await fixture(t, async (name) => name === 'check_book'
    ? { state: 'ready', revision: hash, diagnostics: [], checks: { bundle: 'passed', declarations: 'passed', layout: 'completed', typescript: 'not-run', fixtures: 'not-run', print: 'not-run' },
      image: { data: 'aW1hZ2U=', mimeType: 'image/png', ...imageMetadata } }
    : { state: 'error', error: { code: 'TEST_FAILURE', message: 'Actionable failure.' } });
  const bridge = join(work, 'bridge.cjs');
  await build({ entryPoints: [resolve('desktop/mcp-bridge.ts')], outfile: bridge, bundle: true, platform: 'node', format: 'cjs', target: 'node22', logLevel: 'silent' });
  const transport = new StdioClientTransport({ command: process.execPath, args: [bridge, '--connection', descriptorPath], stderr: 'pipe' });
  let errors = '';
  transport.stderr?.on('data', (chunk) => { errors += String(chunk); });
  const client = new Client({ name: 'Official client test', version: '1' });
  t.after(() => client.close());
  await client.connect(transport);
  const { tools } = await client.listTools();
  assert.deepEqual(tools.map(({ name }) => name).sort(), mcpTools.map(({ name }) => name).sort());
  assert.ok(tools.every(({ inputSchema }) => inputSchema.type === 'object'));
  assert.ok(tools.every(({ title, annotations, outputSchema }) => title && annotations?.title === title && outputSchema?.type === 'object'));
  for (const name of ['apply_project_changes', 'check_book', 'import_sources'] as const) {
    assert.deepEqual(tools.find((tool) => tool.name === name)?.inputSchema, advertisedSchemas(name).input);
  }

  const valid = { op: 'set_title', title: 'Title' };
  const operations = Array.from({ length: 40 }, () => valid as Record<string, unknown>);
  operations[22] = { op: 'insert_spread', definition: 'story', after: { $ref: 'camp' } };
  const checkArguments = { project: 'book', expectedRevision: hash };
  const applyArguments = { ...checkArguments, idempotencyKey: 'validation-test', label: 'Test', dryRun: true };
  for (const [name, args, path] of [
    ['apply_project_changes', { ...applyArguments, operations }, 'operations[22].after'],
    ['check_book', { ...checkArguments, draft: { operations } }, 'draft.operations[22].after'],
    ['apply_project_changes', { ...applyArguments, operations: [{ op: 'set_format' }] }, 'operations[0].op'],
    ['check_book', { ...checkArguments, preview: { target: { kind: 'contactSheet' } } }, 'preview.target'],
  ] as const) {
    const invalid = await client.callTool({ name, arguments: args });
    assert.equal(invalid.isError, true);
    const error = (invalid.structuredContent as Record<string, unknown>)?.error as { code: string; message: string };
    assert.equal(error.code, 'INVALID_TOOL_ARGUMENTS');
    assert.ok(error.message.startsWith(path), error.message);
    assert.ok(error.message.length < 500, error.message);
    if (path.endsWith('.after')) assert.match(error.message, /insert_spread.*"\$chapter"/);
    if (path.endsWith('.op')) assert.match(error.message, /select_format/);
    if (path === 'preview.target') assert.match(error.message, /\{spreads: \[\.\.\.\]\}/);
  }
  const checked = await client.callTool({ name: 'check_book', arguments: { project: 'book', preview: { target: { spread: 'later' } } } });
  assert.equal(checked.isError, undefined, JSON.stringify(checked));
  assert.equal(checked.content[1].type, 'image');
  assert.deepEqual((checked.structuredContent as Record<string, unknown>)?.image, { mimeType: 'image/png', ...imageMetadata });
  assert.doesNotMatch((checked.content[0] as { text: string }).text, /aW1hZ2U=/);
  const failed = await client.callTool({ name: 'list_projects', arguments: {} });
  assert.equal(failed.isError, true);
  assert.equal(((failed.structuredContent as Record<string, unknown>)?.error as { code: string }).code, 'TEST_FAILURE');
  assert.equal(errors, '');
});

const checks = { bundle: 'failed', declarations: 'not-run', layout: 'not-run', typescript: 'not-run', fixtures: 'not-run', print: 'not-run' };

async function bridgeClient(t: TestContext, work: string, descriptorPath: string) {
  const bridge = join(work, 'bridge.cjs');
  await build({ entryPoints: [resolve('desktop/mcp-bridge.ts')], outfile: bridge, bundle: true, platform: 'node', format: 'cjs', target: 'node22', logLevel: 'silent' });
  const client = new Client({ name: 'Error shape test', version: '1' });
  t.after(() => client.close());
  await client.connect(new StdioClientTransport({ command: process.execPath, args: [bridge, '--connection', descriptorPath], stderr: 'pipe' }));
  return client;
}
const errorOf = (result: { isError?: unknown; structuredContent?: unknown }) => {
  assert.equal(result.isError, true, JSON.stringify(result));
  const content = result.structuredContent as { state: string; error: { code: string; message: string } };
  assert.equal(content.state, 'error');
  assert.equal(typeof content.error.message, 'string');
  return content.error;
};

test('a check that found problems is a successful call, and only a failed call is an MCP error', async (t) => {
  const findings = { state: 'error', revision: hash, checks,
    diagnostics: [{ code: 'template-compile-error', stage: 'template', severity: 'error', message: 'Unexpected token', location: { path: 'template/index.tsx', line: 1, column: 9 } }] };
  const { descriptorPath, work } = await fixture(t, async (name, args) => name === 'check_book' ? findings
    : name === 'inspect_book' && args.view === 'elements' ? { project: 'book', ...findings }
    : { state: 'error', error: { code: 'SPREAD_NOT_FOUND', message: 'Spread nothing does not exist in this book.', operationIndex: 0 } });
  const client = await bridgeClient(t, work, descriptorPath);
  const checked = await client.callTool({ name: 'check_book', arguments: { project: 'book' } });
  assert.equal(checked.isError, undefined, JSON.stringify(checked));
  assert.deepEqual(checked.structuredContent, findings, 'the findings are the result, validated against the output schema');
  const inspected = await client.callTool({ name: 'inspect_book', arguments: { project: 'book', view: 'elements', spread: 'one' } });
  assert.equal(inspected.isError, undefined, JSON.stringify(inspected));
  assert.equal((inspected.structuredContent as { state: string }).state, 'error');
  const failed = await client.callTool({ name: 'inspect_book', arguments: { project: 'book', view: 'spreads', spread: 'nothing' } });
  assert.deepEqual(errorOf(failed), { code: 'SPREAD_NOT_FOUND', message: 'Spread nothing does not exist in this book.', operationIndex: 0 });
});

test('every error of the bridge and the connection carries a SCREAMING_SNAKE code', async (t) => {
  // The codes the two files can produce, read from their source: none is left in another casing.
  for (const file of ['desktop/mcp-connection.ts', 'desktop/mcp-bridge.ts']) {
    const source = await readFile(resolve(file), 'utf8');
    const codes = [...source.matchAll(/McpConnectionError\('([^']+)'|\bcode: '([^']+)'|\? error\.code : '([^']+)'/g)].map((match) => match[1] ?? match[2] ?? match[3]);
    assert.ok(codes.length >= 2, file);
    for (const code of codes) assert.match(code, /^[A-Z][A-Z0-9]*(_[A-Z0-9]+)*$/, file + ': ' + code);
  }
  assert.deepEqual(['connection-busy', 'request-cancelled', 'CANCELLED', 'payload.too large', 'SPREAD_NOT_FOUND'].map(mcpErrorCode),
    ['CONNECTION_BUSY', 'CANCELLED', 'CANCELLED', 'PAYLOAD_TOO_LARGE', 'SPREAD_NOT_FOUND']);

  let release = () => {}, holding = 0;
  const held = new Promise<void>((resolve) => { release = resolve; });
  const { descriptorPath, work, connection } = await fixture(t, async (name, args) => {
    if (name === 'list_templates') throw new Error('The library folder is unreadable.');
    // An app from before 1.0 answers in kebab-case; the bridge reports today's code.
    if (name === 'rebuild_dependencies') return { state: 'error', error: { code: 'npm-unavailable', message: 'npm is not installed.' } };
    if (args.offset === 1) return { state: 'ready', project: 'book', revision: hash, diagnostics: [], checks, filler: 'x'.repeat(mcpLimits.responseBytes - 4096) };
    if (args.offset === 2) { holding++; await held; }
    return { state: 'ready', project: 'book', revision: hash, diagnostics: [], checks };
  });
  const client = await bridgeClient(t, work, descriptorPath);
  const call = (name: string, args: Record<string, unknown> = {}) => client.callTool({ name, arguments: args });
  const inspect = (offset: number) => call('inspect_book', { project: 'book', view: 'spreads', offset });
  assert.equal(errorOf(await call('import_sources', { project: 'book' })).code, 'INVALID_TOOL_ARGUMENTS');
  assert.equal(errorOf(await call('list_templates')).code, 'APP_CALL_FAILED');
  assert.equal(errorOf(await call('rebuild_dependencies', { project: 'book' })).code, 'NPM_UNAVAILABLE');
  const running = Array.from({ length: mcpLimits.callsPerClient }, () => inspect(2));
  // Calls reach the app in no fixed order, so the fifth is sent once the four are running.
  await eventually(() => holding === mcpLimits.callsPerClient);
  assert.equal(errorOf(await inspect(3)).code, 'CONNECTION_BUSY');
  release();
  for (const result of await Promise.all(running)) assert.equal(result.isError, undefined, JSON.stringify(result));
  // The result fits the socket, but not the MCP reply that repeats it as text and structured content.
  assert.equal(errorOf(await inspect(1)).code, 'PAYLOAD_TOO_LARGE');
  await connection.close();
  assert.equal(errorOf(await call('list_projects')).code, 'CONNECTION_UNAVAILABLE');
});

test('a bridge older than the app serves the app’s tools and arguments, and tells the client they changed', async (t) => {
  const { descriptorPath, work } = await fixture(t, async (name, args) => ({ state: 'ready', project: args.project, name }));
  // A bridge built before rebuild_dependencies existed: its own copy of the tools lacks it, as a bridge process that
  // outlived an app update does.
  const bridge = join(work, 'old-bridge.cjs');
  const contract = resolve('src/mcp-contract.ts');
  await build({ entryPoints: [resolve('desktop/mcp-bridge.ts')], outfile: bridge, bundle: true, platform: 'node', format: 'cjs', target: 'node22', logLevel: 'silent',
    plugins: [{ name: 'older-contract', setup(builder) {
      builder.onLoad({ filter: /mcp-contract\.ts$/ }, async (loaded) => loaded.path !== contract ? undefined : ({ loader: 'ts',
        contents: (await readFile(loaded.path, 'utf8')).replace('return mcpTools.map(', "return mcpTools.filter((tool) => tool.name !== 'rebuild_dependencies').map(") }));
    } }] });
  const transport = new StdioClientTransport({ command: process.execPath, args: [bridge, '--connection', descriptorPath], stderr: 'pipe' });
  let changed = 0;
  const client = new Client({ name: 'Outdated bridge test', version: '1' }, { listChanged: { tools: { autoRefresh: false, onChanged: () => { changed++; } } } });
  t.after(() => client.close());
  await client.connect(transport);
  let names: string[] = [];
  for (let attempt = 0; attempt < 100 && !names.includes('rebuild_dependencies'); attempt++) {
    names = (await client.listTools()).tools.map(({ name }) => name);
    if (!names.includes('rebuild_dependencies')) await delay(20);
  }
  assert.deepEqual(names.sort(), mcpTools.map(({ name }) => name).sort(), 'the app’s tools replace the bridge’s own copy');
  await eventually(() => changed > 0);
  const result = await client.callTool({ name: 'rebuild_dependencies', arguments: { project: 'book' } });
  assert.equal(result.isError, undefined, JSON.stringify(result));
  assert.equal((result.structuredContent as Record<string, unknown>)?.name, 'rebuild_dependencies');
});

test('the bridge serves the skills beside it, and the files an update puts there', async (t) => {
  const { descriptorPath, work } = await fixture(t, async () => ({ state: 'ready', projects: [] }));
  const bridge = join(work, 'bridge.cjs');
  await build({ entryPoints: [resolve('desktop/mcp-bridge.ts')], outfile: bridge, bundle: true, platform: 'node', format: 'cjs', target: 'node22', logLevel: 'silent' });
  await cp(resolve('skills'), join(work, 'skills'), { recursive: true });
  const transport = new StdioClientTransport({ command: process.execPath, args: [bridge, '--connection', descriptorPath], stderr: 'pipe' });
  // Skills need protocol revision 2026-07-28.
  const client = new Client({ name: 'Skills test', version: '1' }, { versionNegotiation: { mode: { pin: '2026-07-28' } } });
  t.after(() => client.close());
  await client.connect(transport);
  const skills = new SkillsClient(client);
  assert.ok(skills.supported);
  const uri = 'skill://imageflow-templates/SKILL.md';
  const listing = await skills.list();
  assert.deepEqual(listing.skills.map((skill) => skill.uri), [uri]);
  const [skill] = listing.skills;
  const listed = (entry: typeof skill, file: string) => entry.resources !== 'dynamic' &&
    entry.resources.find((resource) => resource.uri.endsWith('/' + file))?.digest;
  // Every listed file reads back as the listing describes it, examples included.
  for (const file of ['SKILL.md', 'references/authoring-workflow.md', 'examples/minimal.tsx']) await skills.read(skill, file);
  assert.equal((await client.listTools()).tools.length, mcpTools.length);

  // A new connection to the app, here the first tool call, follows files that changed.
  const workflow = join(work, 'skills/imageflow-templates/references/authoring-workflow.md');
  await appendFile(workflow, '\nUpdated.\n');
  await client.callTool({ name: 'list_projects', arguments: {} });
  let current = skill;
  for (let attempt = 0; attempt < 100; attempt++) {
    current = (await skills.get(uri)).skill;
    if (listed(current, 'authoring-workflow.md') !== listed(skill, 'authoring-workflow.md')) break;
    await delay(20);
  }
  assert.notEqual(listed(current, 'authoring-workflow.md'), listed(skill, 'authoring-workflow.md'));

  // Without a new connection, the first read of a changed file fails and reloads the skill.
  await appendFile(workflow, 'Again.\n');
  await assert.rejects(client.readResource({ uri: 'skill://imageflow-templates/references/authoring-workflow.md' }), /changed since/);
  let text = '';
  for (let attempt = 0; attempt < 100 && !text; attempt++) {
    const read = await client.readResource({ uri: 'skill://imageflow-templates/references/authoring-workflow.md' }).catch(() => undefined);
    text = read ? (read.contents[0] as { text: string }).text : '';
    if (!text) await delay(20);
  }
  assert.match(text, /Updated\.\nAgain\./);
});

test('a bridge from another version is told so where a conversation starts, and with arguments that do not fit (#232)', async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'if-mcp-test-'));
  t.after(() => rm(work, { recursive: true, force: true }));
  const descriptorPath = join(work, 'connection.json');
  const connection = await createMcpConnection({ descriptorPath, version: '2.0.0', onCall: async () => ({ projects: [] }) });
  t.after(() => connection.close());
  const bridge = (version?: string) => {
    const adopted: string[][] = [];
    const client = new McpAppClient(descriptorPath, () => 'Version test', version === undefined ? undefined : { version, adopt: (tools) => adopted.push(tools.map(({ name }) => name)) });
    t.after(() => client.close());
    return { client, adopted };
  };
  const current = bridge('2.0.0');
  assert.deepEqual(await current.client.call('list_projects', {}), { projects: [] });
  await eventually(() => current.adopted.length === 1);
  assert.deepEqual(current.adopted[0], mcpTools.map(({ name }) => name), 'the app’s own tools, with the first message');
  await assert.rejects(current.client.call('import_sources', {}), /your client dropped them/);
  await assert.rejects(current.client.call('import_sources', { kind: 'photo' }), (error: Error) => !/dropped/.test(error.message));

  const older = bridge('1.9.0');
  assert.match(String((await older.client.call('list_projects', {})).notice), /started by ImageFlow 1\.9\.0, and ImageFlow 2\.0\.0 is running/);
  assert.equal((await older.client.call('list_templates', {})).notice, undefined, 'not with every reply');
  await assert.rejects(older.client.call('import_sources', {}), /ImageFlow 1\.9\.0/);
  // A bridge from before it named its version.
  assert.match(String((await bridge().client.call('list_projects', {})).notice), /an earlier version of ImageFlow/);
});
