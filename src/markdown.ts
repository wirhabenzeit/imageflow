import { fromMarkdown } from 'mdast-util-from-markdown';
import type { Definition, RootContent, Root } from 'mdast';
import type { DialectInline, TextDialect } from './text-dialect';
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

const attributesOf = (attributes: Record<string, string> | undefined) =>
  Object.entries(attributes ?? {}).map(([name, value]) => ' ' + name + '="' + escape(value) + '"').join('');

/** A text as HTML. `dialect` is the syntax the text is written in beyond Markdown (src/text-dialect.ts), if any. */
export function markdownToHtml(source: string, dialect?: TextDialect) {
  return markdownBlocks(source, dialect).map(({ html }) => html).join('');
}

// Keep source offsets for the continuation engine from the text-flow spike. A YAML header is not part of the text;
// it is blanked in place, so offsets still count from the start of the file. A dialect is asked at four points, and
// nothing here knows what it adds: before parsing, for the text of a node, for a node's inline content and for a blockquote.
export function markdownBlocks(source: string, dialect?: TextDialect): MarkdownBlock[] {
  const body = splitFrontmatter(source).body;
  const root = fromMarkdown(dialect?.prepare?.(body) ?? body);
  const definitions = new Map<string, Definition>();
  function collect(node: Root | RootContent) {
    if (node.type === 'definition' && !definitions.has(node.identifier)) definitions.set(node.identifier, node);
    if ('children' in node) node.children.forEach(collect);
  }
  collect(root);
  const shown = (value: string) => dialect?.text?.(value) ?? value;
  const parts = (children: readonly RootContent[]): DialectInline[] => dialect?.inline?.(children) ?? children.map((node) => ({ node }));
  const quoted = (node: RootContent) => node.type === 'blockquote' ? dialect?.quote?.(node) : undefined;

  function plain(node: Root | RootContent): string {
    if (node.type === 'text') return shown(node.value);
    if (node.type === 'inlineCode') return node.value;
    if (node.type === 'break') return ' ';
    if (!('children' in node)) return '';
    const block = node.type === 'root' || node.type === 'blockquote' || node.type === 'list' || node.type === 'listItem';
    const quote = node.type === 'root' ? undefined : quoted(node);
    const children = quote ? quote.children.map((child) => plain(child.node))
      : parts(node.children).map((part) => 'node' in part ? plain(part.node) : 'text' in part ? part.text : '');
    return children.filter((text) => !block || text).join(block ? '\n' : '');
  }

  function render(node: Root | RootContent, tight = false, inner = false, attributes = ''): string {
    const range = node.position ? ' data-s="' + node.position.start.offset + '" data-e="' + node.position.end.offset + '"' : '';
    const children = () => 'children' in node ? parts(node.children)
      .map((part) => 'node' in part ? render(part.node) : 'text' in part ? escape(part.text) : 'open' in part ? '<' + part.open + '>' : '</' + part.close + '>').join('') : '';
    const wrap = (tag: string, html = children(), attrs = '') => inner ? html : '<' + tag + range + attrs + '>' + html + '</' + tag + '>';
    switch (node.type) {
      case 'root': return children();
      case 'paragraph': {
        // A paragraph that holds nothing that prints, such as only an image or what a dialect leaves out, prints nothing.
        const html = children();
        if (!html.trim()) return '';
        return tight ? html : wrap('p', html, attributes);
      }
      // A heading, quote or list item that holds nothing that prints is left out too.
      case 'heading': { const html = children(); return html.trim() ? wrap('h' + node.depth, html) : ''; }
      case 'text': return escape(shown(node.value));
      case 'emphasis': return wrap('em');
      case 'strong': return wrap('strong');
      case 'link':
      case 'linkReference': {
        const found = node.type === 'link' ? node.url : definitions.get(node.identifier)?.url;
        const url = found && shown(found);
        return url && /^(https?:|mailto:)/i.test(url) ? wrap('a', children(), ' href="' + escape(url) + '"') : children();
      }
      case 'inlineCode': return wrap('code', escape(node.value));
      case 'break': return '<br>';
      case 'blockquote': {
        const quote = quoted(node);
        if (!quote) { const html = children(); return html.trim() ? wrap('blockquote', html) : ''; }
        // What the dialect made of it is rendered as it handed it over, and kept even when empty: its attributes say something.
        return wrap('blockquote', quote.children.map((child) => render(child.node, false, false, attributesOf(child.attributes))).join(''), attributesOf(quote.attributes));
      }
      case 'list': {
        const start = node.ordered && node.start != null ? ' start="' + node.start + '"' : '';
        const items = node.children.map((item) => render(item, !node.spread && !item.spread)).join('');
        if (!items) return '';
        return wrap(node.ordered ? 'ol' : 'ul', items, start);
      }
      case 'listItem': { const html = node.children.map((child) => render(child, tight)).join(''); return html.trim() ? wrap('li', html) : ''; }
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
