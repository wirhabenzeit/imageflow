// The Electron app that hands over to the native one (mac/checks/handover.mjs) is built from its own branch: a temporary worktree, in which the branch's own scripts run with what its lock file names.
// Nothing of it is kept, and no signed bridge is stored anywhere.
import { spawn } from 'node:child_process';
import { access } from 'node:fs/promises';
import { join, resolve } from 'node:path';

const place = resolve('.build/bridge');
const run = (program, args, options = {}) => new Promise((done, failed) => {
  const job = spawn(program, args, { stdio: 'inherit', ...options });
  job.once('error', failed);
  job.once('exit', (code) => code === 0 ? done() : failed(new Error([program, ...args].join(' ') + ' exited ' + code)));
});
const exists = (path) => access(path).then(() => true, () => false);

/** Also what a run that was killed left. Its certificate is still trusted then, and only its own folder says which one that is. */
async function clear() {
  if (await exists(join(place, '.build/upgrade-test/tls.crt'))) await run(process.execPath, ['scripts/upgrade-fixtures.mjs', 'untrust'], { cwd: place });
  if (await exists(place)) await run('git', ['worktree', 'remove', '--force', place]);
  await run('git', ['worktree', 'prune']);
}

/** The folder of the bridge's checkout, and what removes it. One that is given with `path` is used as it stands, and stays. */
export async function bridgeCheckout({ path, ref = 'origin/maintenance/1.1' }) {
  if (path) {
    for (const [part, make] of [['scripts/upgrade-fixtures.mjs', 'It has to be a checkout of maintenance/1.1'], ['node_modules', 'Run npm ci there'], ['dist/index.html', 'Run npm run build there']]) {
      if (!await exists(join(path, part))) throw new Error(`${path} has no ${part}. ${make}.`);
    }
    return { folder: resolve(path), remove: async () => {} };
  }
  await clear();
  const [, remote, branch] = /^(origin)\/(.+)$/.exec(ref) ?? [];
  if (remote) await run('git', ['fetch', '--no-tags', remote, `+refs/heads/${branch}:refs/remotes/${remote}/${branch}`]);
  try {
    await run('git', ['worktree', 'add', '--detach', place, ref]);
    await run('npm', ['ci', '--no-audit', '--no-fund'], { cwd: place });
    await run('npm', ['run', 'build'], { cwd: place });
  } catch (error) { await clear(); throw error; }
  return { folder: place, remove: clear };
}
