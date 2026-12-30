// The two suites of tests that need a Mac. This is the only list of their steps: the version commits (packaged.yml), the releases (release.yml) and `npm run test:pr`
// (scripts/local-mac-tests.mjs) all run it.
//
//   node scripts/mac-suites.mjs swift      the Swift packages, and that the app and its in-app tests compile. Leaves dist/ and .build/mac/ImageFlow.app
//   node scripts/mac-suites.mjs desktop    the desktop smoke tests of the Electron app, with its windows visible
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const xcodebuild = (plan, action) => `xcodebuild -project mac/ImageFlow.xcodeproj -scheme ImageFlow -testPlan ${plan} -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode/development CODE_SIGNING_ALLOWED=NO ${action}`;

/** `minutes`: after which `npm run test:pr` gives a suite up. On a hosted Mac the time limit of the job does that. */
export const suites = {
  swift: { minutes: 45, env: {}, steps: [
    // The editor in the app (Contents/Resources/editor) is dist/, without which mac/bundle.sh only warns in a development build: the app would be compiled, but not whole.
    'npm run build',
    // One build of the app, of its in-app tests, which sit behind `#if canImport(ImageFlow)`, and of the package's tests, which are then run, several classes at once.
    xcodebuild('ImageFlowApp', '-quiet build-for-testing'),
    xcodebuild('ImageFlow', 'test-without-building'),
    // The helper that agents start is a package of its own, so that the app's package needs no MCP SDK.
    'swift test --package-path mac/AgentHelper',
    // The app with the optimizer that a release is built with.
    'bash mac/build.sh',
  ] },
  // A script that fails is run once more (scripts/run-smokes.mjs).
  desktop: { minutes: 20, env: { IMAGEFLOW_HIDE_WINDOW: '1', SMOKE_RETRIES: '1' }, steps: ['npm run test:desktop:smoke -- --visible'] },
};

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [name, ...more] = process.argv.slice(2);
  if (!Object.hasOwn(suites, name ?? '') || more.length) { console.error('Usage: node scripts/mac-suites.mjs ' + Object.keys(suites).join('|')); process.exit(2); }
  const { env, steps } = suites[name];
  for (const step of steps) {
    console.log('\n$ ' + step);
    const { status } = spawnSync('bash', ['-c', step], { cwd: fileURLToPath(new URL('../', import.meta.url)), env: { ...process.env, ...env }, stdio: 'inherit' });
    if (status !== 0) { console.error('Failed: ' + step); process.exit(1); }
  }
}
