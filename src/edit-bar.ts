import { z } from 'zod';
import { commandLabel } from './commands';
import { splitCompact } from './compact-controls';
import { fieldPath } from './inspector-model';
import type { FieldNode, FieldTarget, InspectorNode } from './inspector-model';
import { isParameterValue, parameterSchema } from './parameters';
import type { ParameterValue } from './parameters';
import { openInLabel } from './source-locations';

// The edit bar (ADR 0017): the toolbar shown while cropping a photo, typing text on the page, editing an element or
// editing a Markdown box's settings, described once as data. The Electron app draws it from React; a native shell draws
// the same description with its own controls. Everything here is plain JSON: no functions and no UI. A builder is a pure
// function of the state a bar is drawn from, one per bar, and each describes exactly the controls that bar shows today,
// in their order and groups, with the conditions under which each is enabled. A host sends back an `EditBarAction`, which
// names the bar's owner and revision, so that an action meant for a bar that has since changed or closed is rejected
// rather than applied to whatever is open now (`resolveEditBarAction`).

export const editBarOwnerKinds = ['crop', 'text', 'element', 'popover'] as const;
export type EditBarOwner = { kind: typeof editBarOwnerKinds[number]; id: string };

type Common = {
  // Unique within the bar. The accessible name is `label`; `hint` is the longer tooltip where it differs from it.
  id: string; label: string; enabled: boolean;
  // A named icon the host draws with its own symbol (`minus`, `plus`, `cog`, `more`, `document`, `bold`, `italic`, `strike`).
  icon?: string; hint?: string; shortcut?: string;
  // The bar's primary button (Done).
  primary?: boolean;
};
/** A choice of a menu. A menu's options may nest one level of options as a submenu. */
export type EditBarOption = { id: string; label: string; enabled: boolean; shortcut?: string; separatorBefore?: boolean; options?: EditBarOption[] };
export type EditBarLabel = Common & { kind: 'label'; tone?: 'title' | 'warning' | 'error' };
/** A parameter control. `field` is the inspector model's node unchanged: a host draws it with its existing parameter control and
 * sends the edit back as the field's own `set_parameter`. */
export type EditBarParameter = { kind: 'parameter'; id: string; enabled: boolean; field: FieldNode };
/**
 * A command. `button` presses; `toggle` is on or off (`active`); `slider` takes a number in `min`..`max`; `segmented` and
 * `menu` take the id of one of their `options` (a menu's may be nested; a submenu opens other options); `label` shows text
 * and takes no action. `flyout` is the control that holds the rest of a row (More settings): the parameter controls
 * that did not fit it, in full, under their own titles, drawn by the host in a panel opened from the control.
 */
export type EditBarCommand =
  | (Common & { kind: 'button' })
  | (Common & { kind: 'toggle'; active: boolean })
  | (Common & { kind: 'slider'; value: number; min: number; max: number; step: number })
  | (Common & { kind: 'segmented'; value: string; options: { id: string; label: string; enabled: boolean }[] })
  | (Common & { kind: 'menu'; options: EditBarOption[] })
  | EditBarLabel
  | (Common & { kind: 'flyout'; items: (EditBarParameter | EditBarLabel)[] });
export type EditBarItem = EditBarCommand | EditBarParameter;
export type EditBarGroup = { id: string; items: EditBarItem[] };
export type EditBar = { schema: 1; owner: EditBarOwner; revision: number; groups: EditBarGroup[] };

// ---- The schema, for a host that receives a bar or sends an action ----

const scalar = z.union([z.string(), z.number(), z.boolean()]);
const condition = z.record(z.string(), z.union([scalar, z.array(scalar)]));
const fieldTargetSchema = z.strictObject({
  scope: z.enum(['document', 'spread', 'cover', 'box', 'element']), spread: z.string().optional(), page: z.enum(['left', 'right']).optional(),
  cover: z.literal(true).optional(), owner: z.string().optional(), key: z.string(),
});
const fieldSchema = z.strictObject({
  kind: z.literal('field'), target: fieldTargetSchema, param: parameterSchema, label: z.string(), description: z.string().optional(),
  value: z.union([scalar, z.array(z.looseObject({ id: z.string() }))]), when: condition.optional(), compact: z.boolean(),
}) as unknown as z.ZodType<FieldNode>;
const common = { id: z.string().min(1), label: z.string(), enabled: z.boolean(), icon: z.string().optional(), hint: z.string().optional(),
  shortcut: z.string().optional(), primary: z.boolean().optional() };
const option: z.ZodType<EditBarOption> = z.lazy(() => z.strictObject({
  id: z.string().min(1), label: z.string(), enabled: z.boolean(), shortcut: z.string().optional(), separatorBefore: z.boolean().optional(),
  options: z.array(option).optional(),
}));
const parameterItem = z.strictObject({ kind: z.literal('parameter'), id: z.string().min(1), enabled: z.boolean(), field: fieldSchema });
const labelItem = z.strictObject({ ...common, kind: z.literal('label'), tone: z.enum(['title', 'warning', 'error']).optional() });
const finite = z.number().refine(Number.isFinite, 'Not a finite number.');
const item: z.ZodType<EditBarItem> = z.discriminatedUnion('kind', [
  parameterItem, labelItem,
  z.strictObject({ ...common, kind: z.literal('button') }),
  z.strictObject({ ...common, kind: z.literal('toggle'), active: z.boolean() }),
  z.strictObject({ ...common, kind: z.literal('slider'), value: finite, min: finite, max: finite, step: finite }),
  z.strictObject({ ...common, kind: z.literal('segmented'), value: z.string(),
    options: z.array(z.strictObject({ id: z.string().min(1), label: z.string(), enabled: z.boolean() })) }),
  z.strictObject({ ...common, kind: z.literal('menu'), options: z.array(option) }),
  z.strictObject({ ...common, kind: z.literal('flyout'), items: z.array(z.discriminatedUnion('kind', [parameterItem, labelItem])) }),
]) as unknown as z.ZodType<EditBarItem>;
const owner = z.strictObject({ kind: z.enum(editBarOwnerKinds), id: z.string() });
const revision = z.int().nonnegative();

/** Every id an item answers to: its own, and those of the items a flyout holds. Options are named by the action's `value`. */
const idsOf = (items: readonly EditBarItem[]): string[] => items.flatMap((entry) => entry.kind === 'flyout' ? [entry.id, ...idsOf(entry.items)] : [entry.id]);

export const editBarSchema: z.ZodType<EditBar> = z.strictObject({
  schema: z.literal(1), owner, revision,
  groups: z.array(z.strictObject({ id: z.string().min(1), items: z.array(item) })),
}).superRefine((bar, context) => {
  // Group ids and item ids are two sets of names: an action names an item, and a group is only where it sits.
  for (const names of [bar.groups.map((group) => group.id), bar.groups.flatMap((group) => idsOf(group.items))]) {
    const seen = new Set<string>();
    for (const id of names) {
      if (seen.has(id)) context.addIssue({ code: 'custom', message: 'The id ' + id + ' is used twice in the bar.' });
      seen.add(id);
    }
  }
});

/** What a host sends when the user uses a control. `value` is the new value; a button has none. */
export type EditBarAction = { owner: EditBarOwner; revision: number; itemId: string; value?: unknown };
export const editBarActionSchema: z.ZodType<EditBarAction> = z.strictObject({ owner, revision, itemId: z.string().min(1), value: z.unknown().optional() });

export type EditBarRejection = 'stale' | 'owner' | 'unknown-item' | 'disabled' | 'invalid-value';
export type EditBarResolution =
  // A parameter item: the address of the field, as `set_parameter` takes it, and the value to set.
  | { ok: true; item: EditBarParameter; target: FieldTarget; value: ParameterValue }
  // A command: the item (and, for a menu or segmented control, the option) and the value as the host sent it.
  | { ok: true; item: Exclude<EditBarItem, EditBarParameter>; itemId: string; value?: unknown }
  | { ok: false; reason: EditBarRejection };

const find = (bar: EditBar, id: string): EditBarItem | undefined => {
  const search = (items: readonly EditBarItem[]): EditBarItem | undefined => {
    for (const entry of items) {
      if (entry.id === id) return entry;
      const inner = entry.kind === 'flyout' ? search(entry.items) : undefined;
      if (inner) return inner;
    }
    return undefined;
  };
  for (const group of bar.groups) {
    const found = search(group.items);
    if (found) return found;
  }
  return undefined;
};
const findOption = (options: readonly EditBarOption[], id: string): EditBarOption | undefined => {
  for (const candidate of options) {
    if (candidate.id === id) return candidate;
    const inner = candidate.options && findOption(candidate.options, id);
    if (inner) return inner;
  }
  return undefined;
};

/**
 * Checks an action against the bar the host last drew. An action for another owner, or for an earlier revision of this one,
 * is rejected, so that a late click never reaches a bar that has since changed. A control that is disabled takes no action,
 * and a value must be one the control accepts (a parameter's own validation, a slider's range, one of a menu's options).
 */
export function resolveEditBarAction(bar: EditBar, action: EditBarAction): EditBarResolution {
  if (action.owner.kind !== bar.owner.kind || action.owner.id !== bar.owner.id) return { ok: false, reason: 'owner' };
  if (action.revision !== bar.revision) return { ok: false, reason: 'stale' };
  const target = find(bar, action.itemId);
  // A label and a flyout draw nothing the user can set: they have no action.
  if (!target || target.kind === 'label' || target.kind === 'flyout') return { ok: false, reason: 'unknown-item' };
  if (!target.enabled) return { ok: false, reason: 'disabled' };
  const value = action.value;
  switch (target.kind) {
    case 'parameter':
      return isParameterValue(target.field.param, value) ? { ok: true, item: target, target: target.field.target, value: value as ParameterValue } : { ok: false, reason: 'invalid-value' };
    case 'button':
      return value === undefined ? { ok: true, item: target, itemId: target.id } : { ok: false, reason: 'invalid-value' };
    case 'toggle':
      return value === undefined || typeof value === 'boolean' ? { ok: true, item: target, itemId: target.id, value: value ?? !target.active } : { ok: false, reason: 'invalid-value' };
    case 'slider':
      return typeof value === 'number' && Number.isFinite(value) && value >= target.min && value <= target.max
        ? { ok: true, item: target, itemId: target.id, value } : { ok: false, reason: 'invalid-value' };
    case 'segmented': {
      const chosen = target.options.find(({ id }) => id === value);
      return !chosen ? { ok: false, reason: 'invalid-value' } : !chosen.enabled ? { ok: false, reason: 'disabled' } : { ok: true, item: target, itemId: target.id, value };
    }
    case 'menu': {
      const chosen = typeof value === 'string' ? findOption(target.options, value) : undefined;
      // A submenu only opens other options.
      return !chosen || chosen.options ? { ok: false, reason: 'invalid-value' } : !chosen.enabled ? { ok: false, reason: 'disabled' } : { ok: true, item: target, itemId: target.id, value };
    }
  }
}

// ---- Builders ----

const parameter = (field: FieldNode, enabled: boolean): EditBarParameter => ({ kind: 'parameter', id: 'param:' + fieldPath(field.target), enabled, field });
const text = (id: string, label: string, tone?: EditBarLabel['tone'], hint?: string): EditBarLabel =>
  ({ kind: 'label', id, label, enabled: true, ...(tone ? { tone } : {}), ...(hint ? { hint } : {}) });
const button = (id: string, label: string, options: Partial<Common> = {}): EditBarCommand => ({ kind: 'button', id, label, enabled: true, ...options });
const done = (shortcut: '↩' | '⌘↩', enabled = true): EditBarCommand => button('done', 'Done', { shortcut, primary: true, hint: 'Done (' + shortcut + ')', enabled });

/** The fields of a run of nodes as parameter items, in order; a titled group is introduced by a title label and flattened. */
function parametersOf(nodes: readonly InspectorNode[], enabled: boolean, path = ''): (EditBarParameter | EditBarLabel)[] {
  return nodes.flatMap((node, index): (EditBarParameter | EditBarLabel)[] => node.kind === 'field' ? [parameter(node, enabled)]
    : [text('group:' + path + index + ':' + node.label, node.label, 'title'), ...parametersOf(node.children, enabled, path + index + '.')]);
}

/**
 * A bar's one row of settings (CompactRow): the first four top-level fields that fit a row (`field.compact`: a switch, a number,
 * a choice of up to four), each named by its tooltip, and every other node in full under More settings. `nodes` are the nodes to
 * show now, conditions already applied (`visibleControls`). `name` keeps the ids of two rows in one bar apart.
 */
export function settingsRow(name: string, nodes: readonly InspectorNode[], enabled = true): EditBarItem[] {
  const { inline, overflow } = splitCompact(nodes, (node) => node.kind === 'field' && node.compact);
  return [
    ...inline.flatMap((node) => node.kind === 'field' ? [parameter(node, enabled)] : []),
    ...(overflow.length ? [{ kind: 'flyout' as const, id: 'more-settings:' + name, label: 'More settings', icon: 'cog', enabled, items: parametersOf(overflow, enabled) }] : []),
  ];
}

/** A row of settings: the nodes to show now, drawn as one `settingsRow`. */
export type SettingsRow = { id: string; nodes: readonly InspectorNode[] };

const compose = (owner: EditBarOwner, revision: number, groups: (EditBarGroup | undefined)[]): EditBar =>
  ({ schema: 1, owner, revision, groups: groups.filter((group): group is EditBarGroup => !!group && group.items.length > 0) });
const group = (id: string, items: EditBarItem[]): EditBarGroup => ({ id, items });

// The crop bar (CropEditor)

export type CropBarInput = {
  // The box, and the bar's revision.
  box: string; revision: number;
  // The placement's zoom, and the largest zoom. The slider is logarithmic: its value, `min` and `max` are the logarithms.
  zoom: number; maxZoom: number;
  // The print resolution of the photo in its frame, with the quality the app rates it as ('' good) and the limits it is rated by.
  ppi?: { value: number; quality: '' | 'fair' | 'low'; resolution?: { min: number; target: number } };
  // The box has a photo (the photo's actions that need one), the crop can be shown as numbers, and the photo can be turned.
  assigned: boolean; cropValues: boolean; canTurn: boolean;
  // The box's settings rows and the attached ones, when the Inspector does not show them (no docked panel).
  settings?: readonly SettingsRow[];
  // The Caption… button is shown (the box prints captions).
  caption: boolean;
};
export function cropBar(input: CropBarInput): EditBar {
  const { zoom, maxZoom, ppi, assigned } = input;
  const options: EditBarOption[] = [
    { id: 'replace-photo', label: 'Replace Photo…', enabled: true },
    { id: 'remove-photo', label: commandLabel('box-remove-photo'), enabled: assigned, shortcut: 'Backspace' },
    ...(input.cropValues && assigned ? [{ id: 'crop-values', label: 'Crop Values…', enabled: true }] : []),
    ...(input.canTurn && assigned ? [
      { id: 'rotate-left', label: commandLabel('box-rotate-left'), enabled: true, shortcut: '[', separatorBefore: true },
      { id: 'rotate-right', label: commandLabel('box-rotate-right'), enabled: true, shortcut: ']' },
      { id: 'flip-horizontal', label: commandLabel('box-flip-horizontal'), enabled: true },
      { id: 'flip-vertical', label: commandLabel('box-flip-vertical'), enabled: true },
    ] : []),
  ];
  return compose({ kind: 'crop', id: input.box }, input.revision, [
    group('zoom', [
      button('zoom-out', 'Zoom out', { icon: 'minus', hint: 'Zoom Out (−)' }),
      { kind: 'slider', id: 'zoom', label: 'Zoom', enabled: true, value: Math.log(zoom), min: 0, max: Math.log(maxZoom), step: 0.01 },
      button('zoom-in', 'Zoom in', { icon: 'plus', hint: 'Zoom In (+)' }),
      text('zoom-value', zoom.toFixed(1) + '×'),
      ...(ppi ? [text('ppi', Math.round(ppi.value) + ' ppi', ppi.quality === 'low' ? 'error' : ppi.quality === 'fair' ? 'warning' : undefined,
        ppi.resolution ? 'Print resolution · minimum ' + ppi.resolution.min + ' ppi, target ' + ppi.resolution.target + ' ppi' : 'Print resolution')] : []),
    ]),
    group('crop', [button('reset-crop', 'Reset Crop', { hint: 'Fit the photo to its frame. Arrow keys move the photo, ⇧ with them in larger steps.' })]),
    group('photo', [{ kind: 'menu', id: 'photo-actions', label: 'More photo actions', icon: 'more', enabled: true, options }]),
    ...(input.settings ?? []).map((row) => group('settings:' + row.id, settingsRow(row.id, row.nodes))),
    group('caption', input.caption ? [button('caption', 'Caption…')] : []),
    group('done', [done('↩')]),
  ]);
}

// The text bar (InlineTextEditor)

export type TextBarInput = {
  // The field being typed in (its key), the parameter's label, and the bar's revision.
  field: string; label: string; revision: number;
  // The text takes inline Markdown marks, and which marks the selection has now. Bold, italic and strikethrough are the bar's marks.
  formatting: boolean; marks?: { bold?: boolean; italic?: boolean; strike?: boolean };
  // The editor frame has loaded and takes the marks.
  ready: boolean;
  // Editing is blocked (the book is busy, the field changed meanwhile) or the text is being saved.
  disabled: boolean; finishing: boolean; flushing: boolean;
  // The key that saves: Return, or ⌘Return where Return adds a line to multi-line text.
  saveKey: '↩' | '⌘↩';
  // Where else the caption of a photo is placed, as the bar words it.
  elsewhere?: string;
};
export function textBar(input: TextBarInput): EditBar {
  const marks = input.marks ?? {};
  const mark = (id: 'bold' | 'italic' | 'strike', label: string, hint: string, shortcut: string): EditBarCommand =>
    ({ kind: 'toggle', id, label, hint, shortcut, icon: id, enabled: !input.disabled && input.ready, active: !!marks[id] });
  return compose({ kind: 'text', id: input.field }, input.revision, [
    group('title', [text('title', input.label, 'title'), ...(input.elsewhere ? [text('elsewhere', input.elsewhere, undefined, 'The caption belongs to the photo, wherever it is placed.')] : [])]),
    group('format', input.formatting ? [
      mark('bold', 'Bold', 'Bold (⌘B)', '⌘B'), mark('italic', 'Italic', 'Italic (⌘I)', '⌘I'), mark('strike', 'Strikethrough', 'Strikethrough (⇧⌘X)', '⇧⌘X'),
    ] : []),
    group('actions', [
      button('discard', 'Discard', { enabled: !input.finishing }),
      done(input.saveKey, !input.finishing && !input.flushing),
    ]),
  ]);
}

// The element bar (ElementEditor, inline)

export type ElementBarInput = {
  // The element (or the document editor) being edited, its subject as the bar names it, and the bar's revision.
  element: string; subject: string; revision: number;
  // The generated controls for the parameters the editor does not own, conditions applied to the current values.
  nodes: readonly InspectorNode[];
  // The Inspector is docked: it shows the controls that are not lists, so the bar keeps only the lists.
  inspectorHosted: boolean;
  // Editing is stopped (the frame failed, the context is stale, the book is blocked, a save was rejected).
  disabled: boolean;
  // The editor is saving what is typed in it, so Done waits.
  flushing: boolean;
  // The one line shown above the bar: a problem, or a notice; `error` when it is one the user has to act on.
  status?: { message: string; error: boolean };
};
const holdsList = (node: InspectorNode): boolean => node.kind === 'field' ? node.param.type === 'list' : node.children.some(holdsList);
export function elementBar(input: ElementBarInput): EditBar {
  const shown = input.inspectorHosted ? input.nodes.filter(holdsList) : input.nodes;
  return compose({ kind: 'element', id: input.element }, input.revision, [
    group('status', input.status ? [text('status', input.status.message, input.status.error ? 'error' : undefined, input.status.message)] : []),
    group('title', [text('title', input.subject, 'title')]),
    // The row is not limited to four: whatever the element has to show shows, and a template group is a titled run of them.
    group('fields', parametersOf(shown, !input.disabled)),
    group('done', [done('⌘↩', !input.flushing)]),
  ]);
}

// The popover's compact row (EditPopover with `compact`)

export type PopoverBarInput = {
  // The node's first edit path, naming what is edited, and the bar's revision.
  id: string; revision: number;
  // The controls the node shows now: every block's nodes with conditions applied to its values and drafts.
  nodes: readonly InspectorNode[];
  // Editing is paused (the book is blocked): the controls are off, Done still asks.
  blocked: boolean;
  // The box's own part in front of its settings, such as the text source menu (`textSourceMenu`), and other actions after Done.
  content?: readonly EditBarCommand[]; actions?: readonly EditBarCommand[];
};
export function popoverBar(input: PopoverBarInput): EditBar {
  const off = (items: readonly EditBarCommand[]): EditBarCommand[] => items.map((entry) => input.blocked ? { ...entry, enabled: false } : entry);
  return compose({ kind: 'popover', id: input.id }, input.revision, [
    group('content', off(input.content ?? [])),
    group('settings', settingsRow('settings', input.nodes, !input.blocked)),
    group('done', [done('↩')]),
    // Actions are offered only while editing is possible.
    group('actions', input.blocked ? [] : [...(input.actions ?? [])]),
  ]);
}

// Parts of a bar that belong to the box and are described where the box's own control draws them.

/** The menu of the Markdown box's text source (TextContent, compact): Edit Text…, Replace Text and the file's own actions. */
export function textSourceMenu(input: {
  name: string; flow?: { part: number; parts: number };
  assigned: boolean; readable: boolean; present: boolean; linked: boolean; quickLook: boolean;
  // The book's other texts, and the app that opens a linked file (the Markdown file's `openIn`), if the book names one.
  others: readonly { id: string; title: string; file?: string }[]; openIn?: { label: string };
}): EditBarCommand {
  const options: EditBarOption[] = [
    ...(input.assigned ? [{ id: 'edit-text', label: 'Edit Text…', enabled: input.readable }] : []),
    { id: 'replace-text', label: input.assigned ? 'Replace Text' : 'Choose Text', enabled: true, options: [
      ...input.others.map(({ id, title }) => ({ id: 'assign-text:' + id, label: title, enabled: true })),
      { id: 'import-text', label: commandLabel('box-replace-text'), enabled: true, ...(input.others.length ? { separatorBefore: true } : {}) },
    ] },
    ...(input.linked ? [
      { id: 'quick-look', label: commandLabel('asset-preview'), enabled: input.readable && input.quickLook, separatorBefore: true },
      input.openIn ? { id: 'open-in-app', label: openInLabel(input.openIn), enabled: input.present } : { id: 'open-file', label: commandLabel('asset-open'), enabled: input.readable },
    ] : []),
    { id: 'reveal-file', label: commandLabel('asset-reveal'), enabled: input.present },
    { id: 'remove-text', label: commandLabel('box-remove-text'), enabled: input.assigned, separatorBefore: true },
  ];
  return { kind: 'menu', id: 'text-source', label: input.name + (input.flow && input.flow.parts > 1 ? ' ' + input.flow.part + '/' + input.flow.parts : ''), icon: 'document', hint: input.name, enabled: true, options };
}
