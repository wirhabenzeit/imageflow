// Decides whether a pull request needs the macOS desktop smoke job. The job takes minutes of a hosted Mac and cannot
// tell a changed site page from a changed editor, so only changes that no desktop smoke script reads are skipped.
//
//   node scripts/ci-changes.mjs
// Reads EVENT_NAME, BASE_SHA, HEAD_SHA and TARGET_BRANCH (set by ci.yml) and writes `desktop=true|false` and `swift=true|false` to
// $GITHUB_OUTPUT. Anything unexpected (a push, a missing base, a failed diff) runs the jobs: skipping is only for a
// known-safe diff.
import { execFileSync } from 'node:child_process';
import { appendFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { appOfBranch } from './release-app.mjs';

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
  // mac/. Its Swift package has the `swift` job below; its web code is type checked by `npm run build` and tested by
  // the unit tests named here, both in the `check` job. So a change there waits for no second hosted Mac.
  /^mac\//, /^tests\/(?:mac|book-core)-[^/]+\.test\.ts$/,
];

export function desktopRelevant(files) {
  return files.length === 0 || files.some((file) => !ignored.some((pattern) => pattern.test(file)));
}

// package.json holds the commands of the native app's own runs (`test:mac`, `test:mac:headless`, `start:mac`) beside
// everything the desktop job installs and runs. A change to those commands alone changes nothing that job reads, so
// it is taken out of the list; any other difference, or a file that cannot be read, leaves package.json in.
const macScript = /^(?:test|start):mac(?::|$)/;

export function onlyMacScriptsDiffer(before, after) {
  try {
    const rest = (text) => {
      const manifest = JSON.parse(text);
      manifest.scripts = Object.fromEntries(Object.entries(manifest.scripts ?? {}).filter(([name]) => !macScript.test(name)));
      return JSON.stringify(manifest);
    };
    return rest(before) === rest(after);
  } catch {
    return false;
  }
}

// The native app's Swift package (`swift test --package-path mac`): its libraries hold a user's book, so every change
// to them is tested before it merges. Outside `mac/` its tests read the Electron app's template bundling and the
// installed esbuild, which the Swift template compiler must match. The same job tests the helper that agents start
// (`mac/AgentHelper`, a package of its own that builds on this one). ci.yml defines the job and this file decides it.
// The job also compiles the app (mac/build.sh), so what that reads counts as well.
const swiftFiles = [/^mac\/(?:Package\.(?:swift|resolved)$|Sources\/|Tests\/)/, /^mac\/(?:(?:build|bundle)\.sh|(?:identity|acknowledgements|update-key)\.mjs|Info\.plist)$/, /^mac\/(?:Config|entitlements|ImageFlow\.xcodeproj)\//, /^mac\/AgentHelper\/(?:Package\.(?:swift|resolved)$|Sources\/|Tests\/)/, /^desktop\/(?:project|template-library)\.ts$/, /^package-lock\.json$/,
  /^\.github\/workflows\/ci\.yml$/, /^scripts\/ci-changes\.mjs$/];

export function swiftRelevant(files) {
  return files.length === 0 || files.some((file) => swiftFiles.some((pattern) => pattern.test(file)));
}

// The maintenance branch of 1.1 releases the Electron app alone. Its copy of `mac/` is what `main` had when the branch was made and is never built into a release, so
// neither a push to it nor a pull request for it waits for a hosted Mac to test that. `target` is the branch that was pushed, or that the pull request is for.
export function nativeTested(target) {
  return appOfBranch(target ?? '') !== 'electron';
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { EVENT_NAME, BASE_SHA, HEAD_SHA, TARGET_BRANCH } = process.env;
  let relevant = true, swift = true;
  if (EVENT_NAME === 'pull_request' && BASE_SHA && HEAD_SHA) {
    try {
      const files = execFileSync('git', ['diff', '--name-only', BASE_SHA + '...' + HEAD_SHA], { encoding: 'utf8' }).split('\n').filter(Boolean);
      let desktopFiles = files;
      if (files.length > 1 && files.includes('package.json')) {
        const base = execFileSync('git', ['merge-base', BASE_SHA, HEAD_SHA], { encoding: 'utf8' }).trim();
        const at = (commit) => execFileSync('git', ['show', commit + ':package.json'], { encoding: 'utf8' });
        if (onlyMacScriptsDiffer(at(base), at(HEAD_SHA))) desktopFiles = files.filter((file) => file !== 'package.json');
      }
      relevant = desktopRelevant(desktopFiles);
      swift = swiftRelevant(files);
      console.log(`${files.length} changed file(s); desktop smoke tests ${relevant ? 'needed' : 'skipped (no change they read)'}; Swift tests ${swift ? 'needed' : 'skipped (nothing in the Swift package changed)'}.`);
    } catch (error) {
      console.log('Could not list the changed files (' + (error instanceof Error ? error.message : error) + '); running the desktop and Swift jobs.');
    }
  } else console.log('Not a pull request; running the desktop and Swift jobs.');
  if (!nativeTested(TARGET_BRANCH)) {
    swift = false;
    console.log(TARGET_BRANCH + ' releases the Electron app alone; Swift tests skipped.');
  }
  if (process.env.GITHUB_OUTPUT) await appendFile(process.env.GITHUB_OUTPUT, 'desktop=' + relevant + '\nswift=' + swift + '\n');
}
