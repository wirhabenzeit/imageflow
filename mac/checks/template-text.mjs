// Text input in a frame of the template (the heading edited on the page), in the editor page's renderer
// process or in one of its own: typed, inserted, replaced and composed text, and what an input method reads back: the selection, the text near
// it, and the rectangle a candidate window goes to. checks/text-input.mjs does the same in the editor page itself.
// Usage: npm run build && bash mac/build.sh && node mac/checks/template-text.mjs
import assert from 'node:assert/strict';
import { withApp } from './document-app.mjs';

const RIGHT = '\uF703';

await withApp({}, async (app) => {
  const surface = (args) => app.request({ cmd: 'surface', ...args });
  const heading = 'Along the coast';
  /** As the app keeps what is typed, which is nothing while the text is as it was. */
  const draft = async () => Object.values(JSON.parse((await app.request({ cmd: 'drafts' })).drafts)).flat()[0]?.text ?? heading;
  const input = () => surface({ inputState: true, before: 5 });
  /** Waits until the heading has this text and the input method is told this state; answers with that state. */
  async function becomes(what, text, caret, before, extra = () => true) {
    await app.until(`${what}: the text`, draft, (now) => now === text, 5000);
    return app.until(`${what}: what the input method reads`, input, (now) => now.selection[0] === caret && now.selection[1] === 0 &&
      now.before === before && now.caretInView && extra(now), 5000);
  }
  const composing = (length) => (now) => now.marked && now.markedLength === length;
  const plain = (now) => !now.marked;
  const same = (a, b, what) => a.caret.forEach((value, i) => assert.ok(Math.abs(value - b.caret[i]) < 2, `${what}: ${a.caret} is not ${b.caret}`));

  const { ids } = await app.settled();
  await app.request({ cmd: 'sidebar', op: 'select', sheet: ids.indexOf('title') });
  await app.until('the title page', () => app.evaluate(`document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread`), (shown) => shown === 'title');
  await app.settled();
  // The heading is near the foot of the right page.
  await surface({ click: true, x: 0.73, y: 0.83 });
  await app.until('the heading selected in its editor', input, (now) => now.selectedText === heading, 10_000);
  assert.equal(await app.evaluate('document.activeElement?.tagName'), 'IFRAME', 'the heading is edited in a frame');

  await surface({ key: RIGHT, code: 124, unmodified: RIGHT });
  await becomes('Right', heading, 15, 'coast', plain);
  await surface({ key: 'a', code: 0, unmodified: 'a' });
  await becomes('A typed key', heading + 'a', 16, 'oasta', plain);
  await surface({ text: 'TXT' });
  await becomes('Inserted text', heading + 'aTXT', 19, 'taTXT', plain);

  // Kept as it was composed, the text stands where it stood: so the caret then says where the composition had to be.
  await surface({ marked: 'にほ' });
  const marked = await becomes('Marked text', heading + 'aTXTにほ', 21, 'にほ', composing(2));
  await surface({ text: 'にほ' });
  const kept = await becomes('The composition kept', heading + 'aTXTにほ', 21, 'TXTにほ', plain);
  same(marked, kept, 'the end of the composition');

  // As long as what was composed, so the caret keeps its offset and Chromium reports no other selection.
  await surface({ marked: 'かな' });
  await becomes('Marked again', heading + 'aTXTにほかな', 23, 'かな', composing(2));
  await surface({ text: '仮名' });
  await becomes('A composition of the same length', heading + 'aTXTにほ仮名', 23, 'Tにほ仮名', plain);
  await surface({ marked: 'に' });
  await becomes('Marked a third time', heading + 'aTXTにほ仮名に', 24, 'に', composing(1));
  await surface({ text: '日本語' });
  await becomes('A longer composition', heading + 'aTXTにほ仮名日本語', 26, '仮名日本語', plain);
  await surface({ marked: 'xy' });
  await becomes('Marked before it is dropped', heading + 'aTXTにほ仮名日本語xy', 28, 'xy', composing(2));
  await surface({ marked: '' });
  await becomes('A dropped composition', heading + 'aTXTにほ仮名日本語', 26, '仮名日本語', plain);
  // An accent menu replaces the letter before the caret, which stays at its offset too.
  await surface({ text: 'é', replace: [25, 1] });
  await becomes('A replaced letter', heading + 'aTXTにほ仮名日本é', 26, '仮名日本é', plain);

  const whole = heading + 'aTXTにほ仮名日本é';
  await surface({ key: 'a', code: 0, unmodified: 'a', modifiers: ['command'] });
  await app.until('Command-A', input, (now) => now.selectedText === whole && now.selection[0] === 0 && now.selection[1] === whole.length, 5000);
  await app.evaluate(`window.__imageflowEditBar.action('done')`);
  await app.until('the heading saved', () => app.evaluate(`document.querySelector('.inline-text-editor.showing') === null`), Boolean, 10_000);
  await app.quit();
});
console.log('Template text passed: typed, inserted, replaced and composed text in a frame of the template, and what an input method reads there.');
