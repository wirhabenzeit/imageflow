import assert from 'node:assert/strict';
import { cp, mkdir, mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { execFileSync } from 'node:child_process';
import { _electron } from 'playwright-core';
import { bookShows, checkCompositionKeys, closeApp, copySpreadStarter, testBook, clickPage } from './ui-actions.mjs';
import { copySample } from '../desktop/sample-book.mjs';

// A real desktop session: editing typography/occurrences, pending typing, composition, plain paste, fallback,
// save/reopen, failures and conflicts. Runs separately so the default smoke suite stays small.
const root = fileURLToPath(new URL('../', import.meta.url));
await mkdir(join(root, '.build'), { recursive: true });
const work = await mkdtemp(join(root, '.build', 'inline-text-'));
const book = join(work, 'Text.imageflow');
await copySpreadStarter(book);
const templateFile = join(book, 'template/index.tsx');
let source = await readFile(templateFile, 'utf8');
const heading = '<ctx.Text presentation="inline" parameter="heading" as="h1" rect={at.page(margin, 120, page - 2 * margin, 110)} />';
assert.ok(source.includes(heading));
source = source.replace(heading, heading + '\n<ctx.Text presentation="inline" parameter="heading" as="h2" rect={at.page(margin, 270, page - 2 * margin, 40)} />');
// An empty inline span, as a header line shows its credit: the frame hides everything around it.
const titleParameters = "parameters: { heading, subtitle: p.string({ label: 'Subtitle', default: 'A book made in ImageFlow' }) },\n      render: (ctx) => {\n        const at = ctx.geometry.design(canvas);\n        return <PagePaper context={ctx}>";
assert.ok(source.includes(titleParameters));
source = source.replace(titleParameters, titleParameters.replace(") },", "), credit: p.string({ label: 'Authors', default: '', markdown: 'inline' }) },") +
  '\n<div style={{ ...ctx.geometry.css(at.page(margin, 20, page - 2 * margin, 60)), display: "flex", whiteSpace: "nowrap", fontSize: "60pt" }}>' +
  '<span style={{ minWidth: 0, overflow: "hidden" }}><ctx.Text presentation="inline" parameter="credit" as="span" /></span></div>');
await writeFile(templateFile, source);
const projectFile = join(book, 'project.json');
const initial = JSON.parse(await readFile(projectFile, 'utf8'));
// The typographic title page, which the sample book replaces with its title photo.
initial.spreads = [{ ...initial.spreads[0], definition: 'title', boxes: {} }, initial.spreads[1]];
await writeFile(projectFile, JSON.stringify(initial, null, 2));
const firstId = initial.spreads[0].id;
const saved = async (path = 'heading') => JSON.parse(await readFile(projectFile, 'utf8')).spreads[0].params[path];
const ready = 'iframe.canvas-live-frame[data-current][data-ready]';
let app;
try {
  app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
  await app.evaluate(({ dialog }) => { dialog.showMessageBox = async () => ({ response: 0, checkboxChecked: false }); });
  let w = await testBook(app, book, false);
  w.setDefaultTimeout(20000);
  await w.setViewportSize({ width: 1500, height: 1000 }).catch(() => {});
  w.on('console', (message) => { if (message.type() === 'error') console.error('renderer:', message.text()); });
  const artwork = () => w.frameLocator(ready);
  const occurrence = (index = 0, path = 'heading') => artwork().locator('[data-spread="' + firstId + '"] [data-edit="' + path + '"]').nth(index);
  const editor = () => w.frameLocator('.inline-text-editor iframe');
  const input = () => editor().getByRole('textbox');
  async function open(index = 0, path = 'heading') {
    await w.locator(ready).waitFor();
    const target = occurrence(index, path);
    await target.scrollIntoViewIfNeeded();
    const box = await target.boundingBox();
    await clickPage(w, box.x + box.width * .5, box.y + box.height * .5);
    await input().waitFor();
    await w.locator('.inline-text-editor.showing').waitFor();
  }
  // Escape, Tab and single-line Enter close or replace the editor frame on key-down. Playwright's keyboard.press then
  // waits for a key-up the gone frame never acknowledges, which hung CI on a slow runner. Send the key-down to the field
  // instead: it runs the same handler as the real key and doesn't wait on the replaced frame.
  async function frameKey(combo) {
    const key = combo.replace('Shift+', '');
    await input().evaluate((node, { key, shiftKey }) => {
      node.dispatchEvent(new KeyboardEvent('keydown', { key, shiftKey, bubbles: true, cancelable: true }));
    }, { key, shiftKey: combo.startsWith('Shift+') });
  }
  // A real click inside the editor's frame. Just after the frame appears, Chromium can still send the pointer to the
  // app's page (an out-of-process frame's hit testing lags its layout), and the field loses the focus. Move until the
  // frame receives the pointer, then click.
  async function clickEditor(x, y) {
    await input().evaluate(() => {
      window.__pointerSeen = false;
      window.addEventListener('mousemove', () => { window.__pointerSeen = true; }, { once: true, capture: true });
    });
    for (let n = 0; !await input().evaluate(() => window.__pointerSeen); n++) {
      assert.ok(n < 100, 'the pointer reaches the editor frame');
      await w.mouse.move(x + n % 2, y);
      await new Promise((resolve) => setTimeout(resolve, 30));
    }
    await w.mouse.click(x, y);
  }
  // Escape with unsaved typing asks before discarding it.
  const discardPrompt = () => w.getByRole('alertdialog', { name: 'Discard changes' });
  async function discardTyping() {
    await frameKey('Escape');
    await discardPrompt().getByRole('button', { name: 'Discard Changes', exact: true }).click();
    await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  }
  async function done() {
    // The editor waits for its own save to render; that wait is not a pause, so no recovery panel shows meanwhile.
    await w.evaluate(() => {
      window.__doneRecovery = false;
      window.__doneWatch?.disconnect();
      window.__doneWatch = new MutationObserver(() => { if (document.querySelector('.inline-text-recovery')) window.__doneRecovery = true; });
      window.__doneWatch.observe(document.body, { childList: true, subtree: true });
    });
    assert.match(await w.getByRole('button', { name: 'Done', exact: true }).getAttribute('title'), /^Done \((↩|⌘↩)\)$/, 'Done names itself and its key');
    await w.getByRole('button', { name: 'Done', exact: true }).click();
    await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
    await w.locator(ready).waitFor();
    assert.equal(await w.evaluate(() => { window.__doneWatch.disconnect(); return window.__doneRecovery; }), false, 'Done shows no recovery panel');
  }
  const baseline = await saved();
  await open(1);
  assert.equal(await occurrence(0).getAttribute('data-if-editing'), null);
  await occurrence(1).evaluate((node) => { if (!node.hasAttribute('data-if-editing')) throw new Error('Only activated occurrence hides'); });
  const styles = (node) => node.evaluate((node) => {
    const css = getComputedStyle(node); return [css.fontFamily, css.fontSize, css.lineHeight, css.letterSpacing, css.width, css.textWrapMode];
  });
  assert.deepEqual(await styles(input()), await styles(occurrence(1)), 'same typography, width and line wrapping');
  await input().fill('Pending heading');
  await checkCompositionKeys(input());
  assert.equal(await saved(), baseline, 'typing stays pending');
  if (process.env.INLINE_TEXT_SCREENSHOT) await w.screenshot({ path: process.env.INLINE_TEXT_SCREENSHOT });
  assert.equal(await occurrence(0).innerText(), baseline, 'other occurrence stays confirmed');
  await frameKey('Escape');
  await discardPrompt().getByRole('button', { name: 'Keep Editing', exact: true }).click();
  await discardPrompt().waitFor({ state: 'detached' });
  assert.equal(await input().innerText(), 'Pending heading', 'Keep Editing keeps the typing');
  await discardTyping();
  assert.equal(await saved(), baseline);
  console.log('pending typing, occurrence and Escape passed');

  // Typing closed without saving is backed up: opening the field again offers it back, also after an unrelated change and a
  // reload (each gives the book a new revision id, which the backup must not be keyed by), and Dismiss forgets it.
  {
    const changed = JSON.parse(await readFile(projectFile, 'utf8'));
    changed.spreads[0].params.subtitle = 'Unrelated change';
    await writeFile(projectFile, JSON.stringify(changed, null, 2));
    await artwork().getByText('Unrelated change').waitFor();
  }
  await open(1);
  const offer = () => w.getByRole('status').filter({ hasText: 'Unsaved text from' });
  await offer().getByRole('button', { name: 'Restore', exact: true }).click();
  await offer().waitFor({ state: 'detached' });
  for (let n = 0; n < 100 && await input().innerText() !== 'Pending heading'; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(await input().innerText(), 'Pending heading', 'the draft is restored into the field');
  assert.equal(await saved(), baseline, 'a restored draft stays pending until Done');
  await discardTyping();
  await w.close();
  w = await testBook(app, book, false);
  w.setDefaultTimeout(20000);
  await w.setViewportSize({ width: 1500, height: 1000 }).catch(() => {});
  await open(1);
  assert.match(await offer().innerText(), /Pending heading/, 'the draft is offered after a reload');
  await offer().getByRole('button', { name: 'Dismiss', exact: true }).click();
  await offer().waitFor({ state: 'detached' });
  await frameKey('Escape');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  await open(1);
  assert.equal(await offer().count(), 0, 'a dismissed draft is not offered again');
  await frameKey('Escape');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  console.log('draft backup and restore passed');

  // An agent's save on another spread goes through while text is edited on the page, and the editor keeps its
  // typing and saves it afterwards (#231). A save on the edited spread is still refused.
  {
    const { Client } = await import('@modelcontextprotocol/client');
    const { StdioClientTransport } = await import('@modelcontextprotocol/client/stdio');
    const connection = await w.evaluate(() => window.imageflow.mcpSettings(true));
    const client = new Client({ name: 'Inline text beside an agent', version: '1' });
    await client.connect(new StdioClientTransport({ ...connection.value.launch, stderr: 'pipe' }));
    try {
      const call = async (name, args) => {
        const result = await client.callTool({ name, arguments: args }, { timeout: 60000 });
        return { error: !!result.isError, data: result.structuredContent ?? JSON.parse(result.content.find((item) => item.type === 'text').text) };
      };
      const { projects } = (await call('list_books', {})).data;
      const { project, revision } = projects.find((item) => item.folder === book);
      await open(0);
      await input().fill('Typed beside');
      // Neither save pauses the editor: no recovery panel, not even for a frame while the agent's revision renders (F-042).
      await w.evaluate(() => {
        const seen = window.__inlinePaused = { recovery: false, status: [], exportDisabled: false };
        new MutationObserver(() => {
          if (document.querySelector('.inline-text-recovery')) seen.recovery = true;
          // One status line for the whole save, and a toolbar that stays as it was.
          const status = document.querySelector('.status')?.textContent ?? '';
          if (status && seen.status.at(-1) !== status) seen.status.push(status);
          if (document.querySelector('.export-button')?.disabled) seen.exportDisabled = true;
        }).observe(document.body, { childList: true, subtree: true, characterData: true, attributes: true });
      });
      const other = initial.spreads[1].id;
      const same = await call('apply_book_changes', { project, expectedRevision: revision, idempotencyKey: 'inline-same', label: 'Agent heading',
        operations: [{ op: 'set_parameter', scope: 'spread', spread: firstId, key: 'heading', value: 'Agent heading' }] });
      assert.equal(same.data.error?.code, 'EDIT_IN_PROGRESS', JSON.stringify(same.data));
      const beside = await call('apply_book_changes', { project, expectedRevision: revision, idempotencyKey: 'inline-beside', label: 'Agent clears a box',
        operations: [{ op: 'clear_box', spread: other, box: 'hero' }] });
      assert.equal(beside.error, false, JSON.stringify(beside.data));
      assert.equal(beside.data.committed, true);
      const project1 = JSON.parse(await readFile(projectFile, 'utf8'));
      assert.equal(project1.spreads[1].boxes.hero?.photo, undefined, 'the agent cleared the other spread');
      // Typing goes on while the agent's revision renders.
      await input().press('End');
      await input().pressSequentially(' the agent');
      assert.equal(await input().inputValue().catch(() => input().innerText()), 'Typed beside the agent', 'the typing is kept');
      await w.locator(ready).waitFor();
      const seen = await w.evaluate(() => window.__inlinePaused);
      assert.equal(seen.recovery, false, 'the editor never paused for the agent save');
      assert.ok(!seen.status.some((text) => text.startsWith('Updating the book')), 'one status line for the agent save: ' + JSON.stringify(seen.status));
      assert.equal(seen.exportDisabled, false, 'Export stays enabled through the agent save');
      await done();
      assert.equal(await saved(), 'Typed beside the agent', 'the typing saves after the agent change');
      assert.equal(JSON.parse(await readFile(projectFile, 'utf8')).spreads[1].boxes.hero?.photo, undefined, 'and keeps the agent change');
    } finally { await client.close().catch(() => {}); }
  }
  console.log('agent save beside an open text editor passed');

  // Line wrapping comes from the template, including the starter's pre-line class. While editing, every typed space
  // shows (a trailing one too, so the caret moves); the saved text keeps them and the artwork collapses them again.
  await open();
  assert.deepEqual(await input().evaluate((node) => [getComputedStyle(node).whiteSpaceCollapse, getComputedStyle(node).textWrapMode]), ['break-spaces', 'wrap']);
  await input().fill('Ana');
  await input().press('End');
  const caretX = () => input().evaluate(() => { const rect = getSelection().getRangeAt(0).getClientRects()[0] ?? getSelection().getRangeAt(0).getBoundingClientRect(); return rect.right; });
  const beforeSpace = await caretX();
  await input().pressSequentially(' ');
  assert.ok(await caretX() > beforeSpace + 2, 'a typed trailing space moves the caret');
  await input().fill('');
  await input().pressSequentially('  Two  spaces  ');
  assert.equal(await input().innerText(), '  Two  spaces  ', 'typed spaces show while editing');
  await done();
  assert.equal(await saved(), '  Two  spaces  ');
  assert.equal(await occurrence().evaluate((node) => getComputedStyle(node).whiteSpace), 'pre-line');
  assert.equal(await occurrence().innerText(), 'Two spaces', 'the artwork collapses them as the template does');
  console.log('authored whitespace and literal saved spaces passed');


  await open();
  await input().fill('First line');
  await w.keyboard.press('Enter');
  await input().pressSequentially('Second line');
  await done();
  assert.equal(await saved(), 'First line\nSecond line');
  assert.equal(await occurrence(1).innerText(), 'First line\nSecond line');
  assert.equal(await occurrence().getAttribute('data-if-editing'), null);
  assert.equal(await w.locator('.artwork-list [contenteditable], .artwork-list [data-if-editing]').count(), 0);
  console.log('multiline commit and pure artwork passed');

  await open();
  await input().fill('Plain');
  await input().evaluate((node) => {
    const data = new DataTransfer(); data.setData('text/plain', ' pasted\r\ntext'); data.setData('text/html', '<b>WRONG</b>');
    node.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
  });
  assert.equal(await input().locator('b').count(), 0);
  await done();
  assert.equal(await saved(), 'Plain pasted\ntext');
  console.log('plain paste passed');

  await open();
  await input().fill('x'.repeat(91));
  await w.getByRole('button', { name: 'Done', exact: true }).click();
  await w.getByRole('alert').filter({ hasText: 'at most 90' }).waitFor();
  assert.equal(await saved(), 'Plain pasted\ntext');
  assert.equal(await input().innerText(), 'x'.repeat(91));
  await w.getByRole('button', { name: 'Edit Heading', exact: true }).click();
  await w.getByRole('alert').filter({ hasText: 'Fix the text or choose Discard to continue' }).waitFor();
  assert.equal(await w.locator('.inline-text-editor').count(), 1, 'failed navigation retains the draft with explicit recovery');
  await input().fill('Composition');
  await input().dispatchEvent('compositionstart');
  await w.keyboard.press('Meta+Enter');
  assert.equal(await saved(), 'Plain pasted\ntext', 'IME Enter does not commit');
  await w.getByRole('button', { name: 'Done', exact: true }).click();
  assert.equal(await saved(), 'Plain pasted\ntext', 'flush waits for compositionend');
  await input().dispatchEvent('compositionend');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  assert.equal(await saved(), 'Composition');
  console.log('constraints and IME flush passed');

  // The starter's heading is `markdown: 'inline'`: markers convert while typing, shortcuts and the toolbar format the
  // selection, and Undo right after a conversion brings the typed markers back.
  await open();
  await input().fill('');
  await input().pressSequentially('A **bold** and ~~old~~ word');
  assert.equal(await input().locator('strong').innerText(), 'bold');
  assert.equal(await input().locator('s').innerText(), 'old');
  await input().press('ControlOrMeta+a');
  await input().press('ControlOrMeta+i');
  assert.equal(await input().locator('em').count() > 0, true);
  if (process.env.FORMATTED_TEXT_SCREENSHOT) await w.screenshot({ path: process.env.FORMATTED_TEXT_SCREENSHOT });
  await done();
  assert.equal(await saved(), '*A **bold** and ~~old~~ word*');
  assert.equal(await occurrence(1).locator('strong').innerText(), 'bold', 'every occurrence shows the formatting');
  assert.equal(await occurrence(1).locator('em').count() > 0, true);
  await open();
  await input().press('ControlOrMeta+a');
  await input().press('ControlOrMeta+i');
  assert.equal(await input().locator('em').count(), 0, 'italic toggles off for the whole selection');
  await input().pressSequentially('2*3*');
  assert.equal(await input().locator('em').innerText(), '3', 'a matching closing star converts');
  await input().press('ControlOrMeta+z');
  assert.equal(await input().locator('em').count(), 0, 'Undo brings the typed stars back');
  await input().pressSequentially('4');
  await w.getByRole('button', { name: 'Bold (⌘B)', exact: true }).waitFor();
  await done();
  assert.equal(await saved(), '2\\*3\\*4');
  assert.equal(await occurrence().innerText(), '2*3*4');
  console.log('formatted text passed');

  await open(0, 'subtitle');
  await input().fill('Single line');
  await frameKey('Enter');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  assert.equal(await saved('subtitle'), 'Single line');
  await w.locator(ready).waitFor();
  console.log('single line Enter passed');

  await open();
  await input().fill('Keyboard heading');
  await frameKey('Tab');
  await editor().getByRole('textbox', { name: 'Subtitle', exact: true }).waitFor();
  assert.equal(await saved(), 'Keyboard heading');
  await frameKey('Shift+Tab');
  await editor().getByRole('textbox', { name: 'Heading', exact: true }).waitFor();
  await editor().locator('body').evaluate(() => { window.inlineTextInstance = 'retained'; });
  await w.setViewportSize({ width: 1300, height: 900 }).catch(() => {});
  assert.equal(await editor().locator('body').evaluate(() => window.inlineTextInstance), 'retained');
  await frameKey('Escape');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  await w.setViewportSize({ width: 1500, height: 1000 }).catch(() => {});
  console.log('Tab navigation and stable resize passed');


  await open();
  await input().fill('');
  await done();
  assert.equal(await saved(), '');
  await occurrence().locator('.if-text-placeholder').waitFor();
  console.log('empty heading passed');

  // An empty `as="span"` field takes typed keys, not only fill(): Chromium had no caret position in it.
  // Empty, it has no width, which Playwright counts as hidden: wait for the editor instead of the textbox.
  {
    await w.locator(ready).waitFor();
    await occurrence(0, 'credit').scrollIntoViewIfNeeded();
    const box = await occurrence(0, 'credit').boundingBox();
    await clickPage(w, box.x + box.width * .5, box.y + box.height * .5);
    await w.locator('.inline-text-editor.showing').waitFor();
  }
  assert.equal(await input().getAttribute('contenteditable'), 'true');
  // Typed right away, with no click in the editor first.
  await w.keyboard.type('Ana');
  assert.equal(await input().innerText(), 'Ana');
  // With text it is inline again, wrapping as on the page; cleared, it holds the caret again.
  assert.equal(await input().evaluate((node) => getComputedStyle(node).display), 'inline');
  for (let i = 0; i < 3; i++) await w.keyboard.press('Backspace');
  assert.equal(await input().evaluate((node) => getComputedStyle(node).display), 'inline-block');
  // A click in the editor beside the (empty) text keeps the field: it lands on the hidden sheet around it.
  const besideBox = await w.locator('.inline-text-editor').boundingBox();
  await clickEditor(besideBox.x + besideBox.width * .9, besideBox.y + besideBox.height * .5);
  await w.keyboard.type('Ana');
  assert.equal(await input().innerText(), 'Ana');
  await done();
  assert.equal(await saved('credit'), 'Ana');
  console.log('empty inline span passed');

  // Shortened, the text leaves room in the editor beside it: a click there keeps the caret, at the end.
  {
    const box = await occurrence(0, 'credit').boundingBox();
    await clickPage(w, box.x + box.width * .5, box.y + box.height * .5);
    await w.locator('.inline-text-editor.showing').waitFor();
    await w.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  }
  // To the end of the line. On macOS the End key does not move the caret: it scrolls the book away, with an animation
  // the click below would race.
  await w.keyboard.press(process.platform === 'darwin' ? 'Meta+ArrowRight' : 'End');
  await w.keyboard.press('Backspace');
  await w.keyboard.press('Backspace');
  {
    // In the frame's own coordinates: the editor scales the frame, which the boxes Playwright reports inside it miss.
    const { right, middle, width } = await input().evaluate((node) => {
      const rect = node.getBoundingClientRect();
      return { right: rect.right, middle: rect.top + rect.height / 2, width: innerWidth };
    });
    const frame = await w.locator('.inline-text-editor').evaluate((node) => {
      const { x, y, width } = node.getBoundingClientRect();
      return { x, y, scale: width / node.offsetWidth };
    });
    assert.ok(width - right > 40, 'room beside the text to click');
    // Just past the text rather than halfway to the frame's edge: after a save the box can still shrink to the saved
    // text's width while it shows, and a click outside it lands on the canvas, which saves and closes the editor.
    await clickEditor(frame.x + (right + 20) * frame.scale, frame.y + middle * frame.scale);
  }
  await w.keyboard.type('le');
  assert.equal(await input().innerText(), 'Ale');
  await done();
  assert.equal(await saved('credit'), 'Ale');
  console.log('click beside the text passed');

  await open();
  await input().fill('Native');
  await input().pressSequentially(' typing');
  await w.waitForFunction(() => true);
  for (let n = 0; n < 50 && !await app.evaluate(({ Menu }) => Menu.getApplicationMenu().getMenuItemById('native-undo').visible); n++) await new Promise((resolve) => setTimeout(resolve, 50));
  await w.keyboard.press((process.platform === 'darwin' ? 'Meta' : 'Control') + '+z');
  await w.waitForFunction(() => true);
  for (let n = 0; n < 50 && await input().innerText() === 'Native typing'; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.notEqual(await input().innerText(), 'Native typing', 'native menu Undo edits typing');
  assert.equal(await saved(), '', 'typing Undo does not undo the book');
  await w.keyboard.press((process.platform === 'darwin' ? 'Meta' : 'Control') + '+Shift+z');
  for (let n = 0; n < 50 && await input().innerText() !== 'Native typing'; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(await input().innerText(), 'Native typing');
  await done();
  // The file changes before the app has moved to the new revision and the book view shows it; an editor opened in
  // between belongs to the earlier revision, and is disabled or gone once the view catches up. Wait for the view.
  const revision = () => w.evaluate(async () => (await window.imageflow.currentProject()).value.id);
  let since = await revision();
  await w.getByRole('button', { name: 'Undo', exact: true }).click();
  for (let n = 0; n < 50 && await saved() !== ''; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(await saved(), '', 'one book Undo reverses a whole typing session');
  await bookShows(w, { since });
  since = await revision();
  await w.getByRole('button', { name: 'Redo', exact: true }).click();
  for (let n = 0; n < 50 && await saved() !== 'Native typing'; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(await saved(), 'Native typing');
  await bookShows(w, { since });
  console.log('native typing and book Undo/Redo passed');

  await open();
  await input().fill('Retry save');
  await app.evaluate(({ ipcMain }) => {
    const original = ipcMain._invokeHandlers.get('project:save');
    ipcMain.removeHandler('project:save');
    ipcMain.handle('project:save', () => {
      ipcMain.removeHandler('project:save'); ipcMain.handle('project:save', original);
      return { error: 'Injected save failure' };
    });
  });
  await w.getByRole('button', { name: 'Done', exact: true }).click();
  await w.getByRole('alert').filter({ hasText: 'could not be saved' }).waitFor();
  assert.equal(await input().innerText(), 'Retry save');
  assert.equal(await saved(), 'Native typing');
  await done();
  assert.equal(await saved(), 'Retry save');
  console.log('failed save retains typing and retry passed');

  await open();
  await input().fill('Outside apply');
  const second = await occurrence(1).boundingBox();
  await clickPage(w, second.x + second.width * .5, second.y + second.height * .5);
  for (let n = 0; n < 100 && await saved() !== 'Outside apply'; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(await saved(), 'Outside apply');
  // The editor moves to the clicked occurrence once the book shows the applied text; the first one's editor closes.
  await occurrence(1).and(artwork().locator('[data-if-editing]')).waitFor();
  await input().waitFor();
  assert.equal(await input().innerText(), 'Outside apply');
  await frameKey('Escape');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  console.log('outside apply and switching occurrence passed');

  // The outer gesture cannot start canvas commands before the text has applied.
  await open();
  await input().fill('Gesture guard');
  await w.locator('.stage').evaluate((stage) => {
    window.outerPresses = 0;
    stage.addEventListener('pointerdown', () => { window.outerPresses++; });
    stage.addEventListener('mousedown', () => { window.outerPresses++; });
  });
  const next = await occurrence(1).boundingBox();
  await clickPage(w, next.x + next.width * .5, next.y + next.height * .5);
  for (let n = 0; n < 100 && await saved() !== 'Gesture guard'; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(await saved(), 'Gesture guard');
  assert.equal(await w.evaluate(() => window.outerPresses), 0, 'the canvas receives no premature press');
  await occurrence(1).and(artwork().locator('[data-if-editing]')).waitFor();
  await input().waitFor();
  await frameKey('Escape');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });

  // A trusted-activation action is never replayed synthetically; the next real click performs it.
  await w.evaluate(() => {
    window.trustedActions = [];
    const button = document.createElement('button'); button.id = 'trusted-test';
    button.textContent = 'Trusted action'; button.dataset.requiresUserActivation = '';
    button.style.cssText = 'position:fixed;left:400px;top:60px;z-index:1000';
    button.addEventListener('click', (event) => window.trustedActions.push(event.isTrusted));
    document.body.append(button);
  });
  await open();
  await input().fill('Trusted action draft');
  await w.locator('#trusted-test').click();
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  assert.deepEqual(await w.evaluate(() => window.trustedActions), []);
  await w.locator('#trusted-test').click();
  assert.deepEqual(await w.evaluate(() => window.trustedActions), [true]);
  await w.locator('#trusted-test').evaluate((node) => node.remove());
  console.log('pointer isolation and trusted activation passed');

  await open();
  await input().fill('Unsaved external draft');
  const changed = JSON.parse(await readFile(projectFile, 'utf8'));
  changed.spreads[0].params.heading = 'External heading';
  await writeFile(projectFile, JSON.stringify(changed, null, 2));
  await w.getByRole('alert').filter({ hasText: 'changed while' }).waitFor();
  assert.equal(await w.getByRole('textbox', { name: 'Unsaved text — copy before discarding' }).inputValue(), 'Unsaved external draft');
  assert.equal(await saved(), 'External heading');
  await w.getByRole('button', { name: 'Discard', exact: true }).click();
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  await open();
  assert.equal(await input().innerText(), 'External heading');
  await frameKey('Escape');
  await w.locator('.inline-text-editor').waitFor({ state: 'detached' });
  console.log('external conflict recovery passed');

  await w.close();
  w = await testBook(app, book, false);
  await w.setViewportSize({ width: 1500, height: 1000 }).catch(() => {});
  await w.locator(ready).waitFor();
  assert.equal(await occurrence().innerText(), 'External heading', 'reopen uses confirmed text');
  const inspectorHeading = w.getByRole('button', { name: 'Edit Heading', exact: true });
  await inspectorHeading.focus();
  await w.keyboard.press('Enter');
  await w.locator('.edit-popover').waitFor();
  assert.equal(await w.locator('.inline-text-editor').count(), 0);
  await w.locator('.edit-popover').press('Escape');
  console.log('reopen and keyboard panel route passed');

  const id = await w.locator(ready).getAttribute('data-revision');
  const capture = () => w.evaluate(({ id, spread }) => window.imageflow.checkBook(id, { preview: { target: { spread }, maxEdge: 600 } }), { id, spread: firstId });
  console.log('capturing confirmed artwork');
  const confirmedImage = await capture();
  console.log('captured confirmed artwork');
  assert.ok(confirmedImage.value?.image?.data, JSON.stringify(confirmedImage.error));
  await open();
  await input().fill('Unconfirmed export typing');
  const pendingImage = await capture();
  console.log('captured artwork with pending typing');
  assert.equal(pendingImage.value?.image?.data, confirmedImage.value.image.data, 'MCP artwork path excludes typing and UI');
  const pdf = join(work, 'confirmed.pdf');
  await app.evaluate(({ dialog }, path) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath: path });
    dialog.showMessageBox = async () => ({ response: 1 });
  }, pdf);
  console.log('exporting proof');
  const exported = await w.evaluate((id) => window.imageflow.exportBook(id), id);
  assert.ok(!exported.error, exported.error);
  const pdfText = execFileSync('pdftotext', [pdf, '-'], { encoding: 'utf8' });
  assert.ok(pdfText.includes('External heading'));
  assert.ok(!pdfText.includes('Unconfirmed export typing'));
  await discardTyping();
  console.log('proof export contains confirmed text only');

  // A transformed node must retain the accessible parameter route.
  await writeFile(templateFile, source.replace(heading, heading.replace('as="h1"', 'as="h1" style={{ transform: "rotate(8deg)" }}')));
  await w.waitForFunction(() => !document.querySelector('iframe.canvas-live-frame.canvas-live-frame-pending'));
  for (let n = 0; n < 100; n++) {
    const transform = await occurrence().evaluate((node) => getComputedStyle(node).transform).catch(() => 'none');
    if (transform !== 'none') break;
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  const tilted = await occurrence().boundingBox();
  await clickPage(w, tilted.x + tilted.width * .5, tilted.y + tilted.height * .5);
  await w.locator('.edit-popover').waitFor();
  assert.equal(await w.locator('.inline-text-editor').count(), 0);
  await w.locator('.edit-popover').press('Escape');
  console.log('transformed fallback passed');

  // Restore a normal heading and verify display-only capitalization is not saved into the string.
  await writeFile(templateFile, source.replace(heading, heading.replace('as="h1"', 'as="h1" style={{ textTransform: "uppercase" }}')));
  for (let n = 0; n < 100; n++) {
    const css = await occurrence().evaluate((node) => getComputedStyle(node).textTransform).catch(() => 'none');
    if (css === 'uppercase') break;
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  await open();
  await input().fill('Keep lowercase');
  await done();
  assert.equal(await saved(), 'Keep lowercase');
  console.log('display-only capitalization passed');

  // Text too small on screen to edit where it prints opens the panel, with nothing but its field (UI-011).
  await writeFile(templateFile, source.replace(heading, heading.replace('as="h1"', 'as="h1" style={{ fontSize: "6pt", lineHeight: 1 }}')
    .replace('page - 2 * margin, 110)', 'page - 2 * margin, 6)')));
  for (let n = 0; n < 200; n++) {
    const height = await occurrence().boundingBox().then((box) => box?.height ?? 99).catch(() => 99);
    if (height < 12) break;
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  const small = await occurrence().boundingBox();
  assert.ok(small.height < 12, 'The heading is too small for on-page editing: ' + small.height);
  await clickPage(w, small.x + small.width * .5, small.y + small.height * .5);
  const panel = w.locator('.edit-popover');
  await panel.waitFor();
  assert.doesNotMatch(await panel.innerText(), /too small/);
  assert.equal(await panel.getByRole('button', { name: 'Zoom In to Edit on Page' }).count(), 0);
  assert.equal(await w.locator('.inline-text-editor').count(), 0);
  // Escape asks before it discards text typed in the panel, with the same question as on the page; with nothing typed
  // it closes at once.
  const untyped = await saved();
  const panelField = panel.getByRole('textbox', { name: 'Heading', exact: true });
  await panelField.fill('Typed in the panel');
  await w.keyboard.press('Escape');
  await discardPrompt().getByRole('button', { name: 'Keep Editing', exact: true }).click();
  assert.equal(await panelField.inputValue(), 'Typed in the panel', 'Keep Editing keeps the typing');
  assert.ok(await panelField.evaluate((node) => node === document.activeElement), 'Keep Editing returns to the field');
  await w.keyboard.press('Escape');
  await discardPrompt().getByRole('button', { name: 'Discard Changes', exact: true }).click();
  await panel.waitFor({ state: 'detached' });
  await clickPage(w, small.x + small.width * .5, small.y + small.height * .5);
  await panel.waitFor();
  assert.equal(await panelField.inputValue(), untyped, 'Discard Changes saved nothing');
  assert.equal(await saved(), untyped);
  // Leaving the field applies what was typed, as in the Inspector and the bars, and the panel stays.
  await panelField.fill('Applied on leaving');
  await panel.getByRole('button', { name: 'Close', exact: true }).focus();
  for (let n = 0; n < 100 && await saved() !== 'Applied on leaving'; n++) await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(await saved(), 'Applied on leaving');
  assert.equal(await panel.count(), 1);
  await w.keyboard.press('Escape');
  await panel.waitFor({ state: 'detached' });
  console.log('small text opens the plain panel, where Escape asks before discarding');

  // Ownership is tested through both the page and the Inspector, and includes an editor's layout fields.
  const ownedBook = join(work, 'Owned.imageflow');
  await copySample(join(root, 'sample', 'starter'), ownedBook);
  await writeFile(join(ownedBook, 'template/index.tsx'), `
import { defineTemplate, p, Spread, printFormat, mm } from 'imageflow';
const string = (label) => p.string({label, default:'Default text'});
export default defineTemplate({id:'imageflow-starter',version:'1',contract:1,
  format:printFormat({label:'Test',trim:{width:mm(200),height:mm(200)},bleed:mm(0),safe:mm(5),ends:'inside-covers',pageCount:{min:2,max:20,step:2}}),
  parameters:{title:string('Book title')},
  editors:{titles:{label:'Owned book title',parameters:['title'],component:({Control})=><Control parameter="title"/>}},
  spreads:({spread})=>({owned:spread({label:'Ownership',parameters:{heading:string('Spread title')},
    boxes:{hero:{type:'photo',label:'Photo',parameters:{caption:string('Caption')}}},
    elements:{note:{label:'Note',parameters:{text:string('Element text')},
      editor:{label:'Owned note',parameters:['text'],spread:['heading'],component:({Control})=><><Control parameter="text"/><Control parameter="heading" scope="spread"/></>}}},
    render:(ctx)=><Spread>
      <ctx.PhotoBox id="hero" rect={{x:0,y:0,width:200,height:200}}/>
      <ctx.Element id="note" rect={{x:200,y:0,width:200,height:200}}/>
      <ctx.Text parameter="elements.note.text" presentation="inline" rect={{x:220,y:20,width:150,height:20}}/>
      <ctx.Text parameter="heading" presentation="inline" rect={{x:220,y:60,width:150,height:20}}/>
      <ctx.Text parameter="document.title" presentation="inline" rect={{x:220,y:100,width:150,height:20}}/>
      <ctx.Text parameter="boxes.hero.caption" presentation="inline" rect={{x:220,y:140,width:150,height:20}}/>
    </Spread>})})});`);
  const ownedProject = {...initial, spreads:[{id:firstId,definition:'owned',params:{},boxes:{},elements:{}}]};
  await writeFile(join(ownedBook, 'project.json'), JSON.stringify(ownedProject));
  console.log('opening ownership fixture');
  await w.close(); w = await testBook(app, ownedBook, false);
  console.log('ownership fixture opened');
  await w.setViewportSize({width:1500,height:1000}).catch(()=>{});
  await w.locator(ready).waitFor();
  for (const path of ['elements.note.text','heading','document.title']) {
    console.log('opening editor owner:', path);
    const node=occurrence(0,path); await node.scrollIntoViewIfNeeded();const box=await node.boundingBox();
    await clickPage(w, box.x+box.width/2,box.y+box.height/2);
    await w.locator('.element-editor').waitFor();
    assert.equal(await w.locator('.inline-text-editor').count(),0,'owned text opens its custom editor: '+path);
    const src=await w.locator('.element-editor iframe').getAttribute('src');
    assert.ok(src.includes(path==='document.title'?'editor=titles':'element=note'),src);
    await w.locator('.element-editor').getByRole('button',{name:'Close',exact:true}).click();
    await w.locator('.element-editor').waitFor({state:'detached'});
  }
  await open(1,'boxes.hero.caption');
  await frameKey('Escape');await w.locator('.inline-text-editor').waitFor({state:'detached'});
  const ownedHeading=w.getByRole('button',{name:'Edit Spread title',exact:true});
  await ownedHeading.focus();await w.keyboard.press('Enter');
  await w.locator('.element-editor').waitFor();
  assert.equal(await w.locator('.edit-popover').count(),0,'Inspector cannot bypass ownership');
  await w.locator('.element-editor').getByRole('button',{name:'Close',exact:true}).click();
  await w.locator('.element-editor').waitFor({state:'detached'});
  console.log('custom editor ownership and unowned box text passed');

  // Multi-paragraph ctx.Text (F-056): one <p> per paragraph, top-aligned across columns, editable on the page.
  const paraBook = join(work, 'Paragraphs.imageflow');
  await copySample(join(root, 'sample', 'starter'), paraBook);
  await writeFile(join(paraBook, 'template/styles.css'), `
.intro { column-count: 2; column-gap: 12mm; column-fill: auto; font: 11pt/1.4 Georgia, serif; }
.intro p { margin: 0; }
.intro p + p { margin-top: 6pt; }
`);
  await writeFile(join(paraBook, 'template/index.tsx'), `
import { defineTemplate, p, Spread, printFormat, mm } from 'imageflow';
import './styles.css';
export default defineTemplate({id:'imageflow-starter',version:'1',contract:1,
  format:printFormat({label:'Test',trim:{width:mm(200),height:mm(200)},bleed:mm(0),safe:mm(5),ends:'inside-covers',pageCount:{min:2,max:20,step:2}}),
  spreads:({spread})=>({intro:spread({label:'Intro',
    parameters:{
      richIntro:p.string({label:'Rich intro',default:'',multiline:true,markdown:'inline'}),
      plainIntro:p.string({label:'Plain intro',default:'',multiline:true}),
    },
    render:(ctx)=><Spread>
      <ctx.Text parameter="richIntro" presentation="inline" paragraphs className="intro" rect={{x:20,y:20,width:160,height:24}}/>
      <ctx.Text parameter="plainIntro" presentation="inline" paragraphs className="intro" rect={{x:220,y:20,width:160,height:24}}/>
    </Spread>})})});`);
  const paraProjectFile = join(paraBook, 'project.json');
  const paraSaved = async (path) => JSON.parse(await readFile(paraProjectFile, 'utf8')).spreads[0].params[path];
  await writeFile(paraProjectFile, JSON.stringify({
    ...initial,
    spreads: [{ id: firstId, definition: 'intro', params: {
      richIntro: 'First paragraph with enough words to fill the entire first column cleanly right down to its bottom edge before breaking.\n\nSecond paragraph starts at the top of the second column.',
      plainIntro: 'Alpha paragraph\n\nBeta paragraph',
    }, boxes: {}, elements: {} }],
  }));
  await w.close(); w = await testBook(app, paraBook, false);
  await w.setViewportSize({ width: 1500, height: 1000 }).catch(() => {});
  await w.locator(ready).waitFor();
  const richNode = occurrence(0, 'richIntro');
  assert.equal(await richNode.locator('p').count(), 2, 'renders one <p> per paragraph');
  const rects = await richNode.locator('p').evaluateAll((ps) => ps.map((el) => { const r = el.getBoundingClientRect(); return { left: r.left, top: r.top }; }));
  assert.ok(rects[1].left > rects[0].left + 20, 'second paragraph lands in the second column: ' + JSON.stringify(rects));
  assert.ok(Math.abs(rects[0].top - rects[1].top) < 2, 'second column paragraph aligns with first column top: ' + JSON.stringify(rects));
  // Inline-edit formatted paragraphs: Enter starts a new <p>, Shift+Enter adds a soft break, **bold** converts.
  await open(0, 'richIntro');
  assert.equal(await input().locator('p').count(), 2, 'inline editor edits the same <p> structure');
  await w.keyboard.press('Backspace');
  await w.keyboard.type('First **bold**');
  await w.keyboard.press('Shift+Enter');
  await w.keyboard.type('soft line');
  await w.keyboard.press('Enter');
  await w.keyboard.type('Second *para*');
  assert.equal(await input().locator('p').count(), 2, 'Enter created a second <p>');
  await done();
  assert.equal(await paraSaved('richIntro'), 'First **bold**\nsoft line\n\nSecond *para*');
  assert.equal(await richNode.locator('p').count(), 2);
  assert.equal(await richNode.locator('p strong').innerText(), 'bold');
  assert.equal(await richNode.locator('p em').innerText(), 'para');
  // Plain paragraphs: Enter creates a new <p> and saves joined by \n\n.
  await open(0, 'plainIntro');
  assert.equal(await input().locator('p').count(), 2);
  await w.keyboard.press('Backspace');
  await w.keyboard.type('One');
  await w.keyboard.press('Enter');
  await w.keyboard.type('Two');
  await done();
  assert.equal(await paraSaved('plainIntro'), 'One\n\nTwo');
  console.log('multi-paragraph ctx.Text passed');
  console.log('Inline text smoke passed:', work);
} catch (error) {
  if (app) {
    for (const w of app.windows()) {
      console.error('Window', w.url());
      if (w.url() === 'imageflow://editor/') {
        console.error(await w.locator('body').innerText().catch(() => 'closed'));
        await w.screenshot({ path: join(work, 'failure.png') }).catch(() => {});
      }
    }
  }
  throw error;
} finally {
  if (app) await closeApp(app);
  if (process.env.KEEP_INLINE_TEXT_FIXTURE !== '1') await rm(work, { recursive: true, force: true });
}
