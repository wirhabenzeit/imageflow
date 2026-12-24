import type { EditOperation, TemplateInfo } from './desktop';
import type { ContentTarget, KeptItem } from './page-editor';
import { applyProjectCommands, ProjectCommandError } from './project-commands';
import { coverInstance } from './project';
import type { ProjectFiles } from './project';

/** Placing or discarding content a layout set aside, by the commands agents and the native app use. With `to` the item goes into that box, and
 * what the box holds is set aside instead. `change` makes the edit in `files`, or says `false`: the item or the box is no longer there. */
export function keptEdit(template: TemplateInfo, sheet: string, { location, id, source, displaced }: KeptItem, to?: ContentTarget) {
  const target = { ...(sheet === coverInstance ? { cover: true } : { spread: sheet }), item: { location, box: id, source, ...(displaced === undefined ? {} : { displaced }) } };
  const operations: EditOperation[] = [to ? { op: 'place_kept', ...target, to: { ...(to.page ? { page: to.page } : {}), box: to.box }, swap: true } : { op: 'discard_kept', ...target }];
  const change = (files: ProjectFiles): void | false => {
    try { files.project = applyProjectCommands(files, template, operations).files.project; }
    catch (error) {
      if (error instanceof ProjectCommandError) return false;
      throw error;
    }
  };
  return { change, operations };
}
