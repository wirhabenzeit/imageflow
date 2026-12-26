// Agent access of the app: the switch in Settings, and the real MCP client over stdio with the helper of the built app: `initialize` and
// `tools/list` while the app is closed, `list_books`, changes of the book by an agent (in the window, beside the user's typing, taken back, sent twice) and its history of saves,
// what it sees of the book and its template, before and after an edit, what it has drawn (`check_book`), the template's packages and declarations, a text it imports and one it renames, arguments nobody can read, calls that are too large, a wrong token, the app closed and started again, a crash, and the invocation of agents
// that were connected to the Electron app.
// Everything is in a temporary folder; no configuration of an agent is read or written.
// Usage: npm run build && bash mac/build.sh && node mac/checks/agents.mjs
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { cp, lstat, mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { connect } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import sharp from 'sharp';
import { windowOf } from './swift-document-edits.mjs';

const contents = resolve('.build/mac/ImageFlow.app/Contents'), helper = join(contents, 'Helpers/imageflow-mcp'), executable = join(contents, 'MacOS/ImageFlow');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-agents-')));
const userData = join(work, 'user data'), copies = join(work, 'copies'), connection = join(userData, 'mcp-connection.json');
const catalog = JSON.parse(await readFile('mac/Sources/Agents/Resources/mcp-catalog.json', 'utf8'));
const { version } = JSON.parse(await readFile('package.json', 'utf8'));
const book = join(copies, 'books/Agents.imageflow');
await mkdir(userData, { recursive: true });
await cp('sample/starter', book, { recursive: true });
await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });
// The starter's own editor of an element is a map, which needs the internet. This one saves a turn with each click.
const template = join(book, 'template/index.tsx'), code0 = await readFile(template, 'utf8');
const code1 = code0.replace('    panorama: spread({', `    dial: spread({
      label: 'Dial',
      elements: { dial: {
        label: 'Dial', parameters: { turns: p.number({ label: 'Turns', default: 0 }) },
        editor: { label: 'Edit dial', parameters: ['turns'], presentation: 'inline',
          component: ({ values, set }) => <button style={{ width: '100%', height: '100%' }} onClick={() => set({ turns: values.turns + 1 })}>{values.turns}</button> },
      } },
      render: (ctx) => <Paper context={ctx}><ctx.Element id="dial" rect={ctx.geometry.spread('bleed')}><span>{ctx.elements.dial.params.turns}</span></ctx.Element></Paper>,
    }),
$&`);
assert.notEqual(code1, code0);
await writeFile(template, code1);
const manifest = JSON.parse(await readFile(join(book, 'project.json'), 'utf8'));
manifest.spreads.splice(-1, 0, { id: 'dial', definition: 'dial', params: {}, boxes: {}, elements: { dial: { params: {} } } });
await writeFile(join(book, 'project.json'), JSON.stringify(manifest, null, 2) + '\n');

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
    this.child = spawn(executable, ['--work', place, '--user-data', userData,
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
  /** The first start after a build takes long. The template is not the starter's own any more, so the app asks about it each time, and does not quit before it has an answer. */
  async opened() {
    const asks = one => one.book === 'Agents' && one.sheets.some(({ buttons }) => buttons.includes('Not Now'));
    await until('the book is open', async () => (await this.request({ cmd: 'state' })).documents.some(asks), 90);
    await this.request({ cmd: 'press', title: 'Not Now' });
  }
  async quit() {
    // Nothing quits while a sheet is up: the app asks about a template that has changed since, too.
    if (await this.request({ cmd: 'press', title: 'Not Now' }).then(() => true, () => false)) await sleep(1000);
    await this.request({ cmd: 'quit' });
    await Promise.race([this.ended, sleep(30_000).then(() => { throw new Error('The app did not quit'); })]);
  }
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

const tokens = new Set();
/** What the connection file says now. */
async function connected() {
  const now = JSON.parse(await readFile(connection, 'utf8'));
  tokens.add(now.token);
  return now;
}

/** Sends lines to the app's socket and returns all it answers until it closes the connection. */
async function raw(...lines) {
  const socket = connect((await connected()).socket);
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
    const { socket } = await connected();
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

  // What the user sees, and what the agent does.
  const window = windowOf(command => app.request({ cmd: 'window', book: 'Agents', command }), until);
  const shown = () => app.request({ cmd: 'editing', book: 'Agents' }), menu = action => app.request({ cmd: 'action', book: 'Agents', action });
  const saved = async name => JSON.parse(await readFile(join(book, name + '.json'), 'utf8')), spread = (project, id) => project.spreads.find(one => one.id === id);
  const now = async () => (await call(claude, 'list_books')).structuredContent.projects[0];
  const heading = (spread, value) => ({ op: 'set_parameter', scope: 'spread', spread, key: 'heading', value });
  let keys = 0, change;
  const apply = async (operations, more = {}) => {
    const { project, revision } = await now();
    const args = { project, expectedRevision: revision, idempotencyKey: 'check-' + ++keys, label: 'Agent change ' + keys, operations, ...more };
    return { args, result: await call(claude, 'apply_book_changes', args) };
  };
  const setting = async key => (await window.inspector('state')).bookFields.find(field => field.key === key)?.value;
  /** Until the page has drawn the book as it is now, and all else shows it. */
  const isShown = () => until('the window shows the book as it is', async () => { const all = await shown(); return all.isCurrent && all.pageTook?.[0] === all.number && all; }, 20);

  await check('a dry run says what would change, and changes nothing', async () => {
    await app.request({ cmd: 'save', book: 'Agents' });
    const before = await shown(), files = await saved('project');
    const { result: { structuredContent: plan } } = await apply([heading('coast', 'Only planned')], { dryRun: true });
    assert.deepEqual([plan.state, plan.committed, plan.dryRun, plan.affectedSpreads], ['ready', false, true, ['coast']]);
    const after = await shown();
    assert.deepEqual([after.number, after.undo], [before.number, before.undo]);
    assert.deepEqual(await saved('project'), files);
  });
  await check('a change shows in page, settings and sidebar, is on disk when it is answered, and ⌘Z takes all of it back', async () => {
    const { ids } = await window.settled(), old = spread(await saved('project'), 'coast').params.heading;
    await window.select(ids.indexOf('coast'));
    await window.sidebar('settings', { collapsed: false });
    assert.equal(await setting('headingFont'), 'serif');
    await window.timed(async () => { change = await apply([heading('coast', 'Written by an agent'), { op: 'set_parameter', scope: 'document', key: 'headingFont', value: 'sans' }, { op: 'duplicate_spread', spread: 'coast' }]); }, 'the agent’s change');
    const answer = change.result.structuredContent;
    assert.deepEqual([answer.state, answer.committed, answer.history.undo], ['ready', true, 'Agent change ' + keys], JSON.stringify(answer));
    assert.equal(spread(await saved('project'), 'coast').params.heading, 'Written by an agent');
    assert.equal((await now()).revision, answer.revision);
    await isShown();
    assert.equal(await setting('headingFont'), 'sans');
    await until('the sidebar has the new spread', async () => (await shown()).ids.length === ids.length + 1);
    // Settings is still open from switching agents on, and would have the ⌘Z if it were in front.
    await app.request({ cmd: 'front', book: 'Agents' });
    assert.equal((await menu('undoBook:')).enabled, true);
    await until('the sidebar is as before', async () => (await shown()).ids.length === ids.length);
    await isShown();
    assert.equal(await setting('headingFont'), 'serif');
    await app.request({ cmd: 'save', book: 'Agents' });
    assert.equal(spread(await saved('project'), 'coast').params.heading, old);
    assert.equal((await shown()).redo, 'Agent change ' + keys);
  });
  await check('the same request again changes nothing, and one for an older book is refused', async () => {
    const before = await shown();
    const again = (await call(claude, 'apply_book_changes', change.args)).structuredContent;
    assert.deepEqual([again.replayed, again.checkpointId], [true, change.result.structuredContent.checkpointId]);
    const stale = await call(claude, 'apply_book_changes', { ...change.args, idempotencyKey: 'stale', expectedRevision: change.result.structuredContent.revision });
    assert.equal(code(stale), 'REVISION_CONFLICT');
    assert.deepEqual(stale.structuredContent.error.changed, ['project.json']);
    assert.equal(stale.structuredContent.error.currentRevision, (await now()).revision);
    const wrong = await apply([heading('coast', 'Not made'), { op: 'remove_spread', spread: 'nowhere' }]);
    assert.equal(code(wrong.result), 'SPREAD_NOT_FOUND');
    assert.equal(wrong.result.structuredContent.error.operationIndex, 1);
    assert.equal((await shown()).number, before.number);
  });
  await check('where the user is typing an agent is refused; another spread it may change, and the typing goes on', async () => {
    const { ids } = await window.settled();
    await window.select(ids.indexOf('title'));
    await window.click(0.73, 0.83);
    await until('typing', async () => await window.bar() === 'text' && (await shown()).typing, 10);
    const typed = async () => (await window.evaluate('JSON.stringify(window.__imageflowEditBar.getState())')).draft?.text;
    await window.tell({ cmd: 'surface', text: 'typed ' });
    await until('typed', async () => (await typed())?.includes('typed '), 5);
    const before = await shown();
    for (const operations of [[heading('title', 'Over the typing')], [{ op: 'set_title', title: 'The whole book' }]]) {
      const { result } = await apply(operations);
      assert.equal(code(result), 'EDIT_IN_PROGRESS');
      const { activeEditor } = result.structuredContent.error;
      assert.equal(activeEditor.spread, 'title');
      assert.match(activeEditor.field, /heading/);
    }
    assert.equal((await shown()).number, before.number);
    const beside = await apply([heading('weather', 'Beside the typing')]);
    assert.equal(beside.result.structuredContent.committed, true, JSON.stringify(beside.result.structuredContent));
    await until('the page has it', async () => (await shown()).pageTook?.[0] >= before.number + 1);
    assert.ok((await typed()).includes('typed '));
    await window.act('done');
    await until('the typing is saved', async () => spread(await saved('project'), 'title').params.heading.includes('typed '));
    assert.equal(spread(await saved('project'), 'weather').params.heading, 'Beside the typing');
    assert.equal((await shown()).refused.count, before.refused.count);
    await until('the app knows that nobody types', async () => !(await shown()).typing, 10);
    const { result } = await apply([heading('title', 'After the typing')]);
    assert.equal(result.structuredContent.committed, true);
  });
  await check('what the user changes in an open editor is saved, whatever an agent does beside it', async () => {
    const { ids } = await window.settled(), before = await shown();
    await window.select(ids.indexOf('dial'));
    const editing = () => window.evaluate('JSON.stringify(window.__imageflowEditing ?? "")');
    await window.evaluate(`(void window.__imageflowOpenEditor({ element: 'dial' }), 'true')`);
    await until('the editor is open', async () => await editing() === 'element editor', 30);
    const turns = async () => spread(await saved('project'), 'dial').elements.dial.params?.turns ?? 0;
    const click = async () => { const last = await turns(); await window.click(0.5, 0.5); return last; };
    await until('it takes clicks', async () => { await click(); await sleep(500); return await turns() > 0; }, 30);
    await sleep(1000);
    // The page sends its edits late, and the second time does not even say that it has one: then the agent is faster.
    const hold = says => window.evaluate(`(() => {
      const channel = window.__imageflowChannel, request = window.__heldRequest ??= channel.request, event = window.__heldEvent ??= channel.event;
      channel.request = (type, ...rest) => type === 'requestEdit' ? new Promise(done => setTimeout(done, 3000)).then(() => request.call(channel, type, ...rest)) : request.call(channel, type, ...rest);
      channel.event = (type, ...rest) => type === 'pending' && !${says} ? undefined : event.call(channel, type, ...rest);
      return 'true';
    })()`);
    try {
      for (const says of [true, false]) {
        await hold(says);
        const last = await click();
        await sleep(400);
        const { result } = await apply([heading('coast', 'Beside the editor ' + says)]);
        // An edit under way comes first, and makes a newer book than the agent knows.
        if (says) assert.equal(code(result), 'REVISION_CONFLICT');
        else {
          assert.equal(result.structuredContent.committed, true, JSON.stringify(result.structuredContent));
          assert.equal(await turns(), last, 'the agent was first');
        }
        await until('the change of the editor is saved', async () => await turns() === last + 1, 15);
        assert.equal(await editing(), 'element editor');
      }
    } finally { await window.evaluate(`(() => { const channel = window.__imageflowChannel; channel.request = window.__heldRequest; channel.event = window.__heldEvent; return 'true'; })()`); }
    assert.equal(spread(await saved('project'), 'coast').params.heading, 'Beside the editor false');
    assert.equal((await shown()).refused.count, before.refused.count);
    // It goes on, too.
    const last = await click();
    await until('the next click is saved', async () => await turns() === last + 1, 15);
    await window.select(ids.indexOf('coast'));
  });
  await check('a value in a field of the window that is not entered yet keeps an agent out, too', async () => {
    const { id, value } = await window.typeInInspector();
    const { result } = await apply([heading('weather', 'Not now')]);
    assert.equal(code(result), 'EDIT_IN_PROGRESS');
    assert.match(result.structuredContent.error.message, /Nothing can be saved while it is open\.$/);
    await app.request({ cmd: 'endTyping', book: 'Agents' });
    await until('it is entered', async () => JSON.stringify(spread(await saved('project'), id)).includes(JSON.stringify(value).slice(1, -1)));
  });
  await check('a call that is given up while it waits for the window changes nothing, and can be made again', async () => {
    const { project, revision } = await now(), before = await shown(), stop = new AbortController();
    const args = { project, expectedRevision: revision, idempotencyKey: 'given-up', label: 'Given up', operations: [heading('coast', 'Given up')] };
    // The page says that it has an edit under way.
    const pending = active => window.evaluate(`(window.__imageflowChannel.event('pending', { active: ${active} }), 'true')`);
    await pending(true);
    await sleep(200);
    const waiting = assert.rejects(claude.callTool({ name: 'apply_book_changes', arguments: args }, { signal: stop.signal }));
    await sleep(500);
    stop.abort();
    await waiting;
    // The app hears of it through the helper, on another way than of the window: what is made before that counts.
    await sleep(1000);
    await pending(false);
    await sleep(700);
    assert.equal((await shown()).number, before.number);
    const { structuredContent: answer } = await call(claude, 'apply_book_changes', args);
    assert.deepEqual([answer.committed, answer.replayed], [true, undefined], JSON.stringify(answer));
  });
  await check('the history has every save, by whom', async () => {
    const list = async args => (await call(claude, 'list_book_checkpoints', { project: first.project, ...args })).structuredContent;
    const all = await list({ limit: 50 }), labels = all.checkpoints.map(one => one.label);
    assert.equal(all.nextCursor, null);
    assert.deepEqual(all.changedOutsideSinceLatest, []);
    assert.deepEqual(all.checkpoints.flatMap(one => one.changedOutsideBefore ?? []), []);
    const agents = all.checkpoints.filter(one => one.origin === 'mcp');
    assert.equal(agents.length, 5, labels.join('|'));
    assert.ok(labels.includes('Undo ' + change.args.label), labels.join('|'));
    const { checkpoints: [one] } = await list({ idempotencyKey: change.args.idempotencyKey });
    assert.equal(one.checkpointId, change.result.structuredContent.checkpointId);
    assert.equal(one.mcp.client, 'Check agent');
    assert.equal(one.mcp.changes.length, 3);
  });

  await check('an agent sees the book as it is: its revision, spreads, sources, declarations, and what ImageFlow ships', async () => {
    const { project, revision } = await now(), ask = async (tool, args) => {
      const result = await call(claude, tool, { project, ...args });
      assert.notEqual(result.isError, true, JSON.stringify(result.content).slice(0, 600));
      return result;
    };
    const inspect = async (view, more = {}) => (await ask('inspect_book', { view, ...more })).structuredContent;
    const file = await saved('project'), ids = file.spreads.map(({ id }) => id), photos = Object.keys(await saved('photos'));
    const summary = await inspect('summary');
    assert.deepEqual([summary.revision, summary.title, summary.total], [revision, file.title, ids.length], JSON.stringify(summary).slice(0, 600));
    // The book was drawn for it: two boxes of the starter are empty, and the text of the dial is close to the edge.
    assert.deepEqual([summary.checks.bundle, summary.checks.declarations, summary.checks.layout], ['passed', 'passed', 'completed']);
    assert.deepEqual(summary.diagnostics.map(({ code }) => code).sort(), ['page-sequence', 'photo-box-empty', 'text-outside-safe-area'], JSON.stringify(summary.diagnostics));
    assert.ok(summary.pages > ids.length && summary.cover.layout);
    assert.match(summary.templateIdentity.current.hash, /^[0-9a-f]{64}$/);
    const spreads = await inspect('spreads', { limit: 100 });
    assert.deepEqual(spreads.items.map(({ id }) => id), ids);
    assert.equal(spreads.items.find(({ id }) => id === 'coast').params.heading, spread(file, 'coast').params.heading);
    assert.ok((await inspect('cover')).cover.artwork);
    // The declarations are of this book's template, which the starter's is not.
    assert.ok((await inspect('parameters', { spread: 'dial' })).items[0].declarations.elements.dial.parameters.turns);
    const sources = await inspect('sources', { limit: 100 });
    assert.equal(sources.counts.photo, photos.length);
    assert.ok(sources.items.filter(({ kind }) => kind === 'photo').every(({ width, height }) => width > 0 && height > 0), JSON.stringify(sources.items[0]));

    const sheet = await ask('inspect_book', { view: 'sources', photos, sheet: { columns: 4, maxEdge: 900 } }), { image } = sheet.structuredContent;
    assert.deepEqual(image.cells.map(({ photo, missing }) => [photo, missing]), photos.map(id => [id, undefined]));
    const drawn = sheet.content.find(({ type }) => type === 'image');
    assert.equal(drawn.mimeType, 'image/jpeg');
    assert.equal(Buffer.from(drawn.data, 'base64').readUInt16BE(0), 0xffd8);

    const context = (await ask('get_authoring_context')).structuredContent;
    assert.equal(context.revision, revision);
    assert.equal(context.root, book);
    assert.ok(context.template.spreads.dial && context.templateFiles.includes('template/index.tsx') && context.capabilities.templateApi && context.topics.length > 20);
    const { sources: files } = (await ask('get_authoring_context', { includeSource: ['template/index.tsx'] })).structuredContent;
    assert.equal(files['template/index.tsx'].text, code1.slice(0, 32_000));
    const { docs, examples } = (await ask('get_authoring_context', { docs: ['geometry'], includeExamples: ['minimal'] })).structuredContent;
    assert.equal(docs.geometry, await readFile('docs/template-api/geometry.md', 'utf8'));
    assert.equal(examples[0].source, await readFile('docs/examples/minimal.tsx', 'utf8'));

    // After an edit, at once, and after a change of the template, which nobody has told the app of.
    const { result: edit } = await apply([heading('coast', 'Seen by an agent')]), after = await inspect('spreads', { spread: 'coast' });
    assert.deepEqual([after.revision, after.items[0].params.heading], [edit.structuredContent.revision, 'Seen by an agent']);
    try {
      await writeFile(template, code1.replace("label: 'Dial',", "label: 'Another dial',"));
      const changed = (await ask('get_authoring_context')).structuredContent;
      assert.equal(changed.template.spreads.dial.label, 'Another dial');
      assert.notEqual(changed.revision, after.revision);
      await writeFile(template, code1 + '\n}');
      const broken = await inspect('summary');
      assert.deepEqual([broken.checks.bundle, broken.diagnostics[0]?.code, broken.diagnostics[0]?.location.path], ['failed', 'template-compile-error', 'template/index.tsx'], JSON.stringify(broken.diagnostics));
      assert.equal(broken.total, ids.length);
    } finally { await writeFile(template, code1); }
    const mended = await inspect('summary');
    assert.deepEqual([mended.checks.declarations, mended.checks.layout, mended.diagnostics.filter(({ severity }) => severity === 'error')], ['passed', 'completed', []]);
    assert.equal(mended.templateIdentity.current.hash, summary.templateIdentity.current.hash);
  });
  await check('an agent imports a text and renames one, on the open book', async () => {
    const send = async (tool, args) => {
      const { project, revision } = await now();
      const { structuredContent: answer } = await call(claude, tool, { project, expectedRevision: revision, idempotencyKey: 'check-' + ++keys, ...args });
      assert.equal(answer.committed, true, JSON.stringify(answer));
      return answer;
    };
    const listed = async answer => {
      const { structuredContent: view } = await call(claude, 'inspect_book', { project: first.project, view: 'sources', limit: 100 });
      assert.equal(view.revision, answer.revision);
      return new Map(view.items.map(({ id, path }) => [id, path]));
    };
    await mkdir(join(book, 'inbox'), { recursive: true });
    await writeFile(join(book, 'inbox/From an agent.md'), 'Hello\n');
    const imported = await send('import_sources', { kind: 'markdown', paths: ['inbox/From an agent.md'] }), [{ id }] = imported.sources;
    assert.equal((await listed(imported)).get(id), `texts/${id}-From an agent.md`);
    assert.equal((await now()).history.undo, 'Import assets');
    const renamed = await send('rename_source', { source: id, name: 'Greeting' }), path = `texts/${id}-Greeting.md`;
    assert.equal(renamed.source.path, path);
    assert.equal((await listed(renamed)).get(id), path);
    assert.equal(await readFile(join(book, path), 'utf8'), 'Hello\n');
    assert.equal((await readdir(join(book, 'texts'))).filter(name => name.startsWith(id)).length, 1);
    assert.equal((await now()).history.undo, 'Import assets', 'a new name is no step of Undo');
    // The page has the whole book again, as after any change of its files, and follows the next edit.
    await until('the window has the new files', async () => (await shown()).isCurrent, 20);
    assert.equal((await apply([heading('coast', 'After the import')])).result.structuredContent.committed, true);
    // A page that is still loading has the edit from the book it loads, and takes no change. So the page itself is asked.
    await until('the page has the edit', async () => {
      const script = "window.imageflow ? window.imageflow.currentProject().then(one => one.value.project.spreads.find(one => one.id === 'coast').params.heading) : null";
      const { result } = await app.request({ cmd: 'window', book: 'Agents', command: { cmd: 'eval', script } }).catch(() => ({}));
      return result?.includes('After the import') && (await shown()).isCurrent;
    }, 40);
  });
  await check('check_book draws the book in pages of its own: pictures of a spread, a page, the cover and a contact sheet, its elements, types, a draft and fixtures', async () => {
    const ids = (await saved('project')).spreads.map(({ id }) => id), before = await readFile(join(book, 'project.json'), 'utf8');
    const ask = async args => {
      const result = await call(claude, 'check_book', { project: first.project, ...args }), answer = result.structuredContent;
      assert.equal(answer.state, 'ready', JSON.stringify(answer).slice(0, 500));
      const pictures = result.content.filter(({ type }) => type === 'image');
      assert.equal(pictures.length, answer.image || answer.fixtures?.images?.length ? 1 : 0);
      if (!pictures.length) return { answer };
      const { data, info } = await sharp(Buffer.from(pictures[0].data, 'base64')).removeAlpha().raw().toBuffer({ resolveWithObject: true });
      const at = (x, y) => [...data.subarray((Math.floor(y * info.height) * info.width + Math.floor(x * info.width)) * 3).subarray(0, 3)];
      return { answer, info, at, mimeType: pictures[0].mimeType, colours: new Set(Array.from({ length: 400 }, (_, i) => at((i % 20 + .5) / 20, (Math.floor(i / 20) + .5) / 20).join())).size };
    };
    const { answer: plain } = await ask({ include: ['occurrences'] });
    assert.deepEqual(plain.checks, { bundle: 'passed', declarations: 'passed', layout: 'completed', typescript: 'not-run', fixtures: 'not-run', print: 'not-run' });
    assert.ok(plain.diagnostics.some(({ code }) => code === 'photo-box-empty'), JSON.stringify(plain.diagnostics));
    // Its left page is a photo, its right one paper with text.
    const { answer: spread, info, at, colours, mimeType } = await ask({ preview: { target: { spread: 'contents' } } });
    assert.deepEqual([info.width, info.height, mimeType, spread.image.side, spread.image.page], [1000, 500, 'image/png', 'spread', { left: 2, right: 3 }]);
    assert.ok(colours > 100, 'the photo is in the picture');
    for (const channel of at(.98, .5)) assert.ok(channel > 200, 'the paper is in the picture: ' + at(.98, .5));
    const page = await ask({ expectedRevision: spread.revision, preview: { target: { page: 3 }, format: 'jpeg', maxEdge: 600 } });
    assert.deepEqual([page.mimeType, page.info.width, page.info.height, page.answer.image.spread], ['image/jpeg', 600, 600, 'contents']);
    assert.equal(code(await call(claude, 'check_book', { project: first.project, preview: { target: { page: 3 } } })), 'INVALID_TOOL_ARGUMENTS');
    assert.equal((await ask({ preview: { target: { cover: true } } })).answer.image.cover, true);
    const sheet = await ask({ preview: { target: { spreads: ids.slice(0, 3), columns: 3 } } });
    assert.deepEqual(sheet.answer.image.cells.map(({ spread }) => spread), ids.slice(0, 3));
    assert.equal(code(await call(claude, 'check_book', { project: first.project, preview: { target: { spread: 'nowhere-at-all' } } })), 'SPREAD_NOT_FOUND');

    const { answer: inspected } = await ask({ inspect: { spread: 'contents' } }), { structuredContent: elements } = await call(claude, 'inspect_book', { project: first.project, view: 'elements', spread: 'contents' });
    assert.deepEqual(elements.items, inspected.render.inspection.items);
    assert.deepEqual([elements.items[0].kind, elements.items[0].editPaths, elements.checks.layout], ['photo', ['boxes.hero.caption'], 'completed']);
    const { answer: typed } = await ask({ typescript: true });
    // The dial this check adds counts with a parameter whose type it does not look at.
    assert.deepEqual([typed.checks.typescript, typed.diagnostics[0]?.code, typed.diagnostics[0]?.location.path], ['failed', 'typescript-error', 'template/index.tsx']);
    const draft = await ask({ expectedRevision: plain.revision, draft: { operations: [{ op: 'duplicate_spread', spread: 'contents', ref: 'copy' }] }, preview: { target: { spread: '$copy' } } });
    assert.deepEqual([draft.answer.draft.applied, draft.answer.image.draft, draft.answer.image.spread], [true, true, draft.answer.draft.references.copy]);
    const { answer: { fixtures } } = await ask({ fixtures: { layouts: ['dial', 'photo'], cases: ['typical'], preview: {} } });
    assert.deepEqual([fixtures.committed, fixtures.coverage.failed, fixtures.coverage.rendered > 0], [false, 0, true], JSON.stringify(fixtures.coverage));
    assert.equal(await readFile(join(book, 'project.json'), 'utf8'), before);
    assert.equal((await now()).revision, plain.revision);
  });
  await check('rebuild_dependencies of a template without packages: the declarations for editors and the skill are in the book', async () => {
    const context = async () => (await call(claude, 'get_authoring_context', { project: first.project })).structuredContent;
    await writeFile(join(book, 'template/.imageflow-sdk/api.json'), JSON.stringify({ contract: 1, sdk: 'older', generated: true }));
    const old = await context();
    assert.equal(old.sdk.snapshot, 'stale');
    assert.match(old.sdk.notice, /rebuild_dependencies/);
    // One without packages for that moment, since npm would go to the internet for the starter's; mac/checks/swift-template.mjs rebuilds with packages.
    const vendor = join(book, 'template/vendor');
    await cp(vendor, join(work, 'vendor'), { recursive: true });
    try {
      await writeFile(template, await readFile('docs/examples/minimal.tsx', 'utf8'));
      const { structuredContent: rebuilt } = await call(claude, 'rebuild_dependencies', { project: first.project });
      assert.deepEqual([rebuilt.state, rebuilt.imports, rebuilt.packages, rebuilt.reused], ['ready', [], {}, true], JSON.stringify(rebuilt));
      assert.equal(await exists(vendor), false);
      assert.deepEqual((await context()).sdk, { snapshot: 'current' });
    } finally {
      await cp(join(work, 'vendor'), vendor, { recursive: true });
      await writeFile(template, code1);
    }
    assert.equal(await readFile(join(book, '.claude/skills/imageflow-templates/SKILL.md'), 'utf8'), await readFile('skills/imageflow-templates/SKILL.md', 'utf8'));
  });
  await check('the template library: an agent reads it, and saves the book’s template into it, but over nothing it was not told of, and with no site allowed', async () => {
    const list = async () => (await call(claude, 'list_library_templates')).structuredContent.templates, save = async (more = {}) => (await call(claude, 'save_template_to_library', { project: first.project, ...more })).structuredContent;
    const before = await list(), id = code1.match(/^  id: '([^']+)',/m)[1], shipped = before.find(one => one.id === id);
    assert.deepEqual(before.map(one => one.source), before.map(() => 'built-in'));
    assert.ok(before.every(one => /^[a-f0-9]{64}$/.test(one.hash) && one.layouts.length) && !JSON.stringify(before).includes(work));
    // The book's template has the ID of the one it was made from, and other files.
    const refused = await save();
    assert.deepEqual([refused.status, refused.reason, refused.current.hash], ['conflict', 'built-in', shipped.hash], JSON.stringify(refused));
    assert.equal(await exists(join(userData, 'Templates', id)), false);
    const { files, compared } = (await call(claude, 'read_library_template', { template: id, project: first.project })).structuredContent;
    assert.deepEqual([compared, files.find(one => one.path === 'index.tsx').status], ['template/ of the book', 'changed']);
    try {
      await writeFile(template, code1.replace(/^  id: '[^']+',/m, "  id: 'from-an-agent',").replace(/^  network: \[[^\]]*\],/m, "  network: ['https://tiles.example'],"));
      const saved = await save();
      assert.equal(saved.status, 'saved', JSON.stringify(saved));
      assert.match(saved.notice, /does not allow the sites/);
      assert.equal((await save()).status, 'unchanged');
      const mine = (await list()).find(one => one.id === 'from-an-agent');
      assert.deepEqual([mine.source, mine.hash, mine.network, mine.networkTrust], ['imported', saved.template.hash, ['https://tiles.example'], undefined]);
      const read = (await call(claude, 'read_library_template', { template: 'from-an-agent', path: 'index.tsx' })).structuredContent;
      assert.equal(read.text.slice(0, 200), (await readFile(template, 'utf8')).slice(0, 200));
      assert.equal(code(await call(claude, 'read_library_template', { template: 'from-an-agent', path: '../library.json' })), 'PATH_NOT_ALLOWED');
      assert.equal(await exists(join(userData, 'template-trust.json')), false);
    } finally { await writeFile(template, code1); }
  });
  await check('wrong arguments: what is wrong', async () => {
    assert.equal(code(await call(claude, 'check_book', {})), 'INVALID_TOOL_ARGUMENTS');
    assert.equal(code(await call(claude, 'list_books', { title: '\ud800' })), 'INVALID_TOOL_ARGUMENTS');
    await assert.rejects(call(claude, 'no_such_tool'), /not found/);
  });
  await check('a call that is too large is refused, and the next one works', async () => {
    assert.equal(code(await call(claude, 'check_book', { project: 'x'.repeat(2 << 20) })), 'PAYLOAD_TOO_LARGE');
    assert.notEqual((await call(claude, 'list_books')).isError, true);
  });
  await check('the socket: a wrong token, no token, and a line without an end', async () => {
    const { token } = await connected();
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
      // It says how it is used.
      const { status, stderr } = spawnSync(executable, args, { env: { PATH: process.env.PATH, HOME: work, ELECTRON_RUN_AS_NODE: '1' }, encoding: 'utf8', timeout: 20_000 });
      assert.equal(status, 2, stderr);
      assert.match(stderr, /^Usage: ImageFlow/m);
    }
    assert.equal(await exists(mark), false);
  });

  await check('closed: file and socket are gone; started again it is still on, with another token and handle', async () => {
    const before = await connected();
    await app.quit();
    assert.equal(await exists(connection), false);
    assert.equal(await exists(dirname(before.socket)), false);
    assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
    app = await new App().start(book);
    await app.opened();
    const after = await connected();
    assert.notEqual(after.token, before.token);
    const [project] = (await call(claude, 'list_books')).structuredContent.projects;
    assert.notEqual(project.project, first.project);
    assert.equal(code(await call(claude, 'apply_book_changes', change.args)), 'PROJECT_CLOSED');
    const again = (await call(claude, 'apply_book_changes', { ...change.args, project: project.project })).structuredContent;
    assert.deepEqual([again.replayed, again.checkpointId], [true, change.result.structuredContent.checkpointId], JSON.stringify(again));
  });
  await check('what an app that was killed left is no obstacle, and is removed', async () => {
    const before = await connected();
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
    const { socket } = await connected();
    assert.equal((await app.agents(false)).on, false);
    assert.equal(await exists(connection), false);
    assert.equal(await exists(dirname(socket)), false);
    assert.equal(code(await call(claude, 'list_books')), 'CONNECTION_UNAVAILABLE');
    assert.deepEqual(JSON.parse(await readFile(join(userData, 'native-settings.json'), 'utf8')), { agentAccess: false });
    await app.quit();
  });
  await check('the token is in no message and no argument', async () => {
    assert.ok(tokens.size >= 3);
    for (const token of tokens) assert.ok(/^[0-9a-f]{64}$/.test(token) && !log.includes(token));
  });
} catch (error) {
  failed += 1;
  console.log('FAIL ' + (error.stack ?? error));
} finally {
  for (const client of clients) await client.close().catch(() => {});
  for (const app of running) { app.child.kill('SIGKILL'); await app.ended; }
  if (failed) { await writeFile(join(tmpdir(), 'imageflow-agents.log'), log); console.log('The app’s messages: ' + join(tmpdir(), 'imageflow-agents.log')); }
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit(failed ? 1 : 0);
