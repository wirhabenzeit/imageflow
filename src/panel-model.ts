import { useMemo } from 'react';
import type { TemplateInfo } from './template-info';
import { inspectorModel } from './inspector-model';
import type { InspectorModel, InspectorOptions, InspectorSelection } from './inspector-model';
import type { Project } from './project';

// The panel draws from `inspectorModel` (ADR 0016), which is built from the saved book, the template and the selection
// and from nothing else: a draft being typed, a hover or a render report never changes it. So it is built once per saved
// book and selection, and each surface lays its own drafts over the values it holds.

// The template arrives anew with every render report, as an equal copy. A model built from each copy would be rebuilt for
// nothing, so equal copies are one object: the first one seen. A book has one template, but the panel also holds the
// cover's reading of it (sheetTemplate), which arrives anew alongside it: the last few are remembered, so the two do not
// take each other's place with every report.
const canonical = new WeakMap<TemplateInfo, TemplateInfo>();
const recent = new Map<string, TemplateInfo>();
const remembered = 4;
export function stableTemplate(info: TemplateInfo): TemplateInfo {
  let known = canonical.get(info);
  if (!known) {
    const json = JSON.stringify(info);
    known = recent.get(json) ?? info;
    // Most recently seen last, the oldest dropped first.
    recent.delete(json);
    recent.set(json, known);
    if (recent.size > remembered) recent.delete(recent.keys().next().value!);
    canonical.set(info, known);
  }
  return known;
}

/** The inspector model for a selection, kept while the saved book, the template's content and the selection stay the same. */
export function usePanelModel(info: TemplateInfo | undefined, project: Project | undefined, selection: InspectorSelection, options?: InspectorOptions): InspectorModel | undefined {
  const template = info && stableTemplate(info);
  const key = JSON.stringify([selection, options]);
  return useMemo(() => template && project && inspectorModel(template, project, selection, options), [template, project, key]);
}
