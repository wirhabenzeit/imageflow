// The tests that need a Mac. This is the only list of their steps in CI: the version commits (packaged.yml), the releases (release.yml), the nightly run (desktop-full.yml)
// and `npm run test:pr` (scripts/local-mac-tests.mjs) all run it. The `test:mac:*` commands of package.json run single parts of it by hand.
//
//   node scripts/mac-suites.mjs swift      the Swift packages, and that the app and its in-app tests compile. Leaves .build/mac/ImageFlow.app and, but on a hosted Mac, the release build
//   node scripts/mac-suites.mjs nightly    what a pull request leaves out: the Swift tests with nothing skipped, whether an archive of Xcode is the release build, and the in-app tests
import { spawnSync } from 'node:child_process';
import { readdirSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';

const xcodebuild = (plan, action) => `xcodebuild -project mac/ImageFlow.xcodeproj -scheme ImageFlow -testPlan ${plan} -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode/development ${action}`;

/** `minutes`: after which `npm run test:pr` gives a suite up. On a hosted Mac the time limit of the job does that. `nightly`: not one that `npm run test:pr` runs. */
export const suites = {
  swift: { minutes: 45, env: {}, steps: [
    // The type checks of the pages. The app gets pages that its own build makes (mac/web/build.mjs).
    'npm run build',
    // One build of the app, of its in-app tests, which sit behind `#if canImport(ImageFlow)`, and of the package's tests, which are then run, several classes at once.
    xcodebuild('ImageFlowApp', '-quiet build-for-testing'),
    xcodebuild('ImageFlow', 'test-without-building'),
    // What a future iPad app would share still builds without AppKit.
    'node mac/check-ios.mjs',
    // The helper that agents start is a package of its own, so that the app's package needs no MCP SDK.
    'swift test --package-path mac/AgentHelper',
    // The app with the optimizer that a release is built with.
    'bash mac/build.sh',
    // The app as users get it compiles other code (`IMAGEFLOW_RELEASE`), which nothing else builds before a tag. A release and a version commit on a hosted Mac have built it already.
    '[ -n "$GITHUB_ACTIONS" ] || bash mac/build.sh --release',
  ] },
  nightly: { nightly: true, env: {}, steps: [
    'npm run build',
    'TEST_RUNNER_IMAGEFLOW_FULL_TESTS=1 ' + xcodebuild('ImageFlow', 'test'),
    'node mac/check-ios.mjs',
    'swift test --package-path mac/AgentHelper',
    // The app as users get it, as the script makes it and as an archive of Xcode, which is to be the same one, and the checks of a release on the archive. A version commit runs them on
    // the other one.
    'bash mac/build.sh',
    'node mac/checks/archive.mjs',
    'node mac/checks/release.mjs --built .build/mac-archive/ImageFlow.app',
    // Last: they start the app, which the other steps do not need.
    xcodebuild('ImageFlowApp', '-maximum-parallel-testing-workers 4 test'),
  ] },
};

/** xcodebuild names the tests that failed, but with several classes at once not what they said: that is only in the result bundle, which a hosted Mac takes with it. */
function printFailures() {
  const logs = fileURLToPath(new URL('../.build/xcode/development/Logs/Test/', import.meta.url));
  try {
    const newest = readdirSync(logs).filter((name) => name.endsWith('.xcresult')).sort().at(-1);
    const { stdout } = spawnSync('xcrun', ['xcresulttool', 'get', 'test-results', 'summary', '--path', logs + newest], { encoding: 'utf8' });
    for (const { testName, targetName, failureText } of JSON.parse(stdout).testFailures ?? []) console.error(`\n${targetName} ${testName}:\n  ${failureText.replaceAll('\n', '\n  ')}`);
  } catch (error) {
    console.error('What the failed tests said could not be read: ' + error.message);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [name, ...more] = process.argv.slice(2);
  if (!Object.hasOwn(suites, name ?? '') || more.length) { console.error('Usage: node scripts/mac-suites.mjs ' + Object.keys(suites).join('|')); process.exit(2); }
  const { env, steps } = suites[name];
  for (const step of steps) {
    console.log('\n$ ' + step);
    const { status } = spawnSync('bash', ['-c', step], { cwd: fileURLToPath(new URL('../', import.meta.url)), env: { ...process.env, ...env }, stdio: 'inherit' });
    if (status !== 0) {
      if (step.includes('xcodebuild ')) printFailures();
      console.error('Failed: ' + step);
      process.exit(1);
    }
  }
}
