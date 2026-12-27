# Validation

When the template is loaded:

- `id`, `version`, `contract` present; contract version supported; every capability in `requires` provided by this app.
- Exactly one of `format` or `formats`. Unknown declaration properties and `spreadFor` document mismatches are warnings (see [Declaring layouts](declaration.md#declaring-layouts)).
- Unique, stable identifiers for spreads, boxes, elements, and parameters; valid parameter defaults.
- A valid print format.
- Unique `flowOrder` among Markdown boxes of a spread.
- A box ID has one box type, and a parameter ID one parameter type within its scope, across all layouts (see [Switching layouts](switching-layouts.md#switching-layouts)).

When a spread renders:

- Every declared box rendered once; no undeclared box or element ids.
- Assigned files of file parameters exist, are readable, and have an accepted extension; template findings from `issue()`.
- Valid anchor declarations; each `ctx.book.anchor(id)` lookup finds exactly one anchor (otherwise a warning).
- At most one page of a split sheet calls `ctx.facing()` (otherwise a `facing-cycle` warning on both sides).
- No rendered content extends beyond the spread's bleed (Markdown overflow is handled by the flow and reported as unplaced text).

At export:

- The format's checks: page count rule, transparency policy, fonts, resolution of each placed photo, file size. A page count the format does not take, or book ends that do not fit it (`page-sequence`), is a warning while the book is edited and checked, naming the pages to fill or remove ("2 pages to fill before export, or 2 pages to remove"); export and the proof report it as an error. A layout of the wrong kind or side for the format (`layout-format-mismatch`) is an error everywhere.

Errors in edit mode appear in Book check. PDF export reports layout errors and PDF preflight failures, then asks whether to export anyway. It still requires a successful render and correct PDF page count and dimensions. Warnings do not require confirmation.

## Finding codes

Book check, PDF export and `check_book` report findings with stable kebab-case codes (template findings from `issue()` are prefixed with `template:`). Tool-call failures use SCREAMING_SNAKE error codes instead ([Authoring workflow](authoring-workflow.md#verifying)).

### Template and declarations

| Code | Meaning |
| --- | --- |
| `template-compile-error` | Template TSX/CSS failed to compile or bundle. |
| `template-declaration-invalid` | Template declaration failed schema validation. |
| `template-id-mismatch` | Template `id` differs from the book's saved template ID. |
| `template-dependencies` | Template npm dependencies are missing or out of date. |
| `template-preview-aspect` | Template `preview` image aspect ratio differs from the default format. |
| `template-preview-invalid` | Template `preview` image is missing, unreadable or too large. |
| `declaration-unknown-property` | Unknown property in a declaration, with a "did you mean" hint. A 1.0 build reports `choices` beside a picker component this way and suggests renaming it to `choice`: the warning is harmless, and the rename would make the template fail to load there ([Layout families](layout-families.md#layout-families)). |
| `declaration-document-mismatch` | A `spreadFor` layout expects document parameters the template does not match. |
| `declaration-control-missing` | `controls` references a parameter ID not declared in that scope. |
| `declaration-control-cycle` | `controls` `when` conditions form a cycle. |
| `declaration-bar-ignored` | A box's or element's `bar` names a parameter its edit bar does not show in the row (it cannot draw it, it is the fifth or later, or `controls` leaves it out), or the element's editor opens as a dialog and so it has no bar ([`bar`](editing-ui.md#what-the-edit-bar-shows-bar)). |
| `declaration-ends-missing` | A `single-pages` format has no layout allowed on a book end. |
| `declaration-span-unused` | A declared layout's `span` cannot be used in any format of the template. |
| `declaration-picker-component-only` | A layout family's picker is a component with no `choices`, so an app that draws its own controls could show only one variant of it. `picker.component` is deprecated: declare the family's `choices`. A host without `picker-components` reports `declaration-host-picker` instead. |
| `declaration-host-picker` | Only for a host without `picker-components` (the desktop app has it; the native Mac app in development does not): a family's picker component is to be replaced by its declared choices, or by one variant. |
| `declaration-host-editor` | Only for a host without `panel-editors`: a custom editor's parameters are to be shown as generated controls. |
| `typescript-error` | TypeScript diagnostic reported when `check_book` runs with `typescript: true`. |
| `typescript-unavailable` | TypeScript checking could not run. |

### Book, sequence and layouts

| Code | Meaning |
| --- | --- |
| `book-empty` | The book has no spreads yet. |
| `format-unavailable` | The saved format ID is no longer offered by the template. |
| `page-sequence` | Page count or book ends do not fit the format (warning in edit/check, error in export/proof). |
| `layout-format-mismatch` | A spread or page uses a layout whose `span` or `sides` do not fit the format. |
| `layout-render-failed` | A spread or page layout threw while rendering. |
| `layout-error` / `layout-warning` | General layout render error or warning without a narrower code. |
| `layout-slow` | A layout takes 0.5 s or longer to render on a sheet ([Caching expensive calculations](render-function.md#caching-expensive-calculations)). |
| `render-impure` | Render read time, randomness or other state outside its inputs. |
| `outside-bleed` | A rendered box or element extends outside the spread's bleed. |
| `parameter-invalid` | A saved parameter value does not fit the current declaration. |
| `content-undeclared` | Saved box content does not match any box of the template. |
| `element-undeclared` | Saved element settings do not match any element of the template. |
| `edit-path-unknown` | `ctx.edit()` references an undeclared parameter path. |
| `anchor-missing` | `ctx.book.anchor(id)` looked up an anchor no spread declares. |
| `anchor-ambiguous` | Several spreads declare the same anchor ID requested by `ctx.book.anchor(id)`. |
| `facing-cycle` | Both sides of a split sheet called `ctx.facing()`. |
| `credit-conflict` | Two spreads declared the same credit ID with different text or URL. |
| `credit-unprinted` | A declared credit is not marked with `data-credits` on any page. |
| `template:<code>` | Custom finding reported by the template via `issue({ code, message })`. |
| `template-issue-invalid` | Malformed `issue()` payload or raw `data-issue` attribute. |

### Photos, rendered pictures and sources

| Code | Meaning |
| --- | --- |
| `photo-box-empty` | A photo box has no photo assigned. |
| `photo-set-below-min` | A photo set holds fewer than its declared `min` photos. |
| `photo-set-over-max` | A photo set holds more than its declared `max` photos (excess photos do not print). |
| `photo-resolution-low` | A placed photo prints below the format's minimum resolution. |
| `photo-missing` | The assigned photo ID is missing from the book. |
| `photo-decode-failed` | A photo image could not be decoded. |
| `photo-render-failed` | A `PhotoBox` render callback threw. |
| `photo-preview-loading` | A photo preview is still loading from its source. |
| `rendered-image-failed` | A `<RenderedImage>` threw, rejected or timed out. |
| `rendered-image-raster` | An undeclared `<RenderedImage>` returned pixels instead of SVG vectors. |
| `rendered-image-oversized` | A `<RenderedImage>` produced an oversized bitmap. |
| `source-unavailable` | A placed linked or external source's original is missing, offline, denied or unapproved. |
| `source-mirrored` | A linked text or file is being read from its mirrored copy because the original is away. |
| `source-out-of-date` | A linked Lightroom preview is older than its latest Develop edit. |
| `source-reshaped` | A photo's aspect ratio changed in its source since it was placed. |
| `project-input` | An unplaced linked asset is unavailable. |
| `file-missing` | A parameter's assigned file is no longer in the book. |
| `file-unreadable` | A parameter's assigned file could not be read. |
| `file-type` | A parameter's assigned file does not match `accept`. |

### Text and fonts

| Code | Meaning |
| --- | --- |
| `text-source-missing` | The assigned Markdown text is missing from the book. |
| `text-overflow` | Markdown text has leftover content that does not fit its boxes. |
| `text-box-unused` | A Markdown box in a flow chain received no text because the text ended earlier. |
| `text-band-too-tall` | A multi-rect Markdown heading band is taller than a rectangle in `rects`. |
| `text-too-small` | Rendered text is smaller than the format's `minTextSize`. |
| `text-outside-safe-area` | Rendered text extends outside the format's safe area. |
| `text-overlap` | Two rendered text blocks overlap. |
| `text-clipped` | Rendered text is clipped by its container. |
| `text-overflows-box` | Rendered text runs past its container's bounds. |
| `text-stroked` | Text uses `-webkit-text-stroke`, which print export rejects. |
| `text-frontmatter-invalid` | A Markdown source's YAML header could not be parsed. |
| `text-lang-invalid` | A Markdown source's `lang` header is not a valid BCP 47 tag. |
| `text-composition-failed` | A `compositions` function threw while composing a text. |
| `text-composition-mixed` | Boxes in the same text flow chain name conflicting compositions. |
| `font-load-failed` | A `@font-face` font could not be loaded. |
| `font-coverage` | Text uses characters missing from the template's bundled fonts. |

### Cover, export and check requests

| Code | Meaning |
| --- | --- |
| `cover-page-count` | The cover needs a supported interior page count; preview uses a provisional count. |
| `cover-page-sequence` | Interior page sequence errors must be fixed before exporting the cover. |
| `cover-layout-unavailable` | No valid cover layout is selected for the format. |
| `cover-text-near-fold` | Text on the cover sits inside a fold-avoidance zone. |
| `pdf-resource` | PDF preflight found an unembedded font, Type 3 font, forbidden transparency or missing resource. |
| `pdf-file-size` | Exported PDF exceeds the format's `maxFileSize`. |
| `invalid-check-request` | A `check_book` request had invalid arguments. |
| `revision-conflict` | The book changed before a draft or page-number preview check ran. |
| `source-changed` | Book files kept changing while `check_book` waited for them to settle. |
| `fixture-render-failed` | A synthetic fixture spread failed to render in `check_book`. |
| `context-input-unavailable` | A requested file in `get_authoring_context` could not be read. |
