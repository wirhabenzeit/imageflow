# 0017: The edit bar is described once, as data

Status: accepted, 2026-12-19 (#543, step C1). Builds on [0016](0016-app-drawn-controls.md): the panel is drawn from `inspectorModel`; this does the same for the bar shown while editing on the page.

## Context

While a photo is cropped, text is typed on the page, an element is edited or a Markdown box's settings are open, the app shows a bar at the bottom of the canvas. The Electron app had four, each inline JSX in its own component: the crop bar (`CropEditor`), the text bar with its hard-coded bold, italic and strikethrough (`InlineTextEditor`), the element bar (`ElementEditor`) and the popover's compact row (`EditPopover`, with `CompactRow` in `Fields.tsx`). A native Mac app that draws the same bar cannot read JSX, so it would have had to be written to match four components by hand and kept in step with them.

## Decision

1. **A bar is data.** `src/edit-bar.ts` describes an `EditBar` as JSON: `{ schema: 1, owner, revision, groups }`, where `owner` is `{ kind: 'crop' | 'text' | 'element' | 'popover', id }` and each group holds items in the order they are drawn. No functions and no React. A host validates a bar with `editBarSchema`.
2. **Items.** A command is a `button`, `toggle` (`active`), `slider` (`value`, `min`, `max`, `step`), `segmented` or `menu` (`options`, nested one level for a submenu) or a `label` (text, with a `tone` of `title`, `warning` or `error`). Each has an `id`, `label`, optional `icon` name, `hint` (tooltip), `shortcut` and `enabled`. A `flyout` holds the parameter controls that did not fit a row, drawn by the host in a panel (More settings). A **parameter item** is `{ kind: 'parameter', id, field, enabled }`, where `field` is the inspector model's field node unchanged: its address is the `set_parameter` target, and a host draws it with the control it already has for that parameter. Hosts differ in how they draw an item, never in which items there are.
3. **One rule for a row.** A bar's row holds the first four items that fit it (`compactParameter`), and the rest go under More settings. That rule is `splitCompact` in `src/compact-controls.ts`; `CompactRow` and the builders both use it.
4. **Builders.** `cropBar`, `textBar`, `elementBar` and `popoverBar` are pure functions of plain inputs, each describing exactly the controls its bar shows today, in order and grouping, with the conditions that enable them. `textSourceMenu` describes the Markdown box's text source menu, which the popover bar carries. This step changes nothing the user sees: no component calls the builders yet.
5. **Actions carry their owner and revision.** A host answers a control with `EditBarAction = { owner, revision, itemId, value? }`. `resolveEditBarAction(bar, action)` checks it against the bar the host last drew and returns the item, or the field's `set_parameter` target and value, or one of `owner` (another bar's), `stale` (an earlier revision of this bar), `unknown-item`, `disabled` or `invalid-value` (a parameter's own validation, a slider's range, an option the menu has). A late click on a bar that has since changed or closed never reaches whatever is open now.

## Not part of this decision

- Items a template declares for the bar, and drawing the bar in a native shell with a transport between the app and the shell, are later work. Neither changes the template API: `authoring/imageflow.d.ts` is untouched.
- The Electron components do not use the builders yet. Moving them is the next step, and the bar they draw must not change.
- The transient flyouts above a bar (the discard question, the recovery note, the caption panel) are not part of the bar: each is a panel the host draws on its own.
