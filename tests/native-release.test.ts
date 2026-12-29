import assert from 'node:assert/strict';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { nativeAppAssets } from '../src/update-feed';

// Loaded as they are: bundled into this file, each would take itself for the script that was started.
const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { identityHash } = await load('scripts/mac-signing-identity.mjs');
const { refusePublished } = await load('mac/credentials.mjs');
const { notarize } = await load('mac/notarize.mjs');
const { nativeMacArtifactPaths } = await load('scripts/mac-paths.mjs');

const [a, b, c] = ['A', 'B', 'C'].map((letter) => letter.repeat(40));
const name = 'Developer ID Application: Zoë Möller (TEAM123456)';

test('the signing certificate is found by its whole name, and used by its hash', () => {
  const listed = (...lines: [string, string][]) => lines.map(([hash, title], index) => `  ${index + 1}) ${hash} "${title}"`).join('\n') + `\n     ${lines.length} valid identities found\n`;
  const others: [string, string][] = [[b, 'Apple Development: Zoë Möller (TEAM123456)'], [c, name + ' 2']];
  assert.equal(identityHash(listed(...others, [a, name]), name), a);
  assert.equal(identityHash(listed([a, name.normalize('NFD')]), name), a, 'however the letters are composed');
  assert.equal(identityHash(listed([a, name], [a, name]), name), a, 'the same certificate in two keychains');
  assert.throws(() => identityHash(listed([a, name], [b, name]), name), /2 certificates/);
  assert.throws(() => identityHash(listed(...others), name), /No valid identity/);
  assert.throws(() => identityHash('     0 valid identities found\n', name), /No valid identity/);
});

test('the native app is not signed for a tag that would be published', () => {
  for (const tag of ['v1.1.0', 'v1.1.0-beta.8']) assert.throws(() => refusePublished({ GITHUB_REF_NAME: tag }), /bridging release is missing.*handover\.mjs/);
  for (const tag of ['v1.1.0-test.1', undefined]) refusePublished({ GITHUB_REF_NAME: tag });
});

test('the files of a release have the names that the feed looks for', () => {
  assert.deepEqual(nativeMacArtifactPaths('/root', '1.2.0'), Object.fromEntries(Object.entries(nativeAppAssets('1.2.0')).map(([kind, file]) => [kind, '/root/out/' + file])));
});

/** What was run to notarize a file, without `xcrun`. `answers`: what each command says, by its name; an array has one for each time. */
async function notarized(options: Record<string, string>, answers: Record<string, unknown>) {
  const ran: string[][] = [];
  const execute = async (command: string, args: string[]) => {
    const own = command === 'xcrun' ? args : [command, ...args], name = command === 'xcrun' ? args[1] : command;
    ran.push(own);
    const all = answers[name], answer = Array.isArray(all) ? all.shift() : all;
    if (answer instanceof Error) throw answer;
    return { stdout: answer === undefined ? '' : JSON.stringify(answer), stderr: '' };
  };
  const failure: Error | undefined = await notarize(options, execute, async () => {}).then(() => undefined, (error: Error) => error);
  return { ran, failure };
}
const failed = (stdout: string, stderr: string) => Object.assign(new Error('Command failed: xcrun notarytool --key-id SECRET'), { code: 1, stdout, stderr });

test('the app and the disk image are notarized and stapled with the tools of Xcode', async () => {
  const key = { appleApiKey: '/k.p8', appleApiKeyId: 'ID', appleApiIssuer: 'ISSUER' }, accepted = { submit: { id: '1', status: 'Accepted' } };
  const app = await notarized({ appPath: '/a/ImageFlow.app', ...key }, accepted);
  assert.equal(app.failure, undefined);
  const [zipped, sent, stapled] = app.ran, archive = zipped.at(-1)!;
  assert.deepEqual([zipped[0], zipped.at(-2), archive.endsWith('.zip')], ['ditto', '/a/ImageFlow.app', true]);
  assert.deepEqual(sent, ['notarytool', 'submit', archive, '--key', '/k.p8', '--key-id', 'ID', '--issuer', 'ISSUER', '--wait', '--output-format', 'json']);
  assert.deepEqual(stapled, ['stapler', 'staple', '/a/ImageFlow.app']);
  const image = await notarized({ appPath: '/a/ImageFlow.dmg', keychainProfile: 'mine' }, accepted);
  assert.deepEqual(image.ran, [['notarytool', 'submit', '/a/ImageFlow.dmg', '--keychain-profile', 'mine', '--wait', '--output-format', 'json'], ['stapler', 'staple', '/a/ImageFlow.dmg']]);
});

test('what Apple refuses is not stapled, and the error says why without the credentials', async () => {
  const image = { appPath: '/a/ImageFlow.dmg', appleApiKey: '/k.p8', appleApiKeyId: 'SECRET', appleApiIssuer: 'ISSUER' };
  // notarytool ends with 0 for a file that is invalid.
  for (const submit of [{ id: '1', status: 'Invalid' }, failed('{"id":"1","status":"Invalid"}', '')]) {
    const { ran, failure } = await notarized(image, { submit, log: { issues: ['The binary is not signed.'] } });
    assert.match(failure!.message, /Invalid[\s\S]*The binary is not signed/);
    assert.deepEqual(ran.map((args) => args[1]), ['submit', 'log']);
  }
  const offline = await notarized(image, { submit: failed('', 'No network') });
  assert.match(offline.failure!.message, /gave no answer[\s\S]*No network/);
  assert.doesNotMatch(offline.failure!.message, /SECRET/);
  // The ticket is not there at once.
  const accepted = { id: '1', status: 'Accepted' };
  assert.equal((await notarized(image, { submit: accepted, staple: [failed('', 'Error 65'), undefined] })).failure, undefined);
  const never = await notarized(image, { submit: accepted, staple: failed('', 'Error 65') });
  assert.match(never.failure!.message, /could not be stapled[\s\S]*Error 65/);
  assert.equal(never.ran.filter(([name]) => name === 'stapler').length, 5);
});
