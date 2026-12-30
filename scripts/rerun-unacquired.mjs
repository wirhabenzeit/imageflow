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
const fine = new Set(['success', 'skipped', 'neutral']);

/** Whether no runner took this job. `annotations` is the list of messages of the job: a job that was cancelled while it waited looks the same but for them. */
export function unacquired({ conclusion, runner_name: runner, steps, annotations }) {
  return ['cancelled', 'failure'].includes(conclusion) && !runner && !(steps ?? []).some((step) => step.conclusion === 'failure')
    && (annotations ?? []).some((message) => notAcquired.test(message));
}

/**
 * Decides over a run that has ended. `run` is the run of the Actions API, `attempt` the attempt whose end started this, `jobs` that attempt's jobs, each with its `annotations`,
 * and `others` the runs of the same workflow for the same branch. Every job that did not succeed has to be one that no runner took. So a run with a failed test is left alone,
 * and so is one that a person or a newer run cancelled, or that ran out of time.
 */
export function restartDecision({ run, attempt, jobs, others = [] }) {
  const no = (reason) => ({ restart: false, reason });
  if (run.status !== 'completed' || run.run_attempt !== attempt) return no('the run was started again already');
  if (attempt > maxRestarts) return no('it was restarted ' + (attempt - 1) + ' times already');
  const bad = jobs.filter(({ conclusion }) => !fine.has(conclusion)), other = bad.find((job) => !unacquired(job));
  if (!bad.length) return no('no job failed');
  if (other) return no('"' + other.name + '" ended for another reason (' + other.conclusion + ')');
  // Its restart would take the place of the newer run in their `concurrency` group and cancel that one.
  const newer = others.find((one) => one.run_number > run.run_number && one.head_branch === run.head_branch && one.head_repository?.id === run.head_repository?.id);
  if (newer) return no('a newer run took its place (' + newer.html_url + ')');
  return { restart: true, reason: 'no runner took ' + bad.map(({ name }) => name).join(', ') };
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
    return restartDecision({ run, attempt, jobs, others });
  };
  let decision = await decide();
  if (decision.restart && !dry) {
    // Longer each time: 2, 4, 6 and 8 minutes. Then it is asked again, as a newer run or a person may have come first.
    await sleep(attempt * 120_000);
    decision = await decide();
  }
  console.log(`Run ${id}, attempt ${attempt}: ${decision.restart ? (dry ? 'would be restarted' : 'restarting its failed jobs') : 'left as it is'}, as ${decision.reason}.`);
  if (decision.restart && !dry) await gh('--method', 'POST', `repos/${repo}/actions/runs/${id}/rerun-failed-jobs`);
}
