// Runs the external black-box checks of the built app (the ones that inspect processes, OS sandboxing,
// Sparkle self-replacement or the hardened release build and therefore cannot run inside ImageFlowAppTests).
//   node mac/checks/run.mjs             every black-box check
//   node mac/checks/run.mjs --quick     sandbox check only
//   node mac/checks/run.mjs no-node     named check(s)
//   node mac/checks/run.mjs --one-by-one ...
//
// In-process app tests live in `ImageFlowAppTests` (`npm run test:mac:app` or Xcode's `ImageFlowApp` test plan).
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, rmdirSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const quick = ['sandbox'];
const all = ['no-node', 'sandbox', 'upgrade', 'release'];
/** `release` builds another app first. */
const alone = new Set(['release']);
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
  const child = spawn(process.execPath, [root + 'mac/checks/' + name + '.mjs'], { cwd: root, stdio: ['ignore', 'pipe', 'pipe'], detached: true });
  children.add(child);
  for (const stream of [child.stdout, child.stderr]) stream.on('data', (data) => said.push(data));
  const late = setTimeout(() => { said.push(Buffer.from('Ended after ' + (limits[name] ?? limit) / 60_000 + ' minutes\n')); kill(child); }, limits[name] ?? limit);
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
  const next = running.size >= atOnce ? -1 : waiting.findIndex((name) => alone.has(name) ? !running.size : true);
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
