// Independent page layouts with inline formatted text and on-page photo captions.
import { box, defineTemplate, mm, p, Page, printFormat, pt, Spread } from 'imageflow';

const format = printFormat({
  label: 'Example · 20 × 20 cm',
  trim: { width: mm(200), height: mm(200) },
  bleed: { all: mm(3), binding: mm(0) },
  safe: { all: mm(12), binding: mm(15) },
  ends: 'inside-covers',
  pageCount: { min: 2, max: 200, step: 2 },
  output: { minTextSize: pt(7) },
});

const showCaption = p.boolean({ label: 'Show caption', default: true, shows: 'caption' });

export default defineTemplate({
  id: 'example-page-layouts', version: '1.0.0', contract: 1,
  format,
  parameters: { accent: p.color({ label: 'Accent colour', default: '#243b30' }) },
  // `spreads` holds every interior layout: `page()` for reusable single pages and `spread()` for two-page spreads.
  spreads: ({ spread, page }) => ({
    photoPage: page({
      label: 'Photo page',
      boxes: { hero: box.photo('Photo', { showCaption }) },
      render: (ctx) => {
        const safe = ctx.geometry.page('safe');
        // Page coordinates are local to this page (`ctx.side` is 'left' or 'right').
        const photo = { ...safe, height: safe.height - 12 };
        const caption = { ...safe, y: safe.y + safe.height - 8, height: 8 };
        return <Page>
          <ctx.PhotoBox id="hero" rect={photo} />
          {/* Edits the photo's own caption directly on the page while `showCaption` is on. */}
          <ctx.Caption box="hero" rect={caption}
            style={{ margin: 0, font: '8pt/1.3 sans-serif', color: '#555', textAlign: ctx.side === 'right' ? 'right' : 'left' }} />
        </Page>;
      },
    }),
    titlePage: page({
      label: 'Title page',
      parameters: {
        // `markdown: 'inline'` enables **bold**, *italic* and ~~strikethrough~~ while editing inline.
        heading: p.string({ label: 'Heading', default: 'North of the **Arctic** circle', multiline: true, markdown: 'inline' }),
        note: p.string({ label: 'Note', default: '', multiline: true, placeholder: 'Add a short note' }),
      },
      render: (ctx) => {
        const safe = ctx.geometry.page('safe');
        return <Page>
          <ctx.Text parameter="heading" presentation="inline" as="h1" rect={{ ...safe, height: 40 }}
            style={{ margin: 0, font: '400 22pt/1.15 serif', color: ctx.document.accent }} />
          <ctx.Text parameter="note" presentation="inline" paragraphs rect={{ ...safe, y: safe.y + 48, height: safe.height - 58 }}
            style={{ margin: 0, font: '10pt/1.5 serif' }} />
          <span style={{ ...ctx.geometry.css({ ...safe, y: safe.y + safe.height - 6, height: 6 }),
            font: '8pt sans-serif', textAlign: ctx.side === 'right' ? 'right' : 'left' }}>
            {ctx.pageNumbers.left ?? ctx.pageNumbers.right ?? ctx.pageNumbers.number}
          </span>
        </Page>;
      },
    }),
    panorama: spread({
      label: 'Panorama',
      boxes: { hero: box.photo('Panorama', { showCaption }) },
      render: (ctx) => {
        const safe = ctx.geometry.spread('safe');
        return <Spread>
          <ctx.PhotoBox id="hero" rect={ctx.geometry.spread('bleed')} />
          <ctx.Caption box="hero" rect={{ ...safe, y: safe.y + safe.height - 7, height: 7 }}
            style={{ margin: 0, font: '8pt sans-serif', color: '#fff' }} />
        </Spread>;
      },
    }),
  }),
  openingSpreads: [{ pages: { left: { layout: 'photoPage' }, right: { layout: 'titlePage' } } }],
});
