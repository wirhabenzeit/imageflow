// Book folders on a real disk, as `captureBookState` reads them: what a link without a target, or out of the book, does.
import { createHash } from 'node:crypto';
import { cp, lstat, mkdtemp, readdir, readFile, realpath, rm, stat, symlink, unlink } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, sep } from 'node:path';
import { captureBookState, ignoredName } from '../../../../../desktop/revisions';
import { withBookFormat } from '../../../../../src/project';
import { encodeStateBlob, portableManifests } from '../../../../../src/sync-snapshot';
import type { StateBlob } from '../../../../../src/sync-snapshot';
import type { Json } from '../shared';
import type { Topic } from './records';

const sha = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
const text = 'texts/arrival.md', editorLink = 'user@host.123';
const link = (path: string, target: string) => async (book: string) => { await rm(join(book, path), { force: true }); await symlink(target, join(book, path)); };
const both = (...changes: ((book: string) => Promise<void>)[]) => async (book: string) => { for (const change of changes) await change(book); };
/** `same`: the revision is that of the book without the change. */
const folders: { name: string; change: (book: string) => Promise<void>; same?: true }[] = [
  { name: 'as it is', change: async () => {}, same: true },
  { name: 'the link of an editor', change: link('template/.#index.tsx', editorLink), same: true },
  { name: 'links without a target', change: both(link('template/fonts/gone.woff2', '/imageflow-nowhere/gone.woff2'), link('template/through-a-file', 'index.tsx/part'), link('template/chain', 'fonts/gone.woff2')), same: true },
  { name: 'a link to a file of the template', change: link('template/again.tsx', 'index.tsx') },
  { name: 'a link in a circle', change: link('template/circle', 'circle') },
  { name: 'a link out of the book', change: link('template/outside.tsx', '../../outside.tsx') },
  { name: 'a text that is a link without a target', change: link(text, editorLink) },
  { name: 'a text that is missing', change: (book) => unlink(join(book, text)) },
];

/** What is at `path`, seen without the code under test: a digest, or why there is none. Nil for a folder. */
async function reading(book: string, path: string): Promise<string | undefined> {
  const file = join(book, path), entry = await lstat(file).catch(() => undefined);
  if (!entry) return 'missing';
  try {
    if ((await stat(file)).isDirectory()) return undefined;
    return (await realpath(file)).startsWith(book + sep) ? sha(await readFile(file)) : 'unreadable';
  } catch (error) { return entry.isSymbolicLink() && ['ENOENT', 'ENOTDIR'].includes((error as NodeJS.ErrnoException).code!) ? 'danglingLink' : 'unreadable'; }
}

export async function folderCases(root: string): Promise<Topic> {
  const source = join(root, 'tests/fixtures/field-notes'), cases: Json[] = [];
  let first: string | undefined;
  for (const { name, change, same } of folders) {
    const scratch = await realpath(await mkdtemp(join(tmpdir(), 'book-core-goldens-'))), book = join(scratch, 'book');
    try {
      await cp(source, book, { recursive: true });
      await cp(join(source, 'template/index.tsx'), join(scratch, 'outside.tsx'));
      await change(book);
      const files = { [text]: await reading(book, text) }, template: Json = {};
      const walk = async (folder: string) => {
        for (const child of (await readdir(join(book, folder))).filter((one) => !ignoredName(one)).sort()) {
          const path = folder + '/' + child, read = await reading(book, path);
          if (read === undefined) await walk(path); else template[path] = read;
        }
      };
      await walk('template');
      const state = await captureBookState(book).catch(() => undefined);
      if (!state) { cases.push({ name, files, template }); continue; }
      const { project, photos, contentDigests: content, revision } = state;
      first ??= revision;
      if (same && revision !== first) throw new Error('The revision counts ' + name + '.');
      const blob = { version: 1, ...portableManifests(withBookFormat(project, photos), photos), assetsMeta: { version: 1, assets: {} }, originals: {}, proxies: {}, content } as StateBlob;
      cases.push({ name, files, template, content, revision, digest: sha(encodeStateBlob(blob)) });
    } finally { await rm(scratch, { recursive: true, force: true }); }
  }
  return { project: await readFile(join(source, 'project.json'), 'utf8'), photos: await readFile(join(source, 'photos.json'), 'utf8'), cases };
}
