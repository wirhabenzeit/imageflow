import { fromMarkdown } from 'mdast-util-from-markdown';
import type { Blockquote, Definition, Paragraph, PhrasingContent, RootContent, Root } from 'mdast';
import { splitFrontmatter } from './frontmatter';

function escape(text: string) {
  return text.replace(/[&<>"]/g, (char) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[char]!));
}

// A top-level block of a Markdown source, as a template composition receives it: what it is, its plain text, and its
// HTML as a whole (`html`) and without its own element (`content`).
export type MarkdownBlock = {
  type: 'paragraph' | 'heading' | 'blockquote' | 'list' | 'rule';
  depth?: 1 | 2 | 3 | 4 | 5 | 6;
  ordered?: boolean;
  text: string;
  start: number;
  html: string;
  content: string;
};

const blockTypes = { paragraph: 'paragraph', heading: 'heading', blockquote: 'blockquote', list: 'list', thematicBreak: 'rule' } as const;

/*
 * Obsidian's additions to Markdown (docs/guide/books-and-sources.md#texts-from-obsidian), as a book prints them: a wikilink
 * `[[Note]]` or `[[Note|shown]]` is its text, an embed `![[photo.jpg]]` and a comment `%%…%%` are left out, a
 * highlight `==…==` is a `<mark>`, and a callout `> [!note] Title` is a blockquote marked `data-callout="note"` whose
 * title, if it has one, is a paragraph marked `data-callout-title` that stays with what follows it. The file is never changed.
 */
const obsidianTokens = /%%|==|(!?)\[\[([^[\]\n|]*)(?:\|([^[\]\n]*))?\]\]/g;

/** What a wikilink shows: its alias, or its target as Obsidian's reading view writes it (`Note > Heading`). */
function wikilinkText(target: string, alias: string | undefined) {
  if (alias?.trim()) return alias.trim();
  const [note, ...headings] = target.split('#').map((part) => part.trim());
  return [note, ...headings.filter((heading) => heading && !heading.startsWith('^'))].filter(Boolean).join(' > ');
}

type Piece = { node: RootContent } | { text: string } | { delimiter: '%%' | '==' };
type Inline = { node: RootContent } | { text: string } | { mark: 'open' | 'close' };

/**
 * The children of one node with Obsidian's inline syntax resolved. Delimiters pair in order among the node's own
 * children, so a highlight may span emphasis inside it; one without a partner stays as it was typed.
 */
function inline(children: readonly RootContent[]): Inline[] {
  const pieces: Piece[] = [];
  for (const node of children) {
    if (node.type !== 'text') { pieces.push({ node }); continue; }
    let last = 0;
    for (const match of node.value.matchAll(obsidianTokens)) {
      if (match.index > last) pieces.push({ text: node.value.slice(last, match.index) });
      last = match.index + match[0].length;
      if (match[0] === '%%' || match[0] === '==') pieces.push({ delimiter: match[0] });
      else if (!match[1]) pieces.push({ text: wikilinkText(match[2], match[3]) });
    }
    if (last < node.value.length) pieces.push({ text: node.value.slice(last) });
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
  return kept.map((piece, i): Inline => {
    if (!('delimiter' in piece)) return piece;
    if (piece.delimiter === '%%' || i === marks.unpaired) return { text: piece.delimiter };
    open = !open;
    return { mark: open ? 'open' : 'close' };
  });
}

/**
 * A comment that spans lines may hold whole blocks, so it is blanked in the source before parsing, the way the
 * header is: offsets still count from the start of the file. One within a line is resolved with the line's text.
 */
function blankComments(body: string) {
  const at = [...body.matchAll(/%%/g)].map((match) => match.index);
  let result = body;
  for (let i = 0; i + 1 < at.length; i += 2) {
    const [start, end] = [at[i], at[i + 1] + 2];
    if (body.slice(start, end).includes('\n')) result = result.slice(0, start) + body.slice(start, end).replace(/[^\r\n]/g, ' ') + result.slice(end);
  }
  return result;
}

const calloutMarker = /^\[!([^\]\s]+)\][+-]?[ \t]*/;
type Callout = { type: string; title?: Paragraph; body?: Paragraph };
/** A blockquote that is an Obsidian callout: its type, its title line and the rest of its first paragraph. */
function calloutOf(node: Blockquote): Callout | undefined {
  const first = node.children[0];
  const lead = first?.type === 'paragraph' ? first.children[0] : undefined;
  const marker = lead?.type === 'text' ? calloutMarker.exec(lead.value) : null;
  if (!marker || first?.type !== 'paragraph' || lead?.type !== 'text') return;
  const children: PhrasingContent[] = [{ ...lead, value: lead.value.slice(marker[0].length) }, ...first.children.slice(1)];
  // The title is the rest of the marker's line; the paragraph's next lines are the callout's first paragraph.
  const split = children.findIndex((child) => child.type === 'text' && child.value.includes('\n'));
  let title = children, body: PhrasingContent[] = [];
  if (split >= 0) {
    const text = children[split] as Extract<PhrasingContent, { type: 'text' }>;
    const cut = text.value.indexOf('\n');
    title = [...children.slice(0, split), { type: 'text', value: text.value.slice(0, cut) }];
    body = [{ type: 'text', value: text.value.slice(cut + 1) }, ...children.slice(split + 1)];
  }
  const filled = (list: PhrasingContent[]) => list.some((child) => child.type !== 'text' || child.value.trim());
  // The title paragraph takes the blockquote's own offset: the flow tells elements apart by tag and offset.
  return { type: marker[1].toLowerCase(),
    ...(filled(title) ? { title: { type: 'paragraph', children: title, ...(node.position ? { position: node.position } : {}) } } : {}),
    ...(filled(body) ? { body: { ...first, children: body } } : {}) };
}
const calloutChildren = (node: Blockquote, callout: Callout) =>
  [...(callout.title ? [callout.title] : []), ...(callout.body ? [callout.body] : []), ...node.children.slice(1)];

function plain(node: Root | RootContent): string {
  if (node.type === 'text' || node.type === 'inlineCode') return node.value;
  if (node.type === 'break') return ' ';
  if (!('children' in node)) return '';
  const block = node.type === 'root' || node.type === 'blockquote' || node.type === 'list' || node.type === 'listItem';
  const callout = node.type === 'blockquote' ? calloutOf(node) : undefined;
  const children = callout ? calloutChildren(node as Blockquote, callout).map(plain)
    : inline(node.children).map((part) => 'node' in part ? plain(part.node) : 'text' in part ? part.text : '');
  return children.filter((text) => !block || text).join(block ? '\n' : '');
}

export function markdownToHtml(source: string) {
  return markdownBlocks(source).map(({ html }) => html).join('');
}

// Keep source offsets for the continuation engine from the text-flow spike. A YAML header is not part of the text;
// it is blanked in place, so offsets still count from the start of the file.
export function markdownBlocks(source: string): MarkdownBlock[] {
  const root = fromMarkdown(blankComments(splitFrontmatter(source).body));
  const definitions = new Map<string, Definition>();
  function collect(node: Root | RootContent) {
    if (node.type === 'definition' && !definitions.has(node.identifier)) definitions.set(node.identifier, node);
    if ('children' in node) node.children.forEach(collect);
  }
  collect(root);
  const titles = new WeakSet<Paragraph>();

  function render(node: Root | RootContent, tight = false, inner = false): string {
    const range = node.position ? ' data-s="' + node.position.start.offset + '" data-e="' + node.position.end.offset + '"' : '';
    const children = () => 'children' in node ? inline(node.children)
      .map((part) => 'node' in part ? render(part.node) : 'text' in part ? escape(part.text) : part.mark === 'open' ? '<mark>' : '</mark>').join('') : '';
    const wrap = (tag: string, html = children(), attrs = '') => inner ? html : '<' + tag + range + attrs + '>' + html + '</' + tag + '>';
    switch (node.type) {
      case 'root': return children();
      case 'paragraph': {
        // A paragraph that held only an embed or a comment prints nothing.
        const html = children();
        if (!html.trim()) return '';
        return tight ? html : wrap('p', html, titles.has(node) ? ' data-callout-title="" data-keep-next=""' : '');
      }
      case 'heading': return wrap('h' + node.depth);
      case 'text': return escape(node.value);
      case 'emphasis': return wrap('em');
      case 'strong': return wrap('strong');
      case 'link':
      case 'linkReference': {
        const url = node.type === 'link' ? node.url : definitions.get(node.identifier)?.url;
        return url && /^(https?:|mailto:)/i.test(url) ? wrap('a', children(), ' href="' + escape(url) + '"') : children();
      }
      case 'inlineCode': return wrap('code', escape(node.value));
      case 'break': return '<br>';
      case 'blockquote': {
        const callout = calloutOf(node);
        if (!callout) return wrap('blockquote');
        if (callout.title) titles.add(callout.title);
        return wrap('blockquote', calloutChildren(node, callout).map((child) => render(child)).join(''), ' data-callout="' + escape(callout.type) + '"');
      }
      case 'list': {
        const start = node.ordered && node.start != null ? ' start="' + node.start + '"' : '';
        const items = node.children.map((item) => render(item, !node.spread && !item.spread)).join('');
        return wrap(node.ordered ? 'ol' : 'ul', items, start);
      }
      case 'listItem': return wrap('li', node.children.map((child) => render(child, tight)).join(''));
      case 'thematicBreak': return inner ? '' : '<hr' + range + '>';
      default: return '';
    }
  }
  return root.children.flatMap((node): MarkdownBlock[] => {
    const type = blockTypes[node.type as keyof typeof blockTypes];
    if (!type) return [];
    const html = render(node);
    if (!html) return [];
    return [{
      type, text: plain(node), start: node.position?.start.offset ?? 0, html, content: render(node, false, true),
      ...(node.type === 'heading' ? { depth: node.depth } : {}), ...(node.type === 'list' ? { ordered: !!node.ordered } : {}),
    }];
  });
}

// The flow's HTML for a composed text: what the template rendered, with each block's placeholder replaced by the
// block (`data-part="content"`: by its content alone). A placeholder is `<if-block data-i="3"></if-block>`.
export function composeHtml(staged: string, blocks: readonly MarkdownBlock[]) {
  return staged.replace(/<if-block\b([^>]*)><\/if-block>/g, (_, attributes: string) => {
    const block = blocks[Number(/\bdata-i="(\d+)"/.exec(attributes)?.[1] ?? -1)];
    return !block ? '' : /\bdata-part="content"/.test(attributes) ? block.content : block.html;
  });
}
