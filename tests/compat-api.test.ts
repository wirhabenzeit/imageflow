import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { apiSurface, breakingChanges, compareSurfaces } from './compat/api-surface';

// scripts/compat-api.mjs compares the surface books, templates and agents rely on with tests/compat/api-snapshot.json.
// These tests use snapshots of their own, so they do not depend on whether the committed one is up to date.

test('removed and changed entries break a frozen surface; added ones extend it', () => {
  const before = { templateApi: { capabilities: ['anchors', 'geometry'], declarations: { Format: 'type Format = { label: string; };' } }, mcp: { get_book: { readOnly: true } } };
  const extended = { templateApi: { capabilities: ['anchors', 'geometry', 'later'], declarations: { ...before.templateApi.declarations, Later: 'type Later = 1;' } }, mcp: before.mcp };
  assert.deepEqual(compareSurfaces(before, before), []);
  const additions = compareSurfaces(before, extended);
  assert.deepEqual(additions, [{ section: 'templateApi', added: ['capabilities › "later"', 'declarations › Later'], removed: [], changed: [] }]);
  assert.deepEqual(breakingChanges(additions), []);
  const broken = compareSurfaces(before, { templateApi: { capabilities: ['anchors'], declarations: { Format: 'type Format = { label?: string; };' } }, mcp: { get_book: { readOnly: false }, later: { readOnly: true } } });
  assert.deepEqual(breakingChanges(broken), [
    { section: 'templateApi', added: [], removed: ['capabilities › "geometry"'], changed: ['declarations › Format'] },
    { section: 'mcp', added: ['later › readOnly'], removed: [], changed: ['get_book › readOnly'] },
  ]);
});

test('the report fails only when strict, and then only for a removed or changed entry', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-compat-api-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const surface = apiSurface(process.cwd());
  const snapshot = async (name: string, change: (value: typeof surface) => void) => {
    const value = structuredClone(surface);
    change(value);
    await writeFile(join(folder, name), JSON.stringify(value));
    return join(folder, name);
  };
  const report = (file: string, ...flags: string[]) => {
    // Outside Actions, so the test of a failure writes no error annotation into the CI run that runs it.
    const { GITHUB_ACTIONS: _actions, GITHUB_STEP_SUMMARY: _summary, ...env } = process.env;
    return spawnSync(process.execPath, [resolve('scripts', 'compat-api.mjs'), '--snapshot=' + file, ...flags], { encoding: 'utf8', env, timeout: 60000 });
  };
  const same = await snapshot('same.json', () => {});
  // The current code has a capability this snapshot lacks: an addition.
  const older = await snapshot('older.json', (value) => { value.templateApi.capabilities.pop(); });
  // The current code lacks a capability this snapshot has, and declares a type differently.
  const broken = await snapshot('broken.json', (value) => {
    (value.templateApi.capabilities as string[]).push('time-travel');
    value.templateApi.declarations['imageflow.d.ts'].Capability = 'export type Capability = never;';
  });
  for (const flags of [[], ['--strict']]) {
    assert.equal(report(same, ...flags).status, 0);
    const added = report(older, ...flags);
    assert.equal(added.status, 0, added.stdout + added.stderr);
    assert.match(added.stdout, /Added:/);
  }
  const noticed = report(broken);
  assert.equal(noticed.status, 0, noticed.stdout + noticed.stderr);
  assert.match(noticed.stdout, /Removed[^\n]*\n\s+capabilities › "time-travel"/);
  const refused = report(broken, '--strict');
  assert.equal(refused.status, 1, refused.stdout + refused.stderr);
  assert.match(refused.stdout, /Removed[^\n]*\n\s+capabilities › "time-travel"/);
  assert.match(refused.stdout, /Changed[^\n]*\n\s+declarations › imageflow\.d\.ts › Capability/);
  assert.match(refused.stdout, /checked strictly/);
});
