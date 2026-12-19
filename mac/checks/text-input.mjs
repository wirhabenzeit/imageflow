// Text input on the CEF surface: typed characters and keypress, Return, selection and word/line navigation keys,
// Command shortcuts the page handles itself versus Edit menu ones (clipboard, undo, redo), IME composition and the
// NSTextInputClient queries an input method makes (selection, marked range, text near the caret, caret rect).
// Run from mac/checks/assets.mjs with its `request`, on a settled editor. The clipboard is restored afterwards.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';

const codes = { a: 0, b: 11, c: 8, v: 9, x: 7, z: 6, return: 36, delete: 51, left: 123, right: 124 };
const LEFT = '\uF702', RIGHT = '\uF703';

export async function checkTextInput(request) {
  const evaluate = async script => JSON.parse((await request({ cmd: 'eval', script: `JSON.stringify(${script})` })).result);
  const surface = args => request({ cmd: 'surface', ...args });
  const key = (key, code, modifiers = [], unmodified) => surface({ key, code, modifiers, unmodified: unmodified ?? key.toLowerCase() });
  const state = (extra = {}) => surface({ inputState: true, ...extra });
  const until = async (read, ok, what) => {
    const deadline = Date.now() + 3000;
    let value;
    do {
      value = await read();
      if (ok(value)) return value;
      await sleep(40);
    } while (Date.now() < deadline);
    assert.fail(`${what}: ${JSON.stringify(value)}`);
  };
  const area = () => evaluate(`(() => {
    const el = document.querySelector('#text-input-area');
    return { value: el.value, start: el.selectionStart, end: el.selectionEnd, focused: document.activeElement === el,
      keys: window.__textInputKeys.splice(0) };
  })()`);
  const value = (expected, what) => until(area, s => s.value === expected, what);

  let clipboard;
  try { clipboard = execFileSync('pbpaste', { encoding: 'utf8' }); } catch {}
  try {
    await evaluate(`(() => {
      window.__textInputKeys = [];
      const el = document.createElement('textarea');
      el.id = 'text-input-area';
      el.style.cssText = 'position:fixed;inset:0;margin:auto;width:320px;height:120px;z-index:2147483647;font:16px/20px sans-serif';
      for (const type of ['keydown', 'keypress'])
        el.addEventListener(type, e => window.__textInputKeys.push([type, e.key, e.metaKey, e.isComposing]));
      // The page owns Command-B and, while armed, Command-Z (like the rich text editor's own undo).
      el.addEventListener('keydown', e => {
        if (e.metaKey && (e.key === 'b' || (e.key === 'z' && el.dataset.ownUndo))) e.preventDefault();
      });
      document.body.append(el);
      return true;
    })()`);
    await sleep(150);
    await surface({ click: true });
    await until(area, s => s.focused, 'textarea did not take focus');

    // Characters arrive as keydown + keypress (a raw key down and a char), Return as a line break.
    await key('a', codes.a);
    await key('b', codes.b);
    await value('ab', 'typed characters');
    await key('\r', codes.return);
    await key('c', codes.c);
    await value('ab\nc', 'Return in a textarea');
    await until(state, s => s.selection[0] === 4 && s.selection[1] === 0 && s.caretInView, 'caret after typing');

    // Shift-Left selects; Chromium reports the selection and its text back to the input client.
    await key(LEFT, codes.left, ['shift'], LEFT);
    await until(state, s => s.selection[0] === 3 && s.selection[1] === 1 && s.selectedText === 'c', 'Shift-Left selection');
    await key('\x7f', codes.delete);
    await value('ab\n', 'Delete over the selection');

    // Word and line navigation come from Blink's Mac key bindings.
    await surface({ text: 'one two' });
    await value('ab\none two', 'inserted text');
    await key(LEFT, codes.left, ['option'], LEFT);
    await until(area, s => s.start === 7 && s.end === 7, 'Option-Left word step');
    await key(LEFT, codes.left, ['command'], LEFT);
    await until(area, s => s.start === 3 && s.end === 3, 'Command-Left line start');

    // A Command key the page handles reaches it once, as keydown only.
    await area();
    await key('b', codes.b, ['command']);
    const keys = (await until(area, s => s.keys.length > 0, 'Command-B keydown')).keys;
    assert.deepEqual(keys.filter(k => k[1] === 'b'), [['keydown', 'b', true, false]], 'Command-B events');

    // Edit menu shortcuts the page leaves alone: select all, copy, paste, undo, redo.
    await key('a', codes.a, ['command']);
    await until(area, s => s.start === 0 && s.end === 'ab\none two'.length, 'Command-A');
    await key('c', codes.c, ['command']);
    await until(async () => execFileSync('pbpaste', { encoding: 'utf8' }), s => s === 'ab\none two', 'Command-C');
    await key(RIGHT, codes.right, [], RIGHT);
    await key('v', codes.v, ['command']);
    await value('ab\none twoab\none two', 'Command-V');
    await key('z', codes.z, ['command']);
    await value('ab\none two', 'Command-Z');
    await key('Z', codes.z, ['command', 'shift'], 'z');
    await value('ab\none twoab\none two', 'Shift-Command-Z');
    // When the page takes Command-Z itself, the Edit menu must not undo as well.
    await evaluate(`(() => { document.querySelector('#text-input-area').dataset.ownUndo = '1'; return true; })()`);
    await key('z', codes.z, ['command']);
    await sleep(300);
    assert.equal((await area()).value, 'ab\none twoab\none two', 'page-owned Command-Z also ran the Edit menu undo');

    // Composition: marked text is reported back with its range and a caret on screen, then committed.
    await key('a', codes.a, ['command']);
    // Select all comes back from the page as an unhandled key, so it lands after the next key unless awaited.
    await until(area, s => s.start === 0 && s.end === s.value.length && s.end > 0, 'Command-A before clearing');
    await key('\x7f', codes.delete);
    await value('', 'cleared');
    await surface({ marked: 'に' });
    await until(state, s => s.marked && s.markedLength === 1 && s.caretInView, 'first marked text');
    await surface({ marked: 'にほ' });
    const composing = await until(state, s => s.marked && s.markedLength === 2 && s.caretInView, 'updated marked text');
    assert.equal(composing.selection[0], 2, 'selection inside the composition');
    await surface({ text: '日本' });
    await value('日本', 'committed composition');
    await until(state, s => !s.marked && s.selection[0] === 2, 'composition ended');

    // Contenteditable text: the input client can read text before the caret, and the caret follows the text.
    await evaluate(`(() => {
      document.querySelector('#text-input-area').remove();
      const el = document.createElement('div');
      el.id = 'text-input-editable';
      el.contentEditable = 'true';
      el.style.cssText = 'position:fixed;inset:0;margin:auto;width:320px;height:60px;z-index:2147483647;font:16px/20px sans-serif;background:#fff';
      document.body.append(el);
      return true;
    })()`);
    await sleep(150);
    await surface({ click: true });
    await surface({ text: 'hello' });
    const short = await until(() => state({ before: 5 }), s => s.selection[0] === 5 && s.before === 'hello', 'text before the caret');
    await surface({ text: ' world' });
    const long = await until(() => state({ before: 5 }), s => s.selection[0] === 11 && s.before === 'world', 'text before the caret');
    assert.ok(long.caretInView && long.caret[0] > short.caret[0] + 10, `caret did not follow the text: ${JSON.stringify([short.caret, long.caret])}`);
  } finally {
    await evaluate(`(() => {
      document.querySelector('#text-input-area')?.remove();
      document.querySelector('#text-input-editable')?.remove();
      delete window.__textInputKeys;
      return true;
    })()`).catch(() => {});
    if (clipboard !== undefined) execFileSync('pbcopy', { input: clipboard });
  }
}
