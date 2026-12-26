// Builds the Swift tests and runs them in a few processes at once.
//   node mac/test.mjs            all of them; IMAGEFLOW_FULL_TESTS=1 leaves nothing out and waits for the disk, as the nightly run does
//   node mac/test.mjs SyncTests  the tests of these targets
// (`swift test --parallel` starts a process for each test, which takes longer than most tests do.)
import { spawn, execFileSync } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const mac = fileURLToPath(new URL('.', import.meta.url)), given = process.argv.slice(2);
const targets = readdirSync(join(mac, 'Tests'), { withFileTypes: true }).filter((one) => one.isDirectory()).map((one) => one.name);
const unknown = given.filter((name) => !targets.includes(name));
if (unknown.length) { console.error('No such target: ' + unknown.join(', ') + '. There are: ' + targets.join(', ')); process.exit(2); }

/** Of about the same length; a new target joins the last. */
const groups = [['SyncTests'], ['BookCoreTests', 'EditingTests'], ['BookTests', 'AgentToolsTests']];
groups.push(targets.filter((name) => !groups.flat().includes(name)));

try { execFileSync('swift', ['build', '--package-path', mac, '--build-tests'], { stdio: 'inherit' }); } catch { process.exit(1); }
const products = execFileSync('swift', ['build', '--package-path', mac, '--show-bin-path'], { encoding: 'utf8' }).trim();

function run(names) {
  const bundles = names.map((name) => join(products, name + '.xctest'));
  const missing = bundles.filter((path) => !existsSync(path));
  if (missing.length) throw new Error('Not built: ' + missing.join(', '));
  return names.reduce(async (before, name, at) => {
    const results = await before, began = Date.now(), child = spawn('xcrun', ['xctest', bundles[at]], { cwd: mac, stdio: ['ignore', 'pipe', 'pipe'] });
    let said = '';
    for (const stream of [child.stdout, child.stderr]) stream.setEncoding('utf8').on('data', (text) => { said += text; });
    const code = await new Promise((done) => child.once('close', done));
    const failed = code !== 0, counts = [...said.matchAll(/Executed (\d+) tests?/g)].at(-1)?.[1] ?? '0';
    console.log(`${failed ? 'FAILED' : 'ok    '} ${name}: ${counts} tests, ${Math.round((Date.now() - began) / 1000)} s`);
    if (failed) console.log(said.split('\n').filter((line) => /: error: |Fatal error|crash/i.test(line)).join('\n') || said.slice(-3000));
    return [...results, { name, failed, count: Number(counts) }];
  }, Promise.resolve([]));
}
const began = Date.now();
const results = (await Promise.all(groups.map((names) => run(names.filter((name) => !given.length || given.includes(name)))))).flat();
console.log(`${results.reduce((sum, { count }) => sum + count, 0)} tests in ${Math.round((Date.now() - began) / 1000)} s`);
process.exit(results.some(({ failed }) => failed) ? 1 : 0);
