# 0007: Template contract-1 baseline

Status: accepted, 2026-11-13. Implements #92 C–I.

Amended by [0008](0008-baseline-freeze-at-release.md): the baseline is fixed at the first public release, not at this record, and has changed since.

Frozen at `v1.0.0` (#77): the first public release is ImageFlow 1.0.0, tagged `v1.0.0`, not the public betas before it; `contract1Capabilities` at that tag is the frozen baseline. Later features are extensions, appended to `capabilities` and declared in `requires`, as this record describes.

Amended 2026-11-30 (#371): the deprecated `output.fonts` field described below was removed before the 1.0.0 freeze. It is no longer accepted.

## Decision

`contract: 1` guarantees all features in `contract1Capabilities` in `src/runtime-exports.ts`. This includes the calendar's editor context and document editors, and the map's network declarations and asynchronous rendered images. Shipped templates and authoring examples omit `requires` for these features.

That baseline is fixed. Later additive extensions are appended to `capabilities` and declared in a template's optional `requires` list. An app rejects an unsupported extension at template load, with an update hint. A breaking change needs a new contract.

Older templates' explicit lists of baseline features remain accepted. The runtime `capabilities` export keeps all baseline names, and MCP authoring context reports both the guaranteed `baseline` and all supported `capabilities`. Earlier development builds are not supported implementations of the frozen v1 contract; no minimum-runtime field is introduced for those builds.

Type 3 fonts and fonts outside the template bundle are always rejected by print preflight. The old `output.fonts` field is deprecated because its only valid values express those same platform rules. Existing declarations with both flags set to `false` still load, while `true` remains invalid. Templates omit the field; their saved content and format selection are not rewritten.

*Since then (2026-11-30):* `output.fonts` is removed, not deprecated. The 1.0.0 baseline has no such field: a format or cover format that declares it, with any values, fails to load with an error that says to remove it (`removedFeatures` in `src/declaration-check.ts`). The platform rule is unchanged. Templates written during the betas that kept the field must delete it; this was accepted because contract 1 is not frozen before 1.0.0 ([0008](0008-baseline-freeze-at-release.md)). The same change removed the other two deprecated template features, `span: 'left'`/`'right'` ([0009](0009-page-templates.md)) and `data-issue` attributes written by hand, which the Book check now reports as `template-issue-invalid` instead of as the template's own finding; `issue()` is the only way to report one.

## Consequences

- Template authors select a coherent API with `contract: 1` instead of copying feature lists.
- The baseline, authoring declarations, complete examples and API documentation must agree.
- Network features still require user approval. A contract guarantee is not a permission grant.
- The authoring conveniences in #92 are included before the freeze: display-only text fallback with explicit hiding, generated portable SDK snapshots, explicit design-canvas CSS scaling, enum label maps and measured editor geometry. Persistent offline snapshots remain in #94.
