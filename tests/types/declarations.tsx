// Compile-time checks of the authoring types, run by `npm run build` (`tsc -p tests/types`). Each
// `@ts-expect-error` is a declaration a template author must be told about; the build fails if it compiles.
import { box, Choice, defineTemplate, memoize, mm, p, printFormat, Page, Spread, spreadFor } from 'imageflow';
import type { BoundGeometry, DocumentEditorProps, ElementEditorProps, LayoutPickerProps, PhotoBoxState, PhotoRender, RenderContext, VariantTags } from 'imageflow';

const format = printFormat({ label: 'F', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5),
  pageCount: { min: 2, max: 20, step: 2 }, ends: 'inside-covers' });
// A layout from its own file, typed with a document parameter `foo`.
const imported = spreadFor({ foo: p.string({ label: 'Foo', default: 'bar' }) })({
  label: 'Imported', render: (ctx) => <Spread>{ctx.document.foo.toUpperCase()}</Spread>,
});

// A template that does not declare `foo` cannot use the imported layout, whether its spreads are a record...
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: { a: imported } });
// ...or a function, mixed with layouts from its own builder.
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  a: imported,
  b: spread({ label: 'B', render: () => <Spread /> }),
}) });
// Declared, both forms compile, and the builder types `ctx.document` from the template's parameters.
const foo = { foo: p.string({ label: 'Foo', default: 'x' }) };
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported } });
// Document controls name document parameters only.
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: foo, controls: [{ group: 'Text', controls: ['foo'] }], spreads: { a: imported } });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: foo, controls: ['fooo'], spreads: { a: imported } });
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: foo, spreads: ({ spread }) => ({
  a: imported,
  b: spread({ label: 'B', render: (ctx) => <Spread>{ctx.document.foo.toUpperCase()}</Spread> }),
}) });
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  // @ts-expect-error
  b: spread({ label: 'B', render: (ctx) => <Spread>{ctx.document.foo}</Spread> }),
}) });

// Misspelt properties are rejected in nested declarations too, not only at the top level.
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  // @ts-expect-error
  a: spread({ label: 'A', lable: 'A', render: () => <Spread /> }),
  // @ts-expect-error
  b: spread({ label: 'B', boxes: { foo: { type: 'markdown', label: 'Foo', flowOrdr: 2 } }, render: () => <Spread /> }),
  // @ts-expect-error
  c: spread({ label: 'C', elements: { foo: { label: 'Foo', paramters: {} } }, render: () => <Spread /> }),
  // @ts-expect-error
  d: spread({ label: 'D', boxes: { hero: box.photo('Hero', { show: p.boolean({ label: 'Show', default: true }) }, { controls: ['shw'] }) },
    render: () => <Spread /> }),
  ok: spread({
    label: 'OK',
    boxes: { hero: box.photo('Hero'), text: { type: 'markdown', label: 'Text', flowOrder: 1 } },
    elements: { stamp: { label: 'Stamp', parameters: { show: p.boolean({ label: 'Show', default: true }) }, controls: ['show'] } },
    render: (ctx) => <Spread><ctx.PhotoBox id="hero" /><ctx.MarkdownBox id="text" /><ctx.Element id="stamp" /></Spread>,
  }),
}) });

// Spreads written as plain objects get the same checks. TypeScript reports one error per call, so one call each.
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: { a: { label: 'A', lable: 'x', render: () => <Spread /> } } });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: { b: { label: 'B', boxes: { foo: { type: 'markdown', label: 'Foo', flowOrdr: 2 } },
  render: () => <Spread /> } } });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: { c: { label: 'C', elements: { foo: { label: 'Foo', paramters: {} } },
  render: () => <Spread /> } } });
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: { ok: { label: 'OK', boxes: { foo: { type: 'markdown', label: 'Foo', flowOrder: 2 } },
  elements: { e: { label: 'E' } }, render: () => <Spread /> } } });

// Exactly one of `format` and `formats`.
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, spreads: {} });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, formats: { a: format }, spreads: {} });

// Parameter objects written without `p` are checked by their `type`, wherever parameters are declared.
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  // @ts-expect-error
  a: spread({ label: 'A', parameters: { note: { type: 'string', label: 'Note', default: '', mutliline: true } }, render: () => <Spread /> }),
  // @ts-expect-error
  b: spread({ label: 'B', boxes: { hero: { type: 'photo', label: 'Hero', parameters: { show: { type: 'boolean', label: 'Show', default: true, min: 1 } } } },
    render: () => <Spread /> }),
  // @ts-expect-error
  c: spread({ label: 'C', elements: { e: { label: 'E', parameters: { size: { type: 'number', label: 'Size', default: 1, stp: 1 } } } }, render: () => <Spread /> }),
  ok: spread({ label: 'OK', parameters: { note: { type: 'string', label: 'Note', default: '', multiline: true } }, render: () => <Spread /> }),
}) });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: { accent: { type: 'color', label: 'Accent', default: '#000', placeholdr: 'x' } },
  spreads: {} });

// A document parameter declared differently in the template than in spreadFor(): the layout could receive values its
// type does not allow.
const paper = spreadFor({ paper: p.enum({ label: 'Paper', default: 'warm', options: ['warm'] }) })({
  label: 'Paper', render: (ctx) => <Spread>{ctx.document.paper === 'warm' ? 'warm' : 'never'}</Spread>,
});
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: { paper: p.enum({ label: 'Paper', default: 'warm', options: ['warm', 'white'] }) },
  // @ts-expect-error
  spreads: { paper } });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: { paper: p.number({ label: 'Paper', default: 1 }) }, spreads: ({ spread }) => ({ paper,
  b: spread({ label: 'B', render: () => <Spread /> }) }) });
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: { paper: p.enum({ label: 'Paper', default: 'warm', options: ['warm'] }) },
  spreads: { paper } });

const route = {
  zoom: p.number({ label: 'Zoom', default: 1 }),
  size: p.enum({ label: 'Size', default: 'small', options: ['small', 'large'] }),
  note: p.string({ label: 'Note', default: '' }),
};
const doc = { paper: p.enum({ label: 'Paper', default: 'warm', options: ['warm', 'white'] }) };
// Custom editors typed from the element's parameters, the IDs the editor owns, and the document parameters.
function Good({ values, set, Control, document }: ElementEditorProps<typeof route, 'zoom' | 'size', typeof doc>) {
  const z: number = values.zoom;
  const paper: 'warm' | 'white' = document.paper;
  set({ zoom: z + 1, size: 'large' });
  // @ts-expect-error
  set({ zoon: 2 });
  // @ts-expect-error
  set({ zoom: 'x' });
  // @ts-expect-error
  set({ size: 'huge' });
  // @ts-expect-error
  set({ note: 'x' });
  // @ts-expect-error
  const a = <Control parameter="note" />;
  // @ts-expect-error
  const b = <Control parameter="zoon" />;
  return <div>{paper}{a}{b}<Control parameter="zoom" /></div>;
}
// Typed for a parameter the element's editor does not list.
function Wrong({ Control }: ElementEditorProps<typeof route, 'note'>) { return <Control parameter="note" />; }
// Untyped props stay compatible with every declaration.
function Broad({ values, set, Control }: ElementEditorProps) { set({ anything: 1 }); return <Control parameter={String(values.x)} />; }
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: doc, spreads: ({ spread }) => ({
  a: spread({ label: 'A', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom', 'size'], component: Good } } }, render: () => <Spread /> }),
  b: spread({ label: 'B', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom', 'size'], component: Broad } } }, render: () => <Spread /> }),
  // @ts-expect-error
  c: spread({ label: 'C', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom'], component: Wrong } } }, render: () => <Spread /> }),
  // An inline editor can be annotated too; it is then checked against the declaration like a separate one.
  d: spread({ label: 'D', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom'],
    component: ({ values, set }: ElementEditorProps<typeof route, 'zoom'>) => {
      // @ts-expect-error
      set({ size: 'large' });
      set({ zoom: values.zoom + 1 });
      return null;
    } } } }, render: () => <Spread /> }),
}) });

// A plain-object spread passes the template's document parameters to its editors too, so an editor typed with them
// compiles there as it does in the builder.
function PaperEditor({ document }: ElementEditorProps<typeof route, 'zoom', typeof doc>) {
  const paper: 'warm' | 'white' = document.paper;
  return paper;
}
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: doc, spreads: {
  a: { label: 'A', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom'], component: PaperEditor } } }, render: () => <Spread /> },
} });
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: doc, spreads: ({ spread }) => ({
  a: spread({ label: 'A', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom'], component: PaperEditor } } }, render: () => <Spread /> }),
}) });
// ...and an editor that reads a document parameter the template does not declare fails in both forms.
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: {
  a: { label: 'A', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom'], component: PaperEditor } } }, render: () => <Spread /> },
} });
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  // @ts-expect-error
  a: spread({ label: 'A', elements: { e: { label: 'E', parameters: route, editor: { parameters: ['zoom'], component: PaperEditor } } }, render: () => <Spread /> }),
}) });

// Layout families: a layout may only join a family the template declares, through the builder or a plain object.
const GridPicker = ({ variants, current, choose, find }: LayoutPickerProps) =>
  <div>{variants.map(({ id, label }) => <button key={id} aria-pressed={id === current} onClick={() => choose(find({ size: label }) ?? id)}>{label}</button>)}</div>;
defineTemplate({ id: 't', version: '1', contract: 1, format, requires: ['layout-families'],
  layoutFamilies: { grid: { label: 'Photo grid', picker: { label: 'Grid size', component: GridPicker } } },
  spreads: ({ spread }) => ({
    four: spread({ label: '2×2', family: 'grid', variant: { size: '2x2' }, render: () => <Spread /> }),
    nine: spread({ label: '3×3', family: 'grid', variant: { size: '3x3' }, render: () => <Spread /> }),
  }) });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, layoutFamilies: { grid: { label: 'Photo grid' } },
  spreads: ({ spread }) => ({
    four: spread({ label: '2×2', family: 'grid', render: () => <Spread /> }),
    nine: spread({ label: '3×3', family: 'grids', render: () => <Spread /> }),
  }) });
defineTemplate({ id: 't', version: '1', contract: 1, format, layoutFamilies: { grid: { label: 'Photo grid' } }, spreads: {
  four: { label: '2×2', family: 'grid', render: () => <Spread /> },
  nine: { label: '3×3', family: 'grid', render: () => <Spread /> },
} });
defineTemplate({ id: 't', version: '1', contract: 1, format, layoutFamilies: { grid: { label: 'Photo grid' } }, spreads: {
  // TypeScript reports the record at its first entry.
  // @ts-expect-error
  four: { label: '2×2', family: 'grid', render: () => <Spread /> },
  nine: { label: '3×3', family: 'grids', render: () => <Spread /> },
} });
// A picker may instead be the app's own choice by one tag: plain data. A component does not stand beside a `choice`:
// ImageFlow 1.0 requires exactly one of the two. It goes with `choices`, with one axis for a single tag.
defineTemplate({ id: 't', version: '1', contract: 1, format,
  layoutFamilies: { grid: { label: 'Photo grid', picker: { label: 'Grid size', choice: { tag: 'size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } } } } },
  spreads: ({ spread }) => ({
    four: spread({ label: '2×2', family: 'grid', variant: { size: '2x2' }, render: () => <Spread /> }),
    nine: spread({ label: '3×3', family: 'grid', variant: { size: '3x3' }, render: () => <Spread /> }),
  }) });
defineTemplate({ id: 't', version: '1', contract: 1, format,
  // @ts-expect-error
  layoutFamilies: { grid: { label: 'Photo grid', picker: { choice: { tag: 'size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } }, component: GridPicker } } },
  spreads: ({ spread }) => ({
    four: spread({ label: '2×2', family: 'grid', variant: { size: '2x2' }, render: () => <Spread /> }),
    nine: spread({ label: '3×3', family: 'grid', variant: { size: '3x3' }, render: () => <Spread /> }),
  }) });
defineTemplate({ id: 't', version: '1', contract: 1, format,
  layoutFamilies: { grid: { label: 'Photo grid', picker: { component: GridPicker, choices: [{ tag: 'size', label: 'Grid size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } }] } } },
  spreads: ({ spread }) => ({
    four: spread({ label: '2×2', family: 'grid', variant: { size: '2x2' }, render: () => <Spread /> }),
    nine: spread({ label: '3×3', family: 'grid', variant: { size: '3x3' }, render: () => <Spread /> }),
  }) });
defineTemplate({ id: 't', version: '1', contract: 1, format,
  // @ts-expect-error
  layoutFamilies: { grid: { label: 'Photo grid', picker: { choice: { tag: 'size', options: { a: 1 } } } } },
  spreads: ({ spread }) => ({ four: spread({ label: '2×2', family: 'grid', render: () => <Spread /> }) }) });
// `choices` draws one app-chosen control per tag; a template using it lists 'layout-family-choices' in `requires`.
defineTemplate({ id: 't', version: '1', contract: 1, format, requires: ['layout-family-choices'],
  layoutFamilies: { grid: { label: 'Photo grid', picker: { choices: [
    { tag: 'size', label: 'Size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } },
    { tag: 'style', label: 'Style', options: { plain: 'Plain', framed: 'Framed' } },
  ] } } },
  spreads: ({ spread }) => ({
    four: spread({ label: '2×2', family: 'grid', variant: { size: '2x2', style: 'plain' }, render: () => <Spread /> }),
    nine: spread({ label: '3×3', family: 'grid', variant: { size: '3x3', style: 'plain' }, render: () => <Spread /> }),
  }) });
// A picker has one set of axes: not a choice with choices. A component may go with `choices` (it then needs no `requires`:
// a 1.0 build ignores the key and draws the component).
defineTemplate({ id: 't', version: '1', contract: 1, format,
  layoutFamilies: { grid: { label: 'Photo grid', picker: { component: GridPicker, choices: [
    { tag: 'size', label: 'Size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } },
    { tag: 'style', label: 'Style', options: { plain: 'Plain', framed: 'Framed' } },
  ] } } },
  spreads: ({ spread }) => ({
    four: spread({ label: '2×2', family: 'grid', variant: { size: '2x2', style: 'plain' }, render: () => <Spread /> }),
    nine: spread({ label: '3×3', family: 'grid', variant: { size: '3x3', style: 'plain' }, render: () => <Spread /> }),
  }) });
defineTemplate({ id: 't', version: '1', contract: 1, format,
  // @ts-expect-error
  layoutFamilies: { grid: { label: 'Photo grid', picker: { choices: [{ tag: 'size', label: 'Size', options: {} }], choice: { tag: 'size', options: {} } } } },
  spreads: ({ spread }) => ({ four: spread({ label: '2×2', family: 'grid', render: () => <Spread /> }) }) });
// Every axis names its control, and its options are strings.
defineTemplate({ id: 't', version: '1', contract: 1, format,
  // @ts-expect-error
  layoutFamilies: { grid: { label: 'Photo grid', picker: { choices: [{ tag: 'size', options: { a: 'A' } }] } } },
  spreads: ({ spread }) => ({ four: spread({ label: '2×2', family: 'grid', render: () => <Spread /> }) }) });
defineTemplate({ id: 't', version: '1', contract: 1, format,
  // @ts-expect-error
  layoutFamilies: { grid: { label: 'Photo grid', picker: { choices: [{ tag: 'size', label: 'Size', options: { a: 1 } }] } } },
  spreads: ({ spread }) => ({ four: spread({ label: '2×2', family: 'grid', render: () => <Spread /> }) }) });
// Without layoutFamilies, no family can be named.
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  four: spread({ label: '2×2', family: 'grid', render: () => <Spread /> }),
}) });
// A picker is a component of LayoutPickerProps, and tags are strings, numbers or booleans.
defineTemplate({ id: 't', version: '1', contract: 1, format,
  // @ts-expect-error
  layoutFamilies: { grid: { label: 'Photo grid', picker: { component: (props: { values: string[] }) => props.values.length } } },
  spreads: { four: { label: '2×2', family: 'grid', render: () => <Spread /> } } });
defineTemplate({ id: 't', version: '1', contract: 1, format, layoutFamilies: { grid: { label: 'Photo grid' } }, spreads: ({ spread }) => ({
  // @ts-expect-error
  four: spread({ label: '2×2', family: 'grid', variant: { size: [2, 2] }, render: () => <Spread /> }),
}) });

// An element editor may also edit layout (spread) parameters it lists in `spread`; only declared ones are allowed.
const stamp = { show: p.boolean({ label: 'Show', default: true }) };
const caption = { caption: p.string({ label: 'Caption', default: '' }) };
const StampEditor = ({ Control }: import('imageflow').ElementEditorProps) =>
  <div><Control parameter="show" /><Control parameter="caption" scope="spread" /></div>;
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  a: spread({ label: 'A', parameters: caption, render: () => <Spread />,
    elements: { stamp: { label: 'Stamp', parameters: stamp, editor: { parameters: ['show'], spread: ['caption'], component: StampEditor } } } }),
  b: spread({ label: 'B', parameters: caption, render: () => <Spread />,
    // @ts-expect-error
    elements: { stamp: { label: 'Stamp', parameters: stamp, editor: { parameters: ['show'], spread: ['captoin'], component: StampEditor } } } }),
}) });
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: {
  a: { label: 'A', parameters: caption, render: () => <Spread />,
    elements: { stamp: { label: 'Stamp', parameters: stamp, editor: { parameters: ['show'], spread: ['caption'], component: StampEditor } } } },
} });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: {
  a: { label: 'A', parameters: caption, render: () => <Spread />,
    elements: { stamp: { label: 'Stamp', parameters: stamp, editor: { parameters: ['show'], spread: ['captoin'], component: StampEditor } } } },
} });

// Typed scoped editors keep each schema and ownership list separate, even for a shared parameter ID.
const scopedLayout = { zoom: p.string({ label: 'Zoom label', default: '' }), title: p.string({ label: 'Title', default: '' }) };
function Scoped({ values, spread, set, setSpread, Control }: ElementEditorProps<typeof route, 'zoom', typeof doc, typeof scopedLayout, 'zoom'>) {
  set({ zoom: values.zoom + 1 });
  setSpread({ zoom: spread.zoom.toUpperCase() });
  const title: string = spread.title;
  // @ts-expect-error
  set({ zoom: 'x' });
  // @ts-expect-error
  setSpread({ zoom: 2 });
  // @ts-expect-error
  setSpread({ title: 'unowned' });
  // @ts-expect-error
  setSpread({ zoon: 'typo' });
  // @ts-expect-error
  const unowned = <Control parameter="title" scope="spread" />;
  // @ts-expect-error
  const wrongScope = <Control parameter="size" scope="spread" />;
  return <div>{title}{unowned}{wrongScope}<Control parameter="zoom" /><Control parameter="zoom" scope="spread" /></div>;
}
function SpreadOnly({ set, setSpread, Control }: ElementEditorProps<{}, never, typeof doc, typeof scopedLayout, 'zoom'>) {
  // @ts-expect-error
  set({ zoom: 1 });
  setSpread({ zoom: 'label' });
  // @ts-expect-error
  const wrongScope = <Control parameter="zoom" />;
  return <div>{wrongScope}<Control parameter="zoom" scope="spread" /></div>;
}
function NoSpread({ setSpread }: ElementEditorProps<typeof route, 'zoom', typeof doc, typeof scopedLayout, never>) {
  // @ts-expect-error
  setSpread({ zoom: 'unowned' });
  return null;
}
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: doc, spreads: ({ spread }) => ({
  a: spread({ label: 'A', parameters: scopedLayout, elements: { e: { label: 'E', parameters: route,
    editor: { parameters: ['zoom'], spread: ['zoom'], component: Scoped } } }, render: () => <Spread /> }),
  b: spread({ label: 'B', parameters: scopedLayout, elements: { e: { label: 'E',
    editor: { parameters: [], spread: ['zoom'], component: SpreadOnly } } }, render: () => <Spread /> }),
  c: spread({ label: 'C', parameters: scopedLayout, elements: { e: { label: 'E', parameters: route,
    // @ts-expect-error
    editor: { parameters: ['zoom'], spread: ['title'], component: Scoped } } }, render: () => <Spread /> }),
  d: spread({ label: 'D', parameters: scopedLayout, elements: { e: { label: 'E', parameters: route,
    // @ts-expect-error
    editor: { parameters: ['zoom'], component: Scoped } } }, render: () => <Spread /> }),
}) });
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: doc, spreads: {
  a: { label: 'A', parameters: scopedLayout, elements: { e: { label: 'E', parameters: route,
    editor: { parameters: ['zoom'], spread: ['zoom'], component: Scoped } } }, render: () => <Spread /> },
} });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: doc, spreads: {
  a: { label: 'A', parameters: scopedLayout, elements: { e: { label: 'E', parameters: route,
    editor: { parameters: ['zoom'], spread: ['title'], component: Scoped } } }, render: () => <Spread /> },
} });
// Opening spreads name declared layouts and set parameters with plain values, with spreads as a function or a record.
defineTemplate({ id: 't', version: '1', contract: 1, format, requires: ['opening-spreads'],
  spreads: ({ spread }) => ({ a: spread({ label: 'A', parameters: foo, render: () => <Spread /> }) }),
  openingSpreads: [{ layout: 'a', params: { foo: 'x' } }, { layout: 'a' }] });
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported },
  openingSpreads: [{ layout: 'a' }] });
// A layout that is not declared is reported, in either form.
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({ a: spread({ label: 'A', render: () => <Spread /> }) }),
  openingSpreads: [{ layout: 'b' }] });
// @ts-expect-error
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported }, openingSpreads: [{ layout: 'b' }] });
// Parameter values are strings, numbers or booleans.
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported },
  // @ts-expect-error
  openingSpreads: [{ layout: 'a', params: { foo: ['x'] } }] });

// Document editors are typed from the document parameters and the IDs they own, and read the spread's context.
const calendarDocument = { marked: p.string({ label: 'Marked', default: '' }), first: p.date({ label: 'First', default: '2027-01-01' }) };
function Days({ values, set, context, Control }: DocumentEditorProps<typeof calendarDocument, 'marked'>) {
  // `values` holds only the editor's own parameters; other settings come from the context.
  // @ts-expect-error
  values.first;
  const first: string = context.document.first + values.marked;
  const page: number | undefined = context.pageNumbers.number;
  const month: string = context.document.first;
  const anchors = context.book.anchors('month');
  set({ marked: first + month + anchors.length + page });
  // @ts-expect-error
  set({ first: '2027-02-01' });
  // @ts-expect-error
  set({ marked: 3 });
  // @ts-expect-error
  const a = <Control parameter="first" />;
  return <div>{a}<Control parameter="marked" />{context.spread}{context.layout}</div>;
}
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: calendarDocument,
  editors: { days: { label: 'Days', parameters: ['marked'], component: Days } },
  spreads: ({ spread }) => ({ a: spread({ label: 'A', render: (ctx) => <Spread><ol {...ctx.edit('document.marked')} /></Spread> }) }) });
// Element editors read the same context.
function WithContext({ context }: ElementEditorProps<typeof route, 'zoom'>) { return <div>{context.pageNumbers.left}{context.formatId}</div>; }

// Enum maps infer saved values from their keys, with the same checks as array options.
const languageMap = p.enum({ label: 'Language', options: { en: 'English', de: 'Deutsch' }, default: 'en' });
const languageValue: 'en' | 'de' = languageMap.default;
// @ts-expect-error unknown default
p.enum({ label: 'Language', options: { en: 'English' }, default: 'fr' });
// @ts-expect-error labels belong in the map
p.enum({ label: 'Language', options: { en: 'English' }, default: 'en', labels: { en: 'English' } });

// Number-like object keys normalize to string saved values, whether or not the keys are quoted.
const numericEnum = p.enum({ label: 'Year', options: { 2024: 'This year', 10: 'Ten', older: 'Older' }, default: '2024' });
const numericEnumValue: '2024' | '10' | 'older' = numericEnum.default;
// @ts-expect-error defaults remain string saved values
p.enum({ label: 'Year', options: { 2024: 'This year' }, default: 2024 });
// @ts-expect-error missing numeric key
p.enum({ label: 'Year', options: { 2024: 'This year' }, default: '2025' });

// #102: editors shown on the page. `presentation` is typed, and editors read where they are shown.
function OnPage({ presentation, values }: ElementEditorProps<typeof route, 'zoom'>) {
  const where: 'inline' | 'dialog' = presentation;
  return <div>{where}{values.zoom}</div>;
}
function DaysOnPage({ presentation }: DocumentEditorProps<typeof calendarDocument, 'marked'>) { return <div>{presentation === 'inline' ? 'page' : 'panel'}</div>; }
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: calendarDocument,
  editors: { days: { parameters: ['marked'], component: DaysOnPage, presentation: 'inline' } },
  spreads: ({ spread }) => ({ a: spread({ label: 'A', elements: { e: { label: 'E', parameters: route,
    editor: { parameters: ['zoom'], component: OnPage, presentation: 'inline' } } }, render: () => <Spread /> }) }) });
defineTemplate({ id: 't', version: '1', contract: 1, format, parameters: calendarDocument,
  // @ts-expect-error only the panel and the page
  editors: { days: { parameters: ['marked'], component: DaysOnPage, presentation: 'sidebar' } },
  spreads: ({ spread }) => ({ a: spread({ label: 'A', render: () => <Spread /> }) }) });

// Inline plain text is additive; only string paths and the supported presentation are accepted.
defineTemplate({ id: 'inline-text', version: '1', contract: 1, format,
  spreads: ({ spread }) => ({ title: spread({ label: 'Title', parameters: { heading: p.string({ label: 'Heading', default: '' }), count: p.integer({ label: 'Count', default: 1 }) },
    render: (ctx) => <Spread>
      <ctx.Text parameter="heading" presentation="inline" />
      {/* @ts-expect-error string parameters only */}
      <ctx.Text parameter="count" presentation="inline" />
      <ctx.Text parameter="heading" presentation="dialog" />
      <ctx.Text parameter="heading" presentation="inline" paragraphs />
      <ctx.Text parameter="heading" presentation="inline" paragraphs as="blockquote" />
      {/* @ts-expect-error paragraphs renders <p> children, so only container tags are accepted */}
      <ctx.Text parameter="heading" presentation="inline" paragraphs as="p" />
      {/* @ts-expect-error 'inline' or 'dialog', as for editors */}
      <ctx.Text parameter="heading" presentation="popover" />
    </Spread> }) }) });

// A photo's caption is marked by its photo box (UI-019): only this layout's photo boxes are accepted.
defineTemplate({ id: 'inline-caption', version: '1', contract: 1, format,
  spreads: ({ spread }) => ({ photo: spread({ label: 'Photo', boxes: { hero: box.photo('Hero'), story: box.markdown('Story') },
    render: (ctx) => <Spread>
      <ctx.Caption box="hero" as="figcaption" placeholder="Where was this?" className="caption" />
      {/* @ts-expect-error photo boxes only */}
      <ctx.Caption box="story" />
      {/* @ts-expect-error boxes this layout declares */}
      <ctx.Caption box="other" />
    </Spread> }) }) });

// List parameters (#115): `render` reads an array of items with their `id` and every field typed.
const tracks = p.list({ label: 'Tracks', max: 12, item: {
  track: p.file({ label: 'GPX track', accept: ['.gpx'] }),
  colour: p.color({ label: 'Colour', default: '#c0392b' }),
  width: p.number({ label: 'Width', default: 1 }),
}, default: [{ colour: '#000000' }] });
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  map: spread({
    label: 'Map',
    elements: { map: { label: 'Map', parameters: { tracks }, controls: ['tracks'] } },
    render: (ctx) => <Spread>{ctx.elements.map.params.tracks.map((item) => <i key={item.id}>{item.track.length + item.width}{item.colour}</i>)}</Spread>,
  }),
}) });
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  map: spread({
    label: 'Map',
    elements: { map: { label: 'Map', parameters: { tracks } } },
    // @ts-expect-error
    render: (ctx) => <Spread>{ctx.elements.map.params.tracks[0].label}</Spread>,
  }),
}) });
// Item fields are checked like parameters, and default items only name declared fields.
// @ts-expect-error
p.list({ label: 'L', item: { name: p.string({ label: 'Name', default: '', mutliline: true }) } });
// @ts-expect-error
p.list({ label: 'L', item: { name: p.string({ label: 'Name', default: '' }) }, default: [{ title: 'x' }] });
// Default items take each field's value type, including only an enum's declared options.
// @ts-expect-error a string for a number field
p.list({ label: 'Rows', item: { count: p.number({ label: 'Count', default: 0 }) }, default: [{ count: 'wrong' }] });
// @ts-expect-error not one of the enum's options
p.list({ label: 'Rows', item: { side: p.enum({ label: 'Side', options: ['left', 'right'], default: 'left' }) }, default: [{ side: 'up' }] });
// @ts-expect-error a number for a string field
p.list({ label: 'Rows', item: { name: p.string({ label: 'Name', default: '' }) }, default: [{ id: 'a', name: 3 }] });
p.list({ label: 'Rows', item: { side: p.enum({ label: 'Side', options: ['left', 'right'], default: 'left' }),
  count: p.number({ label: 'Count', default: 0 }) }, default: [{ id: 'a', side: 'right' }, { count: 2 }] });
p.list({ label: 'Rows', item: { side: p.enum({ label: 'Side', options: { l: 'Left', r: 'Right' }, default: 'l' }) },
  default: [{ side: 'r' }] });
// An editor can show one field of one item.
function TrackEditor({ values, Control }: ElementEditorProps<{ tracks: typeof tracks }, 'tracks'>) {
  return <>{values.tracks.map((item) => <Control key={item.id} parameter="tracks" itemId={item.id} field="track" />)}</>;
}
void TrackEditor;
// `itemId` and `field` go together, name a declared item field, and only lists take them.
function WrongItemControls({ Control }: ElementEditorProps<{ tracks: typeof tracks; zoom: ReturnType<typeof p.number<{ label: 'Z'; default: 1 }>> }, 'tracks' | 'zoom'>) {
  return <>
    {/* @ts-expect-error */}
    <Control parameter="tracks" itemId="a" field="trak" />
    {/* @ts-expect-error */}
    <Control parameter="tracks" field="track" />
    {/* @ts-expect-error */}
    <Control parameter="zoom" itemId="a" field="track" />
    <Control parameter="tracks" />
    <Control parameter="zoom" />
  </>;
}
void WrongItemControls;
// Without declaration types, a list's value is an array of items.
const untyped = (values: import('imageflow').Values) => Array.isArray(values.tracks) ? values.tracks.map((item) => item.id) : [];
void untyped;
// PhotoBox render callbacks: `box.params` is typed per box, and a shared callback fails on a box without its parameters.
const tilted = (photo: PhotoRender, state: PhotoBoxState<string, { tilt: number }>) =>
  <img src={photo.src} alt={photo.alt} style={{ ...photo.style, rotate: state.params.tilt + 'deg' }} />;
defineTemplate({ id: 't', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  a: spread({
    label: 'A',
    boxes: { hero: box.photo('Hero', { tilt: p.number({ label: 'Tilt', default: 0, min: -10, max: 10 }) }), plain: box.photo('Plain') },
    render: (ctx) => <Spread>
      <ctx.PhotoBox id="hero">{tilted}</ctx.PhotoBox>
      <ctx.PhotoBox id="hero">{(photo, state) => <svg><image href={photo.src} {...photo.image} opacity={state.params.tilt} /></svg>}</ctx.PhotoBox>
      {/* @ts-expect-error */}
      <ctx.PhotoBox id="plain">{tilted}</ctx.PhotoBox>
      {/* @ts-expect-error */}
      <ctx.PhotoBox id="plain">{(_photo, state) => state.params.tilt}</ctx.PhotoBox>
    </Spread>,
  }),
}) });
// A template's own preview image is a path to a file in the template folder.
defineTemplate({ id: 'preview', version: '1', contract: 1, format, preview: './preview.jpg',
  spreads: ({ spread }) => ({ a: spread({ label: 'A', render: () => <Spread /> }) }) });
// @ts-expect-error a path, not an imported image or a list
defineTemplate({ id: 'preview', version: '1', contract: 1, format, preview: ['./preview.jpg'],
  spreads: ({ spread }) => ({ a: spread({ label: 'A', render: () => <Spread /> }) }) });

// `Choice`: the app's segmented control, typed by its option values (the layout-families.md examples).
export function GridSizePicker({ variants, current, choose, readOnly }: LayoutPickerProps) {
  return <Choice label="Grid size" hideLabel value={current} onChange={choose} disabled={readOnly}
    options={variants.map(({ id, variant }) => ({ value: id, label: String(variant.size) }))} />;
}
export function StagePicker({ variants, current, choose, find, readOnly }: LayoutPickerProps) {
  const { kind = 'cycling', photos = 1 } = variants.find(({ id }) => id === current)?.variant ?? {};
  const option = (label: string, tags: VariantTags) => ({ label, value: tags.kind ?? tags.photos, disabled: !find({ kind, photos, ...tags }) });
  return <>
    <Choice label="Stage type" value={kind} disabled={readOnly}
      options={[option('Cycling', { kind: 'cycling' }), option('Stay', { kind: 'stay' })]}
      onChange={(value) => choose(find({ kind: value, photos })!)} />
    <Choice label="Facing photos" value={photos} disabled={readOnly}
      options={[option('Full-page photo', { photos: 1 }), option('Two photos', { photos: 2 })]}
      onChange={(value) => choose(find({ kind, photos: value })!)} />
  </>;
}
// @ts-expect-error An option's value must have the type of the choice's value.
export const mismatched = <Choice label="Size" value={1} options={[{ value: 'a', label: 'A' }]} onChange={() => {}} />;
// @ts-expect-error Every choice is named for assistive technology, even when the label is hidden.
export const unnamed = <Choice value="a" options={[{ value: 'a', label: 'A' }]} onChange={() => {}} />;

// Page builders infer exactly the same parameter and box types as spread builders.
defineTemplate({ id: 'page-builder', version: '1', contract: 1, format,
  spreads: ({ page }) => ({ photo: page({ label: 'Photo page', sides: ['right'],
    parameters: { title: p.string({ label: 'Title', default: '' }) },
    boxes: { hero: { type: 'photo', label: 'Hero' } },
    render: (ctx) => {
      const title: string = ctx.params.title;
      const side: 'left' | 'right' | 'page' = ctx.side;
      // @ts-expect-error page builders reject box IDs the layout does not declare
      const unknown = <ctx.PhotoBox id="missing" />;
      // @ts-expect-error A page layout has no spread: this throws when the page is drawn.
      ctx.geometry.spread();
      // @ts-expect-error Nor one with an area.
      ctx.geometry.spread('bleed');
      // A layout that looks at its side first may name it, and helpers shared with spread layouts still take it.
      const named = ctx.side === 'left' ? ctx.geometry.page('left', 'safe') : ctx.geometry.page('safe');
      const shared = (geometry: BoundGeometry, context: RenderContext) => geometry.inset(geometry.page(), 5);
      shared(ctx.geometry, ctx);
      return <Page><ctx.PhotoBox id="hero" rect={named} /></Page>;
    },
  }) }),
});

defineTemplate({ id: 'page-opening', version: '1', contract: 1, format,
  spreads: ({ page }) => ({ photo: page({ label: 'Photo', render: () => null }) }),
  openingSpreads: [{ pages: { left: { layout: 'photo' }, right: {} } }] });
// @ts-expect-error Opening page layouts must be declared.
defineTemplate({ id: 'page-opening', version: '1', contract: 1, format,
  spreads: ({ page }) => ({ photo: page({ label: 'Photo', render: () => null }) }),
  openingSpreads: [{ pages: { left: { layout: 'missing' } } }] });

// Compositions read typed document settings, and boxes must name declared compositions (Markdown boxes only).
defineTemplate({ id: 'composed', version: '1', contract: 1, format,
  parameters: { language: p.enum({ label: 'Language', default: 'en', options: ['en', 'de'] }) },
  compositions: {
    story: ({ blocks, meta, document }) => {
      const language: 'en' | 'de' = document.language;
      return <>{language}{String(meta.title ?? '')}{blocks.map((block) => block.node)}</>;
    },
  },
  spreads: ({ spread }) => ({
    a: spread({ label: 'A', boxes: { body: box.markdown('Story', { composition: 'story' }) }, render: () => <Spread /> }),
    b: spread({ label: 'B', boxes: { body: { type: 'markdown', label: 'Story', composition: 'story' } }, render: () => <Spread /> }),
    c: spread({ label: 'C', boxes: { body: box.markdown('Story') }, render: () => <Spread /> }),
  }),
});
// @ts-expect-error A box cannot name a composition the template does not declare.
defineTemplate({ id: 'composed-missing', version: '1', contract: 1, format,
  compositions: { story: ({ blocks }) => blocks.map((block) => block.node) },
  spreads: ({ spread }) => ({
    a: spread({ label: 'A', boxes: { body: box.markdown('Story', { composition: 'missing' }) }, render: () => <Spread /> }),
  }),
});
defineTemplate({ id: 'composed-photo', version: '1', contract: 1, format,
  compositions: { story: ({ blocks }) => blocks.map((block) => block.node) },
  spreads: ({ spread }) => ({
    // @ts-expect-error Only Markdown boxes name a composition.
    a: spread({ label: 'A', boxes: { hero: { type: 'photo', label: 'Hero', composition: 'story' } }, render: () => <Spread /> }),
  }),
});

// The book's language (API-024): declared once on the template, overridden per part with `lang`.
defineTemplate({ id: 'language', version: '1', contract: 1, format, language: 'de-CH',
  parameters: { title: p.string({ label: 'Title', default: '' }) },
  spreads: ({ spread, page }) => ({
    a: spread({ label: 'A', boxes: { hero: box.photo('Hero'), story: box.markdown('Story') }, elements: { grid: { label: 'Grid' } },
      render: (ctx) => <Spread lang="de">
        <ctx.MarkdownBox id="story" lang="de-CH" />
        <ctx.Element id="grid" lang="en" />
        <ctx.Text parameter="document.title" lang="fr" />
        <ctx.Caption box="hero" lang="it" />
      </Spread> }),
    b: page({ label: 'B', render: () => <Page lang="en-GB" /> }),
  }) });
// @ts-expect-error A language is a tag string, not a list.
defineTemplate({ id: 'languages', version: '1', contract: 1, format, language: ['de', 'en'], spreads: { a: imported } });

// Removed before 1.0.0: a single end page is a page layout restricted to its side, and print formats have no font policy.
defineTemplate({ id: 'ends', version: '1', contract: 1, format, spreads: ({ spread, page }) => ({
  // @ts-expect-error span: 'right' was removed.
  a: spread({ label: 'A', span: 'right', render: () => <Spread /> }),
  // @ts-expect-error span: 'left' was removed.
  b: spread({ label: 'B', span: 'left', render: () => <Spread /> }),
  c: page({ label: 'C', sides: ['right'], render: () => <Page /> }),
}) });
// @ts-expect-error output.fonts was removed.
printFormat({ label: 'F', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), pageCount: { min: 2, max: 20, step: 2 }, output: { fonts: { allowType3: false, allowSystemFonts: false } } });

// Photo sets (#423): a set's items are drawn one by one by their key, `item` only on a set, and its parameters are
// named by the item's key.
defineTemplate({ id: 'sets', version: '1', contract: 1, format, spreads: ({ spread, page }) => ({
  a: spread({ label: 'A', boxes: { hero: box.photo('Hero', caption), phones: box.photoSet('Phone photos', { min: 0, max: 60, parameters: caption }) },
    credits: (ctx) => ctx.boxes.phones.items.flatMap((item) => item.photo?.credit ? [{ id: item.id, text: item.photo.credit }] : []),
    render: (ctx) => <Spread>
      {ctx.boxes.phones.items.map((item) => <div key={item.id} {...ctx.edit(`boxes.${item.id}.caption`)}>
        <ctx.PhotoBox id="phones" item={item.id}>{(photo, state) => <img src={photo.src} alt={state.id + state.params.caption} />}</ctx.PhotoBox>
        <ctx.Caption box="phones" item={item.id} />
        <ctx.Text parameter={`boxes.${item.id}.caption`} />
        {item.params.caption.toUpperCase()}
      </div>)}
      <ctx.PhotoSetTarget id="phones" rect={{ x: 0, y: 0, width: 10, height: 10 }} />
      <ctx.PhotoBox id="hero" />
      <ctx.Caption box="hero" />
      {/* @ts-expect-error A set needs the item to draw. */}
      <ctx.PhotoBox id="phones" />
      {/* @ts-expect-error A photo box has no items. */}
      <ctx.PhotoBox id="hero" item="x" />
      {/* @ts-expect-error A set needs the item whose caption it shows. */}
      <ctx.Caption box="phones" />
      {/* @ts-expect-error Only a set takes photos there. */}
      <ctx.PhotoSetTarget id="hero" />
      {/* @ts-expect-error A set has items, not parameters of its own. */}
      {ctx.boxes.phones.params}
    </Spread> }),
  b: page({ label: 'B', boxes: { phones: box.photoSet('Phone photos', { max: 36 }) }, render: () => <Page /> }),
  // @ts-expect-error A set has no flow order.
  c: spread({ label: 'C', boxes: { phones: { type: 'photoSet', label: 'Phones', flowOrder: 1 } }, render: () => <Spread /> }),
  // @ts-expect-error A set's controls name its own parameters.
  d: spread({ label: 'D', boxes: { phones: box.photoSet('Phones', { parameters: caption, controls: ['captoin'] }) }, render: () => <Spread /> }),
}) });
// A cover has no photo sets.
defineTemplate({ id: 'cover-sets', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported }, coverFormats: {},
  // @ts-expect-error
  coverLayouts: { front: { label: 'Front', boxes: { phones: { type: 'photoSet', label: 'Phones' } }, render: () => <div /> } } });

// Facing page layout: ctx.facing() returns measured boxes, elements and resolved parameters; geometry.mirror mirrors horizontally.
defineTemplate({ id: 'facing-types', version: '1', contract: 1, format, requires: ['facing-page'], spreads: ({ page }) => ({
  a: page({ label: 'A', boxes: { hero: box.photo('Hero') }, render: (ctx) => {
    const facing = ctx.facing();
    const layout: string | undefined = facing?.layout;
    const side: 'left' | 'right' | undefined = facing?.side;
    const boxRect = facing?.boxes.hero?.rect;
    const captionY: number | undefined = facing?.boxes.hero?.captionRect?.y;
    const mirrored = boxRect ? ctx.geometry.mirror(boxRect) : ctx.geometry.page();
    const elemRect = facing?.elements.map?.rect;
    void [layout, side, captionY, elemRect];
    return <Page><ctx.PhotoBox id="hero" rect={mirrored} /></Page>;
  } }),
}) });

// Cover Markdown boxes: a flap text with a composition, drawn with ctx.MarkdownBox; no flow order on the cover.
defineTemplate({ id: 'cover-text', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported }, coverFormats: {},
  compositions: { flap: ({ blocks }) => blocks.map((block) => block.node) },
  coverLayouts: { jacket: { label: 'Jacket', boxes: { frontFlap: { type: 'markdown', label: 'Front flap text', composition: 'flap' } },
    render: (ctx) => {
      const cover: true | undefined = ctx.book.texts[0]?.boxes[0]?.cover;
      void cover;
      return <ctx.MarkdownBox id="frontFlap" rect={{ x: 0, y: 0, width: 80, height: 200 }} />;
    } } } });
defineTemplate({ id: 'cover-text-flow', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported }, coverFormats: {},
  // @ts-expect-error A cover text does not flow.
  coverLayouts: { jacket: { label: 'Jacket', boxes: { frontFlap: { type: 'markdown', label: 'Flap', flowOrder: 2 } }, render: () => <div /> } } });
// The box helper declares a cover Markdown box as well; a flap region may be missing (null or undefined).
defineTemplate({ id: 'cover-text-helper', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported }, coverFormats: {},
  coverLayouts: { jacket: { label: 'Jacket', boxes: { hero: box.photo('Wrap photo'), frontFlap: box.markdown('Front flap text') },
    render: (ctx) => {
      const flap = ctx.cover.safe.frontFlap;
      return <>{flap && <ctx.MarkdownBox id="frontFlap" rect={flap} />}<ctx.PhotoBox id="hero" rect={ctx.cover.sheet} /></>;
    } } } });
// The box helper's flow order, and a composition the template does not declare, are caught on the cover too.
defineTemplate({ id: 'cover-text-helper-flow', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported }, coverFormats: {},
  // @ts-expect-error A cover text does not flow, from the box helper either.
  coverLayouts: { jacket: { label: 'Jacket', boxes: { frontFlap: box.markdown('Flap', { flowOrder: 2 }) }, render: () => <div /> } } });
defineTemplate({ id: 'cover-text-composition', version: '1', contract: 1, format, parameters: foo, spreads: { a: imported }, coverFormats: {},
  compositions: { flap: ({ blocks }) => blocks.map((block) => block.node) },
  // @ts-expect-error The template declares no composition blurb.
  coverLayouts: { jacket: { label: 'Jacket', boxes: { frontFlap: box.markdown('Flap', { composition: 'blurb' }) }, render: () => <div /> } } });

// Memoize takes pure functions of primitive arguments and returns the same result type.
const parseGpx = memoize((text: string, tolerance: number) => ({ points: [[text.length, tolerance]] as [number, number][] }));
const parsedGpx: { points: [number, number][] } = parseGpx('track', 0.5);
const gpxPoint: number = parsedGpx.points[0][0];
void gpxPoint;
const limitedGpx = memoize((text: string) => text.length, { maxEntries: 16 });
const gpxLength: number = limitedGpx('track');
void gpxLength;
// @ts-expect-error memoize accepts primitive arguments only.
parseGpx({ text: 'track' }, 0.5);
// @ts-expect-error maxEntries is a number.
memoize((text: string) => text, { maxEntries: 'many' });

// `bar` names the declaring box's or element's own parameters, as `controls` does.
const fit = { fit: p.boolean({ label: 'Fit', default: true }), size: p.number({ label: 'Size', default: 1 }) };
defineTemplate({ id: 'bar-types', version: '1', contract: 1, format, spreads: ({ spread }) => ({
  ok: spread({ label: 'OK', boxes: {
    hero: box.photo('Hero', fit, { bar: ['size', 'fit'] }), text: box.markdown('Text', { parameters: fit, controls: ['fit', 'size'], bar: [] }),
    phones: box.photoSet('Phones', { parameters: fit, bar: ['fit'] }),
    plain: { type: 'photo', label: 'Plain', parameters: fit, bar: ['fit'] },
  }, elements: { stamp: { label: 'Stamp', parameters: fit, bar: ['fit'] } }, render: () => <Spread /> }),
  // @ts-expect-error A photo box's bar names its own parameters.
  a: spread({ label: 'A', boxes: { hero: box.photo('Hero', fit, { bar: ['fitt'] }) }, render: () => <Spread /> }),
  // @ts-expect-error So does a Markdown box's.
  b: spread({ label: 'B', boxes: { text: box.markdown('Text', { parameters: fit, bar: ['fitt'] }) }, render: () => <Spread /> }),
  // @ts-expect-error A set's bar names its own parameters.
  c: spread({ label: 'C', boxes: { phones: box.photoSet('Phones', { parameters: fit, bar: ['fitt'] }) }, render: () => <Spread /> }),
  // @ts-expect-error A box written as an object is checked the same.
  d: spread({ label: 'D', boxes: { hero: { type: 'photo', label: 'Hero', parameters: fit, bar: ['fitt'] } }, render: () => <Spread /> }),
  // @ts-expect-error An element's bar names its own parameters.
  e: spread({ label: 'E', elements: { stamp: { label: 'Stamp', parameters: fit, bar: ['fitt'] } }, render: () => <Spread /> }),
}) });
