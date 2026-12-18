// Choose photo grid variants with a picker: a component for the desktop app, with the same choices declared as axes.
import { box, Choice, defineTemplate, mm, p, printFormat, pt, Spread } from 'imageflow';
import type { LayoutPickerProps, RenderContext, VariantAxis } from 'imageflow';

const format = printFormat({
  label: 'Example · 20 × 20 cm', trim: { width: mm(200), height: mm(200) },
  bleed: { all: mm(3), binding: mm(0) }, safe: { all: mm(12), binding: mm(15) },
  ends: 'inside-covers', pageCount: { min: 2, max: 200, step: 2 }, output: { minTextSize: pt(7) },
});

// Every variant is an ordinary layout with fixed boxes. Shared IDs carry content between them: the 2×2 boxes sit in
// the upper left of the 3×3 grid, and `story` is the same Markdown box in every variant that has one.
const sizes = {
  '2x2': { columns: 2, ids: ['a', 'b', 'c', 'd'] },
  '3x3': { columns: 3, ids: ['a', 'b', 'e', 'c', 'd', 'f', 'g', 'h', 'i'] },
} as const;
type Size = keyof typeof sizes;
const photos = <const S extends Size>(size: S) => box.photos(sizes[size].ids, (_id, i) => 'Photo ' + (i + 1));
const parameters = { gap: p.number({ label: 'Gap', default: 4, min: 0, max: 12, step: 1, unit: 'mm' }) };
// The grid's cells on the right page, in the variant's size.
const cells = (ctx: Pick<RenderContext, 'geometry'> & { params: { gap: number } }, size: Size) => {
  const { columns } = sizes[size];
  return ctx.geometry.grid(ctx.geometry.page('right', 'safe'), { columns, rows: columns, columnGap: ctx.params.gap, rowGap: ctx.params.gap });
};
const story = { font: '10pt/1.45 serif' };

// The picker shows two choices, size and text box, and maps them to a variant by its tags. `Choice` is ImageFlow's own
// segmented control, so the picker matches the settings around it. There is no 3×3 grid with a text box: the picker
// disables that option and turns the text box off rather than offering a combination with no layout.
function GridPicker({ variants, current, choose, find, readOnly }: LayoutPickerProps) {
  const tags = variants.find(({ id }) => id === current)?.variant ?? {};
  const pick = (size: unknown, text: unknown) => {
    const id = find({ size: String(size), text: !!text }) ?? find({ size: String(size) });
    if (id) choose(id);
  };
  const textAvailable = !!find({ size: String(tags.size), text: true });
  return <>
    <Choice label="Grid size" value={String(tags.size)} disabled={readOnly} onChange={(size) => pick(size, tags.text)}
      options={Object.keys(sizes).map((size) => ({ value: size, label: size.replace('x', ' × ') }))} />
    <Choice label="Text box" value={!!tags.text} disabled={readOnly} onChange={(text) => pick(tags.size, text)}
      options={[{ value: false, label: 'Photos only' }, { value: true, label: 'With text', disabled: !textAvailable }]} />
  </>;
}

// The same two choices, declared as `choices`. ImageFlow's desktop app draws GridPicker, which disables the missing
// combination. An app that cannot run template components in its panel is to draw these axes instead and, for a
// combination no variant has (3×3 with text), to pick the closest variant; no such app exists yet. Declare the axes
// beside every component: a component alone would leave such an app with one variant. Write them as `choices`, not
// `choice`: ImageFlow 1.0 rejects a component beside a `choice`. `component` with `choices` needs no `requires`: a 1.0
// build ignores `choices` and draws the component, with a harmless warning that suggests renaming it to `choice`,
// which must not be followed.
const axes: VariantAxis[] = [
  { tag: 'size', label: 'Grid size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } },
  { tag: 'text', label: 'Text box', options: { false: 'Photos only', true: 'With text' } },
];

export default defineTemplate({
  id: 'example-layout-family', version: '1.0.0', contract: 1,
  format,
  layoutFamilies: { grid: { label: 'Photo grid', picker: { label: 'Photo grid', component: GridPicker, choices: axes } } },
  spreads: ({ spread }) => ({
    grid4: spread({
      label: 'Grid 2×2', family: 'grid', variant: { size: '2x2', text: false },
      parameters, boxes: photos('2x2'),
      render: (ctx) => <Spread>{sizes['2x2'].ids.map((id, i) => <ctx.PhotoBox key={id} id={id} rect={cells(ctx, '2x2')[i]} />)}</Spread>,
    }),
    grid4text: spread({
      label: 'Grid 2×2 with text', family: 'grid', variant: { size: '2x2', text: true },
      parameters, boxes: { ...photos('2x2'), story: box.markdown('Story') },
      render: (ctx) => <Spread>
        {sizes['2x2'].ids.map((id, i) => <ctx.PhotoBox key={id} id={id} rect={cells(ctx, '2x2')[i]} />)}
        <ctx.MarkdownBox id="story" rect={ctx.geometry.page('left', 'safe')} style={story} />
      </Spread>,
    }),
    grid9: spread({
      label: 'Grid 3×3', family: 'grid', variant: { size: '3x3', text: false },
      parameters, boxes: photos('3x3'),
      render: (ctx) => <Spread>{sizes['3x3'].ids.map((id, i) => <ctx.PhotoBox key={id} id={id} rect={cells(ctx, '3x3')[i]} />)}</Spread>,
    }),
  }),
});
