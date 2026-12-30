// Whether the pushed commits changed the version in package.json: the Packaged app workflow asks on Linux before it asks for a hosted Mac (packaged.yml).
//
//   node scripts/version-changed.mjs
// Reads EVENT_NAME and BEFORE_SHA (the commit the branch had before the push) and writes `build=true|false` to $GITHUB_OUTPUT. A run started by hand builds. So does a
// push whose earlier package.json cannot be read: only a version that is known to be the same is skipped.
import { execFileSync } from 'node:child_process';
import { appendFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

/** `before` and `after` are the texts of package.json; `before` is undefined if there is none to compare with. */
export function versionChanged(before, after) {
  try { return JSON.parse(before).version !== JSON.parse(after).version; } catch { return true; }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { EVENT_NAME, BEFORE_SHA } = process.env;
  const at = (commit) => execFileSync('git', ['show', commit + ':package.json'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  let build = true;
  if (EVENT_NAME === 'push') {
    let before;
    // The first push of a branch has zeros here, and a rewritten one a commit that may be gone: then the parent of the commit counts.
    for (const commit of [BEFORE_SHA, 'HEAD^1']) if (before === undefined && commit && !/^0+$/.test(commit)) try { before = at(commit); } catch { /* the next one */ }
    build = versionChanged(before, at('HEAD'));
  }
  console.log(build ? 'The packaged app is built and tested.' : 'The version is the same as before: no packaged app is built.');
  if (process.env.GITHUB_OUTPUT) await appendFile(process.env.GITHUB_OUTPUT, 'build=' + build + '\n');
}
