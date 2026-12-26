// The Welcome and Templates windows, and the commands of a book as a whole: a book is renamed, duplicated and found again; a template is imported with its question, makes a book that is trusted, is exported, and goes to the Trash; another program's version waits for a choice; and a locked book opens for reading only.
// Usage: npm run build && bash mac/build.sh && node mac/checks/library-windows.mjs [folder for pictures of the windows]
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { chmod, cp, readFile, readdir, rename, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { promisify } from 'node:util';
import { launch } from './document-app.mjs';

const out = process.argv[2], site = 'https://tiles.example';
const app = await launch();
try {
  const documents = async () => (await app.ask({ cmd: 'state' })).documents;
  const named = async (book) => (await documents()).find((one) => one.book === book);
  const welcome = (command = {}) => app.ask({ cmd: 'welcome', ...command });
  const library = (command = {}) => app.ask({ cmd: 'templates', ...command });
  const press = (title) => app.until('a button ' + title, () => app.ask({ cmd: 'press', title }).then(() => true, () => false));
  const asked = (words, book = 'Book') => app.until('asked: ' + words, async () => (await named(book))?.sheets.some(({ texts }) => texts.some((text) => text.includes(words))));
  const picture = async (name, command) => { 
    if (!out) return;
    // A sheet comes with an animation.
    await sleep(700);
    await command({ path: join(out, name + '.png') });
  };
  const project = async (folder) => JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  const books = join(app.work, 'copies/books');
  await app.opened();

  // The title, in the window and in the file.
  await app.ask({ cmd: 'edit', operations: [{ op: 'set_title', title: 'Summer' }] });
  await app.until('the window has the title', async () => (await named('Book')).title === 'Summer');
  console.log('ok   a book is called by its title');

  // Duplicate, with a photo that is linked.
  const away = join(app.work, 'away.jpg'), [photo] = (await readdir(join(app.book, 'photos'))).filter((name) => /\.jpe?g$/.test(name));
  await cp(join(app.book, 'photos', photo), away);
  await writeFile(join(app.work, 'away.md'), '# Away\n');
  const linked = await app.inWindow({ cmd: 'import', op: 'drop', paths: [away, join(app.work, 'away.md')], option: true });
  assert.equal(linked.error, null, JSON.stringify(linked));
  const links = async (folder) => [...Object.values(JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'))), ...Object.values((await project(folder)).texts)].filter((source) => source.linked);
  await app.until('both are linked', async () => (await links(app.book)).length === 2);
  for (const all of [true, false]) {
    const name = all ? 'Copy with all' : 'Copy', copy = join(books, name + '.imageflow');
    await app.ask({ cmd: 'duplicate', path: copy, all });
    await app.until('the copy is open', async () => (await named(name))?.page, 60);
    const [mine, its] = [await project(app.book), await project(copy)];
    assert.equal(its.title, name);
    assert.equal((await links(copy)).length, all ? 0 : 2);
    assert.notEqual(its.bookId, mine.bookId);
    assert.deepEqual(its.spreads, mine.spreads);
    await app.ask({ cmd: 'close', book: name });
    await app.until('the copy is closed', async () => !await named(name));
  }
  console.log('ok   Duplicate makes a book of its own, which opens');

  // Another program writes beside an edit that is not saved.
  const lock = async (on) => { for (const path of [app.book, join(app.book, 'texts')]) await chmod(path, on ? 0o555 : 0o755); };
  const outside = async (title) => writeFile(join(app.book, 'project.json'), JSON.stringify({ ...await project(app.book), title }, null, 2) + '\n');
  for (const [button, title] of [['Keep My Version', 'Mine'], ['Use Version on Disk', 'Theirs']]) {
    // In a folder that takes no new files the edit waits, while the files themselves can be written.
    await lock(true);
    await app.ask({ cmd: 'edit', operations: [{ op: 'set_title', title: title === 'Mine' ? 'Mine' : 'Mine again' }] });
    await outside('Theirs');
    await asked('was changed by another program');
    await picture('versions', ({ path }) => app.ask({ cmd: 'picture', path, sheet: true }));
    await lock(false);
    await press(button);
    await app.until('the chosen version', async () => (await named('Book')).title === title && !(await named('Book')).sheets.length);
    await app.ask({ cmd: 'save' });
    assert.equal((await project(app.book)).title, title);
  }
  console.log('ok   the user chooses between two versions');

  assert.equal((await app.ask({ cmd: 'menu', path: ['File', 'Revert To', 'Last Opened…'] })).enabled, true);
  await asked('Restore the opening content');
  await picture('revert', ({ path }) => app.ask({ cmd: 'picture', path, sheet: true }));
  await press('Restore');
  await app.until('the title it was opened with', async () => !['Mine again', 'Theirs', 'Summer'].includes((await named('Book')).title));
  await app.ask({ cmd: 'save' });
  await app.ask({ cmd: 'menu', path: ['File', 'Show in Finder'] });
  assert.equal((await app.ask({ cmd: 'menus' })).outside.at(-1), app.book);
  console.log('ok   Revert To › Last Opened, and Show in Finder');

  // Welcome.
  await app.ask({ cmd: 'close' });
  await app.until('all books are closed', async () => !(await documents()).length);
  await app.ask({ cmd: 'menu', path: ['Window', 'Welcome to ImageFlow'] });
  const row = (path) => app.until('a row of ' + path, async () => (await welcome()).books.find((one) => one.path === path));
  const mine = await row(app.book);
  assert.ok(mine.hasCover, 'the picture that was drawn before it was closed');
  await welcome({ action: 'Rename…', row: mine.id, title: 'Winter' });
  await app.until('the new title', async () => (await row(app.book)).title === 'Winter');
  assert.equal((await project(app.book)).title, 'Winter');
  assert.deepEqual(await documents(), []);
  const moved = join(app.work, 'Moved.imageflow'), lost = await row(join(books, 'Copy.imageflow'));
  await rename(join(books, 'Copy.imageflow'), join(app.work, 'Hidden')); // Without its ending the bookmark leads there, and it is a book all the same.
  await picture('welcome', welcome);
  await welcome({ action: 'Remove from Recents', row: lost.id });
  await app.until('it is off the list', async () => !(await welcome()).books.some(({ id }) => id === lost.id));
  await rename(join(app.work, 'Hidden'), moved);
  const recents = (await app.ask({ cmd: 'menus' })).menus.find(({ title }) => title === 'File').items.find(({ title }) => title === 'Open Recent').items;
  assert.deepEqual(recents.map(({ title }) => title), ['Copy with all', 'Winter', '-', 'Clear Menu']);
  console.log('ok   Welcome and Open Recent list the books; a closed one is renamed');

  // Templates.
  await app.ask({ cmd: 'menu', path: ['Window', 'Templates'] });
  await app.until('the templates are read', async () => (await library()).templates.length === 3, 60);
  const source = join(app.work, 'Mapped'), code = await readFile('sample/typography/template/index.tsx', 'utf8');
  await cp('sample/typography/template', source, { recursive: true });
  await writeFile(join(source, 'index.tsx'), code.replace("id: 'imageflow-typography',", `id: 'mapped', network: ['${site}'],`).replace("label: 'Typography',", "label: 'Mapped',"));
  const imports = async (file) => {
    await library({ import: [file] });
    await app.until('asked about the import', async () => (await library()).sheets, 60);
    await picture('import', library);
    await press('Import');
    await app.until('imported', async () => !(await library()).isBusy);
  };
  await imports(source);
  let shown = await library();
  assert.deepEqual(shown.sync, [], 'without a storage nothing is said of sync');
  assert.equal(shown.selected, 'mapped', JSON.stringify(shown.results));
  assert.deepEqual([shown.results.length, shown.trusted.includes('mapped')], [1, false]);
  await library({ allow: true, template: 'mapped' });
  await app.until('it is allowed', async () => (await library()).trusted.includes('mapped'));
  const trust = JSON.parse(await readFile(join(app.userData, 'template-trust.json'), 'utf8'));
  assert.ok(JSON.stringify(trust).includes(site));
  await app.until('its picture', async () => (await library()).templates.find(({ id }) => id === 'mapped').hasPicture, 60);
  await picture('templates', library);
  const file = join(app.work, 'Mapped.imageflow-template'), folder = join(books, 'Mapped.imageflow');
  await library({ action: 'Export…', template: 'mapped', place: file });
  await app.until('exported', async () => (await readFile(file).catch(() => '')).length && !(await library()).isBusy);
  await library({ action: 'New Book…', template: 'mapped' });
  await app.ask({ cmd: 'newBook', place: folder });
  await app.until('a book of it is open', async () => (await named('Mapped'))?.page, 60);
  assert.deepEqual((await named('Mapped')).sheets, [], 'its sites are allowed already');
  assert.deepEqual((await app.ask({ cmd: 'editing', book: 'Mapped' })).sites, [site]);
  assert.equal((await app.ask({ cmd: 'menu', path: ['Book', 'Template', 'Stop Trusting This Book’s Template…'] })).enabled, true);
  await asked('Stop trusting', 'Mapped');
  await picture('stop-trusting', ({ path }) => app.ask({ cmd: 'picture', book: 'Mapped', path, sheet: true }));
  await press('Stop Trusting');
  await app.until('it reaches nothing', async () => !(await app.ask({ cmd: 'editing', book: 'Mapped' })).sites.length);
  await app.ask({ cmd: 'close', book: 'Mapped' });
  await app.until('the book is closed', async () => !(await documents()).length);
  await library({ action: 'Move to Trash', template: 'mapped' });
  await press('Move to Trash');
  await app.until('it is gone', async () => !(await library()).templates.some(({ id }) => id === 'mapped'));
  assert.equal((await readdir(join(app.userData, 'Trash'))).length, 1);
  await imports(file);
  assert.equal((await library()).selected, 'mapped');
  console.log('ok   a template is imported, allowed its site, makes a book, is exported, removed and imported from its file');

  await chmod(moved, 0o555);
  await app.ask({ cmd: 'open', paths: [moved] });
  await app.until('the locked book is shown', async () => { const { ids, dirty } = await app.ask({ cmd: 'editing', book: 'Moved' }).catch(() => ({})); return ids?.length && !dirty.length; }, 60);
  assert.deepEqual((await app.ask({ cmd: 'validate', book: 'Moved', actions: ['saveDocument:', 'duplicateBook:', 'revertToOpened:'] })).offers,
    { 'saveDocument:': { enabled: false, title: '' }, 'duplicateBook:': { enabled: true, title: '' }, 'revertToOpened:': { enabled: false, title: '' } });
  await assert.rejects(app.ask({ cmd: 'edit', book: 'Moved', append: 'x' }));
  await app.until('nothing is said to be on its way', async () => (await app.ask({ cmd: 'editing', book: 'Moved' })).status === 'This book is open for reading only.', 30);
  await picture('read-only', ({ path }) => app.ask({ cmd: 'picture', book: 'Moved', path }));
  await app.ask({ cmd: 'close', book: 'Moved' });
  await app.until('it closes', async () => !(await documents()).length);
  await chmod(moved, 0o755);
  console.log('ok   a book that cannot be written opens for reading only');
} catch (error) {
  console.error(app.log.slice(-3000));
  throw error;
} finally {
  await promisify(execFile)('chmod', ['-R', 'u+w', app.work]).catch(() => {});
  await app.stop();
}
