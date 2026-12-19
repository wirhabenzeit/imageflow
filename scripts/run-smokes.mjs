// Runs desktop smoke scripts one after another, each with a time limit, and reports every failure at the end.
//
//   node scripts/run-smokes.mjs [--visible] [--shard=1/2] smoke-desktop smoke-files …
// --shard runs one part of the scripts named, for CI jobs that run beside each other (or SMOKE_SHARD=1/2).
// Hidden by default. --visible also runs compositor/native-focus checks which need an isolated desktop.
//
// A script that hangs (for example a Playwright call that never returns) is killed after SMOKE_TIMEOUT_MINUTES
// (default 6) together with the Electron app it started, so a hang costs minutes and names itself instead of running
// into the CI job limit. Later scripts still run, so one run shows all broken scripts rather than only the first.
//
// On CI a script that exits with a failure is run once more (SMOKE_RETRIES, default 1 on CI and 0 elsewhere). A script
// that passes the second time is reported as flaky in a warning annotation and the summary, and does not fail the run,
// so a hosted-runner hiccup doesn't turn the nightly red while a script that fails twice still does. Timeouts are not
// retried: they cost the full limit and usually mean a hang rather than a hiccup.
//
// scripts/known-failing-smokes.json names scripts that fail for a known reason, each with that reason. Such a script
// still runs, once, and its failure is reported but does not fail the run, so a run is red only for a new failure. When
// it passes, the summary says to take it off the list. Each entry is to be fixed or its script deleted; the list is not
// a place to keep them.
import { spawn, execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { shardOf } from './test-parts.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const knownFailing = JSON.parse(readFileSync(join(root, 'scripts', 'known-failing-smokes.json'), 'utf8'));
const visible = process.argv.includes('--visible');
const shard = process.argv.find((arg) => arg.startsWith('--shard='))?.slice('--shard='.length) ?? process.env.SMOKE_SHARD;
const named = process.argv.slice(2).filter((arg) => arg !== '--visible' && !arg.startsWith('--shard='));
const names = shard ? shardOf(named, shard) : named;
const needsDesktop = new Set(['smoke-inline-editors', 'smoke-mcp-context']);
const acceptsVisible = new Set([...needsDesktop, 'smoke-presentation-startup', 'smoke-presentation-window']);
if (!names.length) {
  console.error('Usage: node scripts/run-smokes.mjs [--visible] <smoke-script> …');
  process.exit(2);
}
const limit = Number(process.env.SMOKE_TIMEOUT_MINUTES || 6) * 60_000;
const annotate = !!process.env.GITHUB_ACTIONS;
const retries = Number(process.env.SMOKE_RETRIES ?? (annotate ? 1 : 0));
const env = { ...process.env, IMAGEFLOW_HIDE_WINDOW: visible ? '' : '1' };
delete env.ELECTRON_RUN_AS_NODE;
let current;

// Playwright starts Electron in its own process group, so also stop any app still running from this checkout's build.
function killLeftovers() {
  try { execFileSync('pkill', ['-KILL', '-f', join(root, '.build', 'desktop')], { stdio: 'ignore' }); } catch {}
}
function stop(child) {
  try { process.kill(-child.pid, 'SIGKILL'); } catch {}
  killLeftovers();
}
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { if (current) stop(current); process.exit(130); });

function run(name) {
  return new Promise((resolve) => {
    const started = Date.now();
    const child = spawn(process.execPath, [join(root, 'scripts', name + '.mjs'),
      ...(visible && acceptsVisible.has(name) ? ['--visible'] : [])], {
      cwd: root, stdio: 'inherit', detached: true,
      env,
    });
    current = child;
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; stop(child); }, limit);
    child.on('exit', (code, signal) => {
      clearTimeout(timer);
      current = undefined;
      const seconds = Math.round((Date.now() - started) / 1000);
      resolve({ name, seconds, timedOut, ok: code === 0 && !timedOut,
        reason: timedOut ? `timed out after ${limit / 60_000} min` : code !== 0 ? `exited with ${signal ?? 'code ' + code}` : '' });
    });
  });
}

const results = [];
const skipped = [];
for (const name of names) {
  if (!visible && needsDesktop.has(name)) {
    skipped.push(name);
    console.log(`↷ ${name} skipped: requires a visible desktop; rerun with --visible in CI or a VM.`);
    continue;
  }
  console.log(`\n▶ ${name}`);
  let result = await run(name);
  const failures = [];
  while (!result.ok) {
    failures.push(result.reason);
    console.error(`✖ ${name} ${result.reason}`);
    killLeftovers();
    if (result.timedOut || failures.length > retries || name in knownFailing) break;
    console.log(`\n↻ ${name} failed once; running it again.`);
    result = await run(name);
  }
  if (result.ok && failures.length) {
    result.flaky = failures[0];
    console.log(`⚠ ${name} passed on retry after: ${failures[0]}`);
    if (annotate) console.log(`::warning title=${name} is flaky::${name} failed (${failures[0]}) and then passed on retry.`);
  } else if (!result.ok && name in knownFailing) {
    result.known = knownFailing[name];
    if (annotate) console.log(`::warning title=${name} is known to fail::${name} ${result.reason}. Known: ${result.known}`);
  } else if (!result.ok && annotate) console.log(`::error title=${name}::${name} ${result.reason}`);
  if (result.ok && name in knownFailing) {
    result.recovered = true;
    if (annotate) console.log(`::warning title=${name} passes again::Remove ${name} from scripts/known-failing-smokes.json.`);
  }
  results.push(result);
}

const failed = results.filter(({ ok, known }) => !ok && !known);
const known = results.filter(({ known }) => known);
console.log('\nSmoke scripts:');
for (const { name, ok, seconds, reason, flaky, known, recovered } of results) {
  console.log(`  ${ok ? flaky ? '⚠' : '✓' : known ? '◌' : '✖'} ${name} (${seconds} s)${ok
    ? (flaky ? ' — flaky: passed on retry after ' + flaky : '') + (recovered ? ' — passes again: remove it from scripts/known-failing-smokes.json' : '')
    : known ? ' — known to fail: ' + known : ' — ' + reason}`);
}
console.log((failed.length ? `\n${failed.length} of ${results.length} failed.`
  : known.length ? `\nNo new failures in ${results.length}.` : `\nAll ${results.length} passed.`)
  + (known.length ? ` ${known.length} known to fail.` : '')
  + (skipped.length ? ` ${skipped.length} skipped (require --visible).` : ''));
process.exit(failed.length ? 1 : 0);
