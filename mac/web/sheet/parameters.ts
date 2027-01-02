// The parameters an editor saves: the popover of a marked node, box or element, and the editors a template brings. An
// edit names the values the book stores for what it replaces, so that it does not write over another one the user has
// not seen. Of two saves made in a row, the second replaces what the first one said and the page does not show yet.
import type { EditOperation } from '../../../src/edit-operations';
import type { TemplateInfo } from '../../../src/template-info';
import type { EditorTarget } from '../../../src/editor-session';
import { fieldPath, ownerEditPaths } from '../../../src/inspector-model';
import type { FieldTarget } from '../../../src/inspector-model';
import type { Project, SpreadState } from '../../../src/project';
import { basisOf, storedValue } from './actions';
import type { Place, SheetEdit } from './actions';

type Stored = { value: unknown };
/** A parameter as the template marks it on a sheet (`resolveEditPath` of src/editing.ts), read back into where its value is. */
function addressIn(path: string) {
  const parts = path.split('.');
  if (parts.length === 1) return { scope: 'spread' as const, key: path };
  if (parts[0] === 'document') return { scope: 'document' as const, key: parts[1] };
  return { scope: parts[0] === 'elements' ? 'element' as const : 'box' as const, owner: parts[1], key: parts[2] };
}

/** What an editor of the template depends on besides what it changes: all it owns, and all of its element's parameters (`editingContext`). */
export function ownedPaths(template: Pick<TemplateInfo, 'editors' | 'spreads' | 'parameters'>, layout: string, target: EditorTarget): string[] {
  const own = (declared: object, keys: readonly string[]) => keys.filter((key) => Object.hasOwn(declared, key));
  if (target.kind === 'document') return own(template.parameters, template.editors?.[target.editor]?.parameters ?? []).map((key) => 'document.' + key);
  const spread = template.spreads[layout], element = spread?.elements[target.element];
  return element ? [...ownerEditPaths('element', target.element, element.parameters), ...own(spread.parameters, element.editor?.spread ?? [])] : [];
}

/** The saves of one editor. `run` asks the app for them (edits.ts). */
export function createParameterSaves(run: (edit: SheetEdit) => Promise<boolean>) {
  /** What was asked for and is not in the book the page shows, by parameter: the newest of each. */
  const asked = new Map<string, Stored>();
  /** `also`: parameters that must be as they are for the edit to hold, though it leaves them alone. */
  return function save({ at, project, sheet, operations, label, also = [] }: {
    at: Place; project: Project; sheet: SpreadState; operations: EditOperation[]; label: string; also?: string[];
  }): Promise<boolean> {
    const sets = operations.flatMap((operation) => operation.op === 'set_parameter' ? [{ path: fieldPath(operation as FieldTarget), stored: { value: operation.value } }] : []);
    const values = [...new Set([...sets.map(({ path }) => path), ...also])].map((path) => {
      const value = asked.has(path) ? asked.get(path)!.value : storedValue(project, sheet, { ...addressIn(path), page: at.page });
      return { parameter: path, ...(value === undefined ? {} : { value }) };
    });
    for (const { path, stored } of sets) asked.set(path, stored);
    return run({ label, operations, expects: { ...basisOf(at), values } }).finally(() => {
      for (const { path, stored } of sets) if (asked.get(path) === stored) asked.delete(path);
    });
  };
}
