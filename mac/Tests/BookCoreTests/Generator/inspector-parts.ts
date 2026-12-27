// What the native Inspector shows beside the sections of src/inspector-model.ts: what is on the sheet, the book's print
// formats, and the photo in the selected box. InspectorContents.swift says the same in Swift, and is compared with this.
import type { ProjectSummary, TemplateInfo } from '../../../../src/desktop';
import { captionSwitch } from '../../../../src/parameters';
import type { Parameters } from '../../../../src/parameters';
import { boxDeclaration, setItemKeys } from '../../../../src/photo-sets';
import type { PageSide, SpreadState } from '../../../../src/project';
import { photoName, sourceFileName } from '../../../../src/source-locations';

type SpreadContentItem = { id: string; kind: string; label: string; value: string; page: string | null; source?: string; items?: SpreadContentItem[]; overLimit?: boolean };
type FormatChoices = { current: string; missing: string | null; options: { id: string; label: string }[] } | null;
type PhotoInBox = { photo: { id: string; name: string } | null; caption: { text: string; printed: boolean } | null };

/** The book as far as these parts read it. */
export type PartsSummary = Pick<ProjectSummary, 'photoIndex' | 'photoProvided'>
  & { project: Pick<ProjectSummary['project'], 'texts'>; sources?: Record<string, { pending?: boolean } | undefined> };

export const inspectorTitles = (isCover: boolean, page: PageSide | undefined) => ({
  title: isCover ? 'Cover settings' : page ? 'Page settings' : 'Spread settings',
  contentsTitle: isCover ? 'On the cover' : page ? 'On this page' : 'On this spread',
});

// The contents of one sheet: every box the layout declares (a photo set as one entry of its own, with its items)
// and every element, in the editor's declaration order.
export function inspectorContents(current: PartsSummary, definition: TemplateInfo['spreads'][string] | undefined, state: SpreadState | undefined,
  page: PageSide | null): SpreadContentItem[] {
  if (!definition) return [];
  const photoValue = (photo: string | undefined) => {
    if (!photo) return 'Empty';
    const title = photoName(current, photo);
    return title || (current.sources?.['photo:' + photo]?.pending ? 'Loading photo…' : 'Missing photo');
  };
  const textValue = (text: string | undefined) => {
    if (!text) return 'No text';
    const reference = current.project.texts[text];
    if (!reference) return 'Missing text';
    return sourceFileName(reference);
  };
  const items: SpreadContentItem[] = [];
  for (const [id, box] of Object.entries(definition.boxes)) {
    if (box.type === 'photoSet') {
      // One row for the set, like the editor's SetRow: its count, then each item as a photo box of its own.
      const keys = setItemKeys(definition, state, id, { beyondMax: true });
      const max = (box as { max?: number }).max;
      items.push({
        id, kind: 'photoSet', label: box.label, page,
        value: keys.length ? String(keys.length) : 'Drop photos on the set to add them',
        items: keys.map((key, index) => ({
          id: key, kind: 'photo' as const, label: boxDeclaration(definition, state, key, { beyondMax: true })?.label ?? key,
          value: photoValue(state?.boxes?.[key]?.photo), page,
          ...(state?.boxes?.[key]?.photo ? { source: state.boxes[key].photo } : {}),
          ...(max !== undefined && index >= max ? { overLimit: true } : {}),
        })),
      });
    } else if (box.type === 'photo') {
      items.push({ id, kind: 'photo', label: box.label, value: photoValue(state?.boxes?.[id]?.photo), page,
        ...(state?.boxes?.[id]?.photo ? { source: state.boxes[id].photo } : {}) });
    } else if (box.type === 'markdown') {
      items.push({ id, kind: 'markdown', label: box.label, value: textValue(state?.boxes?.[id]?.text), page,
        ...(state?.boxes?.[id]?.text ? { source: state.boxes[id].text } : {}) });
    }
  }
  for (const [id, element] of Object.entries(definition.elements)) {
    items.push({ id, kind: 'element', label: element.label, page,
      value: element.editor ? element.editor.label ?? 'Custom editor' : 'Settings' });
  }
  return items;
}

// Book settings' Format selector (App.tsx: shown for more than one format, or for a saved one the template lacks).
export function formatChoices(info: Pick<TemplateInfo, 'formats' | 'formatId'>, saved: string | undefined): FormatChoices {
  const options = Object.entries(info.formats).map(([id, label]) => ({ id, label }));
  const missing = options.length > 0 && !!saved && !Object.hasOwn(info.formats, saved) ? saved : null;
  return options.length > 1 || missing ? { current: missing ?? info.formatId, missing, options } : null;
}

// Whether the template declares caption switches on any of its photo boxes (CaptionField.declaresCaptionBoxes).
function declaresCaptionSwitches(info: Pick<TemplateInfo, 'spreads' | 'coverLayouts'>) {
  return [...Object.values(info.spreads), ...Object.values(info.coverLayouts ?? {})]
    .some((layout) => Object.values(layout.boxes).some((box) => box.type !== 'markdown' && captionSwitch(box.parameters) !== undefined));
}

/** The photo in a selected photo box, and its caption: null for an empty box, the caption also for a photo the book does not list. */
export function photoInBox(current: PartsSummary, info: Pick<TemplateInfo, 'spreads' | 'coverLayouts'>, declared: { parameters: Parameters },
  photoId: string | undefined): PhotoInBox {
  const photo = photoId ? { id: photoId, name: current.photoIndex[photoId]?.title || photoId } : null;
  let caption: PhotoInBox['caption'] = null;
  if (photoId && Object.hasOwn(current.photoIndex, photoId)) {
    const entry = current.photoIndex[photoId];
    const text = Object.hasOwn(entry, 'caption') ? (entry.caption ?? '') : (current.photoProvided?.[photoId]?.caption ?? '');
    const printed = declaresCaptionSwitches(info) ? captionSwitch(declared.parameters) !== undefined : true;
    caption = { text, printed };
  }
  return { photo, caption };
}
