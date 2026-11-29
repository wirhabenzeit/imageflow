import { coverLayoutsFor } from './cover';

/**
 * The template as the exterior cover reads it: its layouts are the cover layouts of the format in use, declared as
 * spread layouts are (boxes, elements, parameters), and spanning the whole sheet. The code that renders, checks and
 * edits a layout instance takes it in place of the template, so the cover (`coverInstance`, see sheetIn) shares that
 * code with the spreads: the render frame passes the template it loaded, the editor the template's declarations.
 */
export function coverTemplate<T extends { formatId: string; spreads: object; coverLayouts?: Record<string, { formats?: readonly string[] }> }>(template: T): T {
  const layouts = coverLayoutsFor(template.coverLayouts, template.formatId);
  return { ...template, spreads: Object.fromEntries(Object.entries(layouts).map(([id, { formats: _formats, ...layout }]) => [id, { ...layout, span: 'spread' }])) };
}
