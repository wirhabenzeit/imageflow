# 0017: The edit bar is described once, as data

Status: accepted, 2026-12-19 (#543, step C1). Builds on [0016](0016-app-drawn-controls.md): the panel is drawn from `inspectorModel`; this does the same for the bar shown while editing on the page.

## Context

While a photo is cropped, text is typed on the page, an element is edited or a Markdown box's settings are open, the app shows a bar at the bottom of the canvas. The Electron app had four, each inline JSX in its own component: the crop bar (`CropEditor`), the text bar with its hard-coded bold, italic and strikethrough (`InlineTextEditor`), the element bar (`ElementEditor`) and the popover's compact row (`EditPopover`, with `CompactRow` in `Fields.tsx`). A native Mac app that draws the same bar cannot read JSX, so it would have had to be written to match four components by hand and kept in step with them.

## Decision

1. **A bar is data.** `src/edit-bar.ts` describes an `EditBar` as JSON: `{ schema: 1, owner, revision, label, hint?, groups }`, where `owner` is `{ kind: 'crop' | 'text' | 'element' | 'popover', id }`, `label` is the bar's name ("Edit Main photo"), `hint` a tooltip for the whole bar (why editing is paused), and each group holds items in the order they are drawn. No functions and no React. A host validates a bar with `editBarSchema`; a compile-time check holds the schemas and the TypeScript types to the same shapes.
2. **Items.** A command is a `button`, `toggle` (`active`), `slider` (`value`, `min`, `max`, `step`) or `menu` (`options`, nested one level for a submenu) or a `label` (text, with a `tone` of `title`, `warning` or `error`). Each has an `id`, `label`, optional `icon` name, `hint` (tooltip), `shortcut` (`{ key, modifiers? }`, which a host draws with its own glyphs) and `enabled`. A menu option may have a `hint` too. A `flyout` holds the parameter controls that did not fit a row, drawn by the host in a panel (More settings), and a `group` is a template's titled group of controls, with its title and description. A **parameter item** is `{ kind: 'parameter', id, field, enabled, presentation, label?, oneLine? }`, where `field` is the inspector model's field node unchanged: its address is the `set_parameter` target, and a host draws it with the control it already has for that parameter. `presentation` is `inline` (small, named by its tooltip) or `full` (with `label` above it, where one is written); the control's description is under it in either. `oneLine` marks a full control in the element bar, whose description is not shown and whose lists are buttons. Hosts differ in how they draw an item, never in which items there are.
3. **One rule for a row.** A bar's row holds the first four items that fit it (`compactParameter`), and the rest go under More settings. That rule is `splitCompact` in `src/compact-controls.ts`; `CompactRow` and the builders both use it.
4. **Builders.** `cropBar`, `textBar`, `elementBar` and `popoverBar` are pure functions of plain inputs. Each describes its bar's controls in their order and groups, with the conditions that enable them; what a bar shows beyond that is listed below. `textSourceMenu` describes the Markdown box's text source menu, which the popover bar carries. Where a bar shows one parameter twice, the later item ids are numbered, so ids stay unique. This step changes nothing the user sees: no component calls the builders yet.
5. **Conditions are applied by the builder's caller.** Field nodes arrive with `when` already applied: what is in a bar is what shows, and a `when` a node still carries is not for the host to evaluate. A host asks for the bar again after a write. This differs from the panel ([0016](0016-app-drawn-controls.md), item 6), whose model keeps every node and its condition so that a host can reveal controls against drafts itself. A bar cannot be handed over that way, because which four controls are inline, and what is under More settings, follows from which controls show.
6. **Actions carry their owner and revision.** A host answers a control with `EditBarAction = { owner, revision, itemId, value? }`. `resolveEditBarAction(bar, action)` checks it against the bar the host last drew and returns the item, or the field's `set_parameter` target and value, or one of `owner` (another bar's), `stale` (another revision of this bar), `unknown-item`, `disabled` (the control, or the submenu an option is in) or `invalid-value` (a parameter's own validation, a slider's range, an option the menu has). A late click on a bar that has since changed or closed never reaches whatever is open now.
7. **The revision follows the controls, not their values.** Whoever builds a bar changes its `revision` only when the set of items (a menu's options included), their targets or their enabled state changes, never when only values do (the zoom or ppi label, a field's value, a toggle's `active`). Otherwise the next step of a slider drag, or the next keystroke, would be rejected as stale.
8. **App and host ship together.** The schema's objects are strict and the bar says `schema: 1`, so a host rejects a property or kind it does not know. Until a versioning rule is added, the app and any host that draws its bars must be released together.

## Not yet described

The Electron bars show these, and the description does not. Moving the components to the builders keeps them as they are; a host that draws only the description lacks them.

- The panels the crop bar's photo menu opens. The options `replace-photo` and `crop-values` are there, but not the photo choices of Replace Photo, nor the Crop Values fields, which are not template parameters and have no `FieldTarget`.
- The caption panel that Caption… opens.
- The text bar's recovery message with the unsaved text, its restore offer (Restore, Dismiss) and the discard question; the popover's discard question likewise.
- A slider's "update while dragging, one Undo step on release".
- That the element bar's status line is drawn above the bar, not in its row. The description only puts it first.

## Not part of this decision

- Items a template declares for the bar, and drawing the bar in a native shell with a transport between the app and the shell, are later work. Neither changes the template API: `authoring/imageflow.d.ts` is untouched.
- The Electron components do not use the builders yet. Moving them is the next step, and the bar they draw must not change.
