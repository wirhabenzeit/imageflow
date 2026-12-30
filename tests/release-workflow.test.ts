import assert from 'node:assert/strict';
import { readdir, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { parse } from 'yaml';

type Step = { name?: string; uses?: string; run?: string; with?: Record<string, unknown>; env?: Record<string, string> };
type Job = { 'runs-on'?: string; permissions?: Record<string, string>; concurrency?: { group: string; 'cancel-in-progress': boolean }; needs?: string | string[]; if?: string; environment?: string; env?: Record<string, string>; steps?: Step[] };
type Needs = Record<string, { result: string; outputs: Record<string, string> }>;
const jobs: Record<string, Job> = parse(await readFile('.github/workflows/release.yml', 'utf8')).jobs;
// The workflow is pushed by the owner, apart from the code (docs/development/native-release.md, The workflow).
const skip = jobs['sign-and-notarize-native'] ? false : 'the workflow has no job for the native app yet';
const results = ['success', 'failure', 'cancelled', 'skipped'], apps = ['electron', 'native', ''];

/** The `if:` of a job as a function. Only the few parts of GitHub's language that these conditions have are taken; a job it names has to be in `needs`, or GitHub gives nothing for it. */
function condition(name: string) {
  const job = jobs[name], needs = [job.needs ?? []].flat(), text = String(job.if).trim().replace(/^\$\{\{([\s\S]*)\}\}$/, '$1').trim();
  const parts: string[] = text.match(/needs\.[\w-]+\.(?:result|outputs\.\w+)|cancelled\(\)|'[\w-]*'|==|&&|\|\||[!()]|\S+/g) ?? [];
  const code = parts.map((part) => {
    const [, from, output] = /^needs\.([\w-]+)\.(?:result|outputs\.(\w+))$/.exec(part) ?? [];
    if (from) {
      assert.ok(needs.includes(from), name + ' does not need ' + from);
      return `needs[${JSON.stringify(from)}].${output ? 'outputs.' + output : 'result'}`;
    }
    assert.match(part, /^(cancelled\(\)|'[\w-]*'|==|&&|\|\||[!()])$/, name + ': ' + part);
    return part;
  }).join(' ');
  // Without one of its status functions GitHub adds success(), which is false as soon as any job further up was skipped.
  const hasStatus = parts.includes('cancelled()'), run = Function('needs', 'cancelled', 'return !!(' + code + ')');
  return { hasStatus, runs: (given: Needs, cancelled = false): boolean => run(given, () => cancelled) };
}
const job = (result: string, outputs: Record<string, string> = {}) => ({ result, outputs });

test('one app is built, and a draft needs every job of that app', { skip }, () => {
  for (const [name, app] of [['mac', 'electron'], ['build-native', 'native'], ['sign-and-notarize-native', 'native']]) {
    for (const given of apps) assert.equal(condition(name).runs({ version: job('success', { app: given }) }), given === app, name + ' for ' + given);
  }
  const { hasStatus, runs } = condition('draft');
  assert.ok(hasStatus);
  let count = 0;
  for (const cancelled of [false, true]) for (const app of apps) for (const version of results) for (const mac of results) for (const native of results) {
    const wanted = !cancelled && version === 'success' && (app === 'electron' ? mac === 'success' : app === 'native' && native === 'success');
    assert.equal(runs({ version: job(version, { app }), mac: job(mac), 'sign-and-notarize-native': job(native) }, cancelled), wanted, [app, cancelled, version, mac, native].join());
    count += 1;
  }
  assert.equal(count, 384);
});

test('publication needs the draft, and the feeds a release that was published', { skip }, () => {
  const publish = condition('publish'), refresh = condition('refresh-feeds');
  assert.ok(publish.hasStatus && refresh.hasStatus);
  for (const cancelled of [false, true]) for (const above of results) {
    for (const version of results) assert.equal(publish.runs({ version: job(version), draft: job(above) }, cancelled), !cancelled && version === 'success' && above === 'success', [cancelled, version, above].join());
    for (const published of ['true', 'false', '']) assert.equal(refresh.runs({ publish: job(above, { published }) }, cancelled), !cancelled && above === 'success' && published === 'true', [cancelled, above, published].join());
  }
});

test('the key of the updates is in two steps, and never beside a credential of Apple', { skip }, () => {
  const holders = Object.entries(jobs).flatMap(([name, { env, steps = [] }]) => {
    assert.doesNotMatch(JSON.stringify(env ?? {}), /secrets\./, name);
    return steps.filter((step) => JSON.stringify(step).includes('SPARKLE_ED_PRIVATE_KEY')).map((step) => [name, step.run, Object.keys(step.env ?? {}).join()]);
  });
  const job = 'sign-and-notarize-native';
  assert.deepEqual(holders, [[job, 'node mac/update-key.mjs check-private', 'SPARKLE_ED_PRIVATE_KEY'], [job, 'node mac/sign-update.mjs', 'SPARKLE_ED_PRIVATE_KEY']]);
  const steps = jobs[job].steps!, at = (text: string) => steps.findIndex(({ run }) => run?.includes(text));
  assert.ok(at('check-private') < at('credentials.mjs sign') && at('credentials.mjs notarize') < at('sign-update.mjs'));
});

test('the native app is built without a secret, and signed where no package is installed', { skip }, () => {
  const build = jobs['build-native'], sign = jobs['sign-and-notarize-native'], steps = sign.steps!;
  assert.equal(build.environment, undefined);
  assert.doesNotMatch(JSON.stringify(build), /secrets\./);
  assert.ok(build.steps!.some(({ run }) => run === 'npm ci'));
  assert.deepEqual([sign.environment, sign.needs], ['release', ['version', 'build-native']]);
  for (const { run = '', uses = '' } of steps) {
    assert.doesNotMatch(run, /\b(?:npm|npx|yarn|pnpm)\b|node_modules|mac\/(?:build|bundle)\.sh/);
    assert.doesNotMatch(uses, /cache/);
  }
  assert.ok(!steps.some((step) => step.with?.cache), 'no cache, which another job may have filled');
  // The app has programs of npm packages in it, so it is started when there is nothing left to take.
  const launch = steps.findIndex(({ run }) => run?.includes('checks/release.mjs')), last = steps.findLastIndex((step) => JSON.stringify(step).includes('secrets.'));
  assert.ok(last > 0 && launch > last && launch === steps.length - 1);
  // `draft` downloads every artifact with a name like this, and refuses files that are not of a release.
  const names = (job: Job) => job.steps!.filter(({ uses }) => uses?.startsWith('actions/upload-artifact')).map((step) => String(step.with?.name));
  assert.deepEqual([names(build).some((name) => name.startsWith('ImageFlow-release-')), names(sign).every((name) => name.startsWith('ImageFlow-release-'))], [false, true]);
  assert.ok(steps.some((step) => step.uses?.startsWith('actions/download-artifact') && step.with?.name === names(build)[0]));
});

// Two release lines (#794): the native app from main, 1.1.x from the maintenance branch. The same workflow files are on both branches, and a run takes those of its commit.
const { maintenanceBranch } = await import(pathToFileURL(resolve('scripts/release-app.mjs')).href) as { maintenanceBranch: string };
type Workflow = { name: string; permissions?: Record<string, string>; concurrency?: unknown; on: Record<string, { branches?: string[]; paths?: string[]; workflows?: string[]; types?: string[] } | null>; jobs: Record<string, Job & { uses?: string }> };
const workflows: Record<string, Workflow> = {}, texts: Record<string, string> = {};
for (const file of (await readdir('.github/workflows')).filter((name) => name.endsWith('.yml'))) {
  texts[file] = await readFile('.github/workflows/' + file, 'utf8');
  workflows[file] = parse(texts[file]);
}
const manifest = await readFile('package.json', 'utf8');
const branchCheck = 'node scripts/release-branch.mjs';

test('every job with the release credentials first requires the branch of the app, with the whole history', () => {
  let found = 0;
  for (const file of ['release.yml', 'upgrade-test.yml']) for (const [name, { environment, steps = [] }] of Object.entries(workflows[file].jobs)) {
    if (environment !== 'release') { assert.doesNotMatch(JSON.stringify(steps), /secrets\./, name); continue; }
    const check = steps.findIndex(({ run }) => run === branchCheck), secret = steps.findIndex((step) => JSON.stringify(step).includes('secrets.'));
    assert.ok(check > 0 && secret > check, file + ' ' + name);
    // Without the history no branch is fetched, and the check could not tell.
    assert.equal(steps.find(({ uses }) => uses?.startsWith('actions/checkout'))?.with?.['fetch-depth'], 0, file + ' ' + name);
    // Nothing of the checkout is installed or built before it.
    for (const { run = '' } of steps.slice(0, check)) assert.doesNotMatch(run, /\bnpm (?:ci|run|install)\b|\.sh\b/, file + ' ' + name);
    found += 1;
  }
  assert.equal(found, 3, 'mac, sign-and-notarize-native and the upgrade test');
  // Before the tag is compared, anything built and anything approved.
  const version = workflows['release.yml'].jobs.version.steps!;
  assert.equal(version.find(({ run }) => run)!.run, branchCheck);
  assert.equal(version[0].with?.['fetch-depth'], 0);
  // The upgrade test builds the Electron app from the checkout, so it asks for a version of it before the credentials too.
  const upgrade = workflows['upgrade-test.yml'].jobs.upgrade.steps!, electron = upgrade.findIndex(({ run }) => run === 'node scripts/release-app.mjs --require electron');
  assert.ok(electron > 0 && electron < upgrade.findIndex((step) => JSON.stringify(step).includes('secrets.')));
  for (const [file, text] of Object.entries(texts)) assert.doesNotMatch(text, /release-main/, file);
});

test('the packaged app and the checks run on both branches that release an app, and each branch has only versions of its app', () => {
  for (const file of ['packaged.yml', 'ci.yml']) assert.deepEqual(workflows[file].on.push?.branches, ['main', maintenanceBranch], file);
  // Before a Mac is asked for: a version of the other app fails on Linux.
  const { version, packaged } = workflows['packaged.yml'].jobs;
  assert.ok(version.steps!.some(({ run }) => run === branchCheck + ' --pushed'));
  assert.deepEqual([version['runs-on'], packaged.needs], ['ubuntu-latest', 'version']);
  // The workflows name the branch as the scripts do.
  let named = 0;
  for (const [file, text] of Object.entries(texts)) for (const [name] of text.matchAll(/maintenance\/[\w.*-]+/g)) {
    assert.equal(name, maintenanceBranch, file);
    named += 1;
  }
  assert.ok(named >= 3);
  // In a run that is started on the maintenance branch, the nightly suite leaves out the native app.
  assert.equal(workflows['desktop-full.yml'].jobs.native.if, `github.ref_name != '${maintenanceBranch}'`);
});

test('the packaged app takes a Mac by itself only when the version changed, and a newer build of a branch cancels the older', () => {
  const { on, concurrency, jobs: { version, packaged } } = workflows['packaged.yml'];
  assert.deepEqual([Object.keys(on), Object.keys(on.push!)], [['push', 'workflow_dispatch'], ['branches']]);
  // The version before the push is only there with the history.
  assert.equal(version.steps![0].with?.['fetch-depth'], 0);
  const compare = version.steps!.find(({ run }) => run === 'node scripts/version-changed.mjs')!;
  assert.deepEqual(compare.env, { EVENT_NAME: '${{ github.event_name }}', BEFORE_SHA: '${{ github.event.before }}' });
  assert.equal(packaged.if, "needs.version.outputs.build == 'true'");
  // Of the job: a push that changes only a dependency must not cancel the build of the version before it.
  assert.deepEqual([concurrency, packaged.concurrency], [undefined, { group: 'packaged-${{ github.ref }}', 'cancel-in-progress': true }]);
});

// A tag alone is enough: no other run has to exist, and what the Packaged app workflow checks is checked before the first signature.
test('a release asks for no other run, and runs the packaged checks before anything is signed', () => {
  const { version, mac, 'build-native': native, 'sign-and-notarize-native': sign } = workflows['release.yml'].jobs;
  assert.doesNotMatch(texts['release.yml'], /release-packaged|packaged\.yml|actions: read/);
  assert.deepEqual([version.permissions, workflows['release.yml'].permissions], [undefined, { contents: 'read' }]);
  const at = ({ steps }: Job, text: string) => { const found = steps!.findIndex(({ run }) => run?.includes(text)); assert.ok(found > 0, text); return found; };
  const packaged = workflows['packaged.yml'].jobs.packaged;
  for (const check of ['mac/checks/release.mjs', 'mac/checks/upgrade.mjs']) {
    at(packaged, check);
    // The archive is made of the app before a check ran, and is uploaded only when all passed.
    assert.ok(at(native, 'bash mac/build.sh --release') < at(native, 'ImageFlow-unsigned.tar.gz') && at(native, 'ImageFlow-unsigned.tar.gz') < at(native, check));
    assert.ok(at(native, check) < native.steps!.findIndex(({ uses }) => uses?.startsWith('actions/upload-artifact')));
  }
  // The build that is released is the one tested, not another one that the check would make.
  assert.ok(native.steps!.some(({ run }) => run === 'node mac/checks/release.mjs --built'));
  assert.deepEqual(sign.needs, ['version', 'build-native']);
  at(packaged, 'npm run test:packaged');
  assert.ok(at(mac, 'npm run package:mac') < at(mac, 'npm run test:packaged:existing') && at(mac, 'npm run test:packaged:existing') < at(mac, 'mac-credentials.mjs sign'));
  // No check may fail without failing its job.
  for (const text of [texts['release.yml'], texts['packaged.yml']]) assert.doesNotMatch(text, /continue-on-error/);
});

test('the release runs every test of a version commit itself, before anything is signed or uploaded', () => {
  const { mac, 'build-native': native } = workflows['release.yml'].jobs, steps = workflows['packaged.yml'].jobs.packaged.steps as (Step & { if?: string })[];
  // What the version commit runs for an app, but for how it chooses that and what only prepares the Mac.
  const prepares = /^(?:npm ci|brew install|node -e|node scripts\/release-app\.mjs$)/;
  const of = (app: string) => steps.filter((step) => !step.if || step.if === `steps.app.outputs.app == '${app}'`).flatMap(({ run }) => run && !prepares.test(run) ? run.trim().split('\n') : []);
  assert.deepEqual(of('native'), ['swift --version && xcrun --show-sdk-version', 'node scripts/mac-suites.mjs swift', 'node mac/checks/release.mjs', 'node mac/checks/upgrade.mjs']);
  assert.deepEqual(of('electron'), ['npm run test:packaged', 'node scripts/mac-suites.mjs desktop']);
  const at = ({ steps }: Job, line: string) => { const found = steps!.findIndex(({ run }) => run?.split('\n').some((one) => one.trim() === line)); assert.ok(found > 0, line); return found; };
  // The release checks its own build, not one that the check would make, and has `test:packaged` in its two halves.
  const upload = native.steps!.findIndex(({ uses }) => uses?.startsWith('actions/upload-artifact')), sign = mac.steps!.findIndex(({ run }) => run?.includes('mac-credentials.mjs sign'));
  for (const line of of('native')) assert.ok(at(native, line === 'node mac/checks/release.mjs' ? line + ' --built' : line) < upload, line);
  for (const line of of('electron').flatMap((one) => one === 'npm run test:packaged' ? ['npm run package:mac', 'npm run test:packaged:existing'] : one)) assert.ok(at(mac, line) < sign, line);
  assert.equal(JSON.parse(manifest).scripts['test:packaged'], 'npm run package:mac && npm run test:packaged:existing');
});

test('an Electron release takes one Mac and a native one two, and only those with credentials wait for the approval', () => {
  const all = Object.entries(workflows['release.yml'].jobs), macs = all.filter(([, one]) => one['runs-on'] !== 'ubuntu-latest').map(([name]) => name);
  assert.deepEqual(macs, ['mac', 'build-native', 'sign-and-notarize-native']);
  for (const [name, one] of all) assert.equal(one.environment === 'release', /secrets\./.test(JSON.stringify(one)), name);
});

test('the signed upgrade test in the Electron release is that of its own workflow, and comes before notarization', () => {
  assert.deepEqual(Object.keys(workflows['upgrade-test.yml'].on), ['workflow_dispatch']);
  const commands = (steps: Step[]) => steps.flatMap(({ run }) => run && /upgrade|sign-fixtures/.test(run) ? [run] : []);
  const steps = workflows['release.yml'].jobs.mac.steps!, wanted = commands(workflows['upgrade-test.yml'].jobs.upgrade.steps!);
  assert.equal(wanted.length, 6);
  assert.deepEqual(commands(steps), wanted);
  const at = (text: string) => steps.findIndex(({ run }) => run?.includes(text));
  // All that is built is built before a step has a certificate, but for the validation at the start.
  assert.ok(at('upgrade-fixtures.mjs build') < at('mac-credentials.mjs sign') && at('test-signed-upgrade.mjs') < at('mac-credentials.mjs notarize'));
  assert.equal((steps.find(({ run }) => run?.includes('untrust')) as Step & { if?: string }).if, 'always()');
});

test('the website and the feeds of both apps are published from main alone, whichever branch a release is tagged on', () => {
  const pages = workflows['pages.yml'], refresh = 'gh workflow run pages.yml --ref main';
  assert.deepEqual(pages.on.push?.branches, ['main']);
  // A release of either branch starts the publication on main, and so does the release workflow, whose own publication starts no release event.
  assert.equal(pages.jobs['release-refresh'].steps![0].run, refresh);
  assert.equal(workflows['release.yml'].jobs['refresh-feeds'].steps![0].run, refresh);
  // What is published is built from main, also in a run that was started elsewhere, and nothing is deployed from another branch.
  assert.match(String(pages.jobs.build.steps![0].with?.ref), /github\.sha \|\| 'main' \}\}$/);
  for (const name of ['deploy-cloudflare', 'deploy']) assert.match(String(pages.jobs[name].if), /github\.ref == 'refs\/heads\/main'/, name);
  for (const { uses = '', if: when } of pages.jobs.build.steps as (Step & { if?: string })[]) if (/upload-(?:pages-)?artifact/.test(uses)) assert.match(String(when), /github\.ref == 'refs\/heads\/main'/, uses);
  assert.deepEqual(pages.jobs.verify.needs, ['build', 'deploy-cloudflare', 'deploy']);
  // The feeds are made from the list of the published releases, by the version of each, so main needs no file of the maintenance branch for them.
  assert.match(texts['pages.yml'], /run: node scripts\/generate-update-feeds\.mjs \.build\/site/);
});
