import assert from 'node:assert/strict';
import { mkdir, mkdtemp, realpath, rename, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileStamp } from '../desktop/file-stamp';
import { forgetObsidianVaults, obsidianURL, obsidianVault } from '../desktop/integrations/obsidian';
import { integrationFor } from '../desktop/integrations';
import { renamedOriginal } from '../desktop/renamed-originals';

async function vault() {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-obsidian-')));
  await mkdir(join(root, 'Vault', '.obsidian'), { recursive: true });
  await mkdir(join(root, 'Vault', 'Portugal'), { recursive: true });
  await mkdir(join(root, 'Vault', 'Archive', '2026'), { recursive: true });
  await mkdir(join(root, 'Plain'), { recursive: true });
  forgetObsidianVaults();
  return root;
}
const observation = async (path: string) => fileStamp(await stat(path, { bigint: true }));

test('a file is in the vault whose folder above it holds .obsidian, and opens there by its path', async (t) => {
  const root = await vault();
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal(await obsidianVault(join(root, 'Vault', 'Portugal', '03.11.md')), join(root, 'Vault'));
  assert.equal(await obsidianVault(join(root, 'Vault', 'Top.md')), join(root, 'Vault'));
  assert.equal(await obsidianVault(join(root, 'Plain', 'Notes.md')), undefined);
  assert.equal(obsidianURL('/Users/me/My Vault/03.11. Odeceixe – Monchique.md'),
    'obsidian://open?path=%2FUsers%2Fme%2FMy%20Vault%2F03.11.%20Odeceixe%20%E2%80%93%20Monchique.md');
});

test('a vault made or removed later is noticed once what was found is forgotten', async (t) => {
  const root = await vault();
  t.after(() => rm(root, { recursive: true, force: true }));
  const note = join(root, 'Plain', 'Notes.md');
  assert.equal(await obsidianVault(note, 0), undefined);
  await mkdir(join(root, 'Plain', '.obsidian'));
  assert.equal(await obsidianVault(note, 1), undefined, 'remembered for a while');
  assert.equal(await obsidianVault(note, 120_000), join(root, 'Plain'));
});

test('a renamed note is found in its folder by its file, not its name', async (t) => {
  const root = await vault();
  t.after(() => rm(root, { recursive: true, force: true }));
  const before = join(root, 'Vault', 'Portugal', '03.11. Odeceixe.md');
  await writeFile(before, 'Text.');
  const stamp = await observation(before);
  await writeFile(join(root, 'Vault', 'Portugal', 'Other.md'), 'Text.');
  const after = join(root, 'Vault', 'Portugal', '03.11. Odeceixe – Monchique.md');
  await rename(before, after);
  // Edited after the rename, as Obsidian would: the file is still the same one.
  await writeFile(after, 'Text, and more.');
  assert.equal(await renamedOriginal(before, stamp), after);
});

test('a note moved to another folder is not followed, in a vault or outside one', async (t) => {
  const root = await vault();
  t.after(() => rm(root, { recursive: true, force: true }));
  const before = join(root, 'Vault', 'Portugal', 'Day.md');
  await writeFile(before, 'Text.');
  const stamp = await observation(before);
  await rename(before, join(root, 'Vault', 'Archive', '2026', 'Day.md'));
  assert.equal(await renamedOriginal(before, stamp), undefined);

  const plain = join(root, 'Plain', 'Notes.md');
  await writeFile(plain, 'Text.');
  const plainStamp = await observation(plain);
  await mkdir(join(root, 'Plain', 'Sub'));
  await rename(plain, join(root, 'Plain', 'Sub', 'Notes.md'));
  assert.equal(await renamedOriginal(plain, plainStamp), undefined);
});

test('a Markdown file in a vault is Obsidian\'s, with its dialect; any other file is no app\'s', async (t) => {
  const root = await vault();
  t.after(() => rm(root, { recursive: true, force: true }));
  const app = await integrationFor(join(root, 'Vault', 'Portugal', 'Day.md'));
  assert.deepEqual(app && [app.id, app.label, app.dialect], ['obsidian', 'Obsidian', 'obsidian']);
  assert.equal(await integrationFor(join(root, 'Plain', 'Notes.md')), undefined);
  // A track kept in a vault is a file of the vault, not a note.
  assert.equal(await integrationFor(join(root, 'Vault', 'Portugal', 'Route.gpx')), undefined);
});

test('a file in the trash, another extension or another file with the name is not taken for the original', async (t) => {
  const root = await vault();
  t.after(() => rm(root, { recursive: true, force: true }));
  const note = join(root, 'Vault', 'Portugal', 'Day.md');
  await writeFile(note, 'Text.');
  const stamp = await observation(note);
  await mkdir(join(root, 'Vault', '.trash'));
  await rename(note, join(root, 'Vault', '.trash', 'Day.md'));
  assert.equal(await renamedOriginal(note, stamp), undefined, 'deleted in Obsidian');
  await rename(join(root, 'Vault', '.trash', 'Day.md'), join(root, 'Vault', 'Portugal', 'Day.txt'));
  assert.equal(await renamedOriginal(note, stamp), undefined, 'another kind of file');
  await writeFile(note, 'A new file with the old name.');
  assert.equal(await renamedOriginal(join(root, 'Vault', 'Portugal', 'Gone.md'), stamp), undefined);
  assert.equal(await renamedOriginal(note, undefined), undefined, 'nothing was read from it');
});

test('a note renamed only in case is found by its real name, which an unapproved one only is', async (t) => {
  const root = await vault();
  t.after(() => rm(root, { recursive: true, force: true }));
  const before = join(root, 'Vault', 'Portugal', 'odeceixe.md');
  await writeFile(before, 'Text.');
  const stamp = await observation(before);
  const after = join(root, 'Vault', 'Portugal', 'Odeceixe.md');
  await rename(before, after);
  const caseInsensitive = await stat(before).then(() => true, () => false);
  if (!caseInsensitive) { t.skip('this volume tells names apart by case'); return; }
  assert.equal(await renamedOriginal(before, stamp), after);
  assert.equal(await renamedOriginal(before, stamp, true), after);
  // Not approved at its path: never found in another folder.
  const moved = join(root, 'Vault', 'Archive', 'Day.md');
  await writeFile(moved, 'Text.');
  const movedStamp = await observation(moved);
  await rename(moved, join(root, 'Vault', 'Archive', '2026', 'Day.md'));
  assert.equal(await renamedOriginal(moved, movedStamp, true), undefined);
  assert.equal(await renamedOriginal(moved, movedStamp), undefined);
});
