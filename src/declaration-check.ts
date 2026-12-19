import type { PageSide } from './project';
import { compactParameter, compactSlots } from './compact-controls';
import { barSchema, controlCycles, controlKeys, controlsSchema } from './controls';
import type { Parameter, Parameters } from './parameters';
import { capabilities } from './runtime-exports';

// Findings about a template declaration that the schema accepts but that are probably mistakes. They are warnings,
// not errors, so a contract-1 template that loaded before keeps loading. The authoring types reject the same
// mistakes at compile time; this covers untyped templates and spreads typed separately with spreadFor().
export type DeclarationWarning = {
  code: 'declaration-unknown-property' | 'declaration-document-mismatch' | 'declaration-control-cycle' | 'declaration-control-missing'
    | 'declaration-span-unused' | 'declaration-ends-missing' | 'declaration-picker-component-only'
    | 'declaration-host-picker' | 'declaration-host-editor' | 'declaration-bar-ignored';
  message: string; path: string; details: Record<string, string>; suggestion: string;
};

const record = (value: unknown): Record<string, unknown> => plain(value) ? value : {};
// Every print format and cover format a declaration holds, with its path.
function declaredFormats(template: Record<string, unknown>): [string, unknown][] {
  return [['format', template.format],
    ...Object.entries(record(template.formats)).map(([id, format]): [string, unknown] => ['formats.' + id, format]),
    ...Object.entries(record(template.coverFormats)).map(([id, format]): [string, unknown] => ['coverFormats.' + id, format])];
}

// Print output fields renamed before 1.0.0. A template that still uses an old name must not load: the schema would
// ignore `minimumTextSize` and `maximumFileSize` as unknown properties, and the book would lose a check or a limit
// without anyone noticing.
const renamedOutput = { minimumTextSize: 'minTextSize', maximumFileSize: 'maxFileSize' };
const renamedResolution = { minimum: 'min', maximum: 'max' };
export function renamedFields(declared: unknown): { path: string; message: string }[] {
  const template = record(declared);
  const found: { path: string; message: string }[] = [];
  const check = (value: unknown, path: string, renamed: Record<string, string>) => {
    for (const [old, name] of Object.entries(renamed)) {
      if (Object.hasOwn(record(value), old)) found.push({ path: path + '.' + old, message: old + ' was renamed ' + name + '. Use ' + path + '.' + name + '.' });
    }
  };
  for (const [path, format] of declaredFormats(template)) {
    const output = record(format).output;
    check(output, path + '.output', renamedOutput);
    check(record(output).resolution, path + '.output.resolution', renamedResolution);
  }
  return found;
}

// Declarations removed before 1.0.0, with what replaces them. A template that still uses one must not load: the
// schema would ignore `output.fonts` as an unknown property, reject `maxFileSize: { pages }` without saying what replaces it, and reject a left or right span without naming page layouts.
export function removedFeatures(declared: unknown): { path: string; message: string }[] {
  const template = record(declared);
  const found: { path: string; message: string }[] = [];
  for (const [path, format] of declaredFormats(template)) {
    if (Object.hasOwn(record(record(format).output), 'fonts')) {
      found.push({ path: path + '.output.fonts', message: 'output.fonts was removed. Print always rejects Type 3 fonts and fonts outside the template bundle. Remove ' + path + '.output.fonts.' });
    }
    // `maxFileSize` was `{ pages, cover? }` in a format: now one number, the limit of the PDF that format exports.
    const limit = record(record(format).output).maxFileSize;
    if (plain(limit)) {
      found.push({ path: path + '.output.maxFileSize', message: 'maxFileSize is one number of bytes now, not { pages }. Use ' + path + '.output.maxFileSize: ' +
        (typeof limit.pages === 'number' ? limit.pages : '<bytes>') + '.' +
        (Object.hasOwn(limit, 'cover') ? ' The cover\'s limit goes in its cover format, as its output.maxFileSize.' : '') });
    }
  }
  for (const [id, definition] of Object.entries(record(template.spreads))) {
    const span = record(definition).span;
    if (span !== 'left' && span !== 'right') continue;
    found.push({ path: 'spreads.' + id + '.span', message: "span: '" + span + "' was removed. Declare the layout with page() and sides: ['" + span +
      "'], and render <Page> in page-local coordinates." });
  }
  return found;
}

// A cover box's `flowOrder` (cover-text): a cover's Markdown box holds its text on its own.
export const coverFlowMessage = 'A cover text starts and ends in its box: nothing flows onto the cover or off it, so a cover box has no flowOrder.';
// A photo set declared in a cover layout (issue 423): covers have photo and Markdown boxes only. The schema rejects it
// too, but as a box with unknown keys first; reported here, the load names what to do.
export const coverSetMessage = 'Photo sets are for spread and page layouts; a cover layout cannot declare one. Declare photo boxes on the cover.';
export function coverPhotoSets(declared: unknown): { path: string; message: string }[] {
  return Object.entries(record(record(declared).coverLayouts)).flatMap(([id, layout]) => Object.entries(record(record(layout).boxes))
    .flatMap(([box, value]) => record(value).type === 'photoSet' ? [{ path: 'coverLayouts.' + id + '.boxes.' + box,
      message: 'Box ' + box + ' is a photo set. ' + coverSetMessage }] : []));
}

// What a declaration that does not load reports: the renamed fields and removed features, the schema's errors and
// the unknown properties. A renamed or removed declaration is also unknown or invalid to the schema, as is what it
// contains; it is reported once, with its replacement.
export function loadIssues(retired: { path: string; message: string }[], schemaIssues: { path: string; message: string }[],
  warnings: DeclarationWarning[]): { path: string; message: string }[] {
  const named = new Set(retired.map(({ path }) => path));
  const covered = (path: string) => named.has(path) || retired.some((issue) => path.startsWith(issue.path + '.'));
  // A strict object reports its unknown keys at its own path: left out when every key it names is a retired one.
  const repeats = ({ path, message }: { path: string; message: string }) => {
    const keys = /^Unrecognized keys?: /.test(message) ? [...message.matchAll(/"([^"]+)"/g)].map(([, key]) => key) : [];
    return keys.length > 0 && keys.every((key) => covered(path + '.' + key));
  };
  return [
    ...retired,
    ...schemaIssues.filter((issue) => !covered(issue.path) && !repeats(issue)),
    ...warnings.filter(({ code, path }) => code === 'declaration-unknown-property' && !covered(path))
      .map(({ path, message, suggestion }) => ({ path, message: message + ' ' + suggestion })),
  ].slice(0, 20);
}

// Known keys come from the schema that validates the declaration, so they cannot drift from it. The walk follows
// objects, records, discriminated unions (parameters by `type`) and optional or default wrappers.
type Def = {
  type: string; shape?: Record<string, Schema>; valueType?: Schema; innerType?: Schema; in?: Schema; out?: Schema;
  options?: Schema[]; discriminator?: string; values?: unknown[]; entries?: Record<string, unknown>;
};
export type Schema = { _zod: { def: Def } };
// A schema that picks its shape from the value it validates, such as a print format by `facingPages`, names the
// schema to walk for a value here.
const chosenShapes = new WeakMap<object, (value: unknown) => Schema>();
export function walkShape<T extends object>(schema: T, choose: (value: unknown) => Schema) {
  chosenShapes.set(schema, choose);
  return schema;
}
function unwrap(schema: Schema, value?: unknown): Def {
  const chosen = chosenShapes.get(schema);
  if (chosen) return unwrap(chosen(value), value);
  const def = schema._zod.def;
  if (def.innerType) return unwrap(def.innerType, value);
  // A preprocessed schema (a transform piped into the schema) is walked as the schema it feeds.
  if (def.type === 'pipe' && def.in) return unwrap(def.in._zod.def.type === 'transform' && def.out ? def.out : def.in, value);
  return def;
}
// The union member a value belongs to, by its discriminator, such as a parameter's `type`.
function member(def: Def, value: Record<string, unknown>) {
  const key = def.discriminator;
  if (!key) return undefined;
  // A literal lists its `values`; an enum, such as a box's `type` of photo or markdown, keeps them in `entries`.
  const allowed = (field: Def) => field.values ?? (field.entries ? Object.values(field.entries) : []);
  return def.options?.map(unwrap).find((option) => option.shape?.[key] && allowed(unwrap(option.shape[key])).includes(value[key]));
}

const plain = (value: unknown): value is Record<string, unknown> => !!value && typeof value === 'object' && !Array.isArray(value);

// Edit distance with adjacent transpositions, for "did you mean".
function distance(a: string, b: string) {
  const d = Array.from({ length: a.length + 1 }, (_, i) => Array.from({ length: b.length + 1 }, (_, j) => (i ? (j ? 0 : i) : j)));
  for (let i = 1; i <= a.length; i++) {
    for (let j = 1; j <= b.length; j++) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost);
      if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) d[i][j] = Math.min(d[i][j], d[i - 2][j - 2] + 1);
    }
  }
  return d[a.length][b.length];
}
// The known key a misspelling most likely meant: same letters in another case, or a few edits away.
export function closest(name: string, known: string[]) {
  const limit = Math.max(1, Math.min(2, Math.floor(name.length / 3)));
  return known.map((key) => ({ key, score: key.toLowerCase() === name.toLowerCase() ? 0 : distance(name, key) }))
    .filter(({ score }) => score <= limit).sort((a, b) => a.score - b.score)[0]?.key;
}

function unknownKeys(value: unknown, schema: Schema, path: string[], found: DeclarationWarning[]) {
  if (!plain(value)) return;
  let def = unwrap(schema, value);
  if (def.type === 'record' && def.valueType) {
    for (const [key, child] of Object.entries(value)) unknownKeys(child, def.valueType, [...path, key], found);
    return;
  }
  // An unknown parameter type is already a schema error.
  if (def.type === 'union') def = member(def, value) ?? def;
  if (def.type !== 'object' || !def.shape) return;
  const known = Object.keys(def.shape);
  for (const [key, child] of Object.entries(value)) {
    if (Object.hasOwn(def.shape, key)) {
      unknownKeys(child, def.shape[key], [...path, key], found);
      continue;
    }
    const suggestion = closest(key, known);
    found.push({
      code: 'declaration-unknown-property', path: [...path, key].join('.'),
      message: (path.length ? path.join(' → ') : 'Template') + ': ImageFlow does not know property ' + key + ' and ignores it.',
      details: { property: key, ...(suggestion ? { didYouMean: suggestion } : {}) },
      suggestion: suggestion ? 'Rename ' + key + ' to ' + suggestion + '.'
        : 'Remove ' + key + ', or move it where ImageFlow reads it. Known here: ' + known.join(', ') + '.',
    });
  }
}

// Spreads typed with spreadFor(document) remember that document; it must match the template's own parameters, or
// ctx.document is typed with settings that do not exist at runtime.
const typedDocuments = new WeakMap<object, Parameters>();
export function rememberDocument(definition: unknown, document: Parameters) {
  if (plain(definition)) typedDocuments.set(definition, document);
}

function documentMismatches(declared: Record<string, unknown>, found: DeclarationWarning[]) {
  const own = plain(declared.parameters) ? declared.parameters : {};
  if (!plain(declared.spreads)) return;
  for (const [id, definition] of Object.entries(declared.spreads)) {
    const typed = plain(definition) ? typedDocuments.get(definition) : undefined;
    if (!typed || typed === own) continue;
    for (const [key, parameter] of Object.entries(typed)) {
      const missing = !Object.hasOwn(own, key);
      if (!missing && JSON.stringify(own[key]) === JSON.stringify(parameter)) continue;
      found.push({
        code: 'declaration-document-mismatch', path: 'spreads.' + id,
        message: 'spreads → ' + id + ': the layout is typed with document parameter ' + key + ' ' +
          (missing ? 'that the template does not declare; ctx.document.' + key + ' is undefined.' : 'declared differently from the template\'s parameters.'),
        details: { spread: id, parameter: key },
        suggestion: 'Pass the template\'s own parameters object to spreadFor(), or declare spreads as a function: spreads: ({ spread }) => ({ … }).',
      });
    }
  }
}

// `schema` is the template schema (src/template.tsx), passed in to keep this module free of an import cycle. `host` is the
// capability list of the app shell drawing the book; with the desktop app's own list, the host warnings find nothing.
export function declarationWarnings(declared: unknown, schema: Schema, host: readonly string[] = capabilities): DeclarationWarning[] {
  const found: DeclarationWarning[] = [];
  unknownKeys(declared, schema, [], found);
  if (plain(declared)) documentMismatches(declared, found);
  if (plain(declared)) controlCycleWarnings(declared, found);
  if (plain(declared)) missingControlWarnings(declared, found);
  if (plain(declared)) spanWarnings(declared, found);
  if (plain(declared)) barWarnings(declared, found);
  // A host without picker components reports each of them as `declaration-host-picker`, which says the same and more.
  if (plain(declared)) found.push(...(host.includes('picker-components') ? pickerComponentWarnings(declared) : []), ...hostSurfaceWarnings(declared, host));
  // A misspelling repeated in many layouts is reported for each; cap the list like schema errors.
  return found.slice(0, 50);
}

// The picker a family declares, as the parts the warnings read: the axes (`choice` or `choices`) and whether a component exists. A component
// beside `choice` does not load (ADR 0016), so in a loaded template the axes beside a component are `choices`.
function familyPickers(declared: Record<string, unknown>) {
  return Object.entries(record(declared.layoutFamilies)).flatMap(([id, family]) => {
    const { picker, label } = record(family);
    if (!plain(picker)) return [];
    const axes = (plain(picker.choice) ? [picker.choice] : Array.isArray(picker.choices) ? picker.choices : []).filter(plain);
    return [{ id, name: typeof label === 'string' ? label : id, axes: axes.length > 0, component: typeof picker.component === 'function' }];
  });
}

// A picker that is a component alone: the desktop app draws it, but a host that draws its own controls (it cannot run
// template components in its panel) has nothing to draw and reaches one variant only. The axes beside it are the fallback.
function pickerComponentWarnings(declared: Record<string, unknown>): DeclarationWarning[] {
  return familyPickers(declared).filter(({ axes, component }) => component && !axes).map(({ id, name }) => ({
    code: 'declaration-picker-component-only', path: 'layoutFamilies.' + id + '.picker',
    message: 'layoutFamilies → ' + id + ': the picker of family ' + name + ' is a component only. Apps that draw their own controls can show only one variant of the family.',
    details: { family: id },
    suggestion: 'Declare the axes the component chooses along as picker.choices beside the component, with one axis for a single tag. The component stays the desktop app\'s picker and other apps draw the axes; ImageFlow 1.0 ignores choices and draws the component.',
  }));
}

// What a host without a surface (`hostSurfaces` in runtime-exports) shows of this declaration instead: a component picker
// as its declared choices, or as one variant when it has none; a custom editor's parameters as generated controls. Each
// warning names what degrades. A host that has every surface gets none, so the desktop app reports nothing.
export function hostSurfaceWarnings(declared: unknown, host: readonly string[]): DeclarationWarning[] {
  const template = record(declared);
  const found: DeclarationWarning[] = [];
  if (!host.includes('picker-components')) {
    for (const { id, name, axes, component } of familyPickers(template)) {
      if (!component) continue;
      found.push({
        code: 'declaration-host-picker', path: 'layoutFamilies.' + id + '.picker',
        message: 'layoutFamilies → ' + id + ': this app does not draw picker components. The picker of family ' + name + ' is ' +
          (axes ? 'shown as its declared choices.' : 'not shown, so only one variant of the family is reachable.'),
        details: { family: id, shown: axes ? 'choices' : 'none' },
        suggestion: axes ? 'Keep the choices and the component consistent: the choices are what this app draws.' : 'Declare the axes as picker.choices beside the component.',
      });
    }
  }
  if (!host.includes('panel-editors')) {
    const names = (value: unknown) => Array.isArray(value) ? value.filter((key): key is string => typeof key === 'string') : [];
    // An editor owns document parameters (`parameters`) or an element's, with the layout's it edits beside them (`spread`).
    const degraded = (path: string, who: string, editor: Record<string, unknown>, details: Record<string, string>) => {
      const owned = [...names(editor.parameters), ...names(editor.spread).map((key) => key + ' (layout)')];
      found.push({
        code: 'declaration-host-editor', path,
        message: path.split('.').join(' → ') + ': this app does not show custom editors. ' + who + ' owns ' + owned.join(', ') + ', which are shown as generated controls.',
        details: { ...details, parameters: owned.join(', ') },
        suggestion: 'Give each of those parameters a label and the limits a generated control needs; no declaration is needed for the fallback.',
      });
    };
    for (const [id, editor] of Object.entries(record(template.editors))) {
      if (plain(editor)) degraded('editors.' + id, 'The document editor ' + id, editor, { editor: id });
    }
    for (const group of ['spreads', 'coverLayouts'] as const) {
      for (const [layout, definition] of Object.entries(record(template[group]))) {
        for (const [key, element] of Object.entries(record(record(definition).elements))) {
          const editor = record(element).editor;
          if (plain(editor)) degraded(group + '.' + layout + '.elements.' + key + '.editor', 'The editor of element ' + key + ' in layout ' + layout, editor, { layout, element: key });
        }
      }
    }
  }
  return found;
}

// Page layouts fit both format kinds; spread layouts need facing pages.
function spanWarnings(declared: Record<string, unknown>, found: DeclarationWarning[]) {
  if (!plain(declared.spreads)) return;
  const formats = (plain(declared.formats) ? Object.values(declared.formats) : [declared.format]).filter(plain);
  const structure = (format: Record<string, unknown>) => plain(format.structure) ? format.structure : {};
  const facing = formats.filter((format) => structure(format).facingPages !== false);
  // Single end pages belong to page delivery with ends: 'single-pages', as the schema requires.
  const ends = facing.filter((format) => structure(format).delivery === 'pages' && structure(format).ends === 'single-pages');
  const layouts = Object.entries(declared.spreads).filter((entry): entry is [string, Record<string, unknown>] => plain(entry[1]))
    .map(([id, definition]) => ({ id, span: definition.span ?? (facing.length || !formats.length ? 'spread' : 'page'), sides: definition.sides }));
  for (const { id, span } of layouts) {
    if (span === 'page' || facing.length > 0 || !formats.length) continue;
    found.push({
      code: 'declaration-span-unused', path: 'spreads.' + id + '.span',
      message: 'spreads → ' + id + ': the layout is for facing pages (span: ' + JSON.stringify(span) + '), but no format of the template has facing pages. No book can use it.',
      details: { spread: id, span: String(span) },
      suggestion: "Set span: 'page' on the layout, or add a format with facing pages.",
    });
  }
  // A format with single ends requires a right page to open and a left page to close the book.
  if (ends.length) {
    for (const side of ['right', 'left'] as const) {
      if (layouts.some(({ span, sides }) => span === 'page' && (!Array.isArray(sides) || sides.includes(side)))) continue;
      found.push({
        code: 'declaration-ends-missing', path: 'spreads',
        message: "spreads: a format has ends: 'single-pages', which requires every book to " + (side === 'right' ? 'open on a single right' : 'close on a single left') +
          ' page, but no page layout allows the ' + side + ' side. No such book can pass the Book check.',
        details: { side },
        suggestion: "Add a page layout (page(), or span: 'page') that allows the " + side + " side, or use ends: 'inside-covers' for that format.",
      });
    }
  }
}

// Conditional controls that can hide each other for good (controlCycles), at document, spread, box and element scope. This runs
// on the declaration as exported, before schema validation, so a controls list the schema rejects is skipped here
// and reported by the schema instead. `details.edit` is the scope's edit-path prefix (empty for the layout's own
// parameters), so the Book check can drop the warning for a layout that marks one of them on the page (render.tsx).
function controlCycleWarnings(declared: Record<string, unknown>, found: DeclarationWarning[]) {
  const check = (scope: unknown, path: string[], layout: string, edit: string) => {
    if (!plain(scope) || scope.controls === undefined) return;
    const controls = controlsSchema.safeParse(scope.controls);
    if (!controls.success) return;
    for (const cycle of controlCycles(controls.data)) {
      const names = cycle.join(', ');
      const where = path.length ? path.join(' → ') + ': ' : 'Book settings: ';
      found.push({
        code: 'declaration-control-cycle', path: [...path, 'controls'].join('.'),
        message: where + (cycle.length === 1
          ? 'control ' + names + ' is in a group that is shown only depending on ' + names + '. Once hidden, the generated controls cannot show it again.'
          : 'controls ' + names + ' are each shown only depending on another of them. Once all are hidden, the generated controls cannot show them again.'),
        details: { controls: names, layout, edit },
        suggestion: (cycle.length === 1 ? 'Move ' + names + ' out of the group' : 'Make one of ' + names + ' unconditional') +
          (edit && edit !== 'document.' ? '.' : ', or mark ' + (cycle.length === 1 ? 'it' : 'one') + ' as editable on the page with ctx.edit or ctx.Text.'),
      });
    }
  };
  // Document parameters: Book settings. `layout` is empty, since no one layout owns them.
  check(declared, [], '', 'document.');
  if (!plain(declared.spreads)) return;
  for (const [id, definition] of Object.entries(declared.spreads)) {
    if (!plain(definition)) continue;
    check(definition, ['spreads', id], id, '');
    for (const group of ['boxes', 'elements'] as const) {
      const scopes = definition[group];
      if (plain(scopes)) for (const [key, scope] of Object.entries(scopes)) check(scope, ['spreads', id, group, key], id, group + '.' + key + '.');
    }
  }
}

// Document parameters that an arranged `controls` list leaves out get no control in Book settings, which is easy to miss
// when adding a setting (beta finding LOG-062). Only a non-empty list counts: an empty one deliberately shows no
// generated controls. Parameters a document editor owns have their control in the editor. `details.edit` lets the
// Book check drop the warning when a spread marks the parameter on the page (placeControlWarnings).
function missingControlWarnings(declared: Record<string, unknown>, found: DeclarationWarning[]) {
  if (!plain(declared.parameters)) return;
  const controls = controlsSchema.safeParse(declared.controls);
  if (!controls.success || !controls.data?.length) return;
  const listed = new Set(controlKeys(controls.data));
  const owned = new Set(Object.values(plain(declared.editors) ? declared.editors : {})
    .flatMap((editor) => plain(editor) && Array.isArray(editor.parameters) ? editor.parameters.filter((key): key is string => typeof key === 'string') : []));
  for (const key of Object.keys(declared.parameters)) {
    if (listed.has(key) || owned.has(key)) continue;
    found.push({
      code: 'declaration-control-missing', path: 'controls',
      message: 'Book settings: document parameter ' + key + ' is not in the template\'s controls, so it has no control in Book settings.',
      details: { parameter: key, controls: key, layout: '', edit: 'document.' },
      suggestion: 'Add ' + key + ' to controls, or mark it on the page with ctx.edit or ctx.Text as document.' + key + '. Leave it out only when the user should not change it.',
    });
  }
}

// What a box's or element's `bar` names and its edit bar does not show in its row, although the declaration loads
// (ADR 0017): a parameter without a generated control, one a box's row cannot draw or has no room for, and a `bar` on an
// element whose editor is a dialog, which has no bar. Names the schema rejects (barProblems) are left to it. A row (a
// box's, and the popover's for an element without an editor) takes `compactSlots` controls of the kinds
// `compactParameter` accepts; the bar of an element with an inline editor takes any number of any kind.
function barWarnings(declared: Record<string, unknown>, found: DeclarationWarning[]) {
  const check = (scope: unknown, path: string[], kind: 'boxes' | 'elements') => {
    if (!plain(scope) || scope.bar === undefined) return;
    const bar = barSchema.safeParse(scope.bar);
    if (!bar.success) return;
    const where = path.join(' → ') + ': ';
    const warn = (reason: string, message: string, suggestion: string, details: Record<string, string> = {}) => found.push({
      code: 'declaration-bar-ignored', path: [...path, 'bar'].join('.'), message: where + message, details: { reason, ...details }, suggestion,
    });
    const editor = record(scope.editor);
    // An element without an editor is edited in the click-to-edit popover, whose row has a box's limits; one with an
    // inline editor has the element bar; one with a dialog editor has neither.
    const row = kind === 'boxes' || scope.editor === undefined;
    if (!row && editor.presentation !== 'inline') {
      warn('no-bar', 'bar has no effect: an element whose editor opens as a dialog has no edit bar.', 'Remove bar, or give the editor presentation: \'inline\'.');
      return;
    }
    const parameters = record(scope.parameters);
    const controls = controlsSchema.safeParse(scope.controls);
    const controlled = controls.success && controls.data ? new Set(controlKeys(controls.data)) : undefined;
    const owned = Array.isArray(editor.parameters) ? editor.parameters : [];
    const inline: string[] = [];
    for (const key of new Set(bar.data)) {
      if (!Object.hasOwn(parameters, key) || owned.includes(key)) continue;
      const parameter = record(parameters[key]);
      if (controlled && !controlled.has(key)) {
        warn('no-control', 'bar names ' + key + ', which controls leaves out, so it has no generated control to show.',
          'Add ' + key + ' to controls, or remove it from bar.', { parameter: key });
      } else if (!row) continue;
      else if (compactParameter(parameter as unknown as Parameter)) inline.push(key);
      else if (typeof parameter.type === 'string') {
        warn('not-inline', 'bar names ' + key + ', which a row cannot show, so it stays under More settings. A row shows switches, numbers and choices of up to four.',
          'Remove ' + key + ' from bar.', { parameter: key });
      }
    }
    if (inline.length > compactSlots) {
      const beyond = inline.slice(compactSlots).join(', ');
      warn('too-many', 'bar names ' + inline.length + ' controls and a row shows ' + compactSlots + ' at a time: ' + beyond +
        ' go under More settings unless conditions hide earlier ones.', 'Name at most ' + compactSlots + ' parameters in bar.', { parameters: beyond });
    }
  };
  for (const group of ['spreads', 'coverLayouts'] as const) {
    for (const [layout, definition] of Object.entries(record(declared[group]))) {
      for (const kind of ['boxes', 'elements'] as const) {
        for (const [key, scope] of Object.entries(record(record(definition)[kind]))) check(scope, [group, layout, kind, key], kind);
      }
    }
  }
}

// Where control-cycle warnings apply in a rendered book. A layout (spread) parameter is reachable on a spread that
// marks it on the page (ctx.edit, ctx.Text), since a marked node's popover always shows layout parameters; whether a
// spread marks it can depend on its own values, so this is decided per spread, not per layout. A cycle among layout
// parameters is therefore reported once for each spread using the layout that marks none of them, located on that
// spread, and not at all when every such spread marks one. Box and element parameters follow the same `controls` and
// conditions in a marked node's popover, so marking them opens no way back: those warnings, and warnings about
// layouts no spread uses, stay as they are. A cycle among document parameters, or a document parameter missing from
// `controls`, is dropped when any spread marks one of them as `document.<id>`, since that node's popover shows it from any page.
export type RenderedSpread = { spread: string; page?: PageSide; layout: string; marked: ReadonlySet<string> };
export function placeControlWarnings(warnings: DeclarationWarning[], rendered: RenderedSpread[]): (DeclarationWarning & { spread?: string; page?: PageSide })[] {
  return warnings.flatMap((warning) => {
    const { code, details } = warning;
    if ((code === 'declaration-control-cycle' || code === 'declaration-control-missing') && details.edit === 'document.') {
      const keys = details.controls.split(', ').map((key) => 'document.' + key);
      return rendered.some(({ marked }) => keys.some((key) => marked.has(key))) ? [] : [warning];
    }
    if (code !== 'declaration-control-cycle' || details.edit !== '') return [warning];
    const instances = rendered.filter(({ layout }) => layout === details.layout);
    if (!instances.length) return [warning];
    const keys = details.controls.split(', ');
    return instances.filter(({ marked }) => !keys.some((key) => marked.has(key))).map(({ spread, page }) => ({ ...warning, spread, ...(page ? { page } : {}) }));
  });
}
