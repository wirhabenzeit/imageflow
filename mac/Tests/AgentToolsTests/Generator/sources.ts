// Calls of `import_sources` and `rename_source`, among other changes of the book.
import { requestFingerprint } from '../../../../desktop/authoring-service';
import type { Json } from '../../BookCoreTests/Generator/shared';
import { recordCalls } from './calls';

const red = 'iVBORw0KGgoAAAANSUhEUgAAAAwAAAAICAIAAABChommAAAACXBIWXMAAAPoAAAD6AG1e1JrAAAAEUlEQVQYlWM4oCBAEDGMKgIATjRaAQVYOp4AAAAASUVORK5CYII=';
const blue = 'iVBORw0KGgoAAAANSUhEUgAAAAwAAAAICAIAAABChommAAAACXBIWXMAAAPoAAAD6AG1e1JrAAAAEUlEQVQYlWMQUDhAEDGMKgIAyiVaAZQwdsoAAAAASUVORK5CYII=';
const text = (value: string) => Buffer.from(value).toString('base64');

export async function sourceCalls(work: string) {
  const book = await recordCalls(work), { steps } = book;
  const take = async (name: string, key: string, kind: string, paths: string[], more: Json = {}) =>
    book.call(name, 'import_sources', { expectedRevision: await book.revision(), idempotencyKey: key, kind, paths: paths.map((path) => 'inbox/' + path), ...more });
  const rename = async (name: string, key: string, source: string, to: string, more: Json = {}) =>
    book.call(name, 'rename_source', { expectedRevision: await book.revision(), idempotencyKey: key, source, name: to, ...more });
  const again = (name: string, key: string) => { const { tool, args } = steps.find((one) => one.args?.idempotencyKey === key)!; return book.call(name, tool, args); };
  const title = [{ op: 'set_title', title: 'By an agent' }];

  await book.files('an agent puts files into the inbox', {
    'inbox/Red ü.PNG': red, 'inbox/again.png': red, 'inbox/deep/blue.png': blue, 'inbox/Notes: one.md': text('# One\n'), 'inbox/two.md': text('Two\n'), 'inbox/walk.gpx': text('<gpx/>\n'), 'inbox/table.CSV': text('a,b\n') });
  // The first save of a book writes project.json in any case here, as it gives the book its id; Electron does so when it changes anyway.
  await book.apply('a title first', 'first', await book.revision(), [{ op: 'set_title', title: 'Imports' }]);
  await book.call('chosen against an older book', 'import_sources', { expectedRevision: 'h1', idempotencyKey: 'stale', kind: 'markdown', paths: ['inbox/two.md'] });
  await take('photos, one of them twice', 'photos', 'photo', ['Red ü.PNG', 'deep/blue.png', 'again.png']);
  await book.sources('what the book has of them');
  await again('sent again', 'photos');
  await take('the same key for other files', 'photos', 'photo', ['Red ü.PNG']);
  await take('photos it has', 'known', 'photo', ['again.png', 'deep/blue.png']);
  await again('those sent again', 'known');
  await take('texts', 'texts', 'markdown', ['two.md', 'Notes: one.md']);
  await take('files of two types', 'files', 'file', ['walk.gpx', 'table.CSV'], { accept: ['.csv', '.gpx'] });
  await take('a type that is not accepted', 'type', 'file', ['walk.gpx'], { accept: ['.csv'] });
  await take('a text as a photo', 'kind', 'photo', ['deep/blue.png', 'two.md']);
  await take('a folder', 'folder', 'photo', ['deep']);
  await book.sources('texts and files are there');
  await book.list('three imports', { include: ['changes'] });
  await book.undo('the user takes back the files');
  await book.sources('the copies stay');
  await book.list('which is a save', { limit: 1 });
  await book.undo('and the texts');
  await take('a text again is a new one', 'more', 'markdown', ['two.md']);

  await rename('a text', 'text', 'arrival', 'Coming in');
  await again('that sent again', 'text');
  await rename('its key for another name', 'text', 'arrival', 'Going out');
  await rename('a file, with its extension', 'file', 'kvaenan', ' Kvænan: the ridge.GPX ');
  await rename('the name it has', 'same', 'arrival', 'Coming in.md');
  await rename('the key is free', 'same', 'notebook', 'Logbook');
  const imported = steps.find((one) => one.args?.idempotencyKey === 'more')!.result.sources[0].id;
  await rename('one that was imported keeps its id in front', 'imported', imported, '.second');
  await rename('a name that is taken', 'taken', 'return', 'Logbook');
  await rename('no name', 'none', 'return', ' .md ');
  await rename('a long name', 'long', 'return', 'x'.repeat(198));
  await rename('a photo', 'photo', 'segla', 'Ridge');
  await rename('no source', 'nowhere', 'nowhere', 'Ridge');
  await rename('chosen against an older book', 'stale', 'return', 'Home', { expectedRevision: 'h1' });
  await book.sources('the new names');
  await book.apply('an edit after them', 'title', await book.revision(), title);
  await book.undo('the user takes the edit back');
  await book.sources('the names stay');
  await book.list('all of it', { include: ['changes'] });

  await book.reopen('closed and opened again');
  for (const key of ['photos', 'text', 'file']) await again('a request of the time before: ' + key, key);
  await take('an old key for something else', 'text', 'markdown', ['two.md']);
  await book.close();

  const requests: Json[] = [
    { tool: 'import_sources', args: { expectedRevision: 'a'.repeat(64), kind: 'photo', paths: ['inbox/ü.jpg', 'inbox/b.jpg'] } },
    { tool: 'import_sources', args: { paths: ['inbox/a.gpx'], accept: ['.gpx'], kind: 'file', expectedRevision: 'a'.repeat(64) } },
    { tool: 'rename_source', args: { expectedRevision: 'b'.repeat(64), source: 'one', name: 'Two' } },
  ];
  const fingerprints = requests.map(({ tool, args }) => ({ tool, args, fingerprint: requestFingerprint(tool, { ...args, project: 'p', idempotencyKey: 'k' }) }));
  return JSON.stringify({ project: book.starter.project, photos: book.starter.photos, template: book.starter.template, steps, fingerprints }, null, 1) + '\n';
}
