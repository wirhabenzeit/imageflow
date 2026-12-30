// Stops a release, before approval and credential access, unless the tagged commit is in the history of the branch that releases this app: `main` for the native app
// (1.2 and later), the maintenance branch for the Electron app (1.1.x). A tag on the other branch, or on a branch that was never merged, is refused. So is a 1.1.x from
// `main`, however its package.json got that version: `main` holds only what the native app is built from.
//
//   node scripts/release-branch.mjs             the checked-out commit, for the version in package.json; in a run for a tag, that tag has to be of the same app
//   node scripts/release-branch.mjs --pushed    for a run on a branch (GITHUB_REF_NAME): fails if that branch releases the other app than package.json says
//
// The rule about apps and branches is in scripts/release-app.mjs. This runs where the release credentials are, so it imports no package.
import { execFile } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { pathToFileURL } from 'node:url';
import { appOfBranch, appOfTag, appOfVersion, branchOfApp } from './release-app.mjs';

const execute = promisify(execFile);
const named = (app) => app === 'native' ? 'the native app' : 'the Electron app';

/** The branch that `version` is released from. With `tag`, the tag that the run is for, both have to be of one app: the tag names the release, package.json decides what is built. */
export function releaseBranch(version, tag) {
  const app = appOfVersion(version);
  if (tag !== undefined && appOfTag(tag) !== app) throw new Error('Tag ' + tag + ' and package.json version ' + version + ' are not of the same app.');
  return { app, branch: branchOfApp(app) };
}

export async function verifyReleaseBranch(cwd = process.cwd(), { version, tag } = {}) {
  version ??= JSON.parse(await readFile(join(cwd, 'package.json'), 'utf8')).version;
  const { app, branch } = releaseBranch(version, tag), remote = 'origin/' + branch, of = 'ImageFlow ' + version + ' is ' + named(app) + ', which is released from ' + branch + '. ';
  try {
    await execute('git', ['rev-parse', '--verify', 'refs/remotes/' + remote + '^{commit}'], { cwd });
    await execute('git', ['merge-base', '--is-ancestor', 'HEAD', 'refs/remotes/' + remote], { cwd });
  } catch (error) {
    if (error.code === 1) throw new Error(of + 'The tagged commit must be on ' + remote + ' before release.');
    throw new Error(of + 'Could not verify the tagged commit against ' + remote + '. The branch has to exist, and to be fetched with full history.', { cause: error });
  }
  console.log(of + 'The tagged commit is on ' + remote + '.');
  return branch;
}

/** Throws if `branch` releases one app and `version` is of the other. A branch that releases nothing may have any version. */
export function requireVersionOfBranch(branch, version) {
  const app = appOfBranch(branch);
  if (app && app !== appOfVersion(version)) throw new Error('ImageFlow ' + version + ' is ' + named(appOfVersion(version)) + ', but ' + branch + ' releases ' + named(app) + '. Its releases are tagged on ' + branchOfApp(appOfVersion(version)) + '.');
  return app;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { GITHUB_REF_TYPE: type, GITHUB_REF_NAME: name } = process.env;
  if (process.argv[2] === '--pushed') {
    const { version } = JSON.parse(await readFile(new URL('../package.json', import.meta.url), 'utf8'));
    const app = type === 'branch' ? requireVersionOfBranch(name, version) : undefined;
    console.log(app ? name + ' releases ' + named(app) + ', as ImageFlow ' + version + ' is.' : 'This run is for no branch that releases an app.');
  } else await verifyReleaseBranch(process.cwd(), { tag: type === 'tag' ? name : undefined });
}
