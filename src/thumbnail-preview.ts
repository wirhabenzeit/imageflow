import type { ProjectSummary, TemplateInfo } from './desktop';
import { shownLayoutStates } from './layouts';
import { coverInstance } from './project';

// Local crops and controls need only redraw their own sheet. Everything visible through the
// book index, anchors, credits or shared text flow conservatively invalidates all pictures.
export function thumbnailInputs(summary: ProjectSummary, template: TemplateInfo) {
  const { spreads, cover, title: _title, importMode: _importMode, ...document } = summary.project;
  const local = new Map([[coverInstance, JSON.stringify(cover) ?? '']]);
  const coverTexts = Object.entries(cover?.boxes ?? {}).flatMap(([box, { text }]) => text ? [[box, text]] : []);
  const index = spreads.map(sheet => {
    local.set(sheet.id, JSON.stringify(sheet));
    const states = shownLayoutStates(sheet);
    if (states.some(({ state }) => {
      const layout = template.spreads[state.definition];
      return !layout || layout.declaresAnchors || layout.declaresCredits || Object.values(state.boxes).some(box => box.text);
    })) return sheet;
    return [sheet.id, !!sheet.split, states.map(({ page, state }) => [page, state.definition, state.sets,
      Object.entries(state.boxes).map(([id, box]) => [id, box.photo, box.rotation, box.mirror])])];
  });
  const shared = JSON.stringify([summary.templateHash ?? summary.id, template.format, document, coverTexts, index,
    summary.network, summary.texts, summary.photoIndex, summary.photoSizes, summary.photoProvided, summary.photoDates,
    Object.keys(summary.photos).map(id => [id, summary.photoRevisions?.[id] ?? summary.id]),
    Object.keys(document.files ?? {}).map(id => summary.sources?.['file:' + id]?.digest ?? summary.id)]);
  return { shared, local, revision: summary.id };
}
