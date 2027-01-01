import { appliesOnReturn, composingKey, keysArrived } from './editor-keys';
import { formattedEditing } from './inline-format';
import { plainText, splitParagraphs } from './inline-text';
import type { Parameter } from './parameters';

const blockTags = new Set(['DIV', 'P', 'LI', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BLOCKQUOTE']);

function readBlockText(block: Node): string {
  let out = '';
  const walk = (parent: Node) => {
    parent.childNodes.forEach((child) => {
      if (child.nodeType === Node.TEXT_NODE) out += (child as Text).data;
      else if (child instanceof HTMLElement) {
        // A trailing <br> in a block is Chromium's caret placeholder, not a saved newline.
        if (child.tagName === 'BR') { if (child.nextSibling) out += '\n'; return; }
        if (blockTags.has(child.tagName) && out && !out.endsWith('\n')) out += '\n';
        walk(child);
      }
    });
  };
  walk(block);
  return plainText(out, true);
}

/** Reads `<p>` blocks from a plain `paragraphs` editable node, joining non-empty paragraphs with `\n\n`. */
export function readPlainParagraphs(node: HTMLElement): string {
  const blocks: string[] = [];
  let loose = '';
  const flush = () => { if (loose) { blocks.push(plainText(loose, true)); loose = ''; } };
  node.childNodes.forEach((child) => {
    if (child instanceof HTMLElement && blockTags.has(child.tagName)) {
      flush();
      blocks.push(readBlockText(child));
    } else if (child.nodeType === Node.TEXT_NODE) {
      loose += (child as Text).data;
    } else if (child instanceof HTMLElement) {
      if (child.tagName === 'BR') { if (child.nextSibling) loose += '\n'; }
      else loose += readBlockText(child);
    }
  });
  flush();
  return blocks.filter((block) => block.length > 0).join('\n\n');
}

function renderPlainParagraphs(node: HTMLElement, text: string) {
  const parts = splitParagraphs(text);
  node.replaceChildren(...(parts.length ? parts : ['']).map((part) => {
    const p = document.createElement('p');
    if (part) p.append(document.createTextNode(part));
    else p.append(document.createElement('br'));
    return p;
  }));
}

/** Edits one occurrence in a private copy of its complete template spread. Ancestors, fonts and layout are retained;
 * the viewport is cropped to the node. This frame never writes project data or updates other occurrences. `key` names
 * the reported text: the node's parameter path, or `captionKey` for a photo's caption. */
export function inlineTextFrame(root: HTMLElement, node: HTMLElement, param: Extract<Parameter, { type: 'string' }>,
  value: string, post: (data: unknown) => void, editorOrigin: string, key = node.dataset.edit!) {
  const sheet = node.closest<HTMLElement>('.if-sheet')!;
  const rect = node.getBoundingClientRect();
  const sheetRect = sheet.getBoundingClientRect();
  const paragraphs = node.hasAttribute('data-paragraphs');
  // Keep the full sheet's width: percentages, grid, inherited CSS and font sizing stay identical to the artwork.
  root.classList.add('if-inline-text-frame');
  sheet.style.position = 'absolute';
  sheet.style.left = -(rect.left - sheetRect.left) + 'px';
  sheet.style.top = -(rect.top - sheetRect.top) + 'px';
  node.dataset.textEditor = '';
  node.removeAttribute('data-empty');
  // The sheet around the node is hidden, and Chromium has no caret position in an empty inline element under a hidden
  // ancestor: an empty `as="span"` field took focus but dropped every typed key. Empty, it is an inline-block, which
  // holds the caret (render.css); with text it stays inline, so it wraps beside the text around it as on the page.
  if (getComputedStyle(node).display === 'inline') node.dataset.inlineDisplay = '';
  // `markdown: 'inline'` strings show their formatting while typing and keep their own Undo history.
  const rich = param.markdown === 'inline' ? formattedEditing(node, value, () => { dirty = true; draft(); }, paragraphs,
    (marks) => post({ type: 'text-marks', marks })) : undefined;
  if (!rich) {
    if (paragraphs) renderPlainParagraphs(node, value);
    else node.replaceChildren(document.createTextNode(value));
  }
  // Chromium forces pre-wrap on plaintext-only regardless of author CSS. Use the normal editing surface with
  // plain-text input/paste guards so the page's own typography and line wrapping remain authoritative. Its spaces
  // all show while editing (render.css).
  node.contentEditable = 'true';
  if (paragraphs && !rich) document.execCommand('defaultParagraphSeparator', false, 'p');
  node.setAttribute('role', 'textbox');
  node.setAttribute('aria-label', param.label);
  node.setAttribute('aria-multiline', String(!!param.multiline));
  node.spellcheck = true;
  let composing = false;
  let dirty = false;
  let pending: number | 'commit' | undefined;
  let inputWhitespace: { value: string; priority: string } | undefined;
  let restoreFrame = 0;
  const restoreWhitespace = () => {
    cancelAnimationFrame(restoreFrame);
    if (!inputWhitespace) return;
    const previous = inputWhitespace;
    inputWhitespace = undefined;
    if (previous.value) node.style.setProperty('white-space', previous.value, previous.priority);
    else node.style.removeProperty('white-space');
  };
  const prepareInput = () => {
    inputWhitespace ??= { value: node.style.getPropertyValue('white-space'), priority: node.style.getPropertyPriority('white-space') };
    node.style.setProperty('white-space', 'pre-wrap', 'important');
    // A cancelled composition can have no input event. Restore before the next paint in that case too.
    cancelAnimationFrame(restoreFrame);
    restoreFrame = requestAnimationFrame(restoreWhitespace);
  };
  const insertText = (text: string) => {
    prepareInput();
    try { document.execCommand('insertText', false, text); }
    finally { restoreWhitespace(); }
  };
  const insertPlainParagraphs = (text: string) => {
    const parts = text.split(/\n(?:[ \t]*\n)+/);
    parts.forEach((part, index) => {
      if (index > 0) document.execCommand('insertParagraph', false);
      const lines = part.split('\n');
      lines.forEach((line, lineIndex) => {
        if (lineIndex > 0) document.execCommand('insertLineBreak', false);
        if (line) insertText(line);
      });
    });
  };
  const values = () => {
    if (!dirty) return { [key]: value };
    // Chromium keeps a lone <br> as the caret container after deleting everything. It is not a saved newline.
    const empty = !node.textContent && node.childNodes.length <= 1;
    // innerText understands the browser's editable line containers, but also applies CSS text-transform and
    // whitespace collapse. Read without those display effects so styling never rewrites the saved string.
    const properties = ['text-transform', 'white-space'];
    const previous = properties.map((key) => [node.style.getPropertyValue(key), node.style.getPropertyPriority(key)]);
    try {
      node.style.setProperty('text-transform', 'none', 'important');
      node.style.setProperty('white-space', 'pre-wrap', 'important');
      if (rich) return { [key]: empty ? '' : rich.read(!!param.multiline) };
      if (paragraphs) return { [key]: empty ? '' : readPlainParagraphs(node) };
      return { [key]: plainText(empty ? '' : node.innerText, !!param.multiline) };
    } finally {
      properties.forEach((key, i) => previous[i][0] ? node.style.setProperty(key, previous[i][0], previous[i][1]) : node.style.removeProperty(key));
    }
  };
  const measure = () => post({ type: 'text-size', height: Math.max(node.getBoundingClientRect().height, node.scrollHeight) });
  const draft = () => {
    post({ type: 'editor-draft', values: values() });
    queueMicrotask(measure);
  };
  const finish = (request?: number) => {
    if (composing) { pending = request ?? 'commit'; return; }
    post(request === undefined ? { type: 'editor-commit', values: values() } : { type: 'editor-flushed', request, values: values() });
  };
  node.addEventListener('compositionstart', () => { composing = true; });
  node.addEventListener('compositionend', () => {
    composing = false;
    draft();
    if (pending !== undefined) { const request = pending; pending = undefined; finish(request === 'commit' ? undefined : request); }
  });
  node.addEventListener('input', (event) => {
    restoreWhitespace();
    if (rich && !composing) rich.convert(event as InputEvent);
    dirty = true;
    draft();
  });
  const formats: Record<string, 'bold' | 'italic' | 'strike'> = { formatBold: 'bold', formatItalic: 'italic', formatStrikeThrough: 'strike' };
  node.addEventListener('beforeinput', (event) => {
    if (rich && !event.isComposing && !composing) {
      // The Edit menu's Undo and Redo arrive here; the browser's own history does not know about conversions.
      if (event.inputType === 'historyUndo' || event.inputType === 'historyRedo') {
        event.preventDefault();
        if (event.inputType === 'historyUndo') rich.undo(); else rich.redo();
        return;
      }
      if (formats[event.inputType]) { event.preventDefault(); rich.toggle(formats[event.inputType]); return; }
      if (rich.insert(event)) return;
      if (event.inputType !== 'insertParagraph' && event.inputType !== 'insertLineBreak') rich.checkpoint(event.inputType.startsWith('delete') ? 'delete' : 'insert');
    }
    if (event.inputType.startsWith('format') || event.inputType === 'insertFromDrop') { event.preventDefault(); return; }
    // Rich editable surfaces otherwise turn repeated typed spaces into NBSP. Preserve literal spaces in the
    // input operation, then restore the authored display before painting. Keep the browser's native Undo stack.
    prepareInput();
    if (event.isComposing || composing) return;
    if (event.inputType === 'insertParagraph') {
      if (paragraphs && rich) { event.preventDefault(); restoreWhitespace(); rich.paragraph(); return; }
      if (paragraphs) return;
      event.preventDefault();
      if (param.multiline && rich) rich.newline(() => insertText('\n'));
      else if (param.multiline) insertText('\n');
      else { restoreWhitespace(); finish(); }
    } else if (event.inputType === 'insertLineBreak') {
      if (paragraphs && !rich) return;
      event.preventDefault();
      if (param.multiline && rich) rich.newline(() => insertText('\n'));
      else if (param.multiline) insertText('\n');
      else { restoreWhitespace(); finish(); }
    }
  });
  node.addEventListener('paste', (event) => {
    event.preventDefault();
    const pasted = plainText(event.clipboardData?.getData('text/plain') ?? '', !!param.multiline);
    if (paragraphs && rich) { rich.paste(pasted); return; }
    if (paragraphs) { insertPlainParagraphs(pasted); return; }
    // insertText keeps the browser's typing Undo history, unlike replacing textContent on every input.
    rich?.checkpoint('paste', true);
    insertText(pasted);
  });
  node.addEventListener('drop', (event) => { event.preventDefault(); });
  // The frame is larger than the text it shows (an empty field, a short line). A click beside the text would land on
  // the hidden sheet and take focus from the field, so typing went nowhere. Let the click focus this frame (preventing
  // it would keep the frame unfocused), then put the caret back in the field, at the end nearer the click.
  // The release that ends a press beside the text; a gesture that ends outside the frame leaves none.
  let release: (() => void) | undefined;
  const forgetRelease = () => {
    if (release) document.removeEventListener('mouseup', release, true);
    release = undefined;
  };
  window.addEventListener('blur', forgetRelease);
  document.addEventListener('mousedown', (event) => {
    forgetRelease();
    if (event.button !== 0 || node.contains(event.target as Node) || node.contentEditable !== 'true') return;
    const rect = node.getBoundingClientRect();
    const before = event.clientY < rect.top || (event.clientY <= rect.bottom && event.clientX < rect.left);
    const restore = () => {
      // The field can be disabled meanwhile, by a save that is rendering.
      if (node.contentEditable !== 'true') return;
      node.focus({ preventScroll: true });
      // Inside the first or last paragraph, even an empty one, not between `<p>` blocks.
      const edge = paragraphs ? (before ? node.firstElementChild : node.lastElementChild) ?? node : node;
      const walker = document.createTreeWalker(edge, NodeFilter.SHOW_TEXT);
      let text: Node | null = before ? walker.nextNode() : null;
      if (!before) for (let next = walker.nextNode(); next; next = walker.nextNode()) text = next;
      const range = document.createRange();
      range.selectNodeContents(text ?? edge);
      range.collapse(before);
      getSelection()?.removeAllRanges();
      getSelection()?.addRange(range);
    };
    // After the press has moved focus, and again on the release: a drag on the hidden sheet would otherwise select
    // around the field.
    setTimeout(restore);
    release = () => { release = undefined; restore(); };
    document.addEventListener('mouseup', release, { once: true, capture: true });
  }, true);
  node.addEventListener('keydown', (event) => {
    event.stopPropagation();
    if (composing || composingKey(event)) return;
    const command = (event.metaKey || event.ctrlKey) && !event.altKey ? event.key.toLowerCase() : '';
    if (rich && command) {
      const mark = command === 'b' && !event.shiftKey ? 'bold' : command === 'i' && !event.shiftKey ? 'italic' : command === 'x' && event.shiftKey ? 'strike' : undefined;
      if (mark) { event.preventDefault(); rich.toggle(mark); return; }
      if (command === 'z' || command === 'y') {
        event.preventDefault();
        if (command === 'z' && !event.shiftKey) rich.undo(); else rich.redo();
        return;
      }
    }
    if (['b', 'i', 'u'].includes(command)) { event.preventDefault(); return; }
    if (event.key === 'Escape') { event.preventDefault(); post({ type: 'editor-cancel' }); }
    else if (appliesOnReturn(event, !!param.multiline)) { event.preventDefault(); finish(); }
    else if (event.key === 'Tab') {
      event.preventDefault();
      post({ type: 'editor-step', direction: event.shiftKey ? -1 : 1, values: values() });
    }
  });
  // Leaving the frame flushes through the host's outside-click/Tab route. Do not also submit on DOM blur:
  // disabling the field or clicking Discard must not race a second commit against a failed save.
  window.addEventListener('message', (event) => {
    if (event.source !== parent || event.origin !== editorOrigin) return;
    if (event.data?.type === 'editor-flush') void keysArrived().then(() => finish(event.data.request));
    else if (event.data?.type === 'text-focus') node.focus({ preventScroll: true });
    else if (event.data?.type === 'text-replace' && typeof event.data.value === 'string') {
      // A restored draft replaces the text as one edit the field's Undo can take back.
      node.focus({ preventScroll: true });
      if (rich) rich.replace(event.data.value);
      else {
        const range = document.createRange();
        range.selectNodeContents(node);
        getSelection()?.removeAllRanges();
        getSelection()?.addRange(range);
        const text = plainText(event.data.value, !!param.multiline);
        if (paragraphs) {
          document.execCommand('delete');
          if (text) insertPlainParagraphs(text);
        } else if (text) insertText(text); else document.execCommand('delete');
      }
    } else if (event.data?.type === 'text-disabled') node.contentEditable = event.data.disabled ? 'false' : 'true';
    else if (event.data?.type === 'text-format' && rich && ['bold', 'italic', 'strike'].includes(event.data.mark)) {
      node.focus({ preventScroll: true });
      rich.toggle(event.data.mark);
    }
  });
  post({ type: 'editor-ready' });
  measure();
  node.focus({ preventScroll: true });
  // Select the saved text on activation, just as the generated parameter field does.
  const selection = getSelection();
  const range = document.createRange();
  range.selectNodeContents(node);
  selection?.removeAllRanges();
  selection?.addRange(range);
}
