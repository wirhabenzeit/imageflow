// Runs the checks of the built app, up to four at a time, all of them although one fails, and says at the end what failed and how long each took.
//   node mac/checks/run.mjs            every check
//   node mac/checks/run.mjs --quick    a few that open, edit, save and quit the app: for every change of it
//   node mac/checks/run.mjs zoom sync  these
//   node mac/checks/run.mjs --one-by-one ...
// The app stays in the background, behind all windows and without the keyboard (QuietChecks.swift), so the checks do not take it from each other.
// IMAGEFLOW_VISIBLE=1 shows it, and runs them one by one.
//
// A check that fails is run once more, by itself. One that then passes is reported as unsteady and does not fail the run: it is the check that needs
// work, or to go. What a check says is printed when it ends.
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, rmdirSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const quick = ['menus', 'input', 'template-process'];
/** The long ones first, so that none of them is left to run alone at the end. */
const all = ['edits', 'template', 'sync', 'panels', 'no-node', 'book-check', 'canvas', 'agents', 'library-windows', 'new-books', 'export', 'late-pictures', 'template-trust', 'page-channel', 'page-boxes', 'asset-panel', 'import-library', 'picture-facts',
  'import-files', 'text-editor', 'zoom', 'sandbox', 'preview-mode', 'template-text', 'settings', 'upgrade', ...quick, 'documents', 'release'];
/** Parts of one file. */
const parts = Object.fromEntries(['edits', 'panels', 'template', 'documents'].map((part) => [part, ['swift-document.mjs', '--only', part]]));
/** `open -a` gives a book to any running app of the bundle; `release` builds another app first. */
const alone = new Set(['documents', 'release']);
/** They build the same stand-in for Lightroom into .build/unit. */
const lightroom = new Set(['asset-panel', 'import-library', 'picture-facts']);
const limit = 5 * 60_000, limits = { release: 15 * 60_000 };
/** Apps of two checkouts would take the processor from each other, and time is part of many checks. */
const lock = '/tmp/imageflow-checks.lock';

const options = ['--quick', '--one-by-one'];
const given = process.argv.slice(2), names = given.filter((name) => !name.startsWith('--')), unknown = given.filter((name) => !options.includes(name) && !all.includes(name));
if (unknown.length) { console.error('No such check: ' + unknown.join(', ') + '. There are: ' + all.join(', ')); process.exit(2); }
const atOnce = given.includes('--one-by-one') || process.env.IMAGEFLOW_VISIBLE === '1' ? 1 : 4;
const root = fileURLToPath(new URL('../..', import.meta.url));
if (!existsSync(root + '.build/mac/ImageFlow.app')) { console.error('Build the app first: npm run build && bash mac/build.sh'); process.exit(2); }

const children = new Set();
let locked = false;
const unlock = () => { if (locked) { locked = false; rmdirSync(lock); } };
const kill = (child) => { try { process.kill(-child.pid, 'SIGKILL'); } catch { /* it has ended */ } };
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { children.forEach(kill); unlock(); process.exit(130); });

async function run(name, again = false) {
  const began = Date.now(), said = [];
  const [file, ...more] = parts[name] ?? [name + '.mjs'];
  const child = spawn(process.execPath, [root + 'mac/checks/' + file, ...more], { cwd: root, stdio: ['ignore', 'pipe', 'pipe'], detached: true });
  children.add(child);
  for (const stream of [child.stdout, child.stderr]) stream.on('data', (data) => said.push(data));
  const late = setTimeout(() => { said.push(Buffer.from('Ended after ' + (limits[name] ?? limit) / 60_000 + ' minutes\n')); kill(child); }, limits[name] ?? limit);
  // `exit`, as a helper that outlives its check would hold the pipes open.
  const code = await new Promise((done) => child.once('exit', done));
  clearTimeout(late);
  kill(child);
  children.delete(child);
  const seconds = Math.round((Date.now() - began) / 1000);
  console.log(`\n== ${name}${again ? ', once more' : ''}: ${code === 0 ? 'ok' : 'failed'} after ${seconds} s\n` + Buffer.concat(said).toString().trimEnd());
  return { name, passed: code === 0, seconds };
}

for (let told = false; !locked;) {
  try { mkdirSync(lock); locked = true; } catch (error) {
    if (error.code !== 'EEXIST') throw error;
    if (!told) console.log('Another run has ' + lock + '. Waiting for it (remove the folder if there is none).');
    told = true;
    await sleep(2000);
  }
}
const began = Date.now(), results = [], running = new Map();
const waiting = all.filter((name) => names.length ? names.includes(name) : !given.includes('--quick') || quick.includes(name));
while (waiting.length || running.size) {
  const next = running.size >= atOnce ? -1 : waiting.findIndex((name) => alone.has(name) ? !running.size : !(lightroom.has(name) && [...running.keys()].some((one) => lightroom.has(one))));
  if (next >= 0) {
    const [name] = waiting.splice(next, 1);
    running.set(name, run(name));
    if (!alone.has(name)) continue;
  }
  const ended = await Promise.race(running.values());
  running.delete(ended.name);
  results.push(ended);
}
for (const result of results) {
  result.state = result.passed ? 'ok' : (await run(result.name, true)).passed ? 'UNSTEADY' : 'FAILED';
}
unlock();
console.log('\n' + results.map(({ name, seconds, state }) => state.padEnd(9) + name + ' (' + seconds + ' s)').join('\n'));
console.log('In all ' + Math.round((Date.now() - began) / 1000) + ' s');
process.exit(results.some(({ state }) => state === 'FAILED') ? 1 : 0);
