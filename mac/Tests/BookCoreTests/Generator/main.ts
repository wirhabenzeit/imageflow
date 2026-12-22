// See generate.mjs.
import { mkdir, readdir, rm, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { coverless, everything, large, quirks } from './books';
import { jsonCases, restoreCases, schemaCases } from './documents';
import { editCases } from './edits';
import { mergeCases } from './merge-books';
import { mergeRuleCases } from './merge-rules';
import { readBook } from './shared';
import type { Json } from './shared';

const args = process.argv.slice(2), option = (name: string) => { const at = args.indexOf('--' + name); return at < 0 ? undefined : args[at + 1]; };
const root = resolve(import.meta.dirname, '../..'), sample = (name: string) => readBook(name, join(root, 'sample', name));
let total = 0;
async function write(folder: string, name: string, { text, report }: { text: string; report: Json }) {
  await mkdir(folder, { recursive: true });
  await writeFile(join(folder, name + '.json'), text);
  total += Buffer.byteLength(text);
  console.log(name, JSON.stringify({ ...report, bytes: Buffer.byteLength(text) }));
}

if (option('large')) {
  const folder = resolve(option('large')!);
  await write(folder, 'edits-large', editCases(large(await sample('starter')), { parameters: 60, refused: 20, switches: 30, sequences: 12, swaps: 2, drags: 2 }));
} else if (option('book')) {
  const folder = resolve(option('out') ?? ''), name = option('name') ?? 'book';
  if (!option('out') || folder.startsWith(root)) throw new Error('--out has to name a folder outside the repository.');
  const book = await readBook(name, resolve(option('book')!));
  await write(folder, 'edits-' + name, editCases(book, { parameters: 120, refused: 60, switches: 80, sequences: 60, swaps: 20, drags: 20 }));
  await write(folder, 'schema-' + name, schemaCases(book, 1500));
  await write(folder, 'restore-' + name, restoreCases(book, 100));
  await write(folder, 'merge-' + name, mergeCases(book, 60));
} else {
  const fixtures = join(root, 'mac/Tests/BookCoreTests/Fixtures'), starter = await sample('starter'), calendar = await sample('calendar'), all = everything(starter);
  for (const file of await readdir(fixtures)) if (file.endsWith('.json')) await rm(join(fixtures, file));
  const some = { parameters: 40, refused: 25, switches: 30, sequences: 16, swaps: 3, drags: 3 };
  for (const [book, amounts] of [[starter, some], [calendar, some], [quirks(starter), some], [all, { parameters: 80, refused: 60, switches: 60, sequences: 30, swaps: 8, drags: 12 }],
    [coverless(starter, 'inside-covers'), some], [coverless(starter, 'single-pages'), some]] as const) await write(fixtures, 'edits-' + book.name, editCases(book, amounts));
  for (const book of [all, quirks(starter)]) await write(fixtures, 'schema-' + book.name, schemaCases(book, 700));
  for (const book of [all, quirks(starter)]) await write(fixtures, 'restore-' + book.name, restoreCases(book, 40));
  await write(fixtures, 'json', jsonCases());
  await write(fixtures, 'merge-rules', mergeRuleCases());
  await write(fixtures, 'merge-starter', mergeCases(starter, 24));
}
console.log('bytes written:', total);
process.exit(0);
