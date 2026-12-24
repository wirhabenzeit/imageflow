// The snapshots of sync, each part written to Fixtures/sync/. Every file has a random sequence of its own.
import { join } from 'node:path';
import { byLine, readBook } from '../shared';
import type { Book, Fixture } from '../shared';
import { captures, decisions, keys, observed, tips } from './decisions';
import { folderCases } from './folders';
import { blobs, canonical, digests, headers, texts } from './records';
import type { Topic } from './records';
import { stateFixture } from './states';

const topics: Record<string, (root: string) => Topic | Promise<Topic>> = { canonical, digests, blobs, texts, headers, keys, tips, decisions, observed, captures, folders: folderCases };

/** `all`: starts with the starter, of which every kind of merge is a source of states. */
export async function syncFixtures(root: string, [starter, ...made]: Book[]): Promise<Fixture[]> {
  const others = [['calendar', 'sample/calendar'], ['typography', 'sample/typography'], ['field-notes', 'tests/fixtures/field-notes'], ['spread-starter', 'tests/fixtures/spread-starter']];
  const books = [...await Promise.all(others.map(([name, folder]) => readBook(name, join(root, folder)))), ...made];
  return [
    await stateFixture(starter, true), ...await Promise.all(books.map((book) => stateFixture(book, false))),
    ...await Promise.all(Object.entries(topics).map(async ([name, make]) => { const { cases, ...more } = await make(root); return { name, text: byLine({ ...more, cases }, ['cases']), report: { cases: cases.length } }; })),
  ];
}
