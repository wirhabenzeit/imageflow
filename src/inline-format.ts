import { charsToSegments, convertClosing, marksOf, noMarks, segmentsToChars, serializeFormatted, toggleMark, wordAt, parseFormatted } from './formatted-text';
import type { Mark, Marks, RichChar } from './formatted-text';
import { splitParagraphs } from './inline-text';

// Formatting in the inline text editor, for string parameters declared with `markdown: 'inline'`. The editable node
// shows <strong>, <em> and <s> in the template's own type; the saved value is the Markdown subset of formatted-text.ts.
// Because conversions and shortcuts rewrite the node, this editor keeps its own Undo history instead of the browser's.

const markTags: Record<string, Mark> = { STRONG: 'bold', B: 'bold', EM: 'italic', I: 'italic', S: 'strike', STRIKE: 'strike', DEL: 'strike' };
const blockTags = new Set(['DIV', 'P', 'LI', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BLOCKQUOTE']);
// Internal separator between `<p>` blocks in `paragraphs` mode; serialized back as `\n\n`.
const PARA = '\u2029';

function elementMarks(element: HTMLElement, marks: Marks): Marks {
  const next = { ...marks };
  const tag = markTags[element.tagName];
  if (tag) next[tag] = true;
  // Chromium keeps formatting as inline styles when it merges lines or deletes across a boundary.
  const weight = element.style.fontWeight;
  if (weight) next.bold = weight === 'bold' || weight === 'bolder' || Number(weight) >= 600;
  if (element.style.fontStyle) next.italic = element.style.fontStyle === 'italic' || element.style.fontStyle === 'oblique';
  const decoration = element.style.textDecorationLine || element.style.textDecoration;
  if (decoration) next.strike = decoration.includes('line-through');
  return next;
}

export function parseRichValue(value: string, paragraphs = false): RichChar[] {
  if (!paragraphs) return segmentsToChars(parseFormatted(value));
  const parts = splitParagraphs(value);
  const chars: RichChar[] = [];
  parts.forEach((part, index) => {
    if (index > 0) chars.push({ ch: PARA, ...noMarks });
    chars.push(...segmentsToChars(parseFormatted(part)));
  });
  return chars;
}

export function serializeRichValue(chars: RichChar[], multiline: boolean, paragraphs = false): string {
  if (!paragraphs) return serializeFormatted(chars.map((char) => multiline || char.ch !== '\n' ? char : { ...char, ch: ' ' }));
  const groups: RichChar[][] = [[]];
  for (const char of chars) {
    if (char.ch === PARA) groups.push([]);
    else groups[groups.length - 1].push(char);
  }
  return groups.filter((group) => group.length > 0).map((group) => serializeFormatted(group)).join('\n\n');
}

/** The node's characters with their marks, and the character index of each requested DOM point. */
export function readRich(node: HTMLElement, points: readonly (readonly [Node | null, number])[] = [], paragraphs = false) {
  const chars: RichChar[] = [];
  const offsets = points.map(() => -1);
  const at = (container: Node, offset: number) => points.forEach(([c, o], i) => { if (c === container && o === offset && offsets[i] < 0) offsets[i] = chars.length; });
  const walkChild = (child: ChildNode, marks: Marks) => {
    if (child.nodeType === Node.TEXT_NODE) {
      const text = (child as Text).data;
      points.forEach(([c, o], i) => { if (c === child && offsets[i] < 0) offsets[i] = chars.length + Math.min(o, text.length); });
      for (const ch of text) chars.push({ ch, ...marks });
    } else if (child instanceof HTMLElement) {
      // A <br> at the end of a line container is the browser's caret placeholder, not a saved newline.
      if (child.tagName === 'BR') { if (child.nextSibling) chars.push({ ch: '\n', ...noMarks }); return; }
      if (blockTags.has(child.tagName) && chars.length && chars[chars.length - 1].ch !== '\n' && chars[chars.length - 1].ch !== PARA) chars.push({ ch: '\n', ...noMarks });
      walk(child, elementMarks(child, marks));
    }
  };
  const walk = (parent: Node, marks: Marks) => {
    parent.childNodes.forEach((child, index) => {
      at(parent, index);
      walkChild(child, marks);
    });
    at(parent, parent.childNodes.length);
  };
  if (paragraphs) {
    let started = false;
    node.childNodes.forEach((child, index) => {
      if (child instanceof HTMLElement && blockTags.has(child.tagName)) {
        if (started) chars.push({ ch: PARA, ...noMarks });
        started = true;
        at(node, index);
        walk(child, elementMarks(child, noMarks));
      } else {
        at(node, index);
        walkChild(child, noMarks);
      }
    });
    at(node, node.childNodes.length);
  } else {
    walk(node, noMarks);
  }
  return { chars, offsets: offsets.map((offset) => offset < 0 ? chars.length : offset) };
}

function segmentNodes(chars: RichChar[]) {
  return charsToSegments(chars).map((segment) => {
    let content: Node = document.createTextNode(segment.text);
    for (const [mark, tag] of [['strike', 's'], ['italic', 'em'], ['bold', 'strong']] as const) {
      if (!segment[mark]) continue;
      const wrapper = document.createElement(tag);
      wrapper.append(content);
      content = wrapper;
    }
    return content;
  });
}

export function renderRich(node: HTMLElement, chars: RichChar[], paragraphs = false) {
  if (!paragraphs) { node.replaceChildren(...segmentNodes(chars)); return; }
  const groups: RichChar[][] = [[]];
  for (const char of chars) {
    if (char.ch === PARA) groups.push([]);
    else groups[groups.length - 1].push(char);
  }
  node.replaceChildren(...groups.map((group) => {
    const p = document.createElement('p');
    if (group.length) {
      p.append(...segmentNodes(group));
      if (group[group.length - 1].ch === '\n') p.append(document.createElement('br'));
    } else p.append(document.createElement('br'));
    return p;
  }));
}

// The DOM point of a character index: the end of the text before it, so typing continues that text's style.
function pointAt(node: HTMLElement, index: number, paragraphs = false): [Node, number] {
  if (paragraphs) {
    let seen = 0;
    for (let i = 0; i < node.children.length; i++) {
      if (i > 0) seen += 1;
      const block = node.children[i] as HTMLElement;
      const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
      let hasText = false;
      for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) {
        hasText = true;
        if (index <= seen + text.data.length) return [text, Math.max(0, index - seen)];
        seen += text.data.length;
      }
      if (!hasText && index <= seen) return [block, 0];
    }
    const last = node.lastElementChild;
    if (last) {
      const walker = document.createTreeWalker(last, NodeFilter.SHOW_TEXT);
      let tail: Text | null = null;
      for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) tail = text;
      return tail ? [tail, tail.data.length] : [last, 0];
    }
    return [node, node.childNodes.length];
  }
  const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
  let seen = 0;
  for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) {
    if (index <= seen + text.data.length) return [text, index - seen];
    seen += text.data.length;
  }
  return [node, node.childNodes.length];
}

type State = { chars: RichChar[]; start: number; end: number };

/** The marks a formatting command would take away at this selection: what the whole of it has, or the word around the caret (`wordAt`), or else what is typed next there. */
export function activeMarks(chars: RichChar[], start: number, end: number, next: Marks): Mark[] {
  const [from, to] = start === end ? wordAt(chars, start) ?? [start, start] : [start, end];
  const held = chars.slice(from, to).filter(({ ch }) => ch !== PARA && ch !== '\n');
  return (['bold', 'italic', 'strike'] as const).filter((mark) => held.length ? held.every((char) => char[mark]) : next[mark]);
}

/** `marked` is told the marks at the caret or of the selection whenever they are others. */
export function formattedEditing(node: HTMLElement, value: string, changed: () => void, paragraphs = false, marked: (marks: Mark[]) => void = () => {}) {
  const undo: State[] = [];
  const redo: State[] = [];
  let lastEdit = 0;
  let lastKind = '';
  // Marks for the next typed text at a caret, after a shortcut without a selection or a live conversion.
  let pending: { marks: Marks; at: number } | undefined;

  const selection = () => {
    const current = getSelection();
    const { chars, offsets } = readRich(node, [[current?.anchorNode ?? null, current?.anchorOffset ?? 0], [current?.focusNode ?? null, current?.focusOffset ?? 0]], paragraphs);
    const inside = !!current?.anchorNode && node.contains(current.anchorNode);
    const [a, b] = inside ? offsets : [chars.length, chars.length];
    return { chars, start: Math.min(a, b), end: Math.max(a, b) };
  };
  const select = (start: number, end = start) => {
    const range = document.createRange();
    range.setStart(...pointAt(node, start, paragraphs));
    range.setEnd(...pointAt(node, end, paragraphs));
    const current = getSelection();
    current?.removeAllRanges();
    current?.addRange(range);
  };
  const show = (state: State) => {
    renderRich(node, state.chars, paragraphs);
    select(state.start, state.end);
    changed();
  };
  // Typing groups into one Undo step until a pause, a different kind of edit, or a conversion.
  const checkpoint = (kind: string, force = false) => {
    const now = performance.now();
    if (force || kind !== lastKind || now - lastEdit > 1000) {
      undo.push(selection());
      if (undo.length > 200) undo.shift();
    }
    redo.length = 0;
    lastEdit = now;
    lastKind = force ? 'format' : kind;
  };
  const step = (from: State[], to: State[]) => {
    const state = from.pop();
    if (!state) return;
    to.push(selection());
    pending = undefined;
    lastKind = 'history';
    show(state);
  };
  // The marks the browser gives typed text: those of the elements around the caret.
  const caretMarks = (): Marks => {
    const chain: HTMLElement[] = [];
    for (let at = getSelection()?.anchorNode ?? null; at && at !== node; at = at.parentNode) if (at instanceof HTMLElement) chain.unshift(at);
    return chain.reduce((marks, element) => elementMarks(element, marks), { ...noMarks });
  };
  const marksBefore = (chars: RichChar[], index: number): Marks => pending?.at === index ? pending.marks : index > 0 && chars[index - 1].ch !== PARA ? marksOf(chars[index - 1]) : { ...noMarks };

  let said = '[]';
  const tellMarks = () => {
    const { chars, start, end } = selection(), marks = activeMarks(chars, start, end, marksBefore(chars, start));
    if (JSON.stringify(marks) === said) return;
    said = JSON.stringify(marks);
    marked(marks);
  };

  renderRich(node, parseRichValue(value, paragraphs), paragraphs);
  document.addEventListener('selectionchange', () => {
    if (pending && selection().start !== pending.at) pending = undefined;
    tellMarks();
  });

  return {
    read: (multiline: boolean) => serializeRichValue(readRich(node, [], paragraphs).chars, multiline, paragraphs),
    checkpoint,
    /** Replaces all text with a formatted value (a restored draft), as one Undo step. */
    replace(value: string) {
      checkpoint('replace', true);
      pending = undefined;
      const chars = parseRichValue(value, paragraphs);
      show({ chars, start: chars.length, end: chars.length });
    },
    undo: () => step(undo, redo),
    redo: () => step(redo, undo),
    toggle(mark: Mark) {
      const { chars, start, end } = selection();
      const range = start === end ? wordAt(chars, start) : [start, end];
      if (!range) {
        const marks = marksBefore(chars, start);
        pending = { marks: { ...marks, [mark]: !marks[mark] }, at: start };
        tellMarks();
        return;
      }
      checkpoint('format', true);
      pending = undefined;
      show({ chars: toggleMark(chars, range[0], range[1], mark), start, end });
    },
    /** Handles text typed with pending marks. True when the input was handled here. */
    insert(event: InputEvent) {
      if (event.inputType !== 'insertText' || !event.data || !pending) return false;
      const { chars, start, end } = selection();
      if (start !== end || start !== pending.at) { pending = undefined; return false; }
      const marks = pending.marks;
      pending = undefined;
      // The browser types into the elements around the caret: let it, when they already carry these marks.
      if (marks.bold === caretMarks().bold && marks.italic === caretMarks().italic && marks.strike === caretMarks().strike) return false;
      event.preventDefault();
      checkpoint('insert');
      const typed = [...event.data].map((ch) => ({ ch, ...marks }));
      show({ chars: [...chars.slice(0, start), ...typed, ...chars.slice(start)], start: start + typed.length, end: start + typed.length });
      return true;
    },
    /** A typed line break. The browser inserts it, which keeps a caret on a new last line; the next text keeps the
     * style of the text before it, or the style chosen for it. */
    newline(insert: () => void) {
      const { chars, start, end } = selection();
      const marks = marksBefore(chars, start);
      checkpoint('insert');
      if (paragraphs) {
        show({ chars: [...chars.slice(0, start), { ch: '\n', ...noMarks }, ...chars.slice(end)], start: start + 1, end: start + 1 });
        pending = { marks, at: start + 1 };
        return;
      }
      insert();
      pending = { marks, at: selection().start };
    },
    /** Splits into a new `<p>` paragraph (`Enter` in `paragraphs` mode). */
    paragraph() {
      const { chars, start, end } = selection();
      checkpoint('insert', true);
      pending = undefined;
      show({ chars: [...chars.slice(0, start), { ch: PARA, ...noMarks }, ...chars.slice(end)], start: start + 1, end: start + 1 });
    },
    /** Pastes plain text in `paragraphs` mode, splitting blank lines into `<p>` blocks while keeping markers literal. */
    paste(text: string) {
      const { chars, start, end } = selection();
      const marks = marksBefore(chars, start);
      checkpoint('paste', true);
      pending = undefined;
      const parts = text.split(/\n(?:[ \t]*\n)+/);
      const inserted: RichChar[] = [];
      parts.forEach((part, index) => {
        if (index > 0) inserted.push({ ch: PARA, ...noMarks });
        for (const ch of part) inserted.push({ ch, ...marks });
      });
      const caret = start + inserted.length;
      show({ chars: [...chars.slice(0, start), ...inserted, ...chars.slice(end)], start: caret, end: caret });
    },
    /** After typing a marker character: converts `**text**`, `*text*` and `~~text~~` once the closing marker matches. */
    convert(event: InputEvent) {
      if (event.inputType !== 'insertText' || !/[*~]$/.test(event.data ?? '')) return;
      const { chars, start, end } = selection();
      const converted = start === end ? convertClosing(chars, start) : undefined;
      if (!converted) return;
      // The typed markers are their own Undo step: Undo right after a conversion brings them back, as typed.
      checkpoint('format', true);
      renderRich(node, converted.chars, paragraphs);
      select(converted.caret);
      pending = { marks: converted.outside, at: converted.caret };
    },
  };
}
