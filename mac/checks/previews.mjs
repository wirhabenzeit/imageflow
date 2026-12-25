// Opens the app on a disposable starter book and checks the previews the app pictures in hidden pages: every sheet
// gets one, in sRGB; the layout picker's tiles render; template code in a preview's page is sent no cookie and reaches
// no server on this machine; the live editor keeps its coordinates when a panel resizes it; an edit shows
// in the previews and no older picture replaces it; and previews that never finish are given up on when the window closes.
// Usage: npm run build && bash mac/build.sh && node mac/checks/previews.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFile, mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import sharp from 'sharp';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-previews-'));
const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain',
    '--disable-background-networking'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') }, stdio: ['pipe', 'ignore', 'pipe'],
    detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending, book;
const passes = [], problems = [];
output.on('line', line => {
  if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
  console.error(line);
  book ??= /^ImageFlow document service book: (.+)$/.exec(line)?.[1];
  const pass = /^Preview pass finished: (\d+) sheets, (?:(\d+) failures|all cached)/.exec(line);
  if (pass) passes.push({ sheets: Number(pass[1]), failures: Number(pass[2] ?? 0) });
  if (/^Previews failed|failed to render|^Preview .*failed/i.test(line)) problems.push(line);
});
function request(command) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + command.cmd)), 30000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const sidebar = (op, args) => request({ cmd: 'sidebar', op, ...args });
const layouts = (op, args) => request({ cmd: 'layouts', op, ...args });
const previewPages = async () => (await request({ cmd: 'hiddenPages' })).pages.filter(page => page.page.startsWith('preview-'));
const refused = async () => (await previewPages()).flatMap(page => page.refused ?? []).map(entry => entry.url);

async function until(what, read, ready, timeout = 90000) {
  const deadline = Date.now() + timeout;
  let value;
  do {
    value = await read();
    if (ready(value)) return value;
    await sleep(200);
  } while (Date.now() < deadline);
  throw new Error(what + ' did not happen ' + JSON.stringify(value));
}

/// The preview the window shows of each sheet, by its place in the book: the colour most of it has and its width.
/// The app writes each into its work folder, under the sheet's ID.
const read = new Map();
let ids = [];
async function previews() {
  const found = new Map();
  for (const [index, id] of ids.entries()) {
    const path = join(dir, 'spread-' + createHash('sha256').update(id).digest('hex') + '.png');
    const written = await stat(path).then(info => path + ' ' + info.mtimeMs, () => undefined);
    if (!written) continue;
    if (!read.has(written)) {
      try {
        const { data, info } = await sharp(await readFile(path)).removeAlpha().raw().toBuffer({ resolveWithObject: true });
        const colours = new Map();
        for (let i = 0; i < data.length; i += 3 * 7) {
          const colour = data.readUIntBE(i, 3);
          colours.set(colour, (colours.get(colour) ?? 0) + 1);
        }
        const [colour] = [...colours].sort((a, b) => b[1] - a[1])[0];
        read.set(written, { colour: '#' + colour.toString(16).padStart(6, '0'), width: info.width });
      } catch { continue; } // Replaced while it was read.
    }
    found.set(index + 1, read.get(written));
  }
  return found;
}

// The server a preview's page must not reach: whatever arrives here got out.
const reached = [];
const server = createServer((request, response) => { reached.push(request.url); response.end('reached'); });
await new Promise(done => server.listen(0, '127.0.0.1', done));
const local = 'http://127.0.0.1:' + server.address().port;

/// Template code that runs where a sheet is pictured, and nowhere else: the editor's frames are not at this host.
const inPreview = body => `
{
  const page = globalThis as any;
  if (page.location?.host === 'render' && new URLSearchParams(page.location.search).get('view') === 'sheet') {
    ${body}
  }
}
`;

try {
  ids = (await until('Opening the book', () => sidebar('state'), state => state.ready && state.rendered)).ids;
  const sheets = ids.length;
  await until('The first preview pass', async () => passes.length, count => count > 0);
  assert.deepEqual(passes[0], { sheets, failures: 0 });

  const paper = /--paper: (#[0-9a-f]{6});/.exec(await readFile(join(book, 'template/styles.css'), 'utf8'))[1];
  const first = await previews();
  assert.equal(first.size, sheets, 'a sheet has no preview');
  for (const preview of first.values()) assert.equal(preview.width, 2400);
  // The sheets that are mostly paper show it in exactly the template's colour: the pictures are sRGB.
  const onPaper = [...first].filter(([, preview]) => preview.colour === paper).map(([sheet]) => sheet);
  assert.ok(onPaper.length >= 3, 'few sheets have the paper colour ' + paper + ' ' + JSON.stringify([...first]));
  console.error(`Previews: ${sheets} sheets, ${onPaper.length} of them on ${paper}`);

  // The layout picker, on an interior spread.
  await sidebar('select', { index: 2 });
  await until('The layout tiles', () => layouts('state'),
    state => state.choiceCount > 1 && state.renderedTileCount === state.choiceCount);
  const pages = await previewPages();
  for (const view of ['view=sheet', 'view=layouts']) assert.ok(pages.some(page => page.url.includes(view)), 'no ' + view);
  for (const page of pages) {
    assert.ok(page.url.startsWith('https://render/render/'), page.url);
    assert.equal(page.cookieHeaders, undefined, 'a preview page sent a cookie ' + page.url);
    assert.deepEqual(page.cookies ?? [], [], 'a preview page holds a cookie ' + page.url);
  }
  const record = await request({ cmd: 'hiddenPages' });
  assert.ok(record.editorCookies.length, 'the editor has no cookie to keep from previews');

  // The live editor's view keeps the page's coordinates when a panel's divider changes its size: a click lands where it
  // points, and the sheet can be pictured when it is left.
  await until('The editor', () => sidebar('state'), state => state.ready);
  for (const width of [330, 200, 260]) {
    await sidebar('divider', { width });
    await sleep(400);
    const { aligned, layoutWidth } = await request({ cmd: 'surface' });
    assert.deepEqual({ aligned, layoutWidth: Math.round(layoutWidth) }, { aligned: true, layoutWidth: 1200 }, 'the sidebar is ' + width + ' wide');
  }

  // Template code in a preview, after the editor's server, the render server and one of its own.
  const origins = JSON.parse((await request({ cmd: 'eval',
    script: 'JSON.stringify([location.origin, new URL(document.querySelector("iframe").src).origin])' })).result);
  const targets = { editor: origins[0], render: origins[1], local };
  assert.ok(Object.values(targets).every(target => target.startsWith('http://127.0.0.1:')), JSON.stringify(targets));
  await appendFile(join(book, 'template/index.tsx'), inPreview(`
    for (const [name, target] of Object.entries(${JSON.stringify(targets)})) {
      new page.Image().src = target + '/image';
      page.fetch(target + '/' + name, { mode: 'no-cors', credentials: 'include' })
        .then(() => 'reached', () => 'refused').then((outcome: string) => page.fetch('/outcome/' + name + '/' + outcome));
    }`));
  const outcomes = await until('The template\'s attempts', async () => [...new Set((await refused())
    .map(url => /\/outcome\/(\w+)\/(\w+)$/.exec(url)?.slice(1).join(' ')).filter(Boolean))].sort(),
    found => found.length >= 3);
  assert.deepEqual(outcomes, ['editor refused', 'local refused', 'render refused']);
  assert.deepEqual(reached, [], 'a preview page reached a server on this machine');
  for (const page of await previewPages()) assert.equal(page.cookieHeaders, undefined);

  // An edit shows in the previews; a second one while they render wins, and stays.
  const styles = join(book, 'template/styles.css');
  const original = await readFile(styles, 'utf8');
  const recolour = colour => writeFile(styles, original.replace('--paper: ' + paper + ';', '--paper: ' + colour + ';'));
  const shows = colour => found => onPaper.every(sheet => found.get(sheet)?.colour === colour);
  await recolour('#d0e8ff');
  await until('Previews of the edit', previews, shows('#d0e8ff'));
  await recolour('#ffd8d8');
  await until('A preview of the next edit', previews, found => [...found.values()].some(p => p.colour === '#ffd8d8'));
  await recolour('#d8ffd8');
  await until('Previews of the last edit', previews, shows('#d8ffd8'));
  for (let i = 0; i < 20; i++) {
    await sleep(250);
    assert.ok(shows('#d8ffd8')(await previews()), 'an older preview replaced a newer one');
  }
  assert.deepEqual(passes.filter(pass => pass.failures), [], 'a preview failed');
  assert.deepEqual(problems, []);

  // Previews that never finish: the window closes all the same.
  await appendFile(join(book, 'template/index.tsx'), inPreview('for (;;) {}'));
  const before = passes.length;
  await until('A preview of the looping template', previewPages,
    found => found.some(page => page.open && page.url.includes('view=sheet')), 30000);
  // Longer than a whole pass takes: the previews are stuck, not slow.
  await sleep(10000);
  assert.equal(passes.length, before, 'the looping template\'s previews finished');
  const closing = Date.now();
  await request({ cmd: 'close' });
  assert.equal(await Promise.race([exited, sleep(30000, 'still running', { ref: false })]), 0);
  const took = Date.now() - closing;
  assert.ok(took < 20000, `closing took ${took} ms`);
  console.error(`Closed with previews in flight in ${took} ms`);
  console.error('Previews passed');
} finally {
  if (child.exitCode === null && child.signalCode === null) { try { process.kill(-child.pid, 'SIGKILL'); } catch {} }
  server.close();
  await rm(dir, { recursive: true, force: true, maxRetries: 5 }).catch(() => {});
}
