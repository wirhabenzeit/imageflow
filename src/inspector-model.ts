import { compactParameter } from './compact-controls';
import { controlTree, visibleControls } from './controls';
import type { Condition, ControlTree } from './controls';
import { sheetTemplate } from './cover-sheet';
import { withDefaultCover } from './default-cover';
import type { SpreadDefinition, TemplateInfo } from './desktop';
import { readEdit, resolveEditPath } from './editing';
import type { EditTarget } from './editing';
import { editorOwnedDocument } from './editor-session';
import type { InspectorTarget } from './inspector-targets';
import { axisOptions, pickerAxes, pickerFamily } from './layouts';
import { resolveParams } from './parameters';
import type { Parameter, ParameterValue } from './parameters';
import { boxDeclaration } from './photo-sets';
import { coverInstance, scopeSpread, scopeState, sheetIn } from './project';
import type { PageSide, Project, SpreadState, Values } from './project';

// What the editor's panel shows for a selection, as plain data. Electron draws its Inspector from this; a host that
// cannot run the editor's React (a native shell) draws the same sections, fields and family choices, and sends each edit as
// one `set_parameter` command (ADR 0016). There is no function, class, Map or Set in the result: it is JSON as it
// stands, and survives a round trip through JSON unchanged.
//
// What is decided here, and so the same in every host:
//  - which scopes have sections: the book's settings, the selected sheet's layout (or the cover's), the selected box's or
//    element's own parameters, and the parameters a node on the page marks;
//  - the order, groups, labels and descriptions `controls` give them, and which parameters have no generated control
//    because a custom editor owns them or the page edits them itself;
//  - the address of every field, which is exactly what `set_parameter` takes.
// What is not: how a field is drawn, whether a text field applies on Return, a drag, a draft or a flyout. A host may draw
// a field however fits it, but not change which fields there are.
//
// Conditions. A section holds its FULL tree: a node whose `when` fails for the saved values is still in it, with its
// condition kept as data, together with the section's resolved `values`. `visibleControls(section.nodes, values)` is the
// tree to show now, which is what the Electron Inspector (`ModelFields`: saved values) shows; the edit popover evaluates
// the same tree against values with its unsaved drafts laid over them (`editBlocks`, `withDrafts`). A host that
// re-evaluates as the user edits never has to ask for a new model to reveal a control.
//
// Custom editors. The parameters an editor owns are left out of the normal sections, as the editor itself shows them, and
// returned again as `editor-fallback` sections of generated controls. Whether a host draws them is its decision, from its
// capabilities (`panel-editors`): a host with the editor shows its component, one without shows the fallback, and Electron
// shows it when an editor frame fails. The model does not look at capabilities, so the same model serves both.

/**
 * The address of a parameter, exactly as `set_parameter` takes it (src/project-operations.ts): `{ op: 'set_parameter',
 * ...target, value }` is a valid command for it on the project the model was built from. `document` and `cover` need
 * no sheet; a layout's `spread` setting names its spread and, on a sheet shown as pages, its page; a box or element
 * names its owner and its sheet, the cover as `cover: true`.
 */
export type FieldTarget = { scope: 'document' | 'spread' | 'cover' | 'box' | 'element'; spread?: string; page?: PageSide; cover?: true; owner?: string; key: string };

/** One control. `param` is the whole declaration (type and every option, unchanged), so a host needs nothing else to draw it. */
export type FieldNode = {
  kind: 'field'; target: FieldTarget; param: Parameter;
  // The `controls` label, else the parameter's. The description is the control's own, shown under it; the parameter's
  // own `description` stays in `param` (help text, a tooltip).
  label: string; description?: string;
  // The saved value, or the default where none is saved or it is not allowed (`resolveValue`).
  value: ParameterValue;
  // Shown only while the section's values satisfy it. Absent: always.
  when?: Condition;
  // Whether it fits one row of a bar (`compactParameter`).
  compact: boolean;
  // Only where the box or element it belongs to declares `bar`: its place in that list, or false when the list leaves it
  // out. The edit bar's builders read it (ADR 0017); a panel does not.
  bar?: number | false;
};
export type GroupNode = { kind: 'group'; label: string; description?: string; when?: Condition; children: InspectorNode[] };
export type InspectorNode = FieldNode | GroupNode;

export type SectionKind = 'document' | 'layout' | 'cover' | 'box' | 'element' | 'marked' | 'editor-fallback';
export type Section = {
  // Stable within a model: `document`, `layout`, `box:<id>`, `element:<id>`, `marked`, `document-editor:<id>`, `element-editor:<id>`.
  id: string;
  // `layout` is a spread's or a page's settings; `cover` the cover layout's. `box` and `element` are the selected one's
  // parameters. `marked` are parameters a node on the page marks (`ctx.edit`, `ctx.Text`) beside or instead of an owner's.
  kind: SectionKind;
  title: string;
  nodes: InspectorNode[];
  // The scope's resolved values, which the nodes' `when` read. Empty for `marked`, whose fields have no conditions.
  values: Values;
  // `editor-fallback` only: whose parameters these are. A document editor owns document parameters; an element editor an
  // element's, and the layout settings it lists in `spread`.
  editor?: { kind: 'document' | 'element'; id: string };
};

/** One control of a family picker: choosing `value` of `tag` switches the sheet to layout `definition` (`resolveVariant`). */
export type FamilyAxis = {
  family: string; label: string; tag: string;
  // The tag value the sheet's layout has; absent while the control shows nothing (the sheet is outside the family).
  current?: string;
  options: { value: string; label: string; definition: string }[];
};

export type InspectorModel = {
  // The sheet the model is for. `layout` is its layout's ID. `problem` says why it has no layout section: the sheet is
  // not in the book (`missing-sheet`), or is shown as pages and the selection names no page (`page-required`) or one it
  // does not have (`no-such-page`), or it has no layout yet (`no-layout`: a blank page, a cover not chosen), or the
  // template no longer has its layout (`unknown-layout`). The book's settings are there all the same.
  sheet: { id: string; page?: PageSide; cover: boolean; split: boolean; layout?: string;
    problem?: 'missing-sheet' | 'page-required' | 'no-such-page' | 'no-layout' | 'unknown-layout' };
  // Whether the book can be changed; echoed from `options.readOnly`. The model has the same content either way: a read-only
  // book shows its fields, and the host does not let them be edited.
  readOnly: boolean;
  // The layout family the sheet's layout belongs to, when it has a picker: its axes (the app draws these), and whether the
  // template also has a component for it (the desktop app draws that instead of the axes; `axes` is then its fallback).
  family?: { id: string; label: string; component: boolean; axes: FamilyAxis[] };
  // In order: layout (or cover), the selected owner's, marked parameters, book settings, then the editor fallbacks.
  sections: Section[];
};

/** What is selected. A box or element is addressed by its ID as the layout declares it (a photo set's item by its item key). */
export type InspectorSelection = {
  // A spread's ID, or `coverInstance` for the cover.
  sheet: string; page?: PageSide;
  // The selected box or element. Its section shows the parameters the node edits (`edits`), or all of them.
  owner?: { type: 'box' | 'element'; id: string };
  // The paths the selected node edits, as `target.edits` of the book's geometry gives them (`boxes.hero.caption`,
  // `title`, `document.markedDates`). The paths of a marked node alone make `marked` sections; with an `owner`, the paths
  // of its own parameters make its section and the others `marked` fields beside it. Absent with an owner: every parameter
  // of the owner, which is what a hidden target edits.
  edits?: readonly string[];
};

export type InspectorOptions = {
  // Layout settings the page itself edits, which the section leaves out: those a marked node edits (`markedSettings`,
  // from the live render, which only the host has). The ones an element editor lists in `editor.spread` are known
  // from the declaration and left out in any case. Document, box and element parameters have no such exclusion.
  onPage?: readonly string[];
  readOnly?: boolean;
};

const own = <T,>(record: Record<string, T> | undefined, key: string) => record && Object.hasOwn(record, key) ? record[key] : undefined;

/* ---------- logic the editor's components share with the model ---------- */

/** The layout settings an element editor owns (`editor.spread`): the editor edits them, so the layout's section does not. */
export const editorSpreadSettings = (definition: Pick<SpreadDefinition, 'elements'> | undefined) =>
  Object.values(definition?.elements ?? {}).flatMap(({ editor }) => editor?.spread ?? []);

/**
 * The layout settings that marked nodes edit on the page: by a marked node other than one inside an element with its
 * own editor, which opens that editor instead.
 */
export const markedSettings = (targets: readonly Pick<InspectorTarget, 'owner' | 'edits'>[], definition: Pick<SpreadDefinition, 'elements'> | undefined) =>
  targets.filter(({ owner }) => !(owner?.type === 'element' && definition?.elements[owner.id]?.editor))
    .flatMap(({ edits }) => edits.filter((path) => !path.includes('.')));

/** The layout settings the page edits, so the panel leaves them out: the marked ones and the ones an element editor lists. */
export const settingsOnPage = (targets: readonly Pick<InspectorTarget, 'owner' | 'edits'>[], definition: Pick<SpreadDefinition, 'elements'> | undefined) =>
  new Set<string>([...markedSettings(targets, definition), ...editorSpreadSettings(definition)]);

/** The edit paths of a box or element's parameters: where `edits` of a target start. */
const ownerPrefix = (type: 'box' | 'element', id: string) => (type === 'element' ? 'elements.' : 'boxes.') + id + '.';
/** All the parameters of a box or element as edit paths, for a target the page does not draw (one the layout leaves off). */
export const ownerEditPaths = (type: 'box' | 'element', id: string, parameters: object) =>
  Object.keys(parameters).map((key) => ownerPrefix(type, id) + key);
/** What a node edits besides its own box's or element's parameters, such as a spread setting marked in its caption. */
export const attachedEditPaths = (edits: readonly string[], owner: { type: 'box' | 'element'; id: string }) =>
  edits.filter((path) => !path.startsWith(ownerPrefix(owner.type, owner.id)));

/** Whether an element's editor owns the parameter an edit target names: it is edited there, not in the generated controls. */
export const editorOwns = (elements: SpreadDefinition['elements'] | undefined, target: EditTarget) =>
  target.scope === 'element' && !!own(elements, target.owner!)?.editor?.parameters.includes(target.key);

/* ---------- arranging the edit targets of a node ---------- */

export type Shown =
  | { kind: 'field'; target: EditTarget; label: string; description?: string }
  | { kind: 'group'; label: string; description?: string; children: Shown[] };
export const shownFields = (items: Shown[]): Extract<Shown, { kind: 'field' }>[] =>
  items.flatMap((item) => item.kind === 'field' ? [item] : shownFields(item.children));

// A node's targets in the order they are shown: a box's or element's own parameters as a block per owner (its `controls`
// give the order, groups and conditions), and any other marked parameter alone.
type Block =
  | { kind: 'bare'; target: EditTarget }
  | { kind: 'owner'; scope: 'box' | 'element'; owner: string; label: string; targets: EditTarget[]; values: Values; tree: ControlTree[]; bar?: string[] };

function blocksOf(targets: EditTarget[], template: TemplateInfo, spread: SpreadState): Block[] {
  const layout = template.spreads[spread.definition];
  const blocks: Block[] = [];
  const done = new Set<string>();
  for (const target of targets) {
    if (done.has(target.path)) continue;
    // A set item's parameters are its set's (boxDeclaration).
    const declaration = target.scope === 'box' ? boxDeclaration(layout, spread, target.owner!, { beyondMax: true }) : target.scope === 'element' ? layout?.elements[target.owner!] : undefined;
    if (!declaration) {
      done.add(target.path);
      blocks.push({ kind: 'bare', target });
      continue;
    }
    const same = targets.filter((item) => item.scope === target.scope && item.owner === target.owner);
    for (const item of same) done.add(item.path);
    const saved = (target.scope === 'box' ? spread.boxes : spread.elements)[target.owner!]?.params ?? {};
    blocks.push({ kind: 'owner', scope: target.scope as 'box' | 'element', owner: target.owner!, label: declaration.label, targets: same,
      values: resolveParams(declaration.parameters, saved), tree: controlTree(declaration.parameters, declaration.controls),
      ...(declaration.bar ? { bar: declaration.bar } : {}) });
  }
  return blocks;
}

/** Keeps the fields `leaf` accepts, as the nodes it makes of them; a group with none left is dropped. */
function mapTree<L, G>(tree: readonly ControlTree[], leaf: (node: Extract<ControlTree, { kind: 'field' }>) => L | undefined,
  group: (node: Extract<ControlTree, { kind: 'group' }>, children: (L | G)[]) => G): (L | G)[] {
  return tree.flatMap((node): (L | G)[] => {
    if (node.kind === 'field') { const mapped = leaf(node); return mapped === undefined ? [] : [mapped]; }
    const children = mapTree(node.children, leaf, group);
    return children.length ? [group(node, children)] : [];
  });
}

/**
 * The edit popover's arrangement before it was drawn from the model; the model and `editBlocks` give the same fields and
 * order, which the tests hold them to. Kept as the plain reading of the rules below.
 *
 * Orders the targets of a node for display. A box's or element's own parameters follow its `controls` (order, groups,
 * labels, conditions on the current values, with `drafts`, values not saved yet, laid over them); parameters it leaves
 * out are not shown. Other marked parameters, such as a spread heading on a ctx.Text node, are explicit requests to edit
 * them here and always show.
 */
export function arrange(targets: EditTarget[], template: TemplateInfo, spread: SpreadState, drafts: Record<string, Values[string]>): Shown[] {
  return blocksOf(targets, template, spread).flatMap((block): Shown[] => {
    if (block.kind === 'bare') return [{ kind: 'field', target: block.target, label: block.target.param.label }];
    const values = { ...block.values, ...Object.fromEntries(block.targets.filter(({ path }) => path in drafts).map(({ key, path }) => [key, drafts[path]])) };
    const byKey = new Map(block.targets.map((item) => [item.key, item]));
    return mapTree<Shown, Shown>(visibleControls(block.tree, values),
      (node) => { const item = byKey.get(node.key); return item ? { kind: 'field', target: item, label: node.label, ...(node.description ? { description: node.description } : {}) } : undefined; },
      (node, children) => ({ kind: 'group', label: node.label, ...(node.description ? { description: node.description } : {}), children }));
  });
}

/* ---------- drawing and writing the model's fields (the Electron panel, the reference renderer) ---------- */

/**
 * The generated controls of the custom editor a host does not show (its frame failed, or the host lacks `panel-editors`):
 * the `editor-fallback` section the model holds for it. An element editor's section is in the model of a selection that has
 * its element as `owner`; a document editor's is in every model. Undefined where the editor owns nothing to show.
 */
export const editorFallback = (model: Pick<InspectorModel, 'sections'> | undefined, editor: NonNullable<Section['editor']>) =>
  model?.sections.find((section) => section.kind === 'editor-fallback' && section.editor?.kind === editor.kind && section.editor.id === editor.id);

/** The fields of a tree, in order, groups flattened. */
export const fieldsOf = (nodes: readonly InspectorNode[]): FieldNode[] => nodes.flatMap((node) => node.kind === 'field' ? [node] : fieldsOf(node.children));

/** The edit path a field has on the page (`heading`, `document.paper`, `boxes.hero.caption`): the inverse of `resolveEditPath`. */
export const fieldPath = ({ scope, owner, key }: FieldTarget) =>
  scope === 'document' ? 'document.' + key : scope === 'spread' || scope === 'cover' ? key : (scope === 'element' ? 'elements.' : 'boxes.') + owner + '.' + key;

/**
 * Sets a field's value in the layout state it is in: a layout setting, or a box's or element's parameter (an entry a box
 * or element has not got yet is made). `state` is what the target's sheet and page name: the spread, the page's state
 * or the cover. The one write behind every edit the panel makes, so it lands where `set_parameter` would put the value.
 */
export function writeFieldIn(state: Pick<SpreadState, 'params' | 'boxes' | 'elements'>, target: FieldTarget, value: Values[string]) {
  if (target.scope === 'spread' || target.scope === 'cover') { state.params[target.key] = value; return; }
  const group = target.scope === 'element' ? state.elements : state.boxes;
  (group[target.owner!] ??= { params: {} }).params[target.key] = value;
}

/** The ID of the sheet a target is on: its spread, or the cover (a cover setting names no sheet, a cover box says `cover`); none for a document parameter. */
export const sheetIdOfField = (target: FieldTarget) =>
  target.scope === 'document' ? undefined : target.cover || target.scope === 'cover' ? coverInstance : target.spread;

/** Whether a target is a field of this very sheet and page: what a panel showing them may write. */
export const fieldIsOn = (target: FieldTarget, sheet: string, page?: PageSide) => sheetIdOfField(target) === sheet && target.page === page;

/** The sheet a target is on: its spread, or the cover; none for a document parameter. */
export const sheetOfField = (project: Pick<Project, 'spreads' | 'cover'>, target: FieldTarget) =>
  target.scope === 'document' ? undefined : sheetIn(project, sheetIdOfField(target));

/** The layout state a target is in: the sheet's own, or its page's. */
export const stateOfField = (project: Pick<Project, 'spreads' | 'cover'>, target: FieldTarget) => {
  const sheet = sheetOfField(project, target);
  return sheet && scopeState(sheet, target.page);
};

/** Writes `value` where the target says, in a project being edited. Nothing is written for a sheet or page the book does not have. */
export function writeField(project: Project, target: FieldTarget, value: Values[string]) {
  if (target.scope === 'document') { project.params[target.key] = value; return; }
  const state = stateOfField(project, target);
  if (state) writeFieldIn(state, target, value);
}

/** Nodes with the values their conditions read: a scope's resolved values, which a block of the popover has its own of. */
export type NodeBlock = { nodes: InspectorNode[]; values: Values };

/**
 * What the edit popover of a marked node shows, as blocks in the order of the node's edit paths: a box's or element's
 * own parameters as one block (its section), and any other marked parameter alone (the `marked` section). `targets`
 * are the node's resolved edit targets, which give the order, as `arrange` takes it.
 */
export function editBlocks(model: InspectorModel, targets: readonly Pick<EditTarget, 'path' | 'scope' | 'owner'>[]): NodeBlock[] {
  const marked = new Map(fieldsOf(model.sections.find(({ kind }) => kind === 'marked')?.nodes ?? []).map((field) => [fieldPath(field.target), field]));
  const done = new Set<string>();
  return targets.flatMap(({ path, scope, owner }): NodeBlock[] => {
    const section = scope === 'box' || scope === 'element' ? model.sections.find(({ id }) => id === scope + ':' + owner) : undefined;
    if (section) {
      if (done.has(section.id)) return [];
      done.add(section.id);
      return [{ nodes: section.nodes, values: section.values }];
    }
    // A path named twice shows once.
    const field = done.has(path) ? undefined : marked.get(path);
    done.add(path);
    return field ? [{ nodes: [field], values: {} }] : [];
  });
}

/** `values` with the drafts of a block's fields (by edit path) laid over them, so a condition sees what is typed before it is saved. */
export const withDrafts = (block: NodeBlock, drafts: Record<string, Values[string]>): Values => ({
  ...block.values,
  ...Object.fromEntries(fieldsOf(block.nodes).flatMap(({ target }) => fieldPath(target) in drafts ? [[target.key, drafts[fieldPath(target)]]] : [])),
});

/* ---------- the model ---------- */

type Sheet = { id: string; page?: PageSide; cover: boolean };

/** The address of an edit target on a sheet: what `set_parameter` takes for it. */
export function parameterAddress(sheet: Sheet, target: Pick<EditTarget, 'scope' | 'owner' | 'key'>): FieldTarget {
  if (target.scope === 'document') return { scope: 'document', key: target.key };
  const where = sheet.cover ? { cover: true as const } : { spread: sheet.id, ...(sheet.page ? { page: sheet.page } : {}) };
  if (target.scope === 'spread') return sheet.cover ? { scope: 'cover', key: target.key } : { scope: 'spread', ...where, key: target.key };
  return { scope: target.scope, ...where, owner: target.owner!, key: target.key };
}

const fieldOf = (target: FieldTarget, param: Parameter, value: ParameterValue, more: { label?: string; description?: string; when?: Condition; bar?: number | false } = {}): FieldNode => ({
  kind: 'field', target, param, label: more.label ?? param.label, ...(more.description ? { description: more.description } : {}), value,
  ...(more.when ? { when: more.when } : {}), compact: compactParameter(param), ...(more.bar !== undefined ? { bar: more.bar } : {}),
});

// A control tree as nodes, each field addressed by `address` (a field it gives none for is left out) and valued from `values`.
// `bar` is the declaration's, which each field gets its place in.
function nodesOf(tree: readonly ControlTree[], address: (key: string) => FieldTarget | undefined, values: Values, bar?: readonly string[]): InspectorNode[] {
  return mapTree<FieldNode, GroupNode>(tree, (node) => {
    const target = address(node.key);
    const place = bar?.indexOf(node.key);
    return target && fieldOf(target, node.param, values[node.key] as ParameterValue, { ...node, ...(place === undefined ? {} : { bar: place < 0 ? false : place }) });
  }, (node, children) => ({ kind: 'group', label: node.label, ...(node.description ? { description: node.description } : {}), ...(node.when ? { when: node.when } : {}), children }));
}

// Generated controls for parameters, one each in the order given, no groups or conditions: the fallback of an editor.
export function plainFields(owned: readonly { param: Parameter; target: FieldTarget; value: ParameterValue }[]): InspectorNode[] {
  return owned.map(({ target, param, value }) => fieldOf(target, param, value));
}

/**
 * The inspector for a selection: plain data (see the header). `project` is read, never changed; the same inputs give the
 * same model. A selection the book cannot show is not an error: the model says why in `sheet.problem` and keeps the
 * sections that do not depend on it.
 *
 * `saved` is the project as the file has it. The model describes the book as every view shows it and as the commands
 * see it: with the exterior cover its format offers, in the first cover layout when none is saved or the saved one is
 * not this format's (withDefaultCover). A host need not complete the project first, and a field of a cover no file
 * holds yet is still a `set_parameter` the commands accept.
 */
export function inspectorModel(info: TemplateInfo, saved: Project, selection: InspectorSelection,
  options: InspectorOptions = {}): InspectorModel {
  const project = withDefaultCover(saved, info);
  const cover = selection.sheet === coverInstance;
  const sheetState = sheetIn(project, selection.sheet);
  const split = !!sheetState?.split;
  const sheet: Sheet = { id: selection.sheet, ...(selection.page && !cover ? { page: selection.page } : {}), cover };
  const template = sheetTemplate(info, selection.sheet);
  const layouts = template.spreads;
  // The layout state the selection is in: the sheet's own, or its page's.
  const state = !sheetState ? undefined : cover ? sheetState : split && !selection.page ? undefined : !split && selection.page ? undefined : scopeSpread(sheetState, selection.page);
  const definition = state?.definition ? state.definition : undefined;
  const layout = definition === undefined ? undefined : own(layouts, definition);
  const problem = !sheetState ? (cover ? 'no-layout' : 'missing-sheet') : !cover && split && !selection.page ? 'page-required'
    : !cover && !split && selection.page ? 'no-such-page' : !state || definition === undefined ? 'no-layout' : !layout ? 'unknown-layout' : undefined;
  const model: InspectorModel = {
    sheet: { id: sheet.id, ...(sheet.page ? { page: sheet.page } : {}), cover, split, ...(definition !== undefined ? { layout: definition } : {}), ...(problem ? { problem } : {}) },
    readOnly: !!options.readOnly, sections: [],
  };
  const sections = model.sections;

  if (state && layout && definition !== undefined) {
    // The family picker: one control per axis; the component, if any, the desktop app's own for it.
    const familyId = cover ? undefined : pickerFamily(layouts, definition, info.layoutFamilies);
    const declared = familyId === undefined ? undefined : info.layoutFamilies![familyId];
    if (familyId !== undefined && declared) {
      const axes = pickerAxes(declared);
      const tagOf = (id: string, tag: string) => String(layouts[id]?.variant?.[tag]);
      model.family = { id: familyId, label: declared.label, component: !!declared.picker?.component, axes: axes.map((axis) => {
        const { options: choices, shown } = axisOptions(layouts, familyId, definition, axis, axes);
        // A variant that lacks the axis's tag has no value of it: nothing is shown as chosen, as in the desktop app's control.
        return { family: familyId, label: axis.label, tag: axis.tag, ...(shown !== undefined && layouts[shown]?.variant?.[axis.tag] !== undefined ? { current: tagOf(shown, axis.tag) } : {}),
          options: choices.map(({ value, label }) => ({ value: tagOf(value, axis.tag), label, definition: value })) };
      }) };
    }

    // The layout's own settings, less those the page edits (the host's `onPage`) and those an element editor owns.
    const exclude = [...(options.onPage ?? []), ...editorSpreadSettings(layout)];
    const values = resolveParams(layout.parameters, state.params);
    const nodes = nodesOf(controlTree(layout.parameters, layout.controls, exclude), (key) => parameterAddress(sheet, { scope: 'spread', key }), values);
    if (nodes.length) sections.push({ id: 'layout', kind: cover ? 'cover' : 'layout', title: cover ? 'Cover settings' : sheet.page ? 'Page settings' : 'Spread settings', nodes, values });

    // What the selected node edits. The editor's own filter applies: an element editor's parameters are edited in it.
    const owner = selection.owner;
    const declaredOwner = !owner ? undefined : owner.type === 'element' ? own(layout.elements, owner.id) : boxDeclaration(layout, state, owner.id, { beyondMax: true });
    const paths = selection.edits ?? (owner && declaredOwner ? ownerEditPaths(owner.type, owner.id, declaredOwner.parameters) : []);
    const targets = paths.map((path) => resolveEditPath(template, definition, path, sheet.page, state)).filter((target): target is EditTarget => !!target && !editorOwns(layout.elements, target));
    const marked: FieldNode[] = [];
    for (const block of blocksOf(targets, template, state)) {
      if (block.kind === 'bare') {
        const { target } = block;
        marked.push(fieldOf(parameterAddress(sheet, target), target.param, readEdit(project, sheetState!, target)));
        continue;
      }
      const byKey = new Map(block.targets.map((item) => [item.key, item]));
      const owned = nodesOf(block.tree, (key) => byKey.has(key) ? parameterAddress(sheet, byKey.get(key)!) : undefined, block.values, block.bar);
      if (owned.length) sections.push({ id: block.scope + ':' + block.owner, kind: block.scope, title: block.label, nodes: owned, values: block.values });
    }
    if (marked.length) sections.push({ id: 'marked', kind: 'marked', title: 'On the page', nodes: marked, values: {} });
  }

  // The book's settings, less the document parameters a custom editor owns.
  const documentValues = resolveParams(info.parameters, project.params);
  const documentNodes = nodesOf(controlTree(info.parameters, info.controls, editorOwnedDocument(info)), (key) => ({ scope: 'document', key }), documentValues);
  if (documentNodes.length) sections.push({ id: 'document', kind: 'document', title: 'Book settings', nodes: documentNodes, values: documentValues });

  // The fallbacks of custom editors, for a host that does not show them or whose frame failed: a document editor's
  // parameters, and those of the selected element's editor (its own, and the layout settings it lists).
  for (const [id, editor] of Object.entries(info.editors ?? {})) {
    const owned = [...new Set(editor.parameters)].filter((key) => Object.hasOwn(info.parameters, key))
      .map((key) => ({ param: info.parameters[key], target: { scope: 'document', key } as FieldTarget, value: documentValues[key] as ParameterValue }));
    if (owned.length) sections.push({ id: 'document-editor:' + id, kind: 'editor-fallback', title: editor.label ?? id, nodes: plainFields(owned), values: documentValues, editor: { kind: 'document', id } });
  }
  const element = state && layout && selection.owner?.type === 'element' ? own(layout.elements, selection.owner.id) : undefined;
  if (state && layout && element?.editor) {
    const id = selection.owner!.id;
    const values = resolveParams(element.parameters, state.elements[id]?.params ?? {});
    const layoutValues = resolveParams(layout.parameters, state.params);
    const owned = [
      ...[...new Set(element.editor.parameters)].filter((key) => Object.hasOwn(element.parameters, key))
        .map((key) => ({ param: element.parameters[key], target: parameterAddress(sheet, { scope: 'element', owner: id, key }), value: values[key] as ParameterValue })),
      ...[...new Set(element.editor.spread ?? [])].filter((key) => Object.hasOwn(layout.parameters, key))
        .map((key) => ({ param: layout.parameters[key], target: parameterAddress(sheet, { scope: 'spread', key }), value: layoutValues[key] as ParameterValue })),
    ];
    if (owned.length) sections.push({ id: 'element-editor:' + id, kind: 'editor-fallback', title: element.editor.label ?? element.label, nodes: plainFields(owned),
      // The values of both scopes the fields are of, the element's own first in line where a key is in both.
      values: { ...Object.fromEntries((element.editor.spread ?? []).filter((key) => Object.hasOwn(layoutValues, key)).map((key) => [key, layoutValues[key]])), ...values }, editor: { kind: 'element', id } });
  }
  return model;
}
