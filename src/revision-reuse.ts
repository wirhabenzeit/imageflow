import type { RenderProject } from './project';

function templateBundleKey(template: RenderProject['template']) {
  // The hash names the template bundle's URLs and changes whenever its files change. Without one the session-based
  // URLs change with every revision, so the descriptor itself is compared.
  if (template.hash) return JSON.stringify(['hash', template.hash]);
  return JSON.stringify(['full', template.script, template.css ?? '', template.assets, template.fonts ?? {}, template.pictureScopes ?? {}]);
}

/**
 * Whether a mounted editor render frame can reconcile `next` in place without reloading its template module or
 * violating its CSP: same edit view, template bundle, allowed network origins and chosen print format.
 */
export function canReuseRender(previous: RenderProject | undefined, next: RenderProject | undefined) {
  if (!previous || !next || previous.mode !== 'edit' || next.mode !== 'edit') return false;
  if (templateBundleKey(previous.template) !== templateBundleKey(next.template)) return false;
  const previousOrigins = [...(previous.network ?? [])].sort();
  const nextOrigins = [...(next.network ?? [])].sort();
  if (JSON.stringify(previousOrigins) !== JSON.stringify(nextOrigins)) return false;
  if (previous.project.template.id !== next.project.template.id) return false;
  if ((previous.project.format ?? '') !== (next.project.format ?? '')) return false;
  return true;
}
