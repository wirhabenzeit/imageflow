import assert from 'node:assert/strict';
import { readdir, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { parse } from 'yaml';

type Job = { id?: number; name: string; conclusion: string | null; runner_name: string | null; steps: { conclusion: string | null }[]; annotations: string[] };
type Run = { status: string; run_attempt: number; run_number: number; head_branch: string; head_repository: { id: number } | null; html_url: string; path?: string; jobs?: { name: string; conclusion: string | null }[] };
// Loaded as it is: bundled into this file, it would take itself for the script that was started.
const { restartDecision, maxRestarts, groupJobs } = await import(pathToFileURL(resolve('scripts/rerun-unacquired.mjs')).href) as {
  restartDecision(given: { run: Run; attempt: number; jobs: Job[]; others?: Run[] }): { restart: boolean; reason: string; wait?: boolean; job?: number }; maxRestarts: number; groupJobs: Record<string, string[]> };

// The messages and the shapes are those of runs of this repository.
const queue = 'Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times.';
const passed: Job = { name: 'check', conclusion: 'success', runner_name: 'GitHub Actions 1', steps: [{ conclusion: 'success' }], annotations: [] };
const skipped: Job = { name: 'draft', conclusion: 'skipped', runner_name: null, steps: [], annotations: [] };
const lost: Job = { name: 'swift', conclusion: 'cancelled', runner_name: '', steps: [], annotations: ['The job was not acquired by Runner of type hosted even after multiple attempts', queue] };
const waiting = (message: string): Job => ({ ...lost, annotations: [message, queue] });
const failed: Job = { name: 'desktop', conclusion: 'failure', runner_name: 'GitHub Actions 2', steps: [{ conclusion: 'success' }, { conclusion: 'failure' }], annotations: ['Process completed with exit code 1.'] };
const run: Run = { status: 'completed', run_attempt: 1, run_number: 10, head_branch: 'main', head_repository: { id: 1 }, html_url: 'https://example.invalid/10' };
const decide = (jobs: Job[], over: Partial<Run> = {}, others: Run[] = [run]) => restartDecision({ run: { ...run, ...over }, attempt: over.run_attempt ?? 1, jobs, others });

test('jobs that no runner took are started again', () => {
  assert.deepEqual(decide([passed, lost, skipped]), { restart: true, reason: 'no runner took swift' });
  assert.equal(decide([{ ...lost, conclusion: 'failure' }]).restart, true);
  assert.equal(decide([{ ...lost, steps: [{ conclusion: 'cancelled' }], runner_name: null }]).restart, true, 'with the one step that GitHub sometimes adds');
});

test('a run that a person or a newer run cancelled stays as it is, also while its jobs waited for a runner', () => {
  for (const message of ['The run was canceled by @someone.', 'Canceling since a higher priority waiting request for CI-refs/heads/main exists']) {
    assert.equal(decide([passed, waiting(message)]).restart, false, message);
    assert.equal(decide([lost, waiting(message)]).restart, false, 'one job was given up before: ' + message);
  }
  assert.equal(decide([{ ...lost, annotations: [] }]).restart, false, 'cancelled without a reason');
});

test('a job that really failed is not repeated, and a lost one of the same run starts alone', () => {
  assert.equal(decide([failed]).restart, false);
  assert.match(decide([failed, passed]).reason, /"desktop" ended for another reason \(failure\)/);
  const late: Job = { ...failed, conclusion: 'cancelled', steps: [{ conclusion: 'cancelled' }], annotations: ['The job has exceeded the maximum execution time of 20m0s'] };
  for (const other of [failed, late]) assert.deepEqual(decide([other, { ...lost, id: 7 }, { ...lost, id: 8 }]), { restart: true, reason: 'no runner took swift, swift', job: 7 });
  // Without a failure all lost jobs start at once.
  assert.equal(decide([{ ...lost, id: 7 }, { ...lost, id: 8 }]).job, undefined);
  // A job that ended for no known reason may have been stopped by somebody.
  assert.equal(decide([lost, { ...late, annotations: [] }]).restart, false);
  assert.equal(decide([{ ...lost, steps: [{ conclusion: 'failure' }] }]).restart, false);
  // A job that ran out of time, whatever its annotations say.
  assert.equal(decide([{ ...failed, conclusion: 'cancelled', steps: [{ conclusion: 'cancelled' }], annotations: ['The job has exceeded the maximum execution time of 20m0s', ...lost.annotations] }]).restart, false);
  assert.equal(decide([passed, skipped]).restart, false);
});

test('a run is restarted a few times at most, and once for each end', () => {
  assert.equal(maxRestarts, 4);
  for (const attempt of [1, 2, 3, 4]) assert.equal(decide([lost], { run_attempt: attempt }).restart, true);
  assert.equal(decide([lost], { run_attempt: 5 }).restart, false);
  assert.equal(restartDecision({ run: { ...run, run_attempt: 2 }, attempt: 1, jobs: [lost] }).restart, false, 'started again by somebody else');
  assert.equal(decide([lost], { status: 'in_progress' }).restart, false);
});

test('a run whose branch has a newer one is not restarted, as that would cancel the newer one', () => {
  const newer = { ...run, run_number: 11, html_url: 'https://example.invalid/11' };
  assert.match(decide([lost], {}, [newer, run]).reason, /a newer run took its place .*\/11/);
  assert.equal(decide([lost], {}, [{ ...newer, head_branch: 'other' }, { ...newer, head_repository: { id: 2 } }, { ...run, run_number: 9 }]).restart, true, 'another branch, a fork with the same one, an older run');
});

test('a lost build of a version is restarted although later pushes had runs that built nothing', () => {
  const path = '.github/workflows/packaged.yml', version = { name: 'version', conclusion: 'success' }, gone = { ...lost, name: 'packaged' };
  const against = (jobs: Run['jobs'], status = 'completed') => decide([gone], { path }, [{ ...run, path, run_number: 11, status, jobs }]);
  assert.equal(against([version, { name: 'packaged', conclusion: 'skipped' }]).restart, true, 'the version was the same');
  assert.equal(against([{ name: 'version', conclusion: 'failure' }]).restart, true, 'it ended before its build');
  // One that builds, or did, is in the group.
  for (const conclusion of [null, 'success', 'failure', 'cancelled']) assert.match(against([version, { name: 'packaged', conclusion }], conclusion ? 'completed' : 'queued').reason, /took its place/);
  // One that still compares the version is waited for.
  assert.deepEqual([against([{ name: 'version', conclusion: null }], 'in_progress')].map(({ restart, wait }) => [restart, wait]), [[false, true]]);
  // The newer run that counts may be behind one that does not.
  assert.equal(decide([gone], { path }, [{ ...run, run_number: 12, jobs: [version, { name: 'packaged', conclusion: 'skipped' }] }, { ...run, run_number: 11, jobs: [{ name: 'packaged', conclusion: null }] }]).restart, false);
  // Elsewhere the group is of the whole run, whatever its jobs were.
  assert.equal(decide([lost], { path: '.github/workflows/ci.yml' }, [{ ...run, run_number: 11, jobs: [{ name: 'swift', conclusion: 'skipped' }] }]).restart, false);
});

test('the jobs with a concurrency group of their own are the ones that the script knows', async () => {
  const found: Record<string, string[]> = {}, folder = '.github/workflows/', { on } = parse(await readFile(folder + 'rerun-unacquired.yml', 'utf8'));
  for (const file of (await readdir(folder)).filter((name) => name.endsWith('.yml'))) {
    const { name, jobs } = parse(await readFile(folder + file, 'utf8')) as { name: string; jobs: Record<string, { concurrency?: unknown }> };
    if (on.workflow_run.workflows.includes(name)) for (const [job, { concurrency }] of Object.entries(jobs)) if (concurrency) (found[folder + file] ??= []).push(job);
  }
  assert.deepEqual(groupJobs, found);
});

test('the workflow watches every workflow with a Mac, and runs nothing of the run it looks at', async () => {
  const folder = '.github/workflows/', macs: string[] = [];
  for (const file of (await readdir(folder)).filter((name) => name.endsWith('.yml'))) {
    const text = await readFile(folder + file, 'utf8');
    if (/macos-/.test(text)) macs.push(parse(text).name);
  }
  const text = await readFile(folder + 'rerun-unacquired.yml', 'utf8'), { on, permissions, jobs: { restart } } = parse(text);
  assert.deepEqual([...on.workflow_run.workflows].sort(), macs.sort());
  assert.deepEqual([Object.keys(on), on.workflow_run.types], [['workflow_run'], ['completed']]);
  assert.deepEqual([permissions, restart.permissions], [{ contents: 'read' }, { contents: 'read', actions: 'write', checks: 'read' }]);
  assert.equal(restart['runs-on'], 'ubuntu-latest');
  assert.ok(restart.if.includes('run_attempt <= ' + maxRestarts));
  assert.doesNotMatch(text, /secrets\.|head_sha|head_branch|head_ref|download-artifact|npm /);
  const [checkout] = restart.steps;
  assert.deepEqual([checkout.with.ref, checkout.with['persist-credentials']], ['${{ github.event.repository.default_branch }}', false]);
  // One command, which has nothing of the event in it: the two numbers are in its environment.
  assert.deepEqual(restart.steps.flatMap((step: { run?: string }) => step.run ?? []), ['node scripts/rerun-unacquired.mjs']);
});
