import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { defaultSettings } from '../src/settings';
import { SettingsStore } from '../desktop/settings';

test('old app import preferences migrate without losing appearance or window size', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  await writeFile(file, JSON.stringify({ appearance: 'dark', importMode: 'link', newBookSize: { width: 800, height: 600 } }));
  const store = new SettingsStore(file);
  await store.load();
  assert.deepEqual(store.value, { appearance: 'dark', automaticUpdates: true, updateChannel: 'stable', newBookSize: { width: 800, height: 600 } });
  await store.update({ appearance: 'light' });
  assert.equal('importMode' in JSON.parse(await readFile(file, 'utf8')), false);
  await assert.rejects(() => store.update({ importMode: 'link' }), /Invalid app settings/);
});

test('the removed folder for downloaded books is ignored, whatever it holds, and costs the other settings nothing', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const saved = { appearance: 'dark', automaticUpdates: false, updateChannel: 'beta', newBookSize: { width: 800, height: 600 }, agentAccess: true,
    keepOriginals: false, syncAutomatically: false, sync: { kind: 'icloud' }, syncBooksUnchosen: true };
  for (const booksFolder of ['/Users/someone/Books', null, 7]) {
    await writeFile(file, JSON.stringify({ ...saved, booksFolder }));
    const store = new SettingsStore(file);
    await store.load();
    assert.deepEqual(store.value, saved);
    await store.update({ appearance: 'light' });
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { ...saved, appearance: 'light' });
    await assert.rejects(store.update({ booksFolder: '/tmp' }), /Invalid app settings/);
  }
});

test('the set-up of sync is kept with its backend, validated, and goes with it', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const setup = '0f0e0d0c-0b0a-4908-8706-050403020100';
  const store = new SettingsStore(file);
  await store.update({ syncSetup: setup });
  assert.equal(store.value.syncSetup, undefined, 'nothing without a backend');
  await store.update({ sync: { kind: 'icloud' }, syncSetup: setup });
  await store.update({ appearance: 'dark' });
  const reopened = new SettingsStore(file);
  await reopened.load();
  assert.equal(reopened.value.syncSetup, setup);
  await assert.rejects(reopened.update({ syncSetup: 'yes' }), /Invalid sync setting/);
  await reopened.update({ sync: null });
  assert.equal(reopened.value.syncSetup, undefined);
});

test('automatic update preference is validated and survives reload and unrelated changes', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const store = new SettingsStore(file);
  await store.load();
  assert.equal(store.value.automaticUpdates, true);
  await store.update({ automaticUpdates: false });
  await store.update({ appearance: 'dark' });
  const reopened = new SettingsStore(file);
  await reopened.load();
  assert.equal(reopened.value.automaticUpdates, false);
  assert.equal(reopened.value.appearance, 'dark');
  await assert.rejects(store.update({ automaticUpdates: 'false' }), /Invalid automatic update/);
  assert.equal(store.value.automaticUpdates, false);
});

test('channel preference defaults safely, persists explicit opt-in, and rejects unknown channels', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-channel-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const store = new SettingsStore(file); await store.load();
  assert.equal(store.value.updateChannel, 'stable');
  await store.update({ updateChannel: 'beta' });
  const reopened = new SettingsStore(file); await reopened.load();
  assert.equal(reopened.value.updateChannel, 'beta');
  await assert.rejects(store.update({ updateChannel: 'nightly' }), /Invalid update channel/);
  await store.update({ updateChannel: 'stable' });
  assert.equal(store.value.updateChannel, 'stable');
});


test('a beta installation defaults to Beta while an explicit Stable preference survives it', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-beta-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const betaDefaults = { ...defaultSettings, updateChannel: 'beta' as const };
  const store = new SettingsStore(file, betaDefaults); await store.load();
  assert.equal(store.value.updateChannel, 'beta');
  await store.update({ updateChannel: 'stable' });
  const reopened = new SettingsStore(file, betaDefaults); await reopened.load();
  assert.equal(reopened.value.updateChannel, 'stable');
});

test('agent access is remembered across reloads and only stored while on', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-agents-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const store = new SettingsStore(file);
  await store.load();
  assert.equal(store.value.agentAccess, undefined);
  await store.update({ agentAccess: true });
  await store.update({ appearance: 'dark' });
  const reopened = new SettingsStore(file);
  await reopened.load();
  assert.equal(reopened.value.agentAccess, true);
  await reopened.update({ agentAccess: false });
  assert.equal('agentAccess' in JSON.parse(await readFile(file, 'utf8')), false);
  await assert.rejects(store.update({ agentAccess: 'yes' }), /Invalid agent access/);
});

test('a stored setting for the removed faster book updates is dropped, not a reason to reset the others', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-updates-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  await writeFile(file, JSON.stringify({ appearance: 'dark', automaticUpdates: true, updateChannel: 'beta', fasterBookUpdates: false }));
  const store = new SettingsStore(file);
  await store.load();
  assert.equal(store.value.appearance, 'dark');
  assert.equal('fasterBookUpdates' in store.value, false);
  await assert.rejects(store.update({ fasterBookUpdates: false }), /Invalid app settings/);
});

test('a sync backend this version cannot read leaves sync off and keeps the other settings', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  await writeFile(file, JSON.stringify({ appearance: 'dark', automaticUpdates: false, updateChannel: 'beta', sync: { kind: 'later', where: 'x' } }));
  const warn = t.mock.method(console, 'warn', () => {});
  const store = new SettingsStore(file); await store.load();
  assert.equal(warn.mock.callCount(), 1);
  assert.deepEqual(store.value, { appearance: 'dark', automaticUpdates: false, updateChannel: 'beta' });
  await writeFile(file, JSON.stringify({ appearance: 'dark', automaticUpdates: false, updateChannel: 'beta', sync: { kind: 'folder', path: '/Volumes/Sync' } }));
  const readable = new SettingsStore(file); await readable.load();
  assert.deepEqual(readable.value.sync, { kind: 'folder', path: '/Volumes/Sync' });
});

test('settings a newer version added are kept in the file and cost the known settings nothing', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const later = { pageTurn: 'slide', library: { sort: 'date', folders: ['/Volumes/Books'] } };
  await writeFile(file, JSON.stringify({ appearance: 'dark', automaticUpdates: false, updateChannel: 'stable', agentAccess: true, ...later, importMode: 'link' }));
  const warn = t.mock.method(console, 'warn', () => {});
  const store = new SettingsStore(file); await store.load();
  assert.equal(warn.mock.callCount(), 0, 'a later setting is not a fault');
  assert.deepEqual(store.value, { appearance: 'dark', automaticUpdates: false, updateChannel: 'stable', agentAccess: true });
  await store.update({ newBookSize: { width: 800, height: 600 } });
  assert.deepEqual(JSON.parse(await readFile(file, 'utf8')),
    { appearance: 'dark', automaticUpdates: false, updateChannel: 'stable', agentAccess: true, newBookSize: { width: 800, height: 600 }, ...later });
  assert.equal('pageTurn' in store.value, false, 'what this version does not know stays out of its settings');
  // A window still may not write a setting this version does not know, nor one that was removed.
  await assert.rejects(store.update({ pageTurn: 'fade' }), /Invalid app settings/);
  await assert.rejects(store.update({ importMode: 'link' }), /Invalid app settings/);
  const reopened = new SettingsStore(file); await reopened.load();
  await reopened.update({ appearance: 'light' });
  assert.deepEqual(JSON.parse(await readFile(file, 'utf8')).library, later.library, 'kept through every later write');
});

test('a value this version cannot read keeps its default, leaves the others alone and stays in the file until it is set here', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  await writeFile(file, JSON.stringify({ appearance: 'sepia', automaticUpdates: false, updateChannel: 'nightly', newBookSize: { width: 800, height: 600 }, keepOriginals: false }));
  const warn = t.mock.method(console, 'warn', () => {});
  const store = new SettingsStore(file); await store.load();
  assert.equal(warn.mock.callCount(), 2);
  assert.deepEqual(store.value, { appearance: 'system', automaticUpdates: false, updateChannel: 'stable', newBookSize: { width: 800, height: 600 }, keepOriginals: false });
  await store.update({ automaticUpdates: true });
  const written = JSON.parse(await readFile(file, 'utf8'));
  assert.equal(written.appearance, 'sepia');
  assert.equal(written.updateChannel, 'nightly');
  await store.update({ appearance: 'dark' });
  assert.equal(JSON.parse(await readFile(file, 'utf8')).appearance, 'dark', 'a value set here replaces the one that was kept');
});

test('a sync backend of a later kind stays in the file with its set-up until sync is decided here', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const setup = '0f0e0d0c-0b0a-4908-8706-050403020100';
  const later = { sync: { kind: 'later', where: 'x' }, syncSetup: setup };
  await writeFile(file, JSON.stringify({ appearance: 'dark', automaticUpdates: true, updateChannel: 'stable', ...later }));
  t.mock.method(console, 'warn', () => {});
  const store = new SettingsStore(file); await store.load();
  assert.equal(store.value.sync, undefined);
  assert.equal(store.value.syncSetup, undefined);
  await store.update({ appearance: 'light' });
  await store.update({ syncSetup: setup, syncBooksUnchosen: null });
  assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { appearance: 'light', automaticUpdates: true, updateChannel: 'stable', ...later });
  await store.update({ sync: null });
  assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { appearance: 'light', automaticUpdates: true, updateChannel: 'stable' });
});

test('a settings file that is not an object leaves the defaults', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const warn = t.mock.method(console, 'warn', () => {});
  for (const content of ['[1]', 'null', '{ "appearance": ']) {
    await writeFile(file, content);
    const store = new SettingsStore(file); await store.load();
    assert.deepEqual(store.value, defaultSettings);
  }
  assert.equal(warn.mock.callCount(), 3);
});

test('the update channel is stored only once it was chosen, and follows the running version until then', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-channel-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const betaDefaults = { ...defaultSettings, updateChannel: 'beta' as const };
  // A beta build writes other settings (a window resize is enough) without recording a channel.
  const beta = new SettingsStore(file, betaDefaults); await beta.load();
  await beta.update({ newBookSize: { width: 800, height: 600 } });
  await beta.update({ automaticUpdates: false });
  assert.equal(beta.value.updateChannel, 'beta');
  assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { appearance: 'system', automaticUpdates: false, newBookSize: { width: 800, height: 600 } });
  // The same profile under a final release, and under a later beta again.
  const final = new SettingsStore(file, defaultSettings, true); await final.load();
  assert.equal(final.value.updateChannel, 'stable');
  const later = new SettingsStore(file, betaDefaults); await later.load();
  assert.equal(later.value.updateChannel, 'beta');
  // Chosen once, it is stored and survives unrelated writes and reloads, whatever the build.
  await later.update({ updateChannel: 'beta' });
  await later.update({ appearance: 'dark' });
  assert.equal(JSON.parse(await readFile(file, 'utf8')).updateChannel, 'beta');
  const reopened = new SettingsStore(file); await reopened.load();
  assert.equal(reopened.value.updateChannel, 'beta');
  await reopened.update({ appearance: 'light' });
  assert.equal(JSON.parse(await readFile(file, 'utf8')).updateChannel, 'beta');
});

test('the first final release drops the Beta that betas stored unasked, once, and keeps a Beta chosen after it', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-channel-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const betaDefaults = { ...defaultSettings, updateChannel: 'beta' as const };
  const stored = { appearance: 'dark', automaticUpdates: true, updateChannel: 'beta', newBookSize: { width: 800, height: 600 } };
  await writeFile(file, JSON.stringify(stored));
  // Later betas and development builds (which default to Stable) leave it: only a final release graduates.
  for (const defaults of [betaDefaults, defaultSettings]) {
    const store = new SettingsStore(file, defaults); await store.load();
    assert.equal(store.value.updateChannel, 'beta');
    await store.update({ appearance: 'dark' });
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), stored);
  }
  const final = new SettingsStore(file, defaultSettings, true); await final.load();
  assert.deepEqual(final.value, { ...stored, updateChannel: 'stable' });
  // Nothing was written yet, so a second launch finds the same file and does the same.
  const again = new SettingsStore(file, defaultSettings, true); await again.load();
  assert.equal(again.value.updateChannel, 'stable');
  await again.update({ appearance: 'light' });
  assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { appearance: 'light', automaticUpdates: true, newBookSize: { width: 800, height: 600 }, updateChannelGraduated: true });
  // Beta chosen on the final release stays through its restarts, through the betas it brings and the next final release.
  await again.update({ updateChannel: 'beta' });
  for (const [defaults, finalRelease] of [[defaultSettings, true], [betaDefaults, false], [defaultSettings, true]] as const) {
    const store = new SettingsStore(file, defaults, finalRelease); await store.load();
    assert.equal(store.value.updateChannel, 'beta');
    await store.update({ appearance: 'dark' });
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { appearance: 'dark', automaticUpdates: true, newBookSize: { width: 800, height: 600 }, updateChannel: 'beta', updateChannelGraduated: true });
  }
  await assert.rejects(again.update({ updateChannelGraduated: false }), /Invalid app settings/);
});

test('a Beta chosen on a beta build with this rule survives the final release it leads to', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-channel-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  const betaDefaults = { ...defaultSettings, updateChannel: 'beta' as const };
  // A fresh beta installation, and one upgraded from a beta that stored Beta unasked: choosing in Settings marks both.
  for (const before of [undefined, { appearance: 'system', automaticUpdates: true, updateChannel: 'beta' }]) {
    await rm(file, { force: true });
    if (before) await writeFile(file, JSON.stringify(before));
    const beta = new SettingsStore(file, betaDefaults); await beta.load();
    await beta.update({ updateChannel: 'stable' });
    await beta.update({ updateChannel: 'beta' });
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { appearance: 'system', automaticUpdates: true, updateChannel: 'beta', updateChannelGraduated: true });
    const final = new SettingsStore(file, defaultSettings, true); await final.load();
    assert.equal(final.value.updateChannel, 'beta');
  }
});

test('an answer to the sync question that this version does not know is kept', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  await writeFile(file, JSON.stringify({ appearance: 'dark', automaticUpdates: true, syncBooksUnchosen: 'later' }));
  const store = new SettingsStore(file); await store.load();
  assert.equal(store.value.syncBooksUnchosen, undefined);
  await store.update({ appearance: 'light' });
  assert.equal(JSON.parse(await readFile(file, 'utf8')).syncBooksUnchosen, 'later');
});

test('a stored Stable survives the first final release, and a fresh final installation keeps a later Beta', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-channel-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'settings.json');
  await writeFile(file, JSON.stringify({ appearance: 'dark', automaticUpdates: true, updateChannel: 'stable' }));
  const final = new SettingsStore(file, defaultSettings, true); await final.load();
  await final.update({ appearance: 'light' });
  assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), { appearance: 'light', automaticUpdates: true, updateChannel: 'stable', updateChannelGraduated: true });
  const beta = new SettingsStore(file, { ...defaultSettings, updateChannel: 'beta' }); await beta.load();
  assert.equal(beta.value.updateChannel, 'stable', 'Stable was only ever stored by choice');
  await rm(file);
  const fresh = new SettingsStore(file, defaultSettings, true); await fresh.load();
  await fresh.update({ updateChannel: 'beta' });
  const reopened = new SettingsStore(file, defaultSettings, true); await reopened.load();
  assert.equal(reopened.value.updateChannel, 'beta');
});
