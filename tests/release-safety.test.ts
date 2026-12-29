import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

const script = (name: string) => pathToFileURL(resolve('scripts', name + '.mjs')).href;
function capture(source: string) {
  const result = spawnSync(process.execPath, ['--input-type=module', '-e', `
    import assert from 'node:assert/strict';
    import { generateKeyPairSync } from 'node:crypto';
    import { validateReleaseSecrets, validateProvisioningProfile } from ${JSON.stringify(script('release-secrets'))};
    import { publishRelease } from ${JSON.stringify(script('release-publish'))};
    import { findRelease, publishDraft } from ${JSON.stringify(script('release-draft'))};
    import { retryBookRefresh } from ${JSON.stringify(script('ui-actions'))};
    import { verifyReleaseBranch } from ${JSON.stringify(script('release-branch'))};
    import { withMacCredentials, runCredentialChild } from ${JSON.stringify(script('mac-credentials'))};
    const key = generateKeyPairSync('ec', { namedCurve: 'prime256v1' }).privateKey.export({ type: 'pkcs8', format: 'pem' });
    const secrets = {
      APPLE_SIGNING_IDENTITY: 'Developer ID Application: Test (TEAM)', APPLE_CERTIFICATE_PASSWORD: 'test-password',
      APPLE_CERTIFICATE_P12_BASE64: Buffer.from('test certificate').toString('base64'),
      APPLE_API_KEY_BASE64: Buffer.from(key).toString('base64'), APPLE_API_KEY_ID: 'EXAMPLE123', APPLE_API_ISSUER: 'test-issuer',
    };
    ${source}
  `], { encoding: 'utf8', timeout: 20000 });
  assert.equal(result.status, 0, result.stderr);
  return result;
}
function check(source: string) { capture(source); }

test('signing child output remains visible when the child exits unsuccessfully', () => {
  const result = capture(`
    await assert.rejects(runCredentialChild(['-e', "process.stdout.write('submission progress\\\\n'); process.stderr.write('signing diagnostic\\\\n'); process.exitCode = 23"]), /exited with code 23/);
  `);
  assert.match(result.stdout, /submission progress/);
  assert.match(result.stderr, /signing diagnostic/);
});

test('cancellation preserves child output and waits for exit before credential cleanup can run', () => {
  const result = capture(`
    const { mkdtemp, access, readFile, rm } = await import('node:fs/promises');
    const { tmpdir } = await import('node:os');
    const { join } = await import('node:path');
    const folder = await mkdtemp(join(tmpdir(), 'imageflow-child-cancel-'));
    const ready = join(folder, 'ready'), stopped = join(folder, 'stopped');
    const controller = new AbortController();
    const source = "const fs = require('node:fs'); const [ready, stopped] = process.argv.slice(1); process.on('SIGTERM', () => setTimeout(() => { fs.writeFileSync(stopped, 'closed'); process.stdout.write('child stopped', () => process.exit(0)); }, 80)); process.stdout.write('submission started'); fs.writeFileSync(ready, 'ready'); setInterval(() => {}, 1000);";
    const child = runCredentialChild(['-e', source, ready, stopped], { signal: controller.signal });
    const rejected = assert.rejects(child, { name: 'AbortError' });
    try {
      let started = false;
      for (let attempt = 0; attempt < 500; attempt++) {
        started = await access(ready).then(() => true, () => false);
        if (started) break;
        await new Promise(resolve => setTimeout(resolve, 10));
      }
      assert.ok(started, 'Child must start before cancellation');
      controller.abort();
      await rejected;
      assert.equal(await readFile(stopped, 'utf8'), 'closed', 'Child must finish before the operation rejects');
    } finally {
      controller.abort();
      await child.catch(() => {});
      await rm(folder, { recursive: true, force: true });
    }
  `);
  assert.match(result.stdout, /submission started/);
  assert.match(result.stdout, /child stopped/);
});

test('release preflight rejects empty or invalid API keys before any file or build operation', () => check(`
  validateReleaseSecrets(secrets);
  for (const value of [undefined, '', String.fromCharCode(32, 10, 32)]) {
    assert.throws(() => validateReleaseSecrets({ ...secrets, APPLE_API_KEY_BASE64: value }), /APPLE_API_KEY_BASE64 is required and must not be empty/);
  }
  assert.throws(() => validateReleaseSecrets({ ...secrets, APPLE_API_KEY_BASE64: '%%%%' }), /APPLE_API_KEY_BASE64 must contain valid base64/);
  assert.throws(() => validateReleaseSecrets({ ...secrets, APPLE_API_KEY_BASE64: Buffer.from('invalid PEM').toString('base64') }), /must decode to a valid P-256 private key/);
`));

test('a tag that will be published is not signed without the provisioning profile; rehearsals and local builds may be', () => check(`
  const profile = Buffer.from('test profile').toString('base64');
  for (const tag of ['v1.0.0', 'v1.2.3', 'v1.0.0-beta.31']) {
    const env = { ...secrets, GITHUB_REF_TYPE: 'tag', GITHUB_REF_NAME: tag };
    assert.equal(validateProvisioningProfile({ ...env, APPLE_PROVISIONING_PROFILE_BASE64: profile }), true);
    for (const value of [undefined, '', String.fromCharCode(32, 10)]) {
      assert.throws(() => validateProvisioningProfile({ ...env, APPLE_PROVISIONING_PROFILE_BASE64: value }), /APPLE_PROVISIONING_PROFILE_BASE64 is required and must not be empty.*has no iCloud/);
    }
    assert.throws(() => validateProvisioningProfile({ ...env, APPLE_PROVISIONING_PROFILE_BASE64: '%%%%' }), /must contain valid base64/);
  }
  // Rehearsal and other experimental tags stay drafts; a branch run or a local build is not a release.
  for (const env of [{ GITHUB_REF_TYPE: 'tag', GITHUB_REF_NAME: 'v0.1.0-test.1' }, { GITHUB_REF_TYPE: 'tag', GITHUB_REF_NAME: 'v1.0.0-rc.1' },
    { GITHUB_REF_TYPE: 'branch', GITHUB_REF_NAME: 'v1.0.0' }, {}]) assert.equal(validateProvisioningProfile({ ...secrets, ...env }), false);
  // The six signing and notarization secrets are validated as before, with or without the profile.
  validateReleaseSecrets(secrets);
`));

test('transient source retries depend on codes and remain bounded when wording changes', () => check(`
  let calls = 0, waits = 0;
  const result = await retryBookRefresh(async () => {
    calls++;
    if (calls === 1) return { code: 'BOOK_BUSY', error: 'Completely different wording' };
    if (calls === 2) return { value: { diagnostics: [{ code: 'source-changed' }] } };
    return { value: { diagnostics: [{ code: 'source-unavailable' }] } };
  }, async () => { waits++; }, { delay: 0 });
  assert.equal(calls, 3); assert.equal(waits, 2);
  assert.equal(result.value.diagnostics[0].code, 'source-unavailable');
  calls = 0;
  await retryBookRefresh(async () => { calls++; return { error: 'ImageFlow is finishing another operation in this book.' }; }, async () => {}, { delay: 0 });
  assert.equal(calls, 1, 'Message text alone must never trigger retry');
  calls = 0;
  const busy = await retryBookRefresh(async () => { calls++; return { code: 'BOOK_BUSY', error: 'Busy' }; }, async () => {}, { attempts: 2, delay: 0 });
  assert.equal(calls, 2); assert.equal(busy.code, 'BOOK_BUSY');
`));

test('release lookup errors, partial pagination and duplicate drafts never trigger creation', () => check(`
  let commands = 0;
  const execute = async () => { commands++; throw new Error('Unexpected write'); };
  const options = { tag: 'v1.2.3', prerelease: false, files: ['one.zip', 'two.dmg'] };
  for (const status of [401, 403, 429, 500, 503]) {
    await assert.rejects(publishDraft(options, async () => ({ status }), execute), new RegExp('Release lookup failed with HTTP ' + status));
  }
  await assert.rejects(publishDraft(options, async () => { throw new Error('Network timeout'); }, execute), /Network timeout/);
  await assert.rejects(publishDraft(options, async () => ({ status: 200, body: null }), execute), /Invalid release-lookup response/);
  await assert.rejects(publishDraft(options, async path => path.includes('/tags/') ? { status: 404 } : { status: 503 }, execute), /Draft lookup failed with HTTP 503/);
  await assert.rejects(publishDraft(options, async path => {
    if (path.includes('/tags/')) return { status: 404 };
    if (path.endsWith('page=1')) return { status: 200, body: Array.from({ length: 100 }, () => ({ tag_name: 'other' })) };
    return { status: 500 };
  }, execute), /Draft lookup failed with HTTP 500/);
  await assert.rejects(publishDraft(options, async path => path.includes('/tags/') ? { status: 404 } : { status: 200, body: [{ tag_name: 'v1.2.3', draft: true }, { tag_name: 'v1.2.3', draft: true }] }, execute), /Multiple releases already use/);
  assert.equal(commands, 0);
`));

test('only confirmed absence creates a draft; an existing draft is reused and published releases are rejected', () => check(`
  const options = { tag: 'v1.2.3-test.1', prerelease: true, files: ['one.zip', 'two.dmg'] };
  for (const existing of [false, true]) {
    const calls = [];
    const request = async path => path.includes('/tags/') ? { status: 404 } : { status: 200, body: existing ? [{ tag_name: options.tag, draft: true }] : [] };
    const execute = async (command, args) => {
      calls.push(args);
      return { stdout: JSON.stringify({ isDraft: true, url: 'https://example.invalid/draft', assets: [{ name: 'one.zip' }, { name: 'two.dmg' }] }) };
    };
    await publishDraft(options, request, execute);
    assert.equal(calls[0][1], existing ? 'upload' : 'create');
    if (!existing) for (const flag of ['--draft', '--verify-tag', '--generate-notes', '--prerelease']) assert.ok(calls[0].includes(flag));
  }
  await assert.rejects(publishDraft(options, async () => ({ status: 200, body: { tag_name: options.tag, draft: false } }), async () => { throw new Error('Unexpected write'); }), /Refusing to modify a published release/);
`));

test('stable and beta publication follows the existing latest-release policy', () => check(`
  for (const [version, stable, expectedPrerelease, expectedLatest] of [
    ['1.0.0', false, false, true], ['1.0.0', true, false, true],
    ['1.0.0-beta.7', false, false, true], ['1.1.0-beta.1', true, true, false],
  ]) {
    const calls = []; let edited = false;
    const execute = async (command, args) => {
      calls.push(args);
      if (args[1] === 'edit') edited = true;
      return { stdout: JSON.stringify({ isDraft: !edited, url: 'release', assets: [
        { name: 'ImageFlow-' + version + '-mac-arm64.zip', size: 100 },
        { name: 'ImageFlow-' + version + '-arm64.dmg', size: 200 },
      ] }) };
    };
    const result = await publishRelease({ tag: 'v' + version, version, prerelease: version.includes('-') },
      async () => ({ status: 200, body: stable ? [{ tag_name: 'v1.0.0', draft: false }] : [{ tag_name: 'v1.0.0-beta.6', draft: false }] }), execute);
    assert.equal(result.published, true);
    const edit = calls.find(args => args[1] === 'edit');
    assert.ok(edit.includes('--draft=false'));
    assert.ok(edit.includes('--prerelease=' + expectedPrerelease));
    assert.ok(edit.includes('--latest=' + expectedLatest));
  }
`));

test('publication stops for incomplete assets and rehearsal tags remain private', () => check(`
  for (const version of ['1.0.0', '1.0.0-beta.7', '1.0.0-test.1']) {
    let writes = 0;
    const options = { tag: 'v' + version, version, prerelease: version.includes('-') };
    const execute = async (command, args) => {
      if (args[1] === 'edit') writes++;
      return { stdout: JSON.stringify({ isDraft: true, url: 'draft', assets: [
        { name: 'ImageFlow-' + version + '-mac-arm64.zip', size: 100 },
        { name: 'ImageFlow-' + version + '-arm64.dmg', size: 200 },
      ] }) };
    };
    await assert.rejects(publishRelease(options, async () => ({ status: 500 }), async () => ({ stdout: JSON.stringify({ isDraft: true, assets: [] }) })), /Missing release asset/);
    if (version.endsWith('test.1')) {
      const result = await publishRelease(options, async () => { throw new Error('Unexpected lookup'); }, execute);
      assert.equal(result.published, false);
    } else if (options.prerelease) {
      await assert.rejects(publishRelease(options, async () => ({ status: 503 }), execute), /Cannot determine/);
    }
    assert.equal(writes, 0);
  }
`));

test('publication rejects published releases and incomplete stable-release lookups without editing', () => check(`
  const version = '1.1.0-beta.1';
  const options = { tag: 'v' + version, version, prerelease: true };
  let writes = 0;
  const execute = isDraft => async (command, args) => {
    if (args[1] === 'edit') writes++;
    return { stdout: JSON.stringify({ isDraft, assets: [
      { name: 'ImageFlow-' + version + '-mac-arm64.zip', size: 100 },
      { name: 'ImageFlow-' + version + '-arm64.dmg', size: 200 },
    ] }) };
  };
  await assert.rejects(publishRelease(options, async () => { throw new Error('Unexpected lookup'); }, execute(false)), /Refusing to modify/);
  await assert.rejects(publishRelease(options, async path => path.endsWith('page=1')
    ? { status: 200, body: Array.from({ length: 100 }, () => ({ tag_name: 'v1.0.0-beta.1', draft: false })) }
    : { status: 503 }, execute(true)), /Cannot determine/);
  assert.equal(writes, 0);
`));

test('a release is tagged on the branch of its app: the native app on origin/main, 1.1.x on the maintenance branch, and neither on the other or on an unmerged one', () => check(`
  const { mkdtemp, writeFile, rm } = await import('node:fs/promises');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const { execFileSync } = await import('node:child_process');
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-branch-test-'));
  const git = (...args) => execFileSync('git', args, { cwd: folder, stdio: 'pipe' });
  const commit = message => git('-c', 'user.name=Release Test', '-c', 'user.email=release-test@example.invalid', 'commit', '--allow-empty', '-m', message);
  const publish = branch => git('update-ref', 'refs/remotes/origin/' + branch, 'HEAD');
  const native = { version: '1.2.0' }, repair = { version: '1.1.1' }, verify = given => verifyReleaseBranch(folder, given);
  const onMain = /1\\.2\\.0 is the native app, which is released from main\\. The tagged commit must be on origin\\/main/;
  const onMaintenance = /1\\.1\\.1 is the Electron app, which is released from maintenance\\/1\\.1\\. The tagged commit must be on origin\\/maintenance\\/1\\.1/;
  try {
    git('init', '-b', 'main'); commit('Before the branches part'); publish('main');
    assert.equal(await verify(native), 'main');
    // Without the maintenance branch no 1.1.x is released at all, also from main.
    await assert.rejects(verify(repair), /Could not verify the tagged commit against origin\\/maintenance\\/1\\.1\\. The branch has to exist/);
    publish('maintenance/1.1');
    // What both branches have is of both.
    assert.equal(await verify(repair), 'maintenance/1.1');
    commit('Only on main'); publish('main');
    await verify(native);
    await assert.rejects(verify(repair), onMaintenance);
    await assert.rejects(verify({ version: '1.1.0-test.1' }), /must be on origin\\/maintenance\\/1\\.1/);
    git('switch', '-c', 'unmerged'); commit('Unmerged');
    await assert.rejects(verify(native), onMain);
    await assert.rejects(verify(repair), onMaintenance);
    git('switch', '-c', 'maintenance/1.1', 'refs/remotes/origin/maintenance/1.1'); commit('Only on the maintenance branch');
    await assert.rejects(verify(repair), onMaintenance, 'not pushed there yet');
    publish('maintenance/1.1');
    await verify(repair);
    await assert.rejects(verify(native), onMain);
    await assert.rejects(verify({ version: '1.2.1-beta.1' }), /must be on origin\\/main/);
    // The tag of the run and package.json are of one app, and without a version given it is that of package.json.
    await verify({ ...repair, tag: 'v1.1.1' });
    await assert.rejects(verify({ ...repair, tag: 'v1.2.0' }), /Tag v1\\.2\\.0 and package\\.json version 1\\.1\\.1 are not of the same app/);
    await assert.rejects(verify({ ...repair, tag: 'docs' }), /not of the same app/);
    await writeFile(join(folder, 'package.json'), JSON.stringify({ version: '1.1.2' }));
    assert.equal(await verify(), 'maintenance/1.1');
    await writeFile(join(folder, 'package.json'), JSON.stringify({ version: '1.2.0' }));
    await assert.rejects(verify(), onMain);
  } finally { await rm(folder, { recursive: true, force: true }); }
`));

test('signing credentials exist only inside their operation and API key files exist only for notarization', () => check(`
  const { mkdtemp, writeFile, readFile, access, readdir, rm, stat } = await import('node:fs/promises');
  const { tmpdir } = await import('node:os');
  const { join, dirname } = await import('node:path');
  for (const [mode, failRestore] of [['sign', false], ['notarize', false], ['notarize', true]]) {
    const folder = await mkdtemp(join(tmpdir(), 'imageflow-credential-test-'));
    const previous = ['/example/Work Space.keychain-db', '/example/System.keychain'];
    let list = [...previous], database;
    const execute = async (command, args) => {
      assert.equal(command, 'security');
      if (args[0] === 'list-keychains') {
        if (args.includes('-s')) {
          const next = args.slice(args.indexOf('-s') + 1);
          if (failRestore && database && !next.includes(database)) throw new Error('Restore failed: ' + secrets.APPLE_CERTIFICATE_PASSWORD);
          list = next;
        }
        return { stdout: list.map(path => '    ' + JSON.stringify(path)).join('\\n') };
      }
      if (args[0] === 'create-keychain') { database = args.at(-1); await writeFile(database, 'test db'); }
      if (args[0] === 'import') await access(args[1]);
      if (args[0] === 'delete-keychain') await rm(args[1]);
      return { stdout: '', stderr: '' };
    };
    try {
      await withMacCredentials({ mode, env: secrets, temporary: folder, execute }, async env => {
        assert.equal(env.APPLE_CERTIFICATE_PASSWORD, undefined);
        assert.equal(env.APPLE_CERTIFICATE_P12_BASE64, undefined);
        assert.equal(env.APPLE_API_KEY_BASE64, undefined);
        await access(env.APPLE_SIGNING_KEYCHAIN);
        await assert.rejects(access(join(dirname(database), 'identity.p12')), { code: 'ENOENT' });
        if (mode === 'notarize') {
          assert.equal(await readFile(env.APPLE_API_KEY, 'utf8'), key);
          assert.equal((await stat(env.APPLE_API_KEY)).mode & 0o077, 0);
        } else assert.equal(env.APPLE_API_KEY, undefined);
        throw new Error('Test operation failed');
      }).then(() => assert.fail('Expected failure'), error => {
        assert.match(error.message, failRestore ? /Could not fully clean up temporary signing credentials/ : /Test operation failed/);
        assert.ok(!String(error.errors).includes(secrets.APPLE_CERTIFICATE_PASSWORD), 'Cleanup errors must not expose credential values');
      });
      if (!failRestore) assert.deepEqual(list, previous);
      assert.deepEqual(await readdir(folder), []);
    } finally { await rm(folder, { recursive: true, force: true }); }
  }
`));
