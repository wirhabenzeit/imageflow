import { fromMarkdown } from 'mdast-util-from-markdown';
import type { Blockquote, Paragraph, PhrasingContent, RootContent, Root } from 'mdast';
import type { DialectInline, DialectQuote, TextDialect } from '../text-dialect';

/*
 * Obsidian's additions to Markdown (docs/guide/books-and-sources.md#texts-from-obsidian), as a book prints them: a wikilink
 * `[[Note]]` or `[[Note|shown]]` is its text, an embed `![[photo.jpg]]` and a comment `%%…%%` are left out, a
 * highlight `==…==` is a `<mark>`, and a callout `> [!note] Title` is a blockquote marked `data-callout="note"` whose
 * title, if it has one, is a paragraph marked `data-callout-title` that stays with what follows it. The file is never changed.
 */
const tokens = /%%|==|(!?)\[\[([^[\]\n|]*)(?:\|([^[\]\n]*))?\]\]/g;

/** What a wikilink shows: its alias, or its target as Obsidian's reading view writes it (`Note > Heading`). */
export function wikilinkText(target: string, alias: string | undefined) {
  if (alias?.trim()) return alias.trim();
  const [note, ...headings] = target.split('#').map((part) => part.trim());
  return [note, ...headings.filter((heading) => heading && !heading.startsWith('^'))].filter(Boolean).join(' > ');
}

/*
 * Characters of the source that Markdown would read otherwise than Obsidian does stand in for themselves as
 * placeholders while it is parsed, one UTF-16 unit each, so offsets still count from the start of the file: an
 * escaped `\%%` or `\==` is no delimiter, and `*` or `_` in a wikilink is no emphasis. Text is restored as it prints.
 */
const placeholders: Record<string, string> = { '': '%', '': '=', '': '*', '': '_', '': '' };
const restore = (text: string) => text.replace(/[-]/g, (char) => placeholders[char]);

type Piece = { node: RootContent } | { text: string } | { delimiter: '%%' | '==' };

/**
 * The children of one node with Obsidian's inline syntax resolved. Delimiters pair in order among the node's own
 * children, so a highlight may span emphasis inside it; one without a partner stays as it was typed.
 */
function inline(children: readonly RootContent[]): DialectInline[] {
  const pieces: Piece[] = [];
  for (const node of children) {
    if (node.type !== 'text') { pieces.push({ node }); continue; }
    let last = 0;
    for (const match of node.value.matchAll(tokens)) {
      if (match.index > last) pieces.push({ text: restore(node.value.slice(last, match.index)) });
      last = match.index + match[0].length;
      if (match[0] === '%%' || match[0] === '==') pieces.push({ delimiter: match[0] });
      else if (!match[1]) pieces.push({ text: wikilinkText(restore(match[2]), match[3] === undefined ? undefined : restore(match[3])) });
    }
    if (last < node.value.length) pieces.push({ text: restore(node.value.slice(last)) });
  }
  const paired = (delimiter: '%%' | '==', list: Piece[]) => {
    const at = list.flatMap((piece, i) => 'delimiter' in piece && piece.delimiter === delimiter ? [i] : []);
    return { at, unpaired: at.length % 2 ? at[at.length - 1] : -1 };
  };
  // Comments first: what they hold is gone, highlight delimiters too.
  const comments = paired('%%', pieces);
  const kept: Piece[] = [];
  let inComment = false;
  pieces.forEach((piece, i) => {
    if (comments.at.includes(i) && i !== comments.unpaired) { inComment = !inComment; return; }
    if (inComment) return;
    kept.push(i === comments.unpaired ? { text: '%%' } : piece);
  });
  const marks = paired('==', kept);
  let open = false;
  return kept.map((piece, i): DialectInline => {
    if (!('delimiter' in piece)) return piece;
    if (piece.delimiter === '%%' || i === marks.unpaired) return { text: piece.delimiter };
    open = !open;
    return open ? { open: 'mark' } : { close: 'mark' };
  });
}

/**
 * The source as it is parsed. Code is left as written. A comment that spans lines may hold whole blocks, so it is
 * blanked before parsing, the way the header is; one within a line is resolved with the line's text.
 */
function prepare(body: string) {
  if (!/%%|\\[%=]|\[\[/.test(body)) return body;
  const code: [number, number][] = [];
  const collect = (node: Root | RootContent) => {
    if ((node.type === 'code' || node.type === 'inlineCode') && node.position) code.push([node.position.start.offset!, node.position.end.offset!]);
    else if ('children' in node) node.children.forEach(collect);
  };
  collect(fromMarkdown(body));
  const inCode = (at: number) => code.some(([start, end]) => at >= start && at < end);
  const chars = body.split('');
  for (const match of body.matchAll(/\\+(?=%%|==)/g)) {
    // An odd run of backslashes escapes the delimiter after it; an even one escapes itself.
    const at = match.index + match[0].length - 1;
    if (match[0].length % 2 && !inCode(at)) { chars[at] = ''; chars[at + 1] = chars[at + 1] === '%' ? '' : ''; }
  }
  for (const match of chars.join('').matchAll(/!?\[\[[^[\]\n]*\]\]/g)) {
    for (let at = match.index; at < match.index + match[0].length; at++) {
      if ((chars[at] === '*' || chars[at] === '_') && !inCode(at)) chars[at] = chars[at] === '*' ? '' : '';
    }
  }
  const at = [...chars.join('').matchAll(/%%/g)].map((match) => match.index).filter((index) => !inCode(index));
  for (let i = 0; i + 1 < at.length; i += 2) {
    const [start, end] = [at[i], at[i + 1] + 2];
    if (chars.slice(start, end).includes('\n')) for (let k = start; k < end; k++) if (chars[k] !== '\n' && chars[k] !== '\r') chars[k] = ' ';
  }
  return chars.join('');
}

const calloutMarker = /^\[!([^\]\s]+)\][+-]?[ \t]*/;
/** A blockquote that is a callout: its type, its title line and the rest of its first paragraph. */
function quote(node: Blockquote): DialectQuote | undefined {
  const first = node.children[0];
  const lead = first?.type === 'paragraph' ? first.children[0] : undefined;
  const marker = lead?.type === 'text' ? calloutMarker.exec(lead.value) : null;
  if (!marker || first?.type !== 'paragraph' || lead?.type !== 'text') return;
  const children: PhrasingContent[] = [{ ...lead, value: lead.value.slice(marker[0].length) }, ...first.children.slice(1)];
  // The title is the rest of the marker's line, which may end in a hard break; the paragraph's next lines are the
  // callout's first paragraph.
  const split = children.findIndex((child) => child.type === 'break' || child.type === 'text' && child.value.includes('\n'));
  let title = children, body: PhrasingContent[] = [];
  if (split >= 0 && children[split].type === 'break') {
    title = children.slice(0, split);
    body = children.slice(split + 1);
    if (body[0]?.type === 'text') body[0] = { ...body[0], value: body[0].value.replace(/^\n/, '') };
  } else if (split >= 0) {
    const text = children[split] as Extract<PhrasingContent, { type: 'text' }>;
    const cut = text.value.indexOf('\n');
    title = [...children.slice(0, split), { type: 'text', value: text.value.slice(0, cut) }];
    body = [{ type: 'text', value: text.value.slice(cut + 1) }, ...children.slice(split + 1)];
  }
  const filled = (list: PhrasingContent[]) => list.some((child) => child.type !== 'text' || child.value.trim());
  // The title paragraph takes the blockquote's own offset: the flow tells elements apart by tag and offset.
  const titled: Paragraph | undefined = filled(title) ? { type: 'paragraph', children: title, ...(node.position ? { position: node.position } : {}) } : undefined;
  return { attributes: { 'data-callout': marker[1].toLowerCase() }, children: [
    // The title stays with the paragraph after it, as a heading does.
    ...(titled ? [{ node: titled, attributes: { 'data-callout-title': '', 'data-keep-next': '' } }] : []),
    ...(filled(body) ? [{ node: { ...first, children: body } }] : []),
    ...node.children.slice(1).map((child) => ({ node: child })),
  ] };
}

// Without parsing: a comment and an embed are gone, a wikilink is its text, a highlight and a callout lose their markers.
const printed = (text: string) => text.replace(/%%[\s\S]*?%%/g, ' ').replace(/!\[\[[^[\]\n]*\]\]/g, ' ')
  .replace(/\[\[([^[\]\n|]*)(?:\|([^[\]\n]*))?\]\]/g, (_, target: string, alias?: string) => wikilinkText(target, alias))
  .replace(/==([^\n]*?)==/g, '$1').replace(/^(\s*>\s*)\[![^\]\s]+\][+-]?/gm, '$1');

export const obsidian: TextDialect = { id: 'obsidian', label: 'Obsidian', prepare, text: restore, inline, quote, printed };
