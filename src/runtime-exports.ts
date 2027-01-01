// The named exports of the `imageflow` module that templates import. The renderer provides them at runtime, the
// bundler exposes exactly these names, and the shipped declarations must declare the same set (src/template-types.ts).
export const runtimeExports = [
  'defineTemplate', 'spreadFor', 'p', 'mm', 'pt', 'inch', 'printFormat', 'Spread', 'Page', 'PhotoBox', 'MarkdownBox', 'Element', 'asset', 'file',
  'geometry', 'box', 'issue', 'capabilities', 'RenderedImage', 'FormattedText', 'plainText', 'Choice', 'fonts', 'memoize',
] as const;

// Contract-1 baseline, frozen at v1.0.0, the first public release (ADR 0008). Templates need no `requires` entries
// for these features. Never change or extend this list: later features are extensions, appended to `capabilities`.
export const contract1Capabilities = [
  'anchors', 'geometry', 'box-helpers', 'template-issues', 'typed-components',
  // `spreads: ({ spread }) => …`, `ctx.geometry` with `rect` props, `ctx.Text`, `printFormat`, and `box.photos`.
  'spread-builder', 'bound-geometry', 'text-component', 'format-helper', 'box-records',
  // `controls` on spreads, boxes and elements; `Control` and `importFile` in custom element editors.
  'editor-controls', 'editor-native-controls',
  // `layoutFamilies`, with `family` and `variant` on layouts, and a family's picker: a built-in choice or a component.
  'layout-families',
  // `spread` on an element editor: layout parameters it edits together with the element's own.
  'editor-spread-parameters',
  // `openingSpreads`: the spreads a new book starts with.
  'opening-spreads',
  // `facingPages: false` formats and `span: 'page'` layouts: one page per unit instead of facing spreads.
  'single-pages',
  // Page layouts compose either side of a facing sheet, with <Page>, page-local geometry and per-page editing.
  'page-layouts',
  // `context` in custom editors: the spread they were opened from, as `render` sees it, kept current.
  'editor-context',
  // `editors`: editors of document parameters, opened from nodes marked with them.
  'document-editors',
  // `network`: HTTPS origins element editors may reach once the user allows them (ADR 0006).
  'editor-network',
  // `<RenderedImage>`: host-managed asynchronous pictures, which may use the `network` origins in previews, checks
  // and export (ADR 0006).
  'rendered-images',
  // `image/svg+xml` pictures from <RenderedImage>, placed in the page as vectors with the template's fonts.
  'rendered-vectors',
  // `fonts`: the template's bundled faces and the characters they can set, for text drawn outside the page's own
  // text, such as map labels in a vector picture.
  'font-coverage',
  // `credits` on layouts, collected for the book in `ctx.book.credits`, with a warning for credits printed nowhere.
  'book-credits',
  // `presentation: 'inline'` on element and document editors: editing on the page, in the frame it was opened from.
  'inline-editors',
  // Plain string ctx.Text parameters edited in the template's typography.
  'inline-text',
  // `ctx.Caption`: a photo box's caption, marked so it is typed on the page and saved with the photo (UI-019).
  'inline-caption',
  // `p.list`: lists of flat items with stable IDs, a generated list control and item-level project commands (#115).
  'list-parameters',
  // `preview`: the template's own image for New Book, instead of a render of its opening spread.
  'template-preview',
  // `<PhotoBox>` children: a callback that draws the box's photo from its crop, such as through an SVG mask.
  'photo-render',
  // `markdown: 'inline'` on string parameters: **bold**, *italic* and ~~strikethrough~~, shown by ctx.Text and
  // `<FormattedText>` and typed with live conversion and shortcuts in the inline text editor.
  'formatted-text',
  // `<Choice>`: ImageFlow's own segmented choice for custom editors and layout-family pickers.
  'app-controls',
  // `text.meta` on Markdown boxes: the source's YAML header, the same on every box its text flows through; every
  // placed text in `ctx.book.texts`; and `boxes` in `anchors`.
  'text-metadata',
  // `compositions`: named functions that compose a text from its blocks, adding, replacing or wrapping them; a
  // Markdown box names one with `composition`. `data-keep-next` marks elements that stay with the next one (#230).
  'text-composition',
  // `basedOn`: the template a fork was copied from, so it can take an ID of its own in a book made from that one.
  'template-lineage',
  // `language`: the book's language as `lang` on every rendered page, `lang` on platform components and a Markdown
  // text's `lang` header, so hyphenation and :lang() follow it (API-024).
  'book-language',
  // `paragraphs` on ctx.Text: one `<p>` per paragraph of a multiline string, typed on the page as paragraphs (F-056).
  'text-paragraphs',
  // `coverFormats` and `coverLayouts`: the book's exterior cover as one sheet, sized by the printer's specification.
  // Until beta.30 an extension that cover templates had to name in `requires`; the name stays accepted there.
  'physical-covers',
  // `box.photoSet`: an ordered list of photos in a spread or page layout, drawn item by item with `item` on
  // ctx.PhotoBox and ctx.Caption, with ctx.PhotoSetTarget where the editor takes more (#423).
  'photo-sets',
  // `title` on layouts: the name of the page a layout is on, such as a calendar page's month, shown in the spread list,
  // on the canvas and in the Book check in place of the layout's label.
  'page-titles',
  // `ctx.facing()` on page layouts: the facing page's measured boxes, elements and resolved parameters on a split sheet,
  // plus `geometry.mirror` for spine-symmetric horizontal coordinates.
  'facing-page',
  // Markdown boxes in cover layouts (`type: 'markdown'`, `ctx.MarkdownBox`): a text that starts and ends in its box on
  // the cover, such as a flap text, assigned and checked as on a page; `cover: true` on its `ctx.book.texts` placement.
  'cover-text',
] as const;
// What an app shell (a host) draws or runs of a template's own code in its panel. ImageFlow 1.1 has all of them; a
// shell that cannot run template components there lacks them (the Mac app since 1.2 lacks `picker-components`), and each surface
// a host lacks is to degrade to what the declaration already says: a family's `choices`, an editor's generated controls (ADR 0016).
// Extensions like the rest of the list, appended only; `capabilitiesFor` removes the ones a host lacks. A 1.0 build knows
// neither name, so a template must not list one in `requires` unless 1.0 builds may refuse it, and tests one at run time
// only on a build that lists `layout-family-choices` (the names are appended after it).
export const hostSurfaces = [
  // The host draws a layout family's `picker.component`. Without it the family is to show its declared `choices`.
  'picker-components',
  // The host shows custom element and document editors in its panel, `presentation: 'inline'` editors' panel fallback
  // included. Without it the parameters an editor owns are to be shown as generated controls.
  'panel-editors',
] as const;
export type HostSurface = typeof hostSurfaces[number];
// All supported features, including the baseline names accepted in older templates' `requires` lists. Since v1.0.0
// additive extensions are appended here only, and templates using them declare them in `requires` (ADR 0007, 0008).
const extensions = [
  // `memoize(fn)`: cache the result of a pure calculation with primitive arguments, frozen and bounded, for the
  // lifetime of the template in a render frame (#210).
  'memoize',
  // `picker: { choices: [...] }` on a layout family: one app-drawn segmented choice per variant tag (#541). A 1.0 build
  // does not know `choices`, so a template using it as its only picker form lists this in `requires`.
  'layout-family-choices',
  ...hostSurfaces,
  // `bar` on a box of a cover layout: the parameters its edit bar shows in its row (ADR 0017). ImageFlow 1.0 rejects
  // the key there, so such a template lists this in `requires`; `bar` anywhere else needs no entry.
  'cover-box-bar',
] as const;
// The capabilities of a host that lacks some surfaces; with none missing, the full list the desktop app provides. A
// template reads its host's list as `capabilities`, or lists a surface in `requires` to refuse a host without it.
export function capabilitiesFor({ without = [] }: { without?: readonly HostSurface[] } = {}): readonly string[] {
  return [...contract1Capabilities, ...extensions].filter((name) => !(without as readonly string[]).includes(name));
}
// The surfaces a host lacks when the desktop app runs without template frames in its panel: the test switch
// `IMAGEFLOW_NO_TEMPLATE_FRAMES=1`, read by the main process (ADR 0016). The panel then draws the fallbacks the declaration
// holds, the way a shell that cannot run template components would, so that they are tested in the reference host; editing
// on the page by the template is unchanged. Any other value, or none, is a host with every surface.
export const surfacesWithoutFrames = (value: string | undefined): HostSurface[] => value === '1' ? [...hostSurfaces] : [];
/** The surfaces named in a comma-separated list, as the main process passes them to its windows; names it does not know are left out. */
export const surfacesIn = (list: string | undefined): HostSurface[] => hostSurfaces.filter((name) => list?.split(',').includes(name));
export const capabilities = capabilitiesFor() as readonly [...typeof contract1Capabilities, ...typeof extensions];
export type Capability = typeof capabilities[number];
