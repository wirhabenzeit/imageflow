// Runs the tests of a change that need a Mac, on this one, and leaves the result on the commit: what hosted Macs did for every pull request until they became too scarce.
//
//   npm run test:pr                   the Swift tests, if the change against the base of its pull request needs them (scripts/ci-changes.mjs)
//   npm run test:pr -- --swift        needed or not
//   npm run test:pr -- --base REF     the branch to compare with: that of the open pull request, or else main
//   npm run test:pr -- --no-status    posts nothing
//
// They post the commit status `local/swift`, if the commit is what was tested: nothing uncommitted, before and after, and pushed, or the head of a
// pull request from a fork. The steps are in scripts/mac-suites.mjs, and hosted Macs run the same. It does not run `npm ci`, but compares the installed packages with the lock file.
import { execFileSync, spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { neededSuites } from './ci-changes.mjs';
import { suites } from './mac-suites.mjs';

export const contextOf = (suite) => 'local/' + suite;

/** The names of the suites to run: those that are asked for, or else those that the change needs. */
export const chosenSuites = ({ swift }, needed) => Object.keys(suites).filter((name) => !suites[name].nightly && (swift || needed()[name]));

/** Why no status may be posted, or undefined. `before` and `after` are `{ head, clean }` of the checkout around the tests, `pushed` whether the remote has the commit. */
export function statusRefusal({ interrupted, noStatus, before, after, pushed, repository }) {
  if (interrupted) return 'the run was interrupted';
  if (noStatus) return '--no-status was given';
  if (!before.clean) return 'there were uncommitted changes, so what was tested is no commit';
  if (after.head !== before.head) return 'another commit was checked out while the tests ran';
  if (!after.clean) return 'files changed while the tests ran';
  if (!repository) return 'origin is no repository on GitHub';
  if (!pushed) return 'origin does not have the commit: push it, and run this again';
}

/** `owner/name` of a remote on GitHub. */
export const repositoryOf = (url) => /^(?:https:\/\/(?:[^/@]+@)?github\.com\/|(?:ssh:\/\/)?git@github\.com[:/])([\w.-]+\/[\w.-]+?)(?:\.git)?\/?$/.exec(url.trim())?.[1];

/** How many tests the output of Xcode or `swift test` says it ran. */
export function countTests(output) {
  const sum = (pattern) => [...output.matchAll(pattern)].reduce((all, [, count]) => all + Number(count), 0);
  // XCTest says a number for each class, each bundle and all of them, and may run each bundle by itself: those of the bundles are added.
  // Xcode, which runs classes side by side, says only a line for each test.
  const sideBySide = [...output.matchAll(/Test case '[^'\n]+' (?:passed|failed|skipped) on '/g)].length;
  return sideBySide + sum(/^Test Suite '[^'\n]+\.xctest' (?:passed|failed)[^\n]*\n\s*Executed (\d+) tests?\b/gm) + sum(/Test run with (\d+) tests?\b/g);
}

/** The status of a suite: nothing of the Mac but its versions, as everybody can read it. */
export function statusOf(suite, { passed, tests, failedStep, timedOut, macOS, swift, seconds, behind, base }) {
  const count = tests ? `${tests} tests` : 'no tests counted';
  return { state: passed ? 'success' : 'failure', context: contextOf(suite),
    description: `${passed ? 'Passed' : timedOut ? 'Timed out' : 'Failed at ' + failedStep.split(' ').slice(0, 3).join(' ')}: ${count}, ${Math.max(1, Math.round(seconds / 60))} min, macOS ${macOS}, Swift ${swift}${behind ? `, tested ${behind} commit${behind === 1 ? '' : 's'} behind ${base}` : ''}`.slice(0, 140) };
}

/**
 * Runs the steps of a suite, and stops at the first that fails or when its time is up. `run(command, env, milliseconds)` runs one and says `{ passed, said, timedOut }`.
 * Returns undefined if `interrupted()`: a step that was stopped by hand failed for no reason of its own, and nothing may be said about it.
 */
export async function runSuite(name, { run, interrupted, now = Date.now }) {
  const { steps, env, minutes } = suites[name], began = now(), result = { suite: name, passed: true, tests: 0 };
  for (const step of steps) {
    const { passed, said, timedOut = false } = await run(step, env, began + minutes * 60_000 - now());
    if (interrupted()) return undefined;
    result.tests += countTests(said);
    if (!passed) { Object.assign(result, { passed, timedOut, failedStep: step }); break; }
  }
  return { ...result, seconds: (now() - began) / 1000 };
}

/** `git ls-remote origin 'refs/pull/*\/head'` has a pull request with this last commit: also one from a fork, whose branch is not on origin. */
export const isPullRequestHead = (listed, sha) => listed.split('\n').some((line) => line.startsWith(sha + '\t') && /^refs\/pull\/\d+\/head$/.test(line.slice(sha.length + 1)));

/** `gh` gets the arguments of a command of the GitHub CLI. */
export const postStatus = (gh, repository, sha, status) => gh(['api', '--method', 'POST', '--silent', `repos/${repository}/statuses/${sha}`,
  ...Object.entries(status).flatMap(([key, value]) => ['-f', key + '=' + value])]);

/** A package that is not installed as package-lock.json has it, or undefined. npm keeps what it installed in `installed`, without the optional packages of other systems. */
export function outdatedPackage(lock, installed) {
  return Object.keys(lock.packages).find((path) => path && !lock.packages[path].link && (installed.packages[path] ? installed.packages[path].version !== lock.packages[path].version : !lock.packages[path].optional));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const root = fileURLToPath(new URL('../', import.meta.url));
  const { values } = parseArgs({ options: { swift: { type: 'boolean' }, base: { type: 'string' }, 'no-status': { type: 'boolean' } } });
  const output = (command, args) => execFileSync(command, args, { cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 1 << 26 });
  const attempt = (read) => { try { return read(); } catch { return undefined; } };
  const git = (...args) => output('git', args), gh = (args) => output('gh', args), stop = (text) => { console.error(text); process.exit(1); };
  const checkout = () => ({ head: git('rev-parse', 'HEAD').trim(), clean: !git('status', '--porcelain').trim() });

  if (process.platform !== 'darwin' || process.arch !== 'arm64') stop('These tests need a Mac with Apple silicon.');
  const target = values.base ?? (attempt(() => gh(['pr', 'view', '--json', 'baseRefName', '--jq', '.baseRefName']).trim()) || 'main');
  // Into origin/<branch> itself, which a clone of a single branch would not update otherwise.
  if (attempt(() => git('fetch', '--quiet', 'origin', `+refs/heads/${target}:refs/remotes/origin/${target}`)) === undefined) console.log('Could not fetch ' + target + ' from origin: comparing with what is here.');
  const base = attempt(() => git('rev-parse', '--verify', '--quiet', 'origin/' + target).trim()) ?? target;
  const chosen = chosenSuites(values, () => {
    const needed = neededSuites({ git, base });
    console.log(needed.unread ? 'Could not tell what changed (' + needed.unread.trim() + '), so the tests count as needed.' : `${needed.files} changed file(s) against ${target}.`);
    return needed;
  });
  if (!chosen.length) { console.log('The change does not need the Swift tests. --swift runs them all the same.'); process.exit(0); }
  console.log('To run: ' + chosen.join(', ') + '.');
  const behind = Number(attempt(() => git('rev-list', '--count', 'HEAD..' + base)) ?? 0);
  if (behind) console.log(`Warning: this branch is ${behind} commit(s) behind ${target}, and is tested without them. What is merged is both together: rebase or merge ${target} first if they may touch each other.`);
  const packages = attempt(() => outdatedPackage(JSON.parse(readFileSync(root + 'package-lock.json', 'utf8')), JSON.parse(readFileSync(root + 'node_modules/.package-lock.json', 'utf8'))) ?? '');
  if (packages !== '') stop('The installed packages are not those of package-lock.json' + (packages ? ' (' + packages + ')' : '') + '. Run npm ci first.');

  let interrupted = false, child, ended;
  /** Ends a command and all that it started. */
  async function end({ pid, stdout, stderr }, over) {
    const kill = (signal) => { try { process.kill(-pid, signal); } catch { /* it has ended */ } };
    kill('SIGTERM');
    await Promise.race([over, sleep(5000)]);
    kill('SIGKILL');
    // Whatever is left would hold them open, and the command would never count as ended.
    stdout.destroy();
    stderr.destroy();
  }
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, async () => {
    interrupted = true;
    if (child) await end(child, ended);
    process.exit(130);
  });
  spawn('caffeinate', ['-i', '-w', String(process.pid)], { stdio: 'ignore' }).on('error', () => {}).unref();

  /** Runs a command of a suite, shows what it prints and returns it. */
  async function run(command, env, time) {
    console.log('\n$ ' + command);
    let said = '';
    child = spawn('bash', ['-c', command], { cwd: root, env: { ...process.env, ...env }, stdio: ['ignore', 'pipe', 'pipe'], detached: true });
    for (const [from, to] of [[child.stdout, process.stdout], [child.stderr, process.stderr]]) from.setEncoding('utf8').on('data', (text) => { said += text; to.write(text); });
    ended = new Promise((done) => child.once('close', done));
    let timedOut = false;
    const own = child, over = ended, late = setTimeout(() => { timedOut = true; console.error('\nThe time of this suite is up: ' + command); void end(own, over); }, Math.max(1000, time));
    const code = await ended;
    clearTimeout(late);
    child = undefined;
    return { passed: code === 0 && !timedOut, said, timedOut };
  }

  const before = checkout(), macOS = output('sw_vers', ['-productVersion']).trim(), swift = /Swift version ([\d.]+)/.exec(output('swift', ['--version']))?.[1] ?? 'unknown', results = [];
  for (const suite of chosen) {
    const result = await runSuite(suite, { run, interrupted: () => interrupted });
    if (!result) break;
    results.push({ ...result, macOS, swift, behind, base: target });
  }

  console.log('');
  const url = attempt(() => git('remote', 'get-url', 'origin')) ?? '', repository = repositoryOf(url);
  const refusal = statusRefusal({ interrupted, noStatus: values['no-status'], before, after: checkout(), repository,
    pushed: !!attempt(() => git('branch', '--remotes', '--contains', before.head, '--list', 'origin/*').trim()) || !!attempt(() => isPullRequestHead(git('ls-remote', 'origin', 'refs/pull/*/head'), before.head)) });
  for (const result of interrupted ? [] : results) {
    const status = statusOf(result.suite, result);
    console.log(status.context + ' ' + status.state + '. ' + status.description);
    if (!result.passed) process.exitCode = 1;
    if (!refusal) try { postStatus(gh, repository, before.head, status); } catch (error) { console.error('The status could not be posted: ' + (error.stderr || error.message)); process.exitCode = 1; }
  }
  console.log(refusal ? 'No status is posted: ' + refusal + '.' : results.length ? 'Posted to ' + before.head.slice(0, 8) + '.' : 'Nothing ran.');
}
