import { useMemo } from 'react';
import type { TemplateInfo } from './desktop';
import { inspectorModel } from './inspector-model';
import type { InspectorModel, InspectorOptions, InspectorSelection } from './inspector-model';
import type { Project } from './project';

// The panel draws from `inspectorModel` (ADR 0016), which is built from the saved book, the template and the selection
// and from nothing else: a draft being typed, a hover or a render report never changes it. So it is built once per saved
// book and selection, and each surface lays its own drafts over the values it holds.

// The template arrives anew with every render report, as an equal copy. A model built from each copy would be rebuilt for
// nothing, so equal copies are one object: the first one seen. The last template alone is remembered, as a book has one.
const canonical = new WeakMap<TemplateInfo, TemplateInfo>();
let last: { json: string; template: TemplateInfo } | undefined;
export function stableTemplate(info: TemplateInfo): TemplateInfo {
  let known = canonical.get(info);
  if (!known) {
    const json = JSON.stringify(info);
    if (last?.json !== json) last = { json, template: info };
    canonical.set(info, known = last.template);
  }
  return known;
}

/** The inspector model for a selection, kept while the saved book, the template's content and the selection stay the same. */
export function usePanelModel(info: TemplateInfo | undefined, project: Project | undefined, selection: InspectorSelection, options?: InspectorOptions): InspectorModel | undefined {
  const template = info && stableTemplate(info);
  const key = JSON.stringify([selection, options]);
  return useMemo(() => template && project && inspectorModel(template, project, selection, options), [template, project, key]);
}
