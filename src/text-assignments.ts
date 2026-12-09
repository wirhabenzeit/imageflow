import type { RenderProject } from './project';
import type { Template, FlowPosition } from './template';
import { shownLayoutStates } from './layouts';
import { sourceFileName } from './source-locations';
import { onPage } from './page-scope';
import { splitFrontmatter } from './frontmatter';
import { coverTemplate } from './cover-sheet';
import { coverInstance } from './project';

// `composition` is the one the box's layout names for it; the chain's first box decides for the text.
export type TextTarget = { spread: string; page?: import('./project').PageSide; box: string; source: string; composition?: string };

// The Markdown boxes of a layout, in flow order.
const markdownBoxes = (boxes: Template['spreads'][string]['boxes']) => Object.entries(boxes)
  .flatMap(([id, box]) => box.type === 'markdown' ? [[id, box] as const] : [])
  .sort(([, a], [, b]) => (a.flowOrder ?? 1) - (b.flowOrder ?? 1));

/**
 * Where the book places its texts. `chains` are the interior's: each text flows through every box it is assigned to,
 * in book order. `cover` lists the cover's Markdown boxes: each holds its text on its own, from the start, and ends
 * there, so the same text may also flow inside the book. `positions` has both, by `spread:[page:]box` (`.cover:box`).
 */
export function textAssignments(book: RenderProject, template: Template) {
  const chains = new Map<string, TextTarget[]>();
  const positions: Record<string, FlowPosition> = {};
  for (const sheet of book.project.spreads) for (const { page, state: spread } of shownLayoutStates(sheet)) {
    const definition = template.spreads[spread.definition];
    if (!definition) continue;
    for (const [box, { composition }] of markdownBoxes(definition.boxes)) {
      const source = spread.boxes[box]?.text;
      if (!source) continue;
      if (!chains.has(source)) chains.set(source, []);
      chains.get(source)!.push({ spread: spread.id, ...onPage(page), box, source, ...(composition ? { composition } : {}) });
    }
  }
  const cover: TextTarget[] = [];
  const state = book.project.cover;
  // Only a format with a cover shows one (coverOf in render.tsx): a cover saved for another format places nothing.
  const covered = !(template as { unknownChoice?: boolean }).unknownChoice && !!template.coverFormats && Object.hasOwn(template.coverFormats, template.formatId);
  const covers = state && covered && template.coverLayouts ? coverTemplate(template).spreads : undefined;
  const layout = state && covers && Object.hasOwn(covers, state.definition) ? covers[state.definition] : undefined;
  if (state && layout) for (const [box, { composition }] of markdownBoxes(layout.boxes)) {
    const source = state.boxes[box]?.text;
    if (source) cover.push({ spread: coverInstance, box, source, ...(composition ? { composition } : {}) });
  }
  const headers = new Map<string, Pick<FlowPosition, 'title' | 'meta'>>();
  const header = (source: string) => {
    if (headers.has(source)) return headers.get(source)!;
    const title = book.project.texts[source] ? sourceFileName(book.project.texts[source]) : undefined;
    // The header is read from the saved source, before any spread renders: it never depends on where the flow
    // breaks, so a layout may size its boxes from it without feeding back into the flow.
    const text = book.texts[source];
    const meta = (text === undefined ? null : splitFrontmatter(text).meta) ?? {};
    headers.set(source, { title, meta });
    return { title, meta };
  };
  const position = (source: string, part: number, partCount: number): FlowPosition => ({ part, partCount, ...header(source) });
  for (const [source, chain] of chains) {
    chain.forEach(({ spread, page, box }, index) => {
      positions[spread + ':' + (page ? page + ':' : '') + box] = position(source, index + 1, chain.length);
    });
  }
  for (const { box, source } of cover) positions[coverInstance + ':' + box] = position(source, 1, 1);
  return { chains, cover, positions };
}
