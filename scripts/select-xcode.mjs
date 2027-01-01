// The Xcode that builds a release: which one is said in mac/xcode.json alone, and it moves only when somebody changes that file.
// The jobs on a hosted Mac run on the image it names (tests/release-workflow.test.ts compares them, as `runs-on` cannot read a file), and run this before anything is built:
// it has the steps after it use that Xcode (`DEVELOPER_DIR`), and fails if the image does not have exactly that one. mac/checks/release.mjs then asks the built app which one it was.
//   node scripts/select-xcode.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { appendFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import pinned from '../mac/xcode.json' with { type: 'json' };

export { pinned };

/** What Xcode writes into the Info.plist of an app that it builds: 26.6 is 2660, and 26.4.1 is 2641. */
export function builtWith({ xcode, build, sdk }) {
  const [major, minor = '0', patch = '0'] = xcode.split('.');
  return { DTXcode: major.padStart(2, '0') + minor + patch, DTXcodeBuild: build, DTSDKName: sdk };
}

/** The answer of `xcodebuild -version` is of this Xcode. */
export function isPinned(answer, { xcode, build } = pinned) {
  return answer.trim().split(/\s*\n\s*/).join() === `Xcode ${xcode},Build version ${build}`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const DEVELOPER_DIR = `/Applications/Xcode_${pinned.xcode}.app/Contents/Developer`;
  const answer = execFileSync('xcodebuild', ['-version'], { encoding: 'utf8', env: { ...process.env, DEVELOPER_DIR } });
  assert.ok(isPinned(answer), `mac/xcode.json names Xcode ${pinned.xcode} (${pinned.build}), and this Mac has: ${answer}`);
  if (process.env.GITHUB_ENV) appendFileSync(process.env.GITHUB_ENV, `DEVELOPER_DIR=${DEVELOPER_DIR}\n`);
  console.log(answer.trim());
}
