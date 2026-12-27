import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { parse } from 'yaml';

type Step = { name?: string; run?: string; env?: Record<string, string> };
type Job = { needs?: string | string[]; if?: string; env?: Record<string, string>; steps?: Step[] };
type Needs = Record<string, { result: string; outputs: Record<string, string> }>;
const jobs: Record<string, Job> = parse(await readFile('.github/workflows/release.yml', 'utf8')).jobs;
// The workflow is pushed by the owner, apart from the code (docs/development/native-release.md, The workflow).
const skip = jobs['mac-native'] ? false : 'the workflow has no job for the native app yet';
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
  for (const [name, app] of [['mac', 'electron'], ['upgrade-test', 'electron'], ['mac-native', 'native']]) {
    for (const given of apps) assert.equal(condition(name).runs({ version: job('success', { app: given }) }), given === app, name + ' for ' + given);
  }
  const { hasStatus, runs } = condition('draft');
  assert.ok(hasStatus);
  let count = 0;
  for (const cancelled of [false, true]) for (const app of apps) for (const version of results) for (const mac of results) for (const upgrade of results) for (const native of results) {
    const wanted = !cancelled && version === 'success' && (app === 'electron' ? mac === 'success' && upgrade === 'success' : app === 'native' && native === 'success');
    assert.equal(runs({ version: job(version, { app }), mac: job(mac), 'upgrade-test': job(upgrade), 'mac-native': job(native) }, cancelled), wanted, [app, cancelled, version, mac, upgrade, native].join());
    count += 1;
  }
  assert.equal(count, 1536);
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
  assert.deepEqual(holders, [['mac-native', 'node mac/update-key.mjs check-private', 'SPARKLE_ED_PRIVATE_KEY'], ['mac-native', 'node mac/sign-update.mjs', 'SPARKLE_ED_PRIVATE_KEY']]);
  const steps = jobs['mac-native'].steps!, at = (text: string) => steps.findIndex(({ run }) => run?.includes(text));
  assert.ok(at('check-private') < at('npm ci') && at('credentials.mjs notarize') < at('sign-update.mjs'));
});
