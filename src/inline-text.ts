import type { BookGeometry } from './book-geometry';
import { isParameterValue } from './parameters';
import type { Parameter } from './parameters';
import { readEdit, resolveEditPath, writeEdit } from './editing';
import type { EditTarget } from './editing';
import { scopeSpread, sheetIn } from './project';
import type { Project } from './project';

// Text needs less screen area than a map, but still needs a usable caret and line: 48 px along the line and 12 px
// across it, enough for a heading at whole-spread zoom (24 pt is about 16 px there on a laptop). Vertical text (a
// non-horizontal writing mode) runs its lines down the box, so the two sides swap.
export const minimumText = { along: 48, across: 12 };
/** The target's size on screen along its lines and across them. */
export const textExtent = (target: Pick<BookGeometry['targets'][number], 'width' | 'height' | 'vertical'>) =>
  target.vertical ? { along: target.height, across: target.width } : { along: target.width, across: target.height };
export function textFits(target: BookGeometry['targets'][number]) {
  const { along, across } = textExtent(target);
  return target.inlineText && target.upright !== false && along >= minimumText.along && across >= minimumText.across;
}

/** A custom editor remains the sole editing surface for the parameters it owns, including layout fields. */
export function textEditorOwner(template: Parameters<typeof resolveEditPath>[0], layout: string, path: string):
  { kind: 'element'; element: string } | { kind: 'document'; editor: string } | undefined {
  const field = resolveEditPath(template, layout, path);
  if (!field) return;
  if (field.scope === 'document') {
    const found = Object.entries(template.editors ?? {}).find(([, editor]) => editor.parameters.includes(field.key));
    return found && { kind: 'document', editor: found[0] };
  }
  const elements = template.spreads[layout]?.elements ?? {};
  if (field.scope === 'element' && elements[field.owner!]?.editor?.parameters.includes(field.key)) {
    return { kind: 'element', element: field.owner! };
  }
  if (field.scope === 'spread') {
    const found = Object.entries(elements).find(([, element]) => element.editor?.spread?.includes(field.key));
    return found && { kind: 'element', element: found[0] };
  }
}

// A photo's caption (ctx.Caption, UI-019) is typed with the same editor. It is no parameter: the frame reports it under
// `captionKey`, and it is typed as plain text that keeps its line breaks, as the Caption field does.
export const captionKey = 'caption';
export const captionParameter: Extract<Parameter, { type: 'string' }> = { type: 'string', label: 'Caption', default: '', multiline: true };

export function plainText(value: string, multiline: boolean) {
  const normalized = value.replace(/\r\n?|\u2029/g, '\n');
  return multiline ? normalized : normalized.replace(/\n/g, ' ');
}

/** Splits a string into paragraphs separated by one or more blank lines. */
export function splitParagraphs(value: string): string[] {
  const normalized = value.replace(/\r\n?|\u2029/g, '\n');
  if (!normalized) return [];
  return normalized.split(/\n(?:[ \t]*\n)+/).filter((paragraph) => paragraph.length > 0);
}

export function textProblem(param: Parameter, value: string) {
  if (param.type !== 'string') return 'This field is not a string parameter.';
  return isParameterValue(param, value) ? '' : 'Use at most ' + param.maxLength + ' characters. Your typing is kept.';
}

// Recheck identity, declaration and value when the shared save queue runs, not just when Apply was clicked.
// An unrelated change can coexist; a changed field or layout must never be overwritten by stale typing.
export function saveInlineText(project: Project, template: Parameters<typeof resolveEditPath>[0], spreadId: string,
  layout: string, field: EditTarget, before: string, value: string) {
  const spread = sheetIn(project, spreadId);
  const current = resolveEditPath(template, layout, field.path, field.page, spread && scopeSpread(spread, field.page));
  if (!spread || (field.page && !spread.split) || scopeSpread(spread, field.page)?.definition !== layout || !current || JSON.stringify(current) !== JSON.stringify(field) ||
      readEdit(project, spread, current) !== before || textProblem(current.param, value) || textEditorOwner(template, layout, field.path)) return false;
  writeEdit(project, spreadId, current, value);
  return true;
}
