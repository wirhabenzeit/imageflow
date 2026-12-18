# 0016: Controls in the app's panel are declared by the template and drawn by the app

Status: accepted, 2026-12-18 (#544). Builds on [0006](0006-template-capabilities.md) and [0007](0007-template-v1-baseline.md): contract 1 is frozen ([0008](0008-baseline-freeze-at-release.md)) and changes by addition only.

## Context

A template can put React components in the app's panel: a layout family's `picker.component` and the custom element and document editors shown in the dialog panel. They run in sandboxed frames of the Electron renderer. An app shell that cannot run template code in its panel, such as a native Mac shell, could not show them: a family with a component picker reached one variant, and a custom editor's parameters had no control.

## Decision

1. **Who owns what.** Editing on the page is the template's responsibility: what it marks (`ctx.edit`, `ctx.Text`, `ctx.Caption`) and the editors it draws there (`presentation: 'inline'`). Controls in the app's panel are declared by the template and drawn by the app: generated controls from parameters and `controls`, and a family's `choice` or `choices`. A template component in the panel is an optional enhancement that any host may replace by a fallback the declaration already holds.
2. **Components stay, over a declared fallback.** Nothing is removed and no new declaration is added for editors.
   - A picker has at most one of `choice` and `choices`, and a `component` may go with either. The desktop app draws the component; a host without picker components draws the axes. The axes are validated as without a component. With `choices`, the template needs no `requires` entry: a 1.0 build ignores the extra key and draws the component. `component` with `choice` fails 1.0's rule of exactly one form, so `component` with `choices` is the form to document, also for one tag. A picker of `choices` alone still requires `layout-family-choices`.
   - The fallback of a custom editor is generated controls for the parameters it owns (an element editor's `parameters` and `spread`, a document editor's `parameters`). It needs no declaration.
   - A picker that is a component only gets the warning `declaration-picker-component-only`: apps that draw their own controls can show only one variant of the family.
3. **No contract 2.** The change only adds: optional keys, two capabilities and warnings. Every contract-1 template loads and behaves as before in the desktop app; the one new finding for it is the warning above.
4. **Host surfaces are capabilities.** `picker-components` (the host draws a family's `picker.component`) and `panel-editors` (the host shows custom element and document editors in its panel, including the panel fallback of `presentation: 'inline'` editors) are appended after `layout-family-choices`; `contract1Capabilities` is untouched. The desktop app has both. `hostSurfaces` lists them and `capabilitiesFor({ without })` gives the list of a host that lacks some, so a shell can be built without them. A template tests `capabilities.includes('panel-editors')` to adapt, or lists a surface in `requires` to refuse a host without it, which then reports the usual "requires ImageFlow features this app does not provide".
5. **Warnings name what degrades.** For a host that lacks a surface, `hostSurfaceWarnings` gives a `declaration-host-picker` warning per component picker (shown as its declared choices, or only one variant reachable) and a `declaration-host-editor` warning per custom editor (its parameters are shown as generated controls). With the desktop app's own list it finds nothing.

## Consequences

- This step changes nothing the Electron user sees. A later change draws the generated-controls fallback in a shell without the surfaces; the shipped app has no way to switch a surface off.
- A template author who writes a picker component declares its axes too; the samples use `choice` or `choices` and need no component.
- Templates that need the component (a combination it disables) keep it, and name `picker-components` in `requires` only if a host without it must refuse the template.
