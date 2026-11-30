import { coverLayoutsFor } from './cover';
import { coverInstance } from './project';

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

const coverTemplates = new WeakMap<object, object>();
/**
 * The template as the sheet `id` reads it: the cover's layouts for the cover (`coverInstance`), the template's own for a
 * spread. With `sheetIn`, which finds the sheet's state, this is all that tells the cover from a spread: what looks up a
 * layout, a box or a parameter of a sheet takes its template from here. One template gives the same object each time.
 */
export function sheetTemplate<T extends Parameters<typeof coverTemplate>[0]>(template: T, id: string | undefined): T {
  if (id !== coverInstance) return template;
  let cover = coverTemplates.get(template) as T | undefined;
  if (!cover) coverTemplates.set(template, cover = coverTemplate(template));
  return cover;
}
