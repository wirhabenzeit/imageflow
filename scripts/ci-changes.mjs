// Decides whether a pull request needs the macOS desktop smoke job. The job takes minutes of a hosted Mac and cannot
// tell a changed site page from a changed editor, so only changes that no desktop smoke script reads are skipped.
//
//   node scripts/ci-changes.mjs
// Reads EVENT_NAME, BASE_SHA and HEAD_SHA (set by ci.yml) and writes `desktop=true|false` and `swift=true|false` to
// $GITHUB_OUTPUT. Anything unexpected (a push, a missing base, a failed diff) runs the jobs: skipping is only for a
// known-safe diff.
import { execFileSync } from 'node:child_process';
import { appendFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

const ignored = [
  /^site\//, /^spikes\//, /^notes\//,
  // The web viewer (viewer/README.md) is built and deployed on its own; the `check` job type checks it and runs its
  // unit tests. It imports the app's renderer, not the other way round, so a change under src/ still runs the job.
  /^viewer\//, /^tests\/viewer-[^/]+\.test\.ts$/,
  /^docs\/(?:decisions|benchmarks|performance|images)\//,
  /^docs\/(?:releasing|signing)\.md$/,
  /^(?:README|ASSETS)\.md$/, /^LICENSE$/,
  // Other workflows and repository settings do not change the app. ci.yml defines this job, so it stays relevant.
  /^\.github\/(?!workflows\/ci\.yml$)/,
  // The native Mac app. The smoke scripts start the Electron app, and nothing in src/, desktop/ or scripts/ reads
  // mac/. Its Swift package has the `swift` job below; its service is type checked by `npm run build` and tested by
  // the unit tests named here, both in the `check` job. So a change there waits for no second hosted Mac.
  /^mac\//, /^tests\/(?:mac|book-core)-[^/]+\.test\.ts$/,
];

export function desktopRelevant(files) {
  return files.length === 0 || files.some((file) => !ignored.some((pattern) => pattern.test(file)));
}

// The native app's Swift package (`swift test --package-path mac`) reads nothing outside `mac/`: its libraries hold a
// user's book, so every change to them is tested before it merges. ci.yml defines the job and this file decides it.
const swiftFiles = [/^mac\/(?:Package\.(?:swift|resolved)$|Sources\/|Tests\/)/, /^\.github\/workflows\/ci\.yml$/, /^scripts\/ci-changes\.mjs$/];

export function swiftRelevant(files) {
  return files.length === 0 || files.some((file) => swiftFiles.some((pattern) => pattern.test(file)));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { EVENT_NAME, BASE_SHA, HEAD_SHA } = process.env;
  let relevant = true, swift = true;
  if (EVENT_NAME === 'pull_request' && BASE_SHA && HEAD_SHA) {
    try {
      const files = execFileSync('git', ['diff', '--name-only', BASE_SHA + '...' + HEAD_SHA], { encoding: 'utf8' }).split('\n').filter(Boolean);
      relevant = desktopRelevant(files);
      swift = swiftRelevant(files);
      console.log(`${files.length} changed file(s); desktop smoke tests ${relevant ? 'needed' : 'skipped (no change they read)'}; Swift tests ${swift ? 'needed' : 'skipped (nothing in the Swift package changed)'}.`);
    } catch (error) {
      console.log('Could not list the changed files (' + (error instanceof Error ? error.message : error) + '); running the desktop and Swift jobs.');
    }
  } else console.log('Not a pull request; running the desktop and Swift jobs.');
  if (process.env.GITHUB_OUTPUT) await appendFile(process.env.GITHUB_OUTPUT, 'desktop=' + relevant + '\nswift=' + swift + '\n');
}
