// Warns on a pull request that needs tests on a Mac (scripts/ci-changes.mjs) but has no green result of them on its last commit (scripts/local-mac-tests.mjs). The `check` job of
// ci.yml runs this last. It never fails: the tests may still be running, and somebody who merges sees the statuses. Imports no package.
//
//   node scripts/local-status-notice.mjs
// Needs the merge commit of the pull request with its first parent checked out, and GH_TOKEN (statuses: read), GH_REPO, HEAD_SHA and TARGET_BRANCH.
import { execFileSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { neededSuites } from './ci-changes.mjs';
import { contextOf } from './local-mac-tests.mjs';

/** The lines to print. `statuses` are the latest of each context on the commit, or undefined if they could not be read. */
export function notices(needed, statuses) {
  if (!statuses) return [];
  return ['swift', 'desktop'].filter((suite) => needed[suite]).flatMap((suite) => {
    const context = contextOf(suite), state = statuses.find((status) => status.context === context)?.state;
    return state === 'success' ? [] : [`::warning title=${context} is ${state ? 'not green' : 'missing'}::This change needs the ${suite === 'swift' ? 'Swift tests' : 'desktop smoke tests'}, which run on no hosted Mac. `
      + 'Run "npm run test:pr" on a Mac with this commit checked out and pushed; it posts the result here (docs/development/testing.md).'];
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { GH_REPO: repo, HEAD_SHA: sha, TARGET_BRANCH: target } = process.env;
  const run = (command, args) => execFileSync(command, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 1 << 26 });
  try {
    const needed = neededSuites({ git: (...args) => run('git', args), base: 'HEAD^1', head: 'HEAD', target });
    const { statuses } = needed.swift || needed.desktop ? JSON.parse(run('gh', ['api', `repos/${repo}/commits/${sha}/status?per_page=100`])) : { statuses: [] };
    const lines = notices(needed, statuses);
    console.log(lines.length ? lines.join('\n') : 'No local Mac test is missing.');
  } catch { console.log('The statuses of the commit could not be read.'); }
}
