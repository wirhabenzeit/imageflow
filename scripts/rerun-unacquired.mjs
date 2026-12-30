// Restarts the jobs of a run that no hosted runner took. GitHub gives such a job up after a quarter of an hour to a few hours: it is cancelled before its first step, and says
// "The job was not acquired by Runner of type hosted even after multiple attempts". Started by .github/workflows/rerun-unacquired.yml when a run has ended.
//
//   node scripts/rerun-unacquired.mjs              waits a little, then restarts the failed jobs if `restartDecision` says so
//   node scripts/rerun-unacquired.mjs --dry-run    says what it would do, at once
// Needs GH_TOKEN (actions: write, checks: read), GH_REPO, RUN_ID and RUN_ATTEMPT. It only calls the API: nothing of the run it looks at is checked out or executed, and what
// that run could choose (names, branches) is never part of a command.
import { execFile } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { promisify } from 'node:util';
import { pathToFileURL } from 'node:url';

/** How often one run is restarted at most. Restarts by hand count too, as GitHub numbers the attempts of a run together. */
export const maxRestarts = 4;
const notAcquired = /^The job was not acquired by Runner\b/;
/** Workflows whose `concurrency` is of each of these jobs and not of the whole run: there a newer run takes the place of an older one only once it has a job that the older one lost. */
export const groupJobs = { '.github/workflows/packaged.yml': ['packaged'] };
const fine = new Set(['success', 'skipped', 'neutral']);

/** Whether a job ran and failed by itself, or ran out of time, for which GitHub says "cancelled". Nobody stopped its run. */
const failedItself = ({ conclusion, steps, annotations }) => conclusion === 'timed_out' || (conclusion === 'failure' && (steps ?? []).some((step) => step.conclusion === 'failure'))
  || (conclusion === 'cancelled' && (annotations ?? []).some((message) => /has exceeded the maximum execution time/.test(message)));

/** Whether no runner took this job. `annotations` is the list of messages of the job: a job that was cancelled while it waited looks the same but for them. */
export function unacquired({ conclusion, runner_name: runner, steps, annotations }) {
  return ['cancelled', 'failure'].includes(conclusion) && !runner && !(steps ?? []).some((step) => step.conclusion === 'failure')
    && (annotations ?? []).some((message) => notAcquired.test(message));
}

const newerRuns = (run, others) => others.filter((one) => one.run_number > run.run_number && one.head_branch === run.head_branch && one.head_repository?.id === run.head_repository?.id);

/**
 * Decides over a run that has ended. `run` is the run of the Actions API, `attempt` the attempt whose end started this, `jobs` that attempt's jobs, each with its `annotations`,
 * and `others` the runs of the same workflow for the same branch, the newer ones with their `jobs` if the workflow is in `groupJobs`. A run that a person or a newer run cancelled is left alone. If another job of it failed by
 * itself, that one is not repeated: `job` is then the one lost job to start again, and the next lost one follows when that has ended.
 * With `wait` the answer is not known yet: a newer run has still to decide whether it takes the place of this one.
 */
export function restartDecision({ run, attempt, jobs, others = [] }) {
  const no = (reason) => ({ restart: false, reason });
  if (run.status !== 'completed' || run.run_attempt !== attempt) return no('the run was started again already');
  if (attempt > maxRestarts) return no('it was restarted ' + (attempt - 1) + ' times already');
  const bad = jobs.filter(({ conclusion }) => !fine.has(conclusion)), lostJobs = bad.filter(unacquired), other = bad.find((job) => !unacquired(job) && !failedItself(job));
  if (!bad.length) return no('no job failed');
  if (!lostJobs.length) return no('"' + bad[0].name + '" ended for another reason (' + bad[0].conclusion + ')');
  if (other) return no('"' + other.name + '" ended for another reason (' + other.conclusion + ')');
  // Its restart would take the place of the newer run in their `concurrency` group and cancel that one.
  const newer = newerRuns(run, others), grouped = groupJobs[run.path], lost = lostJobs.map(({ name }) => name).filter((name) => grouped?.includes(name));
  // GitHub lists a job once those it needs have ended. One that was skipped, or is missing when the run has ended, was never in the group.
  const place = (one) => {
    if (!lost.length || !one.jobs) return true;
    const same = one.jobs.filter(({ name }) => lost.includes(name));
    if (same.some(({ conclusion }) => conclusion !== 'skipped')) return true;
    return one.status === 'completed' || same.length === lost.length ? false : undefined;
  };
  const taken = newer.find((one) => place(one) === true), open = newer.find((one) => place(one) === undefined);
  if (taken) return no('a newer run took its place (' + taken.html_url + ')');
  if (open) return { ...no('a newer run may take its place (' + open.html_url + ')'), wait: true };
  return { restart: true, reason: 'no runner took ' + lostJobs.map(({ name }) => name).join(', '), ...(lostJobs.length < bad.length ? { job: lostJobs[0].id } : {}) };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { GH_REPO: repo, RUN_ID: id, RUN_ATTEMPT } = process.env, attempt = Number(RUN_ATTEMPT), dry = process.argv.includes('--dry-run');
  if (!repo || !/^\d+$/.test(id ?? '') || !(attempt > 0)) throw new Error('GH_REPO, RUN_ID and RUN_ATTEMPT are required.');
  const gh = async (...args) => (await promisify(execFile)('gh', ['api', ...args], { maxBuffer: 1 << 26 })).stdout;
  const api = async (path) => JSON.parse(await gh(`repos/${repo}/${path}`));
  const list = async (path, key) => JSON.parse(await gh('--paginate', '--slurp', `repos/${repo}/${path}`)).flatMap((page) => key ? page[key] : page);
  const jobs = await list(`actions/runs/${id}/attempts/${attempt}/jobs?per_page=100`, 'jobs');
  for (const job of jobs) job.annotations = fine.has(job.conclusion) ? [] : (await list(`check-runs/${job.id}/annotations?per_page=100`)).map(({ message }) => message);
  const decide = async () => {
    const run = await api('actions/runs/' + id);
    const others = (await api(`actions/workflows/${run.workflow_id}/runs?per_page=100&branch=${encodeURIComponent(run.head_branch ?? '')}`)).workflow_runs;
    if (groupJobs[run.path]) for (const one of newerRuns(run, others)) one.jobs = await list(`actions/runs/${one.id}/jobs?per_page=100`, 'jobs');
    return restartDecision({ run, attempt, jobs, others });
  };
  let decision = await decide();
  if ((decision.restart || decision.wait) && !dry) {
    // Longer each time: 2, 4, 6 and 8 minutes. Then it is asked again, as a newer run or a person may have come first.
    await sleep(attempt * 120_000);
    decision = await decide();
    // The newer run compares the version in less than a minute, once it has a Linux runner.
    for (let look = 0; decision.wait && look < 8; look++) { await sleep(30_000); decision = await decide(); }
  }
  console.log(`Run ${id}, attempt ${attempt}: ${decision.restart ? (dry ? 'would be restarted' : decision.job ? 'restarting one lost job' : 'restarting its failed jobs') : 'left as it is'}, as ${decision.reason}.`);
  if (decision.restart && !dry) await gh('--method', 'POST', decision.job ? `repos/${repo}/actions/jobs/${decision.job}/rerun` : `repos/${repo}/actions/runs/${id}/rerun-failed-jobs`);
}
