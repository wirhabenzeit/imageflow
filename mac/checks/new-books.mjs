// New Book: a book from each template that ImageFlow ships is written, opens, takes an edit, is saved and closed, and opens again from the Welcome window; the picker shows a picture of every template.
// Usage: npm run build && bash mac/build.sh && node mac/checks/new-books.mjs [folder for pictures of the windows]
import assert from 'node:assert/strict';
import { readFile, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { launch } from './document-app.mjs';

const out = process.argv[2];
const app = await launch({ source: null });
try {
  const documents = async () => (await app.ask({ cmd: 'state' })).documents;
  const welcome = (command = {}) => app.ask({ cmd: 'welcome', ...command });
  const project = async (folder) => JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  await app.until('Welcome is there without a book', async () => (await welcome({ look: true })).isVisible);
  assert.deepEqual((await welcome()).books, []);
  await app.ask({ cmd: 'menu', path: ['File', 'New Book…'] });
  const templates = await app.until('the templates', async () => { const { groups } = await app.ask({ cmd: 'newBook' }); return groups.length && groups.flatMap((group) => group.templates); }, 60);
  const starters = JSON.parse(await readFile('.build/mac/ImageFlow.app/Contents/Resources/starters/starters.json', 'utf8'));
  assert.equal(templates.length, starters.length);
  assert.deepEqual(templates.filter(({ unavailable }) => unavailable), []);
  console.log('ok   New Book lists', templates.map(({ label }) => label).join(', '));

  for (const [index, { id, label, spreads }] of templates.entries()) {
    const name = `Made ${index}`, folder = join(app.work, 'copies/books', name + '.imageflow'), isEmpty = index === templates.length - 1;
    await app.ask({ cmd: 'newBook', template: id, start: isEmpty ? 'empty' : 'opening', place: folder });
    const opened = () => app.until(label + ' is open', async () => {
      const [document] = await documents();
      assert.deepEqual(document?.sheets ?? [], [], 'nothing is asked about a template of ImageFlow');
      return document && (document.page || isEmpty) && document;
    }, 60);
    const document = await opened();
    assert.deepEqual([document.title, (await project(folder)).title, (await project(folder)).spreads.length], [name, name, isEmpty ? 0 : spreads]);
    await app.ask({ cmd: 'edit', book: name, append: 'of ' + label });
    await app.until('the window has the new title', async () => (await documents())[0].title === `${name} of ${label}`);
    assert.equal((await app.ask({ cmd: 'save', book: name })).answer, 'saved');
    assert.equal((await project(folder)).title, `${name} of ${label}`);
    await app.ask({ cmd: 'close', book: name });
    await app.until('it is closed', async () => !(await documents()).length);
    const row = await app.until('Welcome lists it', async () => (await welcome()).books.find(({ path }) => path === folder));
    assert.equal(row.title, `${name} of ${label}`);
    await welcome({ action: 'Open', row: row.id });
    await opened();
    await app.ask({ cmd: 'close', book: name });
    await app.until('it is closed again', async () => !(await documents()).length);
    await stat(join(folder, 'template/index.tsx'));
    console.log('ok  ', label, 'makes a book that is edited, closed and opened again');
  }

  await app.until('a picture of every template with spreads', async () => (await app.ask({ cmd: 'newBook' })).groups.flatMap((group) => group.templates).every(({ hasPicture, spreads }) => hasPicture || !spreads), 90);
  if (out) await app.ask({ cmd: 'newBook', path: join(out, 'new-book.png') });
  console.log('ok   the picker shows a picture of every template');
} catch (error) {
  console.error(app.log.slice(-3000));
  throw error;
} finally { await app.stop(); }
