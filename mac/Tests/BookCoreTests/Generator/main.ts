// See generate.mjs.
import { mkdir, readdir, rm, writeFile } from 'node:fs/promises';
import { join, relative, resolve } from 'node:path';
import { coverless, everything, large, quirks, singleSheets } from './books';
import { blankPageCases, jsonCases, restoreCases, schemaCases } from './documents';
import { editFiles, listFiles } from './edits';
import { editFixtures } from './edits/cases';
import type { Amounts } from './edits/cases';
import { listBook } from './edits/lists';
import { reserved_keys, reservedBook } from './edits/reserved_keys';
import { inspectorFixtures } from './inspector';
import { mergeFamilies } from './merge';
import { mergeFixtures } from './merge/cases';
import { mergeRuleFixtures } from './merge-rules';
import { readBook } from './shared';
import { syncFixtures } from './sync';
import { sheetListFixtures } from './sheet-list';
import { templateFixtures } from './template';
import { layoutPickerFixtures } from './layout-picker';
import type { Book, Fixture } from './shared';

const args = process.argv.slice(2), option = (name: string) => { const at = args.indexOf('--' + name); return at < 0 ? undefined : args[at + 1]; };
const root = resolve(import.meta.dirname, '../..'), sample = (name: string) => readBook(name, join(root, 'sample', name));
const base = option('large') ?? option('out') ?? join(root, 'mac/Tests/BookCoreTests/Fixtures');
let total = 0;
async function write(folder: string, name: string, { text, report }: Omit<Fixture, 'name'>) {
  await mkdir(folder, { recursive: true });
  await writeFile(join(folder, name + '.json'), text);
  total += Buffer.byteLength(text);
  console.log(relative(resolve(base), join(folder, name)), JSON.stringify({ ...report, bytes: Buffer.byteLength(text) }));
}
async function writeAll(folder: string, files: Fixture[]) { for (const { name, ...made } of files) await write(folder, name, made); }
const writeEdits = (folder: string, book: Book, amounts: Amounts) => writeAll(join(folder, 'edits', book.name), editFixtures(book, amounts, editFiles));
const writeMerges = (folder: string, book: Book, mixed: number) => writeAll(join(folder, 'merge', book.name), mergeFixtures(book, mixed, mergeFamilies));

if (option('large')) {
  const folder = resolve(option('large')!);
  await writeEdits(folder, large(await sample('starter')), { parameters: 60, refused: 20, switches: 30, sequences: 12, swaps: 2, drags: 2 });
} else if (option('book')) {
  const folder = resolve(option('out') ?? ''), name = option('name') ?? 'book';
  if (!option('out') || folder.startsWith(root)) throw new Error('--out has to name a folder outside the repository.');
  const book = await readBook(name, resolve(option('book')!));
  await writeEdits(folder, book, { parameters: 120, refused: 60, switches: 80, sequences: 60, swaps: 20, drags: 20 });
  await write(folder, 'schema-' + name, schemaCases(book, 1500));
  await write(folder, 'restore-' + name, restoreCases(book, 100));
  await writeMerges(folder, book, 60);
} else {
  const fixtures = join(root, 'mac/Tests/BookCoreTests/Fixtures'), starter = await sample('starter'), calendar = await sample('calendar'), all = everything(starter);
  for (const file of await readdir(fixtures)) await rm(join(fixtures, file), { recursive: true });
  const some = { parameters: 40, refused: 25, switches: 30, sequences: 16, swaps: 3, drags: 3 };
  for (const [book, amounts] of [[starter, some], [calendar, some], [quirks(starter), some], [all, { parameters: 80, refused: 60, switches: 60, sequences: 30, swaps: 8, drags: 12 }],
    [coverless(starter, 'inside-covers'), some], [coverless(starter, 'single-pages'), some],
    [singleSheets(starter), { parameters: 12, refused: 6, switches: 30, sequences: 5, swaps: 1, drags: 1 }]] as const) await writeEdits(fixtures, book, amounts);
  await writeAll(join(fixtures, 'edits', 'lists'), editFixtures(listBook(starter), some, listFiles));
  await writeAll(join(fixtures, 'edits', 'reserved'), editFixtures(reservedBook(starter), some, { reserved_keys }));
  await write(fixtures, 'blank-pages', blankPageCases(all));
  for (const book of [all, quirks(starter)]) await write(fixtures, 'schema-' + book.name, schemaCases(book, 700));
  for (const book of [all, quirks(starter)]) await write(fixtures, 'restore-' + book.name, restoreCases(book, 40));
  await write(fixtures, 'json', jsonCases());
  await writeAll(join(fixtures, 'merge-rules'), mergeRuleFixtures());
  await writeMerges(fixtures, starter, 24);
  await writeAll(join(fixtures, 'template'), await templateFixtures(root));
  await writeAll(join(fixtures, 'sync'), await syncFixtures(root, [starter, quirks(starter), all]));
  await writeAll(join(fixtures, 'layout-picker'), await layoutPickerFixtures(root));
  await writeAll(join(fixtures, 'inspector'), await inspectorFixtures(root, fixtures, [all, quirks(starter)]));
  await writeAll(join(fixtures, 'sheet-list'), await sheetListFixtures(root));
}
console.log('bytes written:', total);
process.exit(0);
