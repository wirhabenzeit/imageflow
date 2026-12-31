# Authoring and compatibility details

Use the generated `.imageflow-sdk/tsconfig.json`, or a project `tsconfig.json` that extends it, to check templates without installing host packages. Run `npm run generate:authoring` and `npx tsc -p sample/starter/template` in this repository. For layouts in their own files, export the document parameters and a builder made from them:

```tsx
// document.ts
export const documentParameters = { accent: p.color({ label: 'Accent', default: '#223344' }) };
export const spread = spreadFor(documentParameters);

// spreads/story.tsx
export const story = spread({
  label: 'Story',
  parameters: { heading: p.string({ label: 'Heading', default: '' }) },
  render: (ctx) => <Spread>
    <ctx.Text parameter="heading" as="h1" style={{ color: ctx.document.accent }} />
  </Spread>,
});
// index.tsx: defineTemplate({ …, parameters: documentParameters, spreads: { story } })
```

Helpers shared between layouts can take a slice of the typed context, such as `Pick<RenderContext<{ label: string }, typeof documentParameters>, 'document' | 'geometry'>`, as the starter's `Paper` and `PagePaper` do. `mm`, `pt`, and `inch` produce structured lengths for the print-format declaration; use CSS strings such as `'30mm'` in React styles. They are not CSS values.

`MarkdownBox` accepts `columns` (default 1, rounded and clamped to 1–6). Use `style={{ columnGap: '5mm' }}` for the gap. Text continues down each column, then through the next assigned box in spread/flow order. Expose a box parameter and pass its resolved value to `columns` if users should control it. Column layout remains platform-owned; avoid overriding its flow machinery with CSS. `rects` draws one box over several rectangles, such as both pages of a spread; `alignHeads` starts their columns level below a head that opens the box (see [One box over several rectangles](boxes-and-elements.md#one-box-over-several-rectangles)).

Numeric `step` is a control increment, not a runtime divisibility constraint. Month precision changes the picker; it writes `YYYY-MM-01`, but existing valid ISO dates are not normalized. Use first-of-month defaults and bounds for month parameters.

Adjusting a selected photo draws it over the box's on-screen rectangle, so it assumes the box is upright. If template CSS rotates or skews a `PhotoBox` (or an ancestor inside the spread), the editor offers only the numeric crop values for it. Clicks act on the box or element drawn on top, in document order; content stacked with `z-index` is not accounted for.

Identifiers start with a letter or digit, then contain letters, digits, underscores or hyphens; reserved Object prototype names are rejected. Dots separate edit-path scopes and cannot occur in identifiers. PhotoBox, MarkdownBox and Element automatically expose their declared parameters; explicit edit marks add parameters. Ordinary nodes need `ctx.edit` or `ctx.Text`. Exported artwork keeps the invisible `data-edit` marks, so checks can name the parameter a text block shows. Avoid overlapping targets or marking several nodes with the identical path list: the current editor identifies targets by spread and path list.

## Persistence and evolution

`project.json` has `schemaVersion` (the lowest book format that holds the book's data, currently up to 7: 1 base, 2 page states — [ADR 0009](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0009-page-templates.md), 3 exterior cover, 4 non-file provider photos — [ADR 0011](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0011-lightroom-classic.md), 5 rotated or mirrored placed photos, 6 texts written in a dialect of Markdown — [ADR 0015](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0015-external-text-sources.md), 7 photo sets — [issue 423](https://github.com/wirhabenzeit/imageflow/issues/423)), `title`, optional `bookId`, `importMode`, `format`, `cover`, `template: { id, version, hash? }`, document `params`, `texts` and `files` registries, and ordered `spreads`. Each spread has `id`, `definition` (its current layout), and one `params`, `boxes` and `elements` state shared by all its layouts, with `sets`, the order of each photo set's items, when it holds any ([Photo sets](stored-data.md#photo-sets)); see [Switching layouts](switching-layouts.md#switching-layouts). The example above shows one spread, not a complete project. Photo metadata is keyed by stable photo ID in `photos.json`; dimensions are derived from image files. Crop centers are normalized 0–1; zoom is 1–20. Constraints are checked on rendering; invalid saved values remain stored and render using defaults. Sources remain in the project even when no box uses them.

New projects copy the starter template. Updating the app does not replace existing project templates. Every supported contract-1 runtime provides the baseline above. The baseline was frozen at ImageFlow 1.0.0, the first public release: a feature added since is an extension, and a template that uses one declares it in `requires`. Keep the app and authoring declarations aligned. Renaming an ID or moving a parameter between scopes requires an explicit project-data migration; there is no automatic migration framework. Photobook starter 0.9.0 replaced the document `paper` and `accent` parameters with `theme`, moved `textSize` from the story and text layouts to the document, replaced the grids' `gutter` with the document `spacing`, removed the calendar layout (the Wall calendar starter has its own) and anchors stories as `section` under `chapter` openers; books made from earlier versions keep their own template and are not migrated.

Three deprecated features of the betas were removed before 1.0.0, without a compatibility path. A template that still uses one of the first two fails to load, with an error that names the replacement; the third is reported by the Book check:

| Removed | Use instead |
| --- | --- |
| `span: 'left'`, `span: 'right'` on a layout (a single end page drawn in spread coordinates) | A page layout: `page({ … })` from the `spreads` builder, or `span: 'page'`, with `sides: ['left']` or `['right']` to keep it to one side, rendering `<Page>` in page-local coordinates (`ctx.geometry.page(area)`, `design(canvas).page(…)`). See [Page layouts](page-layouts.md). |
| `output.fonts` in a print format or cover format | Nothing: remove the field. Print always rejects Type 3 fonts and fonts outside the template bundle. |
| A `data-issue="…"` attribute written by hand | `issue({ code, message, … })`, spread onto the node ([Template findings](template-findings.md)). The hand-written attribute is reported as `template-issue-invalid` and no longer as the template's own finding. |

A book whose template copy used `span: 'left'` or `'right'` keeps its saved content: an end page stays one unit under the same layout ID, so only the template has to change.

Before 1.0.0 these names of the template API changed, without aliases. A template written for a beta has to be changed by hand; the built-in templates were (Photobook starter 0.14.0, Wall calendar 1.3.0, Typography 0.2.0), and the starter's `CHANGELOG.md` says where.

| Before | From 1.0.0 |
| --- | --- |
| `ctx.page` (render and editor context) | `ctx.pageNumbers` |
| `page` of a spread in `ctx.book.spreads` | `pageNumbers` |
| `page` of a photo in `ctx.book.spreads[].photos` | `side` |
| `page` of a box in `ctx.book.texts[].boxes` | `side` |
| `ctx.book.pages` | `ctx.book.pageCount` |
| `ctx.interiorPages` (cover layouts) | `ctx.interiorPageCount` |
| `parts` of a Markdown box's `text` | `partCount` |
| `output.resolution: { minimum, target, maximum }` | `{ min, target, max }` |
| `output.minimumTextSize` | `output.minTextSize` |
| `output.maximumFileSize` (formats and cover formats) | `output.maxFileSize` |
| `output.maxFileSize: { pages, cover }` of a format | `output.maxFileSize`, a number of bytes; the cover's limit is the cover format's `output.maxFileSize` |

A template that declares one of the old `output` names, or `maxFileSize` as an object, fails to load, with an error naming the old field and the new one. An old context name reads as `undefined`: type checking the template (`tsc`, or `check_book` with `typescript: true`) reports each use, and without it a page number is missing or the layout fails to render with the JavaScript error. `anchor.page`, `geometry.page()`, the `page` builder, `<Page>`, `credit.pages` and a spread's `pages` in `ctx.book.spreads` keep their names.

## Panel components and hosts

Controls in the app's panel are declared by the template and drawn by the app; a template component there (a family's `picker.component`, a custom editor in the panel) is an enhancement that a host without it is to replace by a fallback the declaration already holds. The desktop app draws every component. The native Mac app in development draws a family's axes in place of its picker component, and opens custom editors as the desktop app does. Two additive capabilities name the surfaces, `picker-components` and `panel-editors`, appended after the contract-1 baseline ([capabilities](package.md#requirements-and-compatibility)); contract 1 itself is unchanged. A template written for 1.0 loads and behaves as before in the desktop app, which has both. The only new finding for such a template is `declaration-picker-component-only`, a warning, for a family picker that is a component with no `choices`.

`picker.component` is deprecated: a new template declares `choice` or `choices` alone, and an existing one keeps working in the desktop app ([Layout families](layout-families.md#layout-families)). For a template that keeps its component, the form that works on every build is a `component` with `choices` beside it (one axis for a single tag). A 1.0 build ignores the extra key and draws the component, so the template needs no `requires` entry. That build shows the warning `declaration-unknown-property`, "layoutFamilies → *family* → picker: ImageFlow does not know property choices and ignores it", with the suggestion "Rename choices to choice". The warning is harmless. Do not follow the suggestion: 1.0 accepts exactly one of `choice` and `component`, so a template with both fails to load there, and this build rejects the pair as well. A picker of `component` with `choice` is not valid on any build.

The names `picker-components` and `panel-editors` do not exist in 1.0's capability list, although a 1.0 build draws components and editors. `requires: ['picker-components']` (or `'panel-editors'`) therefore makes every 1.0 build refuse the template, and `capabilities.includes('picker-components')` is `false` on one. Declare the fallback instead and list a surface in `requires` only when the template cannot work without it and 1.0 builds may refuse it. To adapt at run time, treat a missing name on a build that predates the names as unknown, not as a host that lacks the surface. A build that lists `layout-family-choices` knows the surface names, so the test is `!capabilities.includes('layout-family-choices') || capabilities.includes('picker-components')` (the same for `panel-editors`).

## The edit bar's parameters (`bar`)

`bar` on a box or element ([Editing UI](editing-ui.md#what-the-edit-bar-shows-bar)) is an addition after 1.0. Contract 1 is unchanged, a template without `bar` behaves as before, and no book data is involved. What a 1.0 build does with a template that declares it depends on where it is:

| `bar` on | A 1.0 build | `requires` |
| --- | --- | --- |
| A photo or Markdown box of a spread or page layout | Loads and shows its first four. A box written as an object gets `declaration-unknown-property` for `bar`; `box.photo`, `box.markdown` and `box.photoSet` of 1.0 drop the option without a warning. | None |
| A photo set | The same | None |
| An element, of a spread, page or cover layout | Loads with `declaration-unknown-property`; its element bar shows every control. | None |
| A box of a cover layout | Refuses a box written as an object, as an unknown key. | `'cover-box-bar'`, which makes 1.0 say that the template is for a newer ImageFlow |

The entry is required on a cover box however the box is written, so a template with one does not load on 1.0. Leave `bar` off cover boxes to keep 1.0 builds.

`bar` is now a checked property. A template that already had a property named `bar` on a box, photo set or element for another purpose, which 1.0 only reported as unknown, fails to load if that value is not a list of the scope's own parameter names. No released template or sample has one.

## Preview limitations

The editor renders the whole book for the canvas and again for thumbnails. Layout choices render independently and restart Markdown from the beginning; they are composition previews, not previews of the actual continuation fragment. Review the main book and exported proof for final flow. Large-book latency and memory use need separate measurement.

The API is the in-process `imageflow` template module. There is no documented public REST or automation API. The messages between the app and its pages (`src/page-protocol.ts`, `src/desktop.ts`) are internal implementation details.

## Enum maps and scaled CSS lengths

`p.enum({ label: 'Language', options: { en: 'English', de: 'Deutsch' }, default: 'en' })` normalizes to the existing array-of-options declaration with labels. Keys become string saved values, including unquoted numeric keys; TypeScript checks the string default against those keys. Maps follow JavaScript property enumeration order: array index keys (such as `'2024'`) are sorted first in ascending order, then other string keys keep insertion order. Use the array form when option order must be explicit. Array options and separate labels remain supported.

`const at = ctx.geometry.design({ width: 420, height: 297 })` exposes `scaleX` and `scaleY`. `at.length(19, 'pt', 'x')` returns a CSS length, rounded to two decimal places. Choose `x`, `y`, `min` or `max` explicitly, including for type sizes; positions still scale on their respective axes. Units are `mm`, `pt` or `px`. Canvas dimensions must be positive and finite. The calendar uses the x axis to preserve its existing typography.

## Generated authoring SDK

The canonical SDK is `authoring/`. `npm run generate:authoring` generates standalone snapshots for the shipped templates; the build runs it automatically. Their tiny `tsconfig.json` extends `./.imageflow-sdk/tsconfig.json`. No template maintains a declaration copy or synchronization test.

Creating a book writes the installed SDK into `template/.imageflow-sdk/`, and the installed agent skill, with this reference and the examples, into `.claude/skills/imageflow-templates/` at the book's root, where Claude Code and other agents that read project skills find it. The skill is generated tooling; it is not a book input and not part of the template. Rebuilding the template's dependencies (the `rebuild_dependencies` agent tool or **Book → Template → Rebuild Template Dependencies**) refreshes both the SDK snapshot and the generated agent skill from the installed app, so an older book's editors, standalone checks and local agent references use the current API. Exporting a template includes a fresh snapshot in the archive for external authoring, without changing its source folder. App import discards all archive-supplied SDK folders, at any depth; new books and subsequent exports use the installed SDK instead. Existing books are never rewritten when opened. The snapshot includes React declarations (the host's React, including React's component, ref and context types that package declarations name), a standalone TypeScript configuration and `api.json` identifying contract 1 and the SDK content digest. Outside ImageFlow, run `tsc -p .imageflow-sdk/tsconfig.json`, or extend that configuration from your own `tsconfig.json`.

`.imageflow-sdk/` is reserved for generated tooling. It is excluded from template hashes, saved-input revisions and runtime imports; the app always checks against its installed SDK. Authored source and other declaration files remain part of template identity. An export may contain different tooling bytes after an app update while retaining the same authored-template hash.

## Actual element geometry in editors

`context.elements[id].rect` is the element’s measured bounding rectangle in millimetres relative to the spread’s trim origin. It comes from the current page, including CSS sizing, rather than reconstructing a whole-spread rectangle. It is `null` before the current page is ready or when the element is not rendered. CSS rotation or skew yields a bounding rectangle. Changes of format, layout, element size, or DOM content/class/style that moves an element refresh the measurements; ordinary editor draft overlays preserve them.

The map editor waits for its first measurement, uses the actual output aspect ratio and width to frame the map, and keeps its existing map stable while the book redraws. Saved map settings remain ordinary parameters.
