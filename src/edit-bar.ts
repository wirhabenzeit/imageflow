import { z } from 'zod';
import { commandLabel } from './commands';
import { compactSlots, splitCompact } from './compact-controls';
import { fieldPath, fieldsOf } from './inspector-model';
import type { FieldNode, FieldTarget, InspectorNode } from './inspector-model';
import { isParameterValue, parameterSchema } from './parameters';
import type { ParameterValue } from './parameters';
import { openInLabel } from './source-locations';

// The edit bar (ADR 0017): the toolbar shown while cropping a photo, typing text on the page, editing an element or
// editing a Markdown box's settings, described once as data. The Electron app draws it from React; a native shell draws
// the same description with its own controls. Everything here is plain JSON: no functions and no UI. A builder is a pure
// function of the state a bar is drawn from, one per bar, and describes that bar's controls in their order and groups,
// with the conditions under which each is enabled; ADR 0017 lists what a bar shows that is not described yet. A host
// sends back an `EditBarAction`, which names the bar's owner and revision, so that an action meant for a bar that has
// since changed or closed is rejected rather than applied to whatever is open now (`resolveEditBarAction`).

export const editBarOwnerKinds = ['crop', 'text', 'element', 'popover'] as const;
export type EditBarOwner = { kind: typeof editBarOwnerKinds[number]; id: string };

/** A key that does what a control does: `key` as `KeyboardEvent.key` names it. A host draws its own glyphs. */
export type EditBarShortcut = { key: string; modifiers?: ('meta' | 'shift' | 'alt' | 'ctrl')[] };

type Common = {
  // Unique within the bar. The accessible name is `label`; `hint` is the longer tooltip where it differs from it.
  id: string; label: string; enabled: boolean;
  // A named icon the host draws with its own symbol (`minus`, `plus`, `cog`, `more`, `document`, `bold`, `italic`, `strike`).
  icon?: string; hint?: string; shortcut?: EditBarShortcut;
  // The bar's primary button (Done).
  primary?: boolean;
};
/**
 * A choice of a menu's submenu. Ids are unique within the whole menu. `opens: 'panel'` marks a choice that opens a surface
 * the description does not hold (Replace Photo…), which the host draws itself (ADR 0017).
 */
export type EditBarChoice = { id: string; label: string; enabled: boolean; hint?: string; shortcut?: EditBarShortcut; separatorBefore?: boolean; opens?: 'panel' };
/** A choice of a menu. One with `options` opens them as a submenu and takes no action itself. */
export type EditBarOption = EditBarChoice & { options?: EditBarChoice[] };
export type EditBarLabel = Common & { kind: 'label'; tone?: 'title' | 'warning' | 'error' };
/**
 * A parameter control. `field` is the inspector model's node unchanged: a host draws it with its existing parameter control
 * and sends the edit back as the field's own `set_parameter`. `presentation` says how much of it is drawn: `inline` is the
 * small control of a bar's row, named only by its tooltip (`field.label`), and a list is never inline; `full` is the control
 * with `label` written above it. `label` is absent where nothing is written above: an inline control, a switch or a list
 * button, which name themselves, and a popover's only control. `field.description`, where the control has one, is under it in
 * either presentation. `oneLine` marks a full control in a one-line place (the element bar): that description is not shown
 * (the parameter's own stays a tooltip), and a list is a button, "Label (3)", that opens the list.
 */
export type EditBarParameter = {
  kind: 'parameter'; id: string; enabled: boolean; field: FieldNode; presentation: 'inline' | 'full'; label?: string; oneLine?: true;
};
/** A template's titled group of controls, drawn under its title (`label`) and description. It takes no action. */
export type EditBarFieldGroup = { kind: 'group'; id: string; label: string; description?: string; items: EditBarEntry[] };
/** What a flyout or a group holds: parameter controls, lines of text, and groups of the same. */
export type EditBarEntry = EditBarParameter | EditBarLabel | EditBarFieldGroup;
/**
 * A command. `button` presses; `toggle` is on or off (`active`), and with `opens: 'panel'` it is on while the host's own
 * panel is open; `slider` takes a number in `min`..`max`, as changes of a gesture that is then committed (`EditBarAction`);
 * `menu` takes the id of one of its `options` (or of one in a submenu), and `detail` is a short text drawn beside its
 * `label` (which part of a flowing text a box shows); `label` shows text and takes no action. `flyout` is the control that
 * holds the rest of a row (More settings): the parameter controls that did not fit it, in full, under their own titles,
 * drawn by the host in a panel opened from the control.
 */
export type EditBarCommand =
  | (Common & { kind: 'button' })
  | (Common & { kind: 'toggle'; active: boolean; opens?: 'panel' })
  | (Common & { kind: 'slider'; value: number; min: number; max: number; step: number })
  | (Common & { kind: 'menu'; detail?: string; options: EditBarOption[] })
  | EditBarLabel
  | (Common & { kind: 'flyout'; items: EditBarEntry[] });
export type EditBarItem = EditBarCommand | EditBarParameter | EditBarFieldGroup;
export type EditBarGroup = { id: string; items: EditBarItem[] };
/**
 * A bar. `label` is its name ("Edit Main photo") and `hint` a tooltip for the whole of it, such as why editing is paused.
 * `revision` changes only when the set of items (a menu's options included), their targets or their enabled state changes,
 * never when only values change (the zoom or ppi label, a field's value, a toggle's `active`), so that the next step of a
 * slider drag or the next keystroke is not rejected as stale.
 */
export type EditBar = { schema: 1; owner: EditBarOwner; revision: number; label: string; hint?: string; groups: EditBarGroup[] };

// ---- The schema, for a host that receives a bar or sends an action ----

const scalar = z.union([z.string(), z.number(), z.boolean()]);
const condition = z.record(z.string(), z.union([scalar, z.array(scalar)]));
const fieldTargetSchema = z.strictObject({
  scope: z.enum(['document', 'spread', 'cover', 'box', 'element']), spread: z.string().optional(), page: z.enum(['left', 'right']).optional(),
  cover: z.literal(true).optional(), owner: z.string().optional(), key: z.string(),
});
const fieldSchema = z.strictObject({
  kind: z.literal('field'), target: fieldTargetSchema, param: parameterSchema, label: z.string(), description: z.string().optional(),
  value: z.union([scalar, z.array(z.object({ id: z.string() }).catchall(scalar))]), when: condition.optional(), compact: z.boolean(),
  bar: z.union([z.int().nonnegative(), z.literal(false)]).optional(),
});
const shortcut = z.strictObject({ key: z.string().min(1), modifiers: z.array(z.enum(['meta', 'shift', 'alt', 'ctrl'])).optional() });
const common = { id: z.string().min(1), label: z.string(), enabled: z.boolean(), icon: z.string().optional(), hint: z.string().optional(),
  shortcut: shortcut.optional(), primary: z.boolean().optional() };
const choiceShape = { id: z.string().min(1), label: z.string(), enabled: z.boolean(), hint: z.string().optional(), shortcut: shortcut.optional(),
  separatorBefore: z.boolean().optional(), opens: z.literal('panel').optional() };
const option = z.strictObject({ ...choiceShape, options: z.array(z.strictObject(choiceShape)).optional() });
const parameterItem = z.strictObject({
  kind: z.literal('parameter'), id: z.string().min(1), enabled: z.boolean(), field: fieldSchema, presentation: z.enum(['inline', 'full']),
  label: z.string().optional(), oneLine: z.literal(true).optional(),
});
const labelItem = z.strictObject({ ...common, kind: z.literal('label'), tone: z.enum(['title', 'warning', 'error']).optional() });
const groupItem = z.strictObject({
  kind: z.literal('group'), id: z.string().min(1), label: z.string(), description: z.string().optional(),
  items: z.lazy((): z.ZodType<EditBarEntry[]> => z.array(entry)),
});
const entry: z.ZodType<EditBarEntry> = z.discriminatedUnion('kind', [parameterItem, labelItem, groupItem]);
const finite = z.number().refine(Number.isFinite, 'Not a finite number.');
/** Every id a list of choices holds, its submenus' included. */
const choiceIds = (options: readonly EditBarOption[]): string[] => options.flatMap((choice) => [choice.id, ...(choice.options ?? []).map(({ id }) => id)]);
const item = z.discriminatedUnion('kind', [
  parameterItem, labelItem, groupItem,
  z.strictObject({ ...common, kind: z.literal('button') }),
  z.strictObject({ ...common, kind: z.literal('toggle'), active: z.boolean(), opens: z.literal('panel').optional() }),
  z.strictObject({ ...common, kind: z.literal('slider'), value: finite, min: finite, max: finite, step: finite.positive() })
    .refine(({ min, max }) => min <= max, 'A slider\'s min cannot be more than its max.'),
  z.strictObject({ ...common, kind: z.literal('menu'), detail: z.string().optional(), options: z.array(option) })
    .refine(({ options }) => new Set(choiceIds(options)).size === choiceIds(options).length, 'An option id is used twice in the menu.'),
  z.strictObject({ ...common, kind: z.literal('flyout'), items: z.array(entry) }),
]);
const owner = z.strictObject({ kind: z.enum(editBarOwnerKinds), id: z.string() });
const revision = z.int().nonnegative();

/** Every id an item answers to: its own, and those of the items a flyout or group holds. Options are named by the action's `value`. */
export const idsOf = (items: readonly EditBarItem[]): string[] => items.flatMap((held) => held.kind === 'flyout' || held.kind === 'group' ? [held.id, ...idsOf(held.items)] : [held.id]);

const barShape = z.strictObject({
  schema: z.literal(1), owner, revision, label: z.string(), hint: z.string().optional(),
  groups: z.array(z.strictObject({ id: z.string().min(1), items: z.array(item) })),
});
export const editBarSchema: z.ZodType<EditBar> = barShape.superRefine((bar, context) => {
  // Group ids and item ids are two sets of names: an action names an item, and a group is only where it sits.
  for (const names of [bar.groups.map((group) => group.id), bar.groups.flatMap((group) => idsOf(group.items))]) {
    const seen = new Set<string>();
    for (const id of names) {
      if (seen.has(id)) context.addIssue({ code: 'custom', message: 'The id ' + id + ' is used twice in the bar.' });
      seen.add(id);
    }
  }
});

/**
 * What a host sends when the user uses a control. `value` is the new value; a button has none. A slider sends `phase`:
 * each `change` of a gesture (a drag, a run of arrow keys) carries the value, which shows at once, and the `commit` that
 * ends it carries none and saves what shows, as one Undo step. A host that sets a value in one go sends both.
 */
export type EditBarAction = { owner: EditBarOwner; revision: number; itemId: string; value?: unknown; phase?: 'change' | 'commit' };
const action = z.strictObject({ owner, revision, itemId: z.string().min(1), value: z.unknown().optional(), phase: z.enum(['change', 'commit']).optional() });
export const editBarActionSchema: z.ZodType<EditBarAction> = action;

// The schemas and the types above are the same shapes: a property added to one and not the other does not compile.
type Flat<T> = T extends object ? { [K in keyof T]: Flat<T[K]> } : T;
type Equal<A, B> = (<G>() => G extends Flat<A> ? 1 : 2) extends (<G>() => G extends Flat<B> ? 1 : 2) ? true : false;
type Expect<T extends true> = T;
export type SchemasMatchTypes = [
  Expect<Equal<z.infer<typeof fieldSchema>, FieldNode>>,
  Expect<Equal<z.infer<typeof option>, EditBarOption>>,
  Expect<Equal<z.infer<typeof parameterItem> | z.infer<typeof labelItem> | z.infer<typeof groupItem>, EditBarEntry>>,
  Expect<Equal<z.infer<typeof item>, EditBarItem>>,
  Expect<Equal<z.infer<typeof barShape>, EditBar>>,
  Expect<Equal<z.infer<typeof action>, EditBarAction>>,
];

export type EditBarRejection = 'stale' | 'owner' | 'unknown-item' | 'disabled' | 'invalid-value';
export type EditBarResolution =
  // A parameter item: the address of the field, as `set_parameter` takes it, and the value to set.
  | { ok: true; item: EditBarParameter; target: FieldTarget; value: ParameterValue }
  // A command: the item (and, for a menu, the option) and the value as the host sent it; a slider's phase.
  | { ok: true; item: Exclude<EditBarItem, EditBarParameter | EditBarFieldGroup>; itemId: string; value?: unknown; phase?: 'change' | 'commit' }
  | { ok: false; reason: EditBarRejection };

const find = (bar: EditBar, id: string): EditBarItem | undefined => {
  const search = (items: readonly EditBarItem[]): EditBarItem | undefined => {
    for (const held of items) {
      if (held.id === id) return held;
      const inner = held.kind === 'flyout' || held.kind === 'group' ? search(held.items) : undefined;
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
// The choice a menu's action names, and whether it can be taken: one in a submenu that is off is off too.
const findOption = (options: readonly EditBarOption[], id: string): { choice: EditBarOption; enabled: boolean } | undefined => {
  for (const candidate of options) {
    if (candidate.id === id) return { choice: candidate, enabled: candidate.enabled };
    const inner = candidate.options?.find((choice) => choice.id === id);
    if (inner) return { choice: inner, enabled: candidate.enabled && inner.enabled };
  }
  return undefined;
};

/**
 * Checks an action against the bar the host last drew. An action for another owner, or for an earlier revision of this one,
 * is rejected, so that a late click never reaches a bar that has since changed. A control that is disabled takes no action,
 * and a value must be one the control accepts (a parameter's own validation, a slider's range, one of a menu's options).
 * Only a slider has a `phase`, and needs one.
 */
export function resolveEditBarAction(bar: EditBar, action: EditBarAction): EditBarResolution {
  if (action.owner.kind !== bar.owner.kind || action.owner.id !== bar.owner.id) return { ok: false, reason: 'owner' };
  if (action.revision !== bar.revision) return { ok: false, reason: 'stale' };
  const target = find(bar, action.itemId);
  // A label, a group and a flyout draw nothing the user can set: they have no action.
  if (!target || target.kind === 'label' || target.kind === 'group' || target.kind === 'flyout') return { ok: false, reason: 'unknown-item' };
  if (!target.enabled) return { ok: false, reason: 'disabled' };
  const value = action.value;
  if ((target.kind === 'slider') !== (action.phase !== undefined)) return { ok: false, reason: 'invalid-value' };
  switch (target.kind) {
    case 'parameter':
      return isParameterValue(target.field.param, value) ? { ok: true, item: target, target: target.field.target, value: value as ParameterValue } : { ok: false, reason: 'invalid-value' };
    case 'button':
      return value === undefined ? { ok: true, item: target, itemId: target.id } : { ok: false, reason: 'invalid-value' };
    case 'toggle':
      return value === undefined || typeof value === 'boolean' ? { ok: true, item: target, itemId: target.id, value: value ?? !target.active } : { ok: false, reason: 'invalid-value' };
    case 'slider':
      if (action.phase === 'commit') return value === undefined ? { ok: true, item: target, itemId: target.id, phase: 'commit' } : { ok: false, reason: 'invalid-value' };
      return typeof value === 'number' && Number.isFinite(value) && value >= target.min && value <= target.max
        ? { ok: true, item: target, itemId: target.id, value, phase: 'change' } : { ok: false, reason: 'invalid-value' };
    case 'menu': {
      const found = typeof value === 'string' ? findOption(target.options, value) : undefined;
      // A submenu only opens other options.
      return !found || found.choice.options ? { ok: false, reason: 'invalid-value' } : !found.enabled ? { ok: false, reason: 'disabled' } : { ok: true, item: target, itemId: target.id, value };
    }
  }
}

/**
 * What a bar's revision follows: its items, their targets, the menu options and what is enabled, and never a value. Whoever
 * builds a bar gives it a new revision when this changes.
 */
export function editBarSignature(bar: EditBar): string {
  const item = (held: EditBarItem): unknown => [held.kind, held.id, held.kind === 'group' ? true : held.enabled,
    held.kind === 'parameter' ? held.field.target : undefined,
    held.kind === 'menu' ? held.options.map((choice) => [choice.id, choice.enabled, (choice.options ?? []).map(({ id, enabled }) => [id, enabled])]) : undefined,
    held.kind === 'flyout' || held.kind === 'group' ? held.items.map(item) : undefined];
  return JSON.stringify([bar.owner, bar.groups.map(({ id, items }) => [id, items.map(item)])]);
}

// ---- Builders ----

const parameter = (field: FieldNode, enabled: boolean, presentation: EditBarParameter['presentation'], label?: string): EditBarParameter =>
  ({ kind: 'parameter', id: 'param:' + fieldPath(field.target), enabled, field, presentation, ...(label ? { label } : {}) });
const text = (id: string, label: string, tone?: EditBarLabel['tone'], hint?: string): EditBarLabel =>
  ({ kind: 'label', id, label, enabled: true, ...(tone ? { tone } : {}), ...(hint ? { hint } : {}) });
const button = (id: string, label: string, options: Partial<Common> = {}): EditBarCommand => ({ kind: 'button', id, label, enabled: true, ...options });
const done = (key: '↩' | '⌘↩', enabled = true): EditBarCommand => button('done', 'Done',
  { shortcut: { key: 'Enter', ...(key === '⌘↩' ? { modifiers: ['meta' as const] } : {}) }, primary: true, hint: 'Done (' + key + ')', enabled });

// What is written above a full control: its name, unless the control names itself (a switch).
const labelled = (field: FieldNode) => field.param.type === 'boolean' ? undefined : field.label;

// A run of nodes as the entries of a flyout or group, in order: `draw` draws a field, and a titled group stays a group.
function entriesOf(nodes: readonly InspectorNode[], draw: (field: FieldNode) => EditBarEntry[], path = ''): EditBarEntry[] {
  return nodes.flatMap((node, index): EditBarEntry[] => node.kind === 'field' ? draw(node) : [{
    kind: 'group', id: 'group:' + path + index + ':' + node.label, label: node.label, ...(node.description ? { description: node.description } : {}),
    items: entriesOf(node.children, draw, path + index + '.'),
  }]);
}

// Ids made from what an item shows (a parameter's path, a group's title) repeat where a bar shows the same thing twice, such
// as a parameter of the box that a node on the page marks too. The later ones are numbered. `seen` runs over the whole bar.
const generated = /^(param|group|note|more-settings):/;
function unique<T extends EditBarItem>(items: readonly T[], seen = new Set<string>()): T[] {
  return items.map((held): T => {
    let id = held.id;
    for (let n = 2; generated.test(id) && seen.has(id); n++) id = held.id + '#' + n;
    seen.add(id);
    return { ...held, id, ...(held.kind === 'flyout' || held.kind === 'group' ? { items: unique(held.items, seen) } : {}) };
  });
}

// The fields that a declaration's `bar` names (`field.bar`), in its order; where a row holds two such owners, the first
// one's come first.
function namedFields(nodes: readonly InspectorNode[]): FieldNode[] {
  const fields = fieldsOf([...nodes]);
  const owners = [...new Set(fields.map(({ target }) => target.scope + ':' + target.owner))];
  const owner = ({ target }: FieldNode) => owners.indexOf(target.scope + ':' + target.owner);
  return fields.filter(({ bar }) => typeof bar === 'number').sort((a, b) => owner(a) - owner(b) || (a.bar as number) - (b.bar as number));
}

// The nodes without the fields a row already draws; a group left empty goes with them.
const without = (nodes: readonly InspectorNode[], drawn: ReadonlySet<InspectorNode>): InspectorNode[] => nodes.flatMap((node): InspectorNode[] => {
  if (drawn.has(node)) return [];
  if (node.kind === 'field') return [node];
  const children = without(node.children, drawn);
  return children.length ? [{ ...node, children }] : [];
});

// What a row draws inline and what it leaves to More settings. The fields a `bar` names come first, wherever their
// `controls` group puts them, and those it leaves out are never inline; fields no `bar` speaks about then fill what is
// left, by the rule of `splitCompact`. A row holds `compactSlots` controls.
function splitRow(nodes: readonly InspectorNode[]) {
  const fits = (node: InspectorNode) => node.kind === 'field' && node.compact;
  const inline: InspectorNode[] = [...namedFields(nodes).filter(fits), ...splitCompact(nodes, (node) => fits(node) && (node as FieldNode).bar === undefined).inline]
    .slice(0, compactSlots);
  return { inline, overflow: without(nodes, new Set(inline)) };
}

// How a row words its controls: what is written above a full one, and a line of text after one.
type RowWording = { label: (field: FieldNode) => string | undefined; note?: (field: FieldNode) => EditBarLabel | undefined };

function row(name: string, nodes: readonly InspectorNode[], enabled: boolean, wording: RowWording = { label: labelled }): EditBarItem[] {
  const { inline, overflow } = splitRow(nodes);
  const draw = (presentation: EditBarParameter['presentation']) => (field: FieldNode): (EditBarParameter | EditBarLabel)[] => {
    const note = wording.note?.(field);
    return [parameter(field, enabled, presentation, presentation === 'full' ? wording.label(field) : undefined), ...(note ? [note] : [])];
  };
  return [
    ...inline.flatMap((node) => node.kind === 'field' ? draw('inline')(node) : []),
    ...(overflow.length ? [{ kind: 'flyout' as const, id: 'more-settings:' + name, label: 'More settings', icon: 'cog', enabled, items: entriesOf(overflow, draw('full')) }] : []),
  ];
}

/**
 * A bar's one row of settings: the first four top-level fields that fit a row (`field.compact`: a switch, a number,
 * a choice of up to four), each inline, and every other node in full under More settings. A declaration's `bar`
 * (`field.bar`) chooses and orders the inline ones instead (`splitRow`). `nodes` are the nodes to show now,
 * conditions already applied (`visibleControls`). `name` keeps the ids of two rows in one bar apart.
 */
export const settingsRow = (name: string, nodes: readonly InspectorNode[], enabled = true): EditBarItem[] => unique(row(name, nodes, enabled));

/** A row of settings: the nodes to show now, drawn as one `settingsRow`. */
export type SettingsRow = { id: string; nodes: readonly InspectorNode[] };

// A group with nothing in it is left out, except a settings row: the row is there, with nothing showing in it.
const compose = (owner: EditBarOwner, revision: number, label: string, groups: EditBarGroup[], hint?: string): EditBar => {
  const seen = new Set<string>();
  return { schema: 1, owner, revision, label, ...(hint ? { hint } : {}),
    groups: groups.filter(({ id, items }) => items.length > 0 || id.startsWith('settings:')).map(({ id, items }) => ({ id, items: unique(items, seen) })) };
};
const group = (id: string, items: EditBarItem[]): EditBarGroup => ({ id, items });

// The crop bar (CropEditor)

export type CropBarInput = {
  // The box, its label (the bar is "Edit <label>"), and the bar's revision.
  box: string; label: string; revision: number;
  // The placement's zoom, and the largest zoom. The slider is logarithmic: its value, `min` and `max` are the logarithms.
  zoom: number; maxZoom: number;
  // The print resolution of the photo in its frame, with the quality the app rates it as ('' good) and the limits it is rated by.
  ppi?: { value: number; quality: '' | 'fair' | 'low'; resolution?: { min: number; target: number } };
  // The box has saved state, without which the bar has no photo actions menu.
  photoActions: boolean;
  // The box has a photo (the photo's actions that need one), the crop can be shown as numbers, and the photo can be turned.
  assigned: boolean; cropValues: boolean; canTurn: boolean;
  // The box's settings rows and the attached ones, when the Inspector does not show them (no docked panel). A row keeps
  // its group even while none of its controls shows.
  settings?: readonly SettingsRow[];
  // The Caption… button, when the box prints captions, and whether its panel is open. A box that prints none has no
  // button, though its panel can still be open (Edit Caption… in the context menu).
  caption?: { open: boolean };
};
export function cropBar(input: CropBarInput): EditBar {
  const { zoom, maxZoom, ppi, assigned } = input;
  const options: EditBarOption[] = [
    { id: 'replace-photo', label: 'Replace Photo…', enabled: true, opens: 'panel' },
    { id: 'remove-photo', label: commandLabel('box-remove-photo'), enabled: assigned, shortcut: { key: 'Backspace' } },
    ...(input.cropValues && assigned ? [{ id: 'crop-values', label: 'Crop Values…', enabled: true, opens: 'panel' as const }] : []),
    ...(input.canTurn && assigned ? [
      { id: 'rotate-left', label: commandLabel('box-rotate-left'), enabled: true, shortcut: { key: '[' }, separatorBefore: true },
      { id: 'rotate-right', label: commandLabel('box-rotate-right'), enabled: true, shortcut: { key: ']' } },
      { id: 'flip-horizontal', label: commandLabel('box-flip-horizontal'), enabled: true },
      { id: 'flip-vertical', label: commandLabel('box-flip-vertical'), enabled: true },
    ] : []),
  ];
  return compose({ kind: 'crop', id: input.box }, input.revision, 'Edit ' + input.label, [
    group('zoom', [
      button('zoom-out', 'Zoom out', { icon: 'minus', hint: 'Zoom Out (−)' }),
      { kind: 'slider', id: 'zoom', label: 'Zoom', enabled: true, value: Math.log(zoom), min: 0, max: Math.log(maxZoom), step: 0.01 },
      button('zoom-in', 'Zoom in', { icon: 'plus', hint: 'Zoom In (+)' }),
      text('zoom-value', zoom.toFixed(1) + '×'),
      ...(ppi ? [text('ppi', Math.round(ppi.value) + ' ppi', ppi.quality === 'low' ? 'error' : ppi.quality === 'fair' ? 'warning' : undefined,
        ppi.resolution ? 'Print resolution · minimum ' + ppi.resolution.min + ' ppi, target ' + ppi.resolution.target + ' ppi' : 'Print resolution')] : []),
    ]),
    group('crop', [button('reset-crop', 'Reset Crop', { hint: 'Fit the photo to its frame. Arrow keys move the photo, ⇧ with them in larger steps.' })]),
    group('photo', input.photoActions ? [{ kind: 'menu', id: 'photo-actions', label: 'More photo actions', icon: 'more', enabled: true, options }] : []),
    ...(input.settings ?? []).map((settings) => group('settings:' + settings.id, row(settings.id, settings.nodes, true))),
    group('caption', input.caption ? [{ kind: 'toggle', id: 'caption', label: 'Caption…', enabled: true, active: input.caption.open, opens: 'panel' }] : []),
    group('done', [done('↩')]),
  ]);
}

// The text bar (InlineTextEditor)

export type TextBarInput = {
  // The field being typed in (its key), the parameter's label, and the bar's revision.
  field: string; label: string; revision: number;
  // The text takes inline Markdown marks. Bold, italic and strikethrough are the bar's buttons; each marks the selection.
  formatting: boolean;
  // The editor frame has loaded and takes the marks.
  ready: boolean;
  // Editing is paused (the book is blocked), the field changed while it was typed in, the text is being saved, and the
  // editor frame is still finishing what is typed.
  blocked: boolean; stale: boolean; finishing: boolean; flushing: boolean;
  // The key that saves: Return, or ⌘Return where Return adds a line to multi-line text.
  saveKey: '↩' | '⌘↩';
  // Where else the caption of a photo is placed, as the bar words it.
  elsewhere?: string;
};
export function textBar(input: TextBarInput): EditBar {
  const marking = input.ready && !input.blocked && !input.stale && !input.finishing;
  const mark = (id: 'bold' | 'italic' | 'strike', label: string, hint: string, shortcut: EditBarShortcut): EditBarCommand =>
    button(id, label, { hint, shortcut, icon: id, enabled: marking });
  return compose({ kind: 'text', id: input.field }, input.revision, 'Edit ' + input.label, [
    group('title', [text('title', input.label, 'title'), ...(input.elsewhere ? [text('elsewhere', input.elsewhere, undefined, 'The caption belongs to the photo, wherever it is placed.')] : [])]),
    group('format', input.formatting ? [
      mark('bold', 'Bold', 'Bold (⌘B)', { key: 'b', modifiers: ['meta'] }), mark('italic', 'Italic', 'Italic (⌘I)', { key: 'i', modifiers: ['meta'] }),
      mark('strike', 'Strikethrough', 'Strikethrough (⇧⌘X)', { key: 'x', modifiers: ['shift', 'meta'] }),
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
  // The editor's own title, which names the bar; without one it is "Edit <subject>".
  title?: string;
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
  // Every control is a full one in a one-line place; a list is a button there, which names it.
  const draw = (field: FieldNode): EditBarEntry[] => [{ ...parameter(field, !input.disabled, 'full', field.param.type === 'list' ? undefined : labelled(field)), oneLine: true }];
  // With a `bar` on the element, the row holds the fields it names, of any kind and number, and More settings the rest.
  const named = fieldsOf([...shown]).some(({ bar }) => bar !== undefined) ? namedFields(shown) : undefined;
  const rest = named ? without(shown, new Set(named)) : [];
  const more: EditBarItem[] = rest.length ? [{ kind: 'flyout', id: 'more-settings:fields', label: 'More settings', icon: 'cog', enabled: !input.disabled,
    items: entriesOf(rest, (field) => [parameter(field, !input.disabled, 'full', labelled(field))]) }] : [];
  return compose({ kind: 'element', id: input.element }, input.revision, input.title ?? 'Edit ' + input.subject, [
    group('status', input.status ? [text('status', input.status.message, input.status.error ? 'error' : undefined, input.status.message)] : []),
    group('title', [text('title', input.subject, 'title')]),
    // The row is not limited to four: without a `bar`, whatever the element has to show shows, and a template group stays a group.
    group('fields', entriesOf(named ?? shown, draw)),
    group('more', more),
    group('done', [done('⌘↩', !input.flushing)]),
  ]);
}

// The popover's compact row (EditPopover with `compact`)

export type PopoverBarInput = {
  // The node's first edit path, naming what is edited, and the bar's revision.
  id: string; revision: number;
  // The box's title, which names the bar; without one it is named by the controls it shows.
  title?: string;
  // The controls the node shows now: every block's nodes with conditions applied to its values and drafts.
  nodes: readonly InspectorNode[];
  // Why editing is paused (the book is blocked): the controls are off, Done still asks.
  blocked?: string;
  // The text the box shows while one of its parameters (by its edit path) is left empty, and where it comes from.
  textFallback?: { parameter: string; text: string; label: string };
  // The box's own part in front of its settings, such as the text source menu (`textSourceMenu`), and other actions after Done.
  content?: readonly EditBarCommand[]; actions?: readonly EditBarCommand[];
};
export function popoverBar(input: PopoverBarInput): EditBar {
  const { blocked, textFallback } = input;
  const off = (items: readonly EditBarCommand[]): EditBarCommand[] => items.map((held) => blocked ? { ...held, enabled: false } : held);
  const fields = fieldsOf([...input.nodes]);
  const wording: RowWording = {
    // A lone control needs no name above it; a parameter of the whole book says so.
    label: (field) => {
      const name = fields.length > 1 ? labelled(field) : undefined;
      return name && name + (field.target.scope === 'document' ? ' · Book' : '');
    },
    note: (field) => {
      const path = fieldPath(field.target);
      return textFallback?.parameter !== path ? undefined : text('note:' + path,
        (String(field.value).trim() ? 'Leave empty to use ' : 'Using ') + textFallback.label + ': ' + textFallback.text);
    },
  };
  return compose({ kind: 'popover', id: input.id }, input.revision, 'Edit ' + (input.title ?? fields.map(({ label }) => label).join(', ')), [
    group('content', off(input.content ?? [])),
    group('settings', row('settings', input.nodes, !blocked, wording)),
    group('done', [done('↩')]),
    // Actions are offered only while editing is possible.
    group('actions', blocked ? [] : [...(input.actions ?? [])]),
  ], blocked);
}

// Parts of a bar that belong to the box and are described where the box's own control draws them.

/** The menu of the Markdown box's text source (`textSource`): Edit Text…, Replace Text and the file's own actions. */
export function textSourceMenu(input: {
  name: string; flow?: { part: number; parts: number };
  assigned: boolean; readable: boolean; present: boolean; linked: boolean; quickLook: boolean;
  // The book's other texts, and the app that opens a linked file (the Markdown file's `openIn`), if the book names one.
  others: readonly { id: string; title: string; file?: string }[]; openIn?: { label: string };
}): EditBarCommand {
  const options: EditBarOption[] = [
    ...(input.assigned ? [{ id: 'edit-text', label: 'Edit Text…', enabled: input.readable }] : []),
    { id: 'replace-text', label: input.assigned ? 'Replace Text' : 'Choose Text', enabled: true, options: [
      ...input.others.map(({ id, title, file }) => ({ id: 'assign-text:' + id, label: title, enabled: true, ...(file ? { hint: file } : {}) })),
      { id: 'import-text', label: commandLabel('box-replace-text'), enabled: true, ...(input.others.length ? { separatorBefore: true } : {}) },
    ] },
    ...(input.linked ? [
      { id: 'quick-look', label: commandLabel('asset-preview'), enabled: input.readable && input.quickLook, separatorBefore: true },
      input.openIn ? { id: 'open-in-app', label: openInLabel(input.openIn), enabled: input.present } : { id: 'open-file', label: commandLabel('asset-open'), enabled: input.readable },
    ] : []),
    { id: 'reveal-file', label: commandLabel('asset-reveal'), enabled: input.present },
    { id: 'remove-text', label: commandLabel('box-remove-text'), enabled: input.assigned, separatorBefore: true },
  ];
  const detail = input.flow && input.flow.parts > 1 ? input.flow.part + '/' + input.flow.parts : undefined;
  return { kind: 'menu', id: 'text-source', label: input.name, ...(detail ? { detail } : {}), icon: 'document', hint: input.name, enabled: true, options };
}
