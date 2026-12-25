// Opens the app on a disposable starter book and drives the native parameter inspector through
// IMAGEFLOW_TEST_CONTROL: sheet 0's real sections and fields load below the layout picker, a spread setting
// (the title spread's heading) and a book setting (page numbers) commit through the form's own change path,
// and each undoes through the sidebar's history. The On-this-spread section rides the same state: its rows
// list the sheet's photo and text boxes with their values, a click selects that element on the canvas (the
// live editor opens the crop or text editor a click on the page itself would), and every section — the
// contents and the parameters included — folds alike and hands its room to the rest of the pane. The
// compact rail keeps the contents as icons below the layout column. Selecting a photo also shows the native
// Selected photo section (photo, Replace, caption button, the box's own parameters and attached marked
// fields), whose box parameter saves and undoes and disappears when the crop editor closes; a story box's
// on-canvas popover must be genuinely visible, not 0×0 or under a hidden ancestor. After every step the
// embedded editor must show the selected spread at the saved revision, the form must show the new values,
// and no preview may drop to a placeholder.
// Usage: npm run build && bash mac/build.sh && node mac/checks/inspector.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-inspector-'));
const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
output.on('line', line => {
  if (line.startsWith('TEST ')) pending?.(JSON.parse(line.slice(5)));
  else console.error(line);
});
function request(command) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + command.cmd)), 30000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const action = (op, args) => request({ cmd: 'sidebar', op, ...args });
const inspector = (op, args) => request({ cmd: 'inspector', op, ...args });
const panels = (op, args) => request({ cmd: 'panels', op, ...args });

const liveFrame = () => request({ cmd: 'eval', script: `(() => {
  const f = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
  return f ? [f.dataset.spread, f.dataset.revision] : [];
})()` });

async function settled() {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await action('state');
    if (state.ready && state.rendered && state.aligned) {
      assert.deepEqual(JSON.parse((await liveFrame()).result), [state.ids[state.selection], state.revision], 'stale embedded editor');
      return state;
    }
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error('The app did not settle ' + JSON.stringify(state));
}

/// Waits until the form describes `sheet` with real fields and `ready` (a predicate on its state) holds.
async function inspectorState(sheet, ready = () => true) {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await inspector('state');
    if (state.sheet === sheet && state.title && !state.busy && ready(state)) return state;
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error('The inspector did not settle ' + JSON.stringify(state));
}

/// Waits until an edit (or the undo of one) has landed: the book is back to a live editor at the saved revision
/// and the form shows what `ready` expects.
async function editSettled(ready, what) {
  const deadline = Date.now() + 90000;
  let book, form;
  do {
    book = await action('state');
    form = await inspector('state');
    if (book.ready && book.rendered && book.aligned && !form.busy && ready(form)) {
      assert.deepEqual(JSON.parse((await liveFrame()).result), [book.ids[book.selection], book.revision],
        'the live editor did not reopen at the new revision');
      return { book, form };
    }
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error(what + ' did not settle ' + JSON.stringify({ ...form, book }));
}

/// Waits until the native "Selected photo" section shows its loaded state (a predicate refines which one).
async function selectedPhotoState(ready = () => true, what = 'section') {
  const deadline = Date.now() + 30000;
  let state;
  do {
    state = await inspector('state');
    const photo = state.selectedPhoto;
    if (photo?.visible && photo.loaded && ready(photo)) return photo;
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error('the selected photo ' + what + ' did not show ' + JSON.stringify(state?.selectedPhoto));
}

/// Waits until the selected-photo section has disappeared and the spread inspector is back.
async function waitPhotoClosed(what) {
  const deadline = Date.now() + 30000;
  let state;
  do {
    state = await inspector('state');
    if (!state.selectedPhoto.visible && !state.selectedPhoto.active) return state;
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error(what + ' did not hide the selected-photo section ' + JSON.stringify(state?.selectedPhoto));
}

// The sidebar lists the cover first, so the title spread is its second entry.
const TITLE = 1;

try {
  // The title spread: the app opens on its second sidebar entry, with the inspector pane open below the layout picker.
  const opened = await settled();
  assert.equal(opened.selection, TITLE);
  const COAST = opened.ids.indexOf('coast');
  assert.ok(COAST > 0, 'the starter has a coast spread: ' + JSON.stringify(opened.ids));
  const first = await inspectorState(TITLE);
  assert.equal(first.visible, true, 'the inspector pane is open by default');
  assert.equal(first.spreadId, opened.ids[TITLE]);
  assert.equal(first.title, 'Spread settings');
  assert.equal(first.readOnly, false);
  assert.ok(first.pickerHeight > 100 && first.inspectorHeight > 100, 'both sections get room: ' + JSON.stringify([first.pickerHeight, first.inspectorHeight]));
  // Only this spread's settings: the document-scope book settings live in the sidebar's Book settings section.
  assert.deepEqual(first.visibleFieldKeys, ['heading', 'subtitle'], 'the form shows only the spread settings: ' + first.visibleFieldKeys);
  for (const key of ['theme', 'headingFont', 'textSize', 'spacing', 'showPageNumbers']) {
    assert.ok(!first.visibleFieldKeys.includes(key), 'a book setting is left out of the inspector: ' + key);
  }
  assert.equal(typeof first.values.heading, 'string');
  assert.ok(first.values.heading.length > 0, 'the title spread has a heading');
  assert.equal(first.documentValues.showPageNumbers, true, 'the book settings arrive apart from the spread ones');
  assert.ok(!('showPageNumbers' in first.values), 'a book setting is not a spread value');

  // The layout grid is not capped to a share of the pane: the whole inspector is one scrolling document, and
  // folding any section shortens that document without resizing the other sections.
  assert.ok(Math.abs(first.pickerHeight - first.pickerContentHeight) < 1.5,
    'the layout grid takes its full content height: ' + JSON.stringify([first.pickerHeight, first.pickerContentHeight]));
  assert.ok(first.scrollHeight >= first.pickerHeight + first.inspectorHeight - 2,
    'the scroll document holds the full picker and parameters: ' + JSON.stringify([first.scrollHeight, first.pickerHeight, first.inspectorHeight]));
  const originalHeading = first.values.heading;

  // From here on every preview replacement must be decoded before it is shown: no placeholder on the canvas
  // and no sidebar tile dropping to its loading state, straight through each edit and undo.
  const blanks = await action('state');
  const noFlicker = (state, step) => {
    assert.equal(state.placeholderDraws, blanks.placeholderDraws, step + ': canvas drew a placeholder');
    assert.equal(state.blankedTiles, blanks.blankedTiles, step + ': sidebar tile lost its artwork');
  };

  // A spread setting through the form's own commit path.
  const heading = 'Native Inspector Test';
  await inspector('set', { key: 'heading', value: heading, scope: 'spread' });
  const edited = await editSettled(form => form.values.heading === heading, 'the heading edit');
  noFlicker(edited.book, 'heading edit');
  assert.equal(edited.form.spreadId, first.spreadId, 'the same spread was edited');
  assert.equal(edited.book.selection, TITLE);
  assert.deepEqual(edited.book.ids, opened.ids, 'a setting never reorders the book');
  assert.notEqual(edited.book.revision, opened.revision, 'the edit saved a new revision');
  assert.ok(edited.book.undo, 'the edit is undoable');
  assert.equal(edited.form.documentValues.showPageNumbers, true, 'a spread edit leaves the book settings alone');

  // A book setting changes the book itself: every spread's output is stale, and still nothing flickers.
  await inspector('set', { key: 'showPageNumbers', value: false, scope: 'document' });
  const bookEdit = await editSettled(form => form.documentValues.showPageNumbers === false, 'the book edit');
  noFlicker(bookEdit.book, 'book edit');
  assert.equal(bookEdit.form.values.heading, heading, 'the spread edit stays');
  assert.notEqual(bookEdit.book.revision, edited.book.revision, 'the book edit saved its own revision');

  // The form follows the selection: another spread has its own fields, and a split sheet its family choices.
  await action('select', { sheet: TITLE + 1 });
  await settled();
  const other = await inspectorState(TITLE + 1);
  assert.notEqual(other.spreadId, first.spreadId);
  assert.ok(other.familyChoiceCount > 0, 'a family layout shows its choices: ' + JSON.stringify(other));
  assert.equal(other.documentValues.showPageNumbers, false, 'the book setting shows on every spread');
  assert.ok(other.visibleFieldKeys.every(key => !['theme', 'headingFont', 'textSize', 'spacing', 'showPageNumbers'].includes(key)),
    'another spread keeps book settings out of the inspector too: ' + other.visibleFieldKeys);
  await action('select', { sheet: TITLE });
  await settled();
  await inspectorState(TITLE);

  // Undo both edits through the sidebar's own history path: the original values come back.
  await action('undo');
  const undoBook = await editSettled(form => form.documentValues.showPageNumbers === true, 'the first undo');
  noFlicker(undoBook.book, 'book undo');
  assert.equal(undoBook.form.values.heading, heading, 'undoing the book edit keeps the heading');
  await action('undo');
  const undone = await editSettled(form => form.values.heading === originalHeading, 'the second undo');
  noFlicker(undone.book, 'heading undo');
  assert.equal(undone.form.documentValues.showPageNumbers, true);
  assert.deepEqual(undone.form.visibleFieldKeys, first.visibleFieldKeys, 'the same fields show again');
  assert.notEqual(undone.book.revision, edited.book.revision, 'undo saved its own revision');

  // A value the template declares invalid is refused without touching the book.
  await inspector('set', { key: 'heading', value: 12, scope: 'spread' }).catch(() => {});
  await sleep(500);
  const afterRefusal = await editSettled(form => form.values.heading === originalHeading, 'the refused edit');
  assert.equal(afterRefusal.book.revision, undone.book.revision, 'a refused edit saves nothing');

  // The On-this-spread section rides the same state: the title spread's inline texts first (with Aa rows), then
  // its photo box with the photo's title.
  const withContents = await inspectorState(TITLE, state =>
    state.contents.some(item => item.kind === 'text') && state.contents.some(item => item.kind === 'photo' && item.id === 'hero'));
  assert.equal(withContents.contentsTitle, 'On this spread', JSON.stringify(withContents.contentsTitle));
  const titleTexts = withContents.contents.filter(item => item.kind === 'text');
  assert.deepEqual(titleTexts.map(item => [item.label, item.value]), [['Heading', 'Along the coast'], ['Subtitle', 'A week on Senja in March']],
    'the cover layout lists its inline texts first: ' + JSON.stringify(withContents.contents));
  assert.ok(titleTexts.every(item => item.id.startsWith('field:') && Array.isArray(item.edits) && item.edits.length > 0),
    'each text row names the fields it edits: ' + JSON.stringify(titleTexts));
  const heroIndex = withContents.contents.findIndex(item => item.kind === 'photo' && item.id === 'hero');
  assert.ok(heroIndex >= titleTexts.length, 'boxes follow the inline texts like Electron: ' + JSON.stringify(withContents.contents));
  const hero = withContents.contents[heroIndex];
  assert.equal(hero.label, 'Title photo');
  assert.ok(hero.value.length > 0, 'the photo row shows its photo\u2019s title: ' + JSON.stringify(hero.value));

  // Clicking the row selects the photo on the canvas: the live editor opens the photo's own crop editor,
  // through the same stage handling a click on the photo itself takes.
  await inspector('selectContent', { id: 'hero' });
  const barState = () => request({ cmd: 'eval', script: `(() => {
    const bar = window.__imageflowEditBar;
    return bar ? JSON.stringify(bar.getState()) : null;
  })()` });
  const openedBy = Date.now() + 15000;
  let photoEditor;
  do {
    if (Date.now() > openedBy) throw new Error('clicking the photo row never photoEditor its editor: ' + (await barState()).result);
    await sleep(120);
    photoEditor = JSON.parse((await barState()).result);
  } while (photoEditor.kind !== 'crop');
  assert.equal(photoEditor.label, 'Title photo', 'the crop editor is the clicked box\u2019s: ' + JSON.stringify(photoEditor));
  assert.equal(photoEditor.spread, 'title', 'the crop editor publishes the box identity: ' + JSON.stringify(photoEditor));
  assert.equal(photoEditor.box, 'hero');
  const titlePhoto = await selectedPhotoState(photo => photo.spreadId === 'title', 'title hero');
  assert.equal(titlePhoto.label, 'Title photo');
  assert.equal(titlePhoto.box, 'hero');
  assert.equal(titlePhoto.photo, 'The peaks at sunset');
  assert.ok(titlePhoto.replaceTitle.includes('Replace'), 'the photo row offers Replace…: ' + titlePhoto.replaceTitle);
  assert.ok(titlePhoto.photoChoices > 0, 'the picker lists other photos of the book');
  assert.equal(titlePhoto.caption, 'The peaks at sunset, Senja', 'the selected photo shows its caption');
  assert.equal(titlePhoto.captionButton, 'The peaks at sunset, Senja');
  assert.equal(titlePhoto.normalSectionsHidden, true, 'the selection replaces the spread inspector while cropping');
  assert.ok(titlePhoto.height > 80, 'the selected-photo section gets its height: ' + titlePhoto.height);
  assert.deepEqual(titlePhoto.boxFieldKeys, [], 'Title photo declares no box parameters: ' + JSON.stringify(titlePhoto.boxFieldKeys));
  assert.deepEqual(titlePhoto.visibleFieldKeys, []);
  await request({ cmd: 'eval', script: `window.__imageflowEditBar ? JSON.stringify(window.__imageflowEditBar.action('done')) : null` });
  await sleep(400);
  await settled();
  const titleClosed = await waitPhotoClosed('Done closing the title photo');
  assert.equal(titleClosed.selectedPhoto.visible, false, 'Done hides the selected-photo section');
  assert.equal(titleClosed.selectedPhoto.normalSectionsHidden, false, 'the spread inspector returns after Done');

  // A text box on another sheet: its row opens the text editor for the story it shows.
  await action('select', { sheet: TITLE + 7 });
  await settled();
  const story = await inspectorState(TITLE + 7, state => state.contentsCount > 0);
  assert.equal(story.contentsTitle, 'On this page', 'a split sheet\u2019s section names its page');
  const body = story.contents.find(item => item.kind === 'markdown');
  assert.ok(body, 'the turning spread lists its story box: ' + JSON.stringify(story.contents));
  assert.equal(body.id, 'body');
  assert.equal(body.page, 'left');
  assert.ok(body.value.length > 0, 'the text row shows its file: ' + JSON.stringify(body.value));
  await inspector('selectContent', { id: 'body' });
  // A story box has no edit bar: its click opens the text popover on the page, as a click on the text does.
  // The popover must actually be visible on the canvas: not 0×0 and not under a hidden ancestor.
  const popover = () => request({ cmd: 'eval', script: `(() => {
    const el = document.querySelector('.edit-popover');
    if (!el) return JSON.stringify({ state: 'none' });
    const rect = el.getBoundingClientRect();
    const style = getComputedStyle(el);
    let hiddenBy = '';
    for (let node = el; node; node = node.parentElement) {
      const computed = getComputedStyle(node);
      const name = typeof node.className === 'string' && node.className ? node.className : node.tagName;
      if (computed.display === 'none') { hiddenBy = 'display:none ' + name; break; }
      if (computed.visibility === 'hidden' && (node === el || style.visibility !== 'visible')) { hiddenBy = 'visibility:hidden ' + name; break; }
      if (parseFloat(computed.opacity) === 0) { hiddenBy = 'opacity:0 ' + name; break; }
    }
    const visible = !hiddenBy && rect.width > 0 && rect.height > 0 && style.visibility !== 'hidden' && parseFloat(style.opacity) > 0;
    return JSON.stringify({ state: 'open', visible, width: Math.round(rect.width), height: Math.round(rect.height), hiddenBy,
      classes: String(el.className) });
  })()` });
  const typedBy = Date.now() + 15000;
  let storyPopover;
  do {
    storyPopover = JSON.parse((await popover()).result);
    if (storyPopover.state === 'open') break;
    if (Date.now() > typedBy) throw new Error('clicking the text row never opened its editor: ' + (await barState()).result);
    await sleep(150);
  } while (true);
  await sleep(120);
  storyPopover = JSON.parse((await popover()).result);
  assert.equal(storyPopover.state, 'open', 'the story box popover is open');
  assert.equal(storyPopover.visible, true, 'the story box controls are visible, not hidden or 0×0: ' + JSON.stringify(storyPopover));
  assert.ok(storyPopover.width > 0 && storyPopover.height > 0, 'the story box controls have a real size: ' + JSON.stringify(storyPopover));
  await request({ cmd: 'eval', script: `document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))` });
  await sleep(400);
  await action('select', { sheet: TITLE });
  await settled();

  // The starter's Chapter opener, coast: "Chapter label · Empty", "Heading · The coast" and "Chapter photo ·
  // Northern lights", in that order; clicking the Heading row selects that inline text on the canvas and opens
  // its text editor there.
  await action('select', { sheet: COAST });
  await settled();
  const coast = await inspectorState(COAST, state =>
    state.contents.some(item => item.kind === 'text' && item.label === 'Heading') && state.contents.some(item => item.kind === 'photo' && item.id === 'hero'));
  assert.equal(coast.contentsTitle, 'On this spread');
  assert.deepEqual(coast.visibleFieldKeys, ['heading', 'eyebrow'], 'the Chapter opener shows only its spread settings: ' + coast.visibleFieldKeys);
  assert.ok(coast.scrollHeight > coast.scrollViewport, 'the expanded inspector has more content than fits and scrolls: ' + JSON.stringify([coast.scrollHeight, coast.scrollViewport, coast.pickerHeight, coast.inspectorHeight]));
  const scrolled = await panels('scroll', { y: 140 });
  assert.ok(scrolled.inspector.scrollY > 60, 'the whole inspector scrolls: ' + scrolled.inspector.scrollY);
  await panels('scroll', { y: 0 });
  const coastTexts = coast.contents.filter(item => item.kind === 'text');
  assert.deepEqual(coastTexts.map(item => [item.label, item.value]), [['Chapter label', 'Empty'], ['Heading', 'The coast']],
    'the Chapter opener texts carry their values or Empty: ' + JSON.stringify(coast.contents));
  const coastPhoto = coast.contents.find(item => item.kind === 'photo' && item.id === 'hero');
  assert.equal(coastPhoto?.label, 'Chapter photo');
  assert.ok(coastPhoto.value.length > 0 && coastPhoto.value !== 'Empty', 'the Chapter photo row names its photo: ' + JSON.stringify(coastPhoto));
  assert.ok(coast.contents.indexOf(coastTexts[0]) < coast.contents.indexOf(coastPhoto), 'texts come before boxes');
  await inspector('selectContent', { id: coastTexts[1].id });
  const inlineEditor = () => request({ cmd: 'eval', script: `document.querySelector('.inline-text-editor, .edit-popover') ? 'open' : 'none'` });
  const selectedBy = Date.now() + 15000;
  while ((await inlineEditor()).result !== 'open') {
    if (Date.now() > selectedBy) throw new Error('clicking the Heading text row never opened an editor: ' + (await barState()).result);
    await sleep(150);
  }
  await request({ cmd: 'eval', script: `document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))` });
  await sleep(400);
  await settled();
  await action('select', { sheet: TITLE });
  await settled();

  // The starter's still spread (sheet 7): selecting its photo on the canvas shows the native Selected photo
  // section with its box parameter fields and caption; changing Show caption saves and undoes; closing the crop
  // editor hides the section again.
  await action('select', { sheet: 7 });
  await settled();
  const openStillPhoto = async () => {
    const selected = await request({ cmd: 'eval', script: `window.__imageflowSelect ? (window.__imageflowSelect({ type: 'photo', id: 'hero', page: 'right' }), 'started') : 'missing'` });
    assert.equal(selected.result, 'started', 'the page bridge selects the still photo on the right page');
    const deadline = Date.now() + 20000;
    let bar;
    do {
      bar = JSON.parse((await request({ cmd: 'eval', script: `(() => { const b = window.__imageflowEditBar; return b ? JSON.stringify(b.getState()) : null; })()` })).result);
      if (bar?.kind === 'crop') break;
      await sleep(120);
    } while (Date.now() < deadline);
    if (bar?.kind !== 'crop') throw new Error('the still photo never opened its crop editor: ' + JSON.stringify(bar));
    return bar;
  };
  const stillBar = await openStillPhoto();
  assert.equal(stillBar.label, 'Photo');
  assert.equal(stillBar.spread, 'still');
  assert.equal(stillBar.page, 'right');
  assert.equal(stillBar.box, 'hero');
  const selectedStill = await selectedPhotoState(photo => photo.spreadId === 'still', 'still photo');
  assert.equal(selectedStill.page, 'right');
  assert.equal(selectedStill.box, 'hero');
  assert.equal(selectedStill.label, 'Photo');
  assert.equal(selectedStill.photo, 'The island and its skerries');
  assert.ok(selectedStill.replaceTitle.includes('Replace'), 'the photo row offers Replace…: ' + selectedStill.replaceTitle);
  assert.ok(selectedStill.photoChoices > 0, 'the picker lists other photos of the book');
  assert.deepEqual(selectedStill.boxFieldKeys, ['caption'], 'the box\u2019s Show caption parameter shows: ' + JSON.stringify(selectedStill.boxFieldKeys));
  assert.deepEqual(selectedStill.visibleFieldKeys, ['caption']);
  assert.deepEqual(selectedStill.attachedFieldKeys, []);
  assert.equal(selectedStill.values.caption, false, 'Show caption starts off');
  assert.equal(selectedStill.caption, 'The island and its skerries, Senja');
  assert.equal(selectedStill.captionButton, 'The island and its skerries, Senja', 'the caption control shows the photo\u2019s caption');
  assert.equal(selectedStill.normalSectionsHidden, true, 'the selection replaces the spread inspector while cropping');
  assert.ok(selectedStill.height > 80, 'the selected-photo section gets its height: ' + selectedStill.height);

  // The Caption button raises the page's own on-canvas caption editor, keeping one caption-editing path.
  await inspector('caption');
  await sleep(300);
  const captionFlyout = JSON.parse((await request({ cmd: 'eval', script: `(() => {
    const panel = document.querySelector('.crop-action-panel');
    const field = panel?.querySelector('textarea');
    if (!panel || !field) return JSON.stringify({ open: false });
    const p = panel.getBoundingClientRect(), f = field.getBoundingClientRect();
    let hidden = '';
    for (let node = panel; node; node = node.parentElement) {
      const computed = getComputedStyle(node);
      if (computed.display === 'none') { hidden = 'display:none ' + (typeof node.className === 'string' ? node.className : node.tagName); break; }
    }
    return JSON.stringify({ open: true, hidden, width: Math.round(p.width), height: Math.round(p.height),
      fieldWidth: Math.round(f.width), fieldHeight: Math.round(f.height) });
  })()` })).result);
  assert.equal(captionFlyout.open, true, 'the Caption button opens the page\u2019s caption editor: ' + JSON.stringify(captionFlyout));
  assert.equal(captionFlyout.hidden, '', 'the caption editor is not under a hidden ancestor: ' + JSON.stringify(captionFlyout));
  assert.ok(captionFlyout.width > 0 && captionFlyout.height > 0 && captionFlyout.fieldWidth > 0 && captionFlyout.fieldHeight > 0,
    'the caption field has a visible box: ' + JSON.stringify(captionFlyout));
  await request({ cmd: 'eval', script: `document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))` });
  await sleep(300);

  // Changing Show caption through the selected-photo form saves one undoable revision; the sheet reopens with the
  // crop editor closed, so the section disappears.
  const beforeChange = await action('state');
  await inspector('setSelected', { key: 'caption', value: true });
  const changed = await editSettled(() => true, 'the Show caption edit');
  assert.notEqual(changed.book.revision, beforeChange.revision, 'the Show caption edit saved a new revision');
  assert.equal(changed.book.selection, 7, 'the edited sheet stays selected');
  await sleep(400);
  const hiddenAfterEdit = await waitPhotoClosed('the sheet reopen after Show caption');
  assert.equal(hiddenAfterEdit.selectedPhoto.normalSectionsHidden, false, 'the spread inspector returns after the edit');

  // Re-select the photo: the saved value shows in its box parameter form.
  await settled();
  await openStillPhoto();
  const updatedStill = await selectedPhotoState(photo => photo.values.caption === true, 'updated Show caption');
  assert.equal(updatedStill.values.caption, true, 'Show caption persisted');
  // Undo restores the box setting.
  await action('undo');
  await editSettled(() => true, 'undo of Show caption');
  await sleep(400);
  await waitPhotoClosed('the sheet reopen after undo');
  await settled();
  await openStillPhoto();
  const restoredStill = await selectedPhotoState(photo => photo.values.caption === false, 'restored Show caption');
  assert.equal(restoredStill.values.caption, false, 'undo restored Show caption');

  // Escape closes the crop editor and hides the selected-photo section again.
  await request({ cmd: 'eval', script: `document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))` });
  await waitPhotoClosed('Escape closing the still photo');
  await settled();
  const afterStill = await inspector('state');
  assert.equal(afterStill.selectedPhoto.visible, false, 'Escape hides the selected-photo section');
  assert.equal(afterStill.selectedPhoto.active, false);
  assert.equal(afterStill.selectedPhoto.normalSectionsHidden, false, 'the spread inspector returns after Escape');
  await action('select', { sheet: TITLE });
  await settled();

  // Every section folds alike; each fold shortens the one scrolling document, and the other sections keep their
  // natural heights.
  const unfolded = await inspector('state');
  assert.ok(unfolded.contentsHeight > 40, 'the contents section shows its rows: ' + unfolded.contentsHeight);
  assert.ok(Math.abs(unfolded.pickerHeight - unfolded.pickerContentHeight) < 1.5, 'the grid is its full content height');
  const contentsFolded = await inspector('foldContents', { collapsed: true });
  assert.equal(contentsFolded.contentsFolded, true);
  assert.ok(contentsFolded.contentsHeight < 40, 'folding the contents leaves its header: ' + contentsFolded.contentsHeight);
  assert.ok(contentsFolded.contentHeight < unfolded.contentHeight - 20,
    'folding the contents shortens the inspector\u2019s scrolling document: ' + JSON.stringify([contentsFolded.contentHeight, unfolded.contentHeight]));
  assert.ok(Math.abs(contentsFolded.inspectorHeight - unfolded.inspectorHeight) < 1, 'the parameters keep their natural height');
  const contentsBack = await inspector('foldContents', { collapsed: false });
  assert.equal(contentsBack.contentsFolded, false);
  assert.ok(Math.abs(contentsBack.contentHeight - unfolded.contentHeight) < 2, 'unfolding restores the document');
  const parametersFolded = await inspector('foldParameters', { collapsed: true });
  assert.equal(parametersFolded.parametersFolded, true);
  assert.ok(parametersFolded.inspectorHeight < 60, 'folding the parameters leaves their header: ' + parametersFolded.inspectorHeight);
  assert.ok(parametersFolded.contentHeight < unfolded.contentHeight - 100, 'folding the parameters shortens the scrolling document');
  const parametersBack = await inspector('foldParameters', { collapsed: false });
  assert.ok(parametersBack.inspectorHeight > 100, 'the parameters take their room back');
  assert.ok(Math.abs(parametersBack.contentHeight - unfolded.contentHeight) < 2, 'the expanded inspector keeps its full document: ' + JSON.stringify([parametersBack.contentHeight, unfolded.contentHeight, parametersBack.inspectorHeight, unfolded.inspectorHeight, parametersBack.contentsHeight, unfolded.contentsHeight, parametersBack.pickerHeight, unfolded.pickerHeight]));

  // The compact rail keeps the contents as icons under the layout column.
  const rail = await request({ cmd: 'panels', op: 'mode', panel: 'inspector', mode: 'compact' });
  assert.equal(rail.inspector.mode, 'compact');
  assert.equal(rail.inspector.parametersHidden, true, 'the rail hides the parameters');
  const railContents = await inspector('state');
  assert.equal(railContents.contentsHidden, false, 'the rail keeps the contents');
  assert.ok(railContents.contentsHeight >= railContents.contentsCount * 36 && railContents.contentsHeight < railContents.contentsCount * 52 + 12,
    'the rail lays the contents icons out in cells below the layout column: ' + JSON.stringify([railContents.contentsHeight, railContents.contentsCount]));
  assert.ok(railContents.scrollHeight > railContents.scrollViewport, 'the compact rail uses the whole scrolling inspector too');
  await request({ cmd: 'panels', op: 'mode', panel: 'inspector', mode: 'expanded' });
  await settled();
  console.log('Inspector passed: sections and fields, a spread edit, a book edit, family choices, undo of both, the On-this-spread list selecting its elements, the selected photo section with its box parameters and caption, and the sections\u2019 folds.');
} finally {
  try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
  await rm(dir, { recursive: true, force: true });
}
