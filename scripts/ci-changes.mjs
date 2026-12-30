// Decides which of the two suites that need a Mac a change needs: the desktop smoke tests and the Swift tests. `npm run test:pr` runs those (scripts/local-mac-tests.mjs), and
// the `check` job of CI says if their result is missing on a pull request (scripts/local-status-notice.mjs). The smoke tests take minutes and cannot tell a changed site page
// from a changed editor, so only changes that no desktop smoke script reads are skipped. Anything unexpected runs both: skipping is only for a known-safe diff.
import { appOfBranch } from './release-app.mjs';

const ignored = [
  /^site\//, /^spikes\//, /^notes\//,
  // The web viewer (viewer/README.md) is built and deployed on its own; the `check` job type checks it and runs its
  // unit tests. It imports the app's renderer, not the other way round, so a change under src/ still runs the job.
  /^viewer\//, /^tests\/viewer-[^/]+\.test\.ts$/,
  /^docs\/(?:decisions|benchmarks|performance|images)\//,
  /^docs\/(?:releasing|signing)\.md$/,
  /^(?:README|ASSETS)\.md$/, /^LICENSE$/,
  // Workflows and repository settings do not change the app, and no test on a developer's Mac runs them.
  /^\.(?:github|circleci)\//,
  // The native Mac app. The smoke scripts start the Electron app, and nothing in src/, desktop/ or scripts/ reads
  // mac/. Its Swift package has the Swift tests below; its web code is type checked by `npm run build` and tested by
  // the unit tests named here, both in the `check` job. So a change there does not wait for the smoke tests.
  /^mac\//, /^tests\/(?:mac|book-core)-[^/]+\.test\.ts$/,
];

export function desktopRelevant(files) {
  return files.length === 0 || files.some((file) => !ignored.some((pattern) => pattern.test(file)));
}

// package.json holds the commands of the native app's own runs (`test:mac`, `test:mac:headless`, `start:mac`) beside
// everything the smoke tests install and run. A change to those commands alone changes nothing that they read, so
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

// The native app's Swift package (`mac/ImageFlow.xctestplan`): its libraries hold a user's book, so every change
// to them is tested before it merges. Outside `mac/` its tests read the Electron app's template bundling and the
// installed esbuild, which the Swift template compiler must match. The same suite tests the helper that agents start
// (`mac/AgentHelper`, a package of its own that builds on this one). scripts/mac-suites.mjs has its steps and this file decides it.
// It also compiles the app (mac/build.sh), so what that reads counts as well.
const swiftFiles = [/^mac\/(?:Package\.(?:swift|resolved)$|Sources\/|Tests\/)/, /^mac\/(?:(?:build|bundle)\.sh|(?:identity|acknowledgements|update-key)\.mjs|Info\.plist|ImageFlow\.xctestplan)$/, /^mac\/(?:Config|entitlements|ImageFlow\.xcodeproj)\//, /^mac\/AgentHelper\/(?:Package\.(?:swift|resolved)$|Sources\/|Tests\/)/, /^desktop\/(?:project|template-library)\.ts$/, /^package-lock\.json$/,
  /^scripts\/(?:ci-changes|local-mac-tests|mac-suites)\.mjs$/];

export function swiftRelevant(files) {
  return files.length === 0 || files.some((file) => swiftFiles.some((pattern) => pattern.test(file)));
}

// The maintenance branch of 1.1 releases the Electron app alone. Its copy of `mac/` is what `main` had when the branch was made and is never built into a release, so
// no pull request for it needs that tested. `target` is the branch that the pull request is for.
export function nativeTested(target) {
  return appOfBranch(target ?? '') !== 'electron';
}

/**
 * The suites that a change needs, `{ swift, desktop }`. `git` runs a git command and returns what it prints. `base` is a commit, `target` the branch the change is for, and `head` a
 * commit, or undefined for the files as they are in the checkout. If git cannot tell what changed, both are needed.
 */
export function neededSuites({ git, base, head, target, read }) {
  const native = nativeTested(target);
  try {
    const lines = (...args) => git(...args).split('\n').filter(Boolean), start = git('merge-base', base, head ?? 'HEAD').trim();
    const files = lines('diff', '--name-only', start, ...(head ? [head] : [])).concat(head ? [] : lines('ls-files', '--others', '--exclude-standard'));
    let forDesktop = files;
    if (files.length > 1 && files.includes('package.json')) {
      const now = head ? git('show', head + ':package.json') : read('package.json');
      if (onlyMacScriptsDiffer(git('show', start + ':package.json'), now)) forDesktop = files.filter((file) => file !== 'package.json');
    }
    // No change at all needs nothing; `desktopRelevant` and `swiftRelevant` take an empty list for one that could not be read.
    return { swift: native && files.length > 0 && swiftRelevant(files), desktop: files.length > 0 && desktopRelevant(forDesktop), files: files.length };
  } catch (error) { return { swift: native, desktop: true, unread: error instanceof Error ? error.message : String(error) }; }
}
