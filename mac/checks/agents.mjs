// Agent access of the app with `--swift-document`: the switch in Settings, and the real MCP client over stdio with the helper of the built app: `initialize` and
// `tools/list` while the app is closed, `list_books`, a tool that is not there yet, arguments nobody can read, calls that are too large, a wrong token, the app closed
// and started again, a crash, and the invocation of agents that were connected to the Electron app.
// Everything is in a temporary folder; no configuration of an agent is read or written.
// Usage: npm run build && bash mac/build.sh && node mac/checks/agents.mjs
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { cp, lstat, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { connect } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';

const contents = resolve('.build/mac/ImageFlow.app/Contents'), helper = join(contents, 'Helpers/imageflow-mcp'), executable = join(contents, 'MacOS/ImageFlow');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-agents-')));
const userData = join(work, 'user data'), copies = join(work, 'copies'), connection = join(userData, 'mcp-connection.json');
const catalog = JSON.parse(await readFile('mac/Sources/Agents/Resources/mcp-catalog.json', 'utf8'));
const { version } = JSON.parse(await readFile('package.json', 'utf8'));
const book = join(copies, 'books/Agents.imageflow');
await mkdir(userData, { recursive: true });
await cp('sample/starter', book, { recursive: true });
await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });

let failed = 0, apps = 0;
async function check(name, body) {
  try { await body(); console.log('ok   ' + name); }
  catch (error) { failed += 1; console.log('FAIL ' + name + '\n     ' + String(error.stack ?? error).split('\n').slice(0, 8).join('\n     ')); }
}
async function until(what, read, seconds = 15) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(50);
  }
}

const running = new Set(), clients = [];
let log = '';
class App {
  pending = new Map();
  next = 1;
  async start(...books) {
    const place = join(work, 'app-' + ++apps);
    await mkdir(place);
    this.child = spawn(executable, ['--work', place, '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--swift-document', '--user-data', userData,
      '--copies', copies, '--use-mock-keychain', '--disable-background-networking', ...books.flatMap(one => ['--book', one]), '-ApplePersistenceIgnoreState', 'YES'],
    { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: join(work, 'user') }, stdio: ['pipe', 'ignore', 'pipe'] });
    running.add(this);
    this.ended = new Promise(done => this.child.on('exit', () => { running.delete(this); done(); }));
    createInterface({ input: this.child.stderr }).on('line', line => {
      log += line + '\n';
      if (!line.startsWith('TEST ')) return;
      const reply = JSON.parse(line.slice(5));
      this.pending.get(reply.id)?.(reply);
    });
    return this;
  }
  request(command) {
    return new Promise((done, fail) => {
      const id = this.next++, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command) + '\n' + log.slice(-1500))), 40_000);
      this.pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
      this.child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
    });
  }
  agents(on) { return this.request({ cmd: 'agents', ...(on === undefined ? {} : { on }) }); }
  opened() { return until('the book is open', async () => (await this.request({ cmd: 'state' })).documents.find(one => one.book === 'Agents')); }
  async quit() { await this.request({ cmd: 'quit' }); await this.ended; }
}

async function agent(name, command, args, env = {}) {
  const transport = new StdioClientTransport({ command, args, env: { PATH: process.env.PATH, HOME: work, ...env }, stderr: 'pipe' });
  const client = new Client({ name, version: '1.0.0' });
  clients.push(client);
  transport.stderr?.on('data', data => { log += name + ': ' + data; });
  await client.connect(transport);
  return client;
}
const call = (client, name, args = {}) => client.callTool({ name, arguments: args });
const code = result => { assert.equal(result.isError, true, JSON.stringify(result).slice(0, 300)); return result.structuredContent.error.code; };
const exists = path => lstat(path).then(() => true, () => false);

/** Sends lines to the app's socket and returns all it answers until it closes the connection. */
async function raw(...lines) {
  const socket = connect(JSON.parse(await readFile(connection, 'utf8')).socket);
  let answer = '';
  socket.on('data', data => { answer += data; });
  socket.on('error', () => {});
  for (const line of lines) socket.write(line + '\n');
  await Promise.race([new Promise(done => socket.on('close', done)), sleep(10_000).then(() => { throw new Error('The app kept the connection'); })]).finally(() => socket.destroy());
  return answer.trim().split('\n').filter(Boolean).map(line => JSON.parse(line));
}

try {
  const claude = await agent('Check agent', helper, ['--connection', connection]);
  await check('with the app closed: instructions, all tools as in the catalog, skills, and a call that says what to do', async () => {
    assert.equal(claude.getInstructions(), catalog.instructions);
    assert.deepEqual(claude.getServerVersion(), { name: 'imageflow', version });
    assert.deepEqual((await claude.listTools()).tools, catalog.tools);
    assert.ok((await claude.listResources()).resources.some(one => one.uri.endsWith('imageflow-templates/SKILL.md')));
    assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
  });

  let app = await new App().start(book);
  await app.opened();
  await check('off until turned on in Settings', async () => {
    const { on, texts } = await app.agents();
    assert.equal(on, false);
    assert.ok(texts.includes('Off'), texts.join('|'));
    assert.equal(await exists(connection), false);
    assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
  });

  let first;
  await check('on: a private file and socket, and the open book', async () => {
    assert.equal((await app.agents(true)).on, true);
    const { socket } = JSON.parse(await readFile(connection, 'utf8'));
    for (const [path, mode] of [[connection, 0o600], [socket, 0o600], [dirname(socket), 0o700]]) assert.equal((await lstat(path)).mode & 0o777, mode, path);
    const result = await call(claude, 'list_books');
    assert.notEqual(result.isError, true);
    assert.deepEqual(JSON.parse(result.content[0].text), result.structuredContent);
    const { projects: [project, ...others], scope } = result.structuredContent;
    assert.equal(others.length, 0);
    assert.ok(scope);
    assert.deepEqual(Object.keys(project).sort(), ['folder', 'history', 'project', 'revision', 'title', 'writable']);
    assert.equal(project.title, JSON.parse(await readFile(join(book, 'project.json'), 'utf8')).title);
    assert.equal(project.folder, book);
    assert.equal(project.writable, true);
    assert.match(project.revision, /^[0-9a-f]{64}$/);
    assert.deepEqual(project.history, {});
    first = project;
    await until('Settings names the agent', async () => (await app.agents()).texts.some(text => text.includes('Check agent')));
  });
  await check('an edit gives another revision, and its name to Undo', async () => {
    await app.request({ cmd: 'edit', book: 'Agents', append: 'edited' });
    const [project] = (await call(claude, 'list_books')).structuredContent.projects;
    assert.equal(project.project, first.project);
    assert.notEqual(project.revision, first.revision);
    assert.ok(project.title.endsWith(' edited'));
    assert.equal(project.history.undo, 'Add Line');
  });

  await check('other tools say that they are not there yet, and wrong arguments what is wrong', async () => {
    const result = await call(claude, 'check_book', { project: first.project });
    assert.equal(code(result), 'TOOL_NOT_AVAILABLE');
    assert.match(result.structuredContent.error.message, /^check_book is not available/);
    assert.equal(code(await call(claude, 'check_book', {})), 'INVALID_TOOL_ARGUMENTS');
    assert.equal(code(await call(claude, 'list_books', { title: '\ud800' })), 'INVALID_TOOL_ARGUMENTS');
    await assert.rejects(call(claude, 'no_such_tool'), /not found/);
  });
  await check('a call that is too large is refused, and the next one works', async () => {
    assert.equal(code(await call(claude, 'check_book', { project: 'x'.repeat(2 << 20) })), 'PAYLOAD_TOO_LARGE');
    assert.notEqual((await call(claude, 'list_books')).isError, true);
  });
  await check('the socket: a wrong token, no token, and a line without an end', async () => {
    const { token } = JSON.parse(await readFile(connection, 'utf8'));
    const list = JSON.stringify({ type: 'call', id: '1', name: 'list_books', args: {} });
    for (const lines of [[JSON.stringify({ type: 'hello', token: '0'.repeat(64), name: 'Other' }), list], [list]]) {
      const answers = await raw(...lines);
      assert.deepEqual(answers.map(one => one.error?.code), ['CONNECTION_UNAUTHORIZED']);
    }
    assert.deepEqual((await raw('x'.repeat(8000))).map(one => one.error?.code), ['PAYLOAD_TOO_LARGE']);
    const large = await raw(JSON.stringify({ type: 'hello', token, name: 'Other' }), 'x'.repeat(2 << 20));
    assert.deepEqual(large.map(one => one.type + (one.error?.code ?? '')), ['ready', 'errorPAYLOAD_TOO_LARGE']);
  });

  await check('agents that were connected to the Electron app start the executable, and get the helper', async () => {
    const bridge = '/Applications/ImageFlow.app/Contents/Resources/app.asar.unpacked/mcp-bridge.cjs';
    const codex = await agent('Old registration', executable, [bridge, '--connection', connection], { ELECTRON_RUN_AS_NODE: '1' });
    assert.deepEqual(codex.getServerVersion(), { name: 'imageflow', version });
    assert.equal((await call(codex, 'list_books')).structuredContent.projects.length, 1);
    await codex.close();
  });
  await check('the executable becomes nothing else', async () => {
    const script = join(work, 'evil.cjs'), mark = join(work, 'ran');
    await writeFile(script, `require('fs').writeFileSync(${JSON.stringify(mark)}, '')`);
    for (const args of [[script], ['-e', 'process.exit(0)'], [script, '--connection', connection]]) {
      // The app without its options: it says how it is used.
      const { status, stderr } = spawnSync(executable, args, { env: { PATH: process.env.PATH, HOME: work, ELECTRON_RUN_AS_NODE: '1' }, encoding: 'utf8', timeout: 20_000 });
      assert.equal(status, 2, stderr);
      assert.match(stderr, /^Usage: ImageFlow/m);
    }
    assert.equal(await exists(mark), false);
  });

  await check('closed: file and socket are gone; started again it is still on, with another token and handle', async () => {
    const before = JSON.parse(await readFile(connection, 'utf8'));
    await app.quit();
    assert.equal(await exists(connection), false);
    assert.equal(await exists(dirname(before.socket)), false);
    assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
    app = await new App().start(book);
    await app.opened();
    const after = JSON.parse(await readFile(connection, 'utf8'));
    assert.notEqual(after.token, before.token);
    const [project] = (await call(claude, 'list_books')).structuredContent.projects;
    assert.notEqual(project.project, first.project);
  });
  await check('what an app that was killed left is no obstacle, and is removed', async () => {
    const before = JSON.parse(await readFile(connection, 'utf8'));
    app.child.kill('SIGKILL');
    await app.ended;
    assert.equal(await exists(connection), true);
    assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
    app = await new App().start(book);
    await app.opened();
    assert.equal(await exists(dirname(before.socket)), false);
    assert.equal((await call(claude, 'list_books')).structuredContent.projects.length, 1);
  });
  await check('turned off while that cannot be saved: agents are cut off all the same, and the user is told', async () => {
    const settings = join(userData, 'native-settings.json'), kept = await readFile(settings);
    await rm(settings);
    // No file can be written in the place of a folder.
    await mkdir(join(settings, 'in the way'), { recursive: true });
    try {
      const { on, switch: shown } = await app.agents(false);
      const { sheets } = await until('the message', async () => { const now = await app.agents(); return now.sheets.length === 1 && now; });
      await app.request({ cmd: 'press', title: 'OK' });
      assert.deepEqual({ on, shown }, { on: false, shown: false });
      assert.ok(sheets[0].some(text => text.startsWith('Agent access is off, but')), sheets[0].join('|'));
      assert.equal(await exists(connection), false);
      assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
    } finally {
      await rm(settings, { recursive: true });
      await writeFile(settings, kept);
    }
    assert.equal((await app.agents(true)).on, true);
    assert.notEqual((await call(claude, 'list_books')).isError, true);
  });
  await check('turned off: agents are cut off, and nothing is left', async () => {
    const { socket } = JSON.parse(await readFile(connection, 'utf8'));
    assert.equal((await app.agents(false)).on, false);
    assert.equal(await exists(connection), false);
    assert.equal(await exists(dirname(socket)), false);
    assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
    assert.deepEqual(JSON.parse(await readFile(join(userData, 'native-settings.json'), 'utf8')), { agentAccess: false });
    await app.quit();
  });
  await check('the token is in no message and no argument', async () => { assert.doesNotMatch(log, /[0-9a-f]{64}/); });
} finally {
  for (const client of clients) await client.close().catch(() => {});
  for (const app of running) { app.child.kill('SIGKILL'); await app.ended; }
  if (failed) { await writeFile(join(tmpdir(), 'imageflow-agents.log'), log); console.log('The app’s messages: ' + join(tmpdir(), 'imageflow-agents.log')); }
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit(failed ? 1 : 0);
