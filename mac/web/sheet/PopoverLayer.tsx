// The popover of a node, box or element on the page: the shared EditPopover with what ImageFlow itself puts in a box, its
// photo or its text. The app draws the bar of any but a photo box's (editBar.ts).
import { EditPopover } from '../../../src/EditPopover';
import { PhotoContent, textSource } from '../../../src/BoxContent';
import type { SourceUsage } from '../../../src/editing';
import { printedCaption } from '../../../src/inline-caption';
import type { EditQueue } from './edits';
import { captionPrinted } from './CropLayer';
import type { SheetHost } from './host';
import { elementEditorOf, ownerDeclaration } from './owner';
import { cropBlocked } from './useCrop';
import type { Popover, ShownPopover } from './usePopover';
import type { BoxAt, SheetView } from './view';

export function PopoverLayer({ host, view, popover, shown, queue, usage, bars, step, openPhoto, openElement }: {
  host: SheetHost; view: SheetView; popover: Popover; shown: ShownPopover; queue: EditQueue; usage: SourceUsage; bars: HTMLElement | null;
  step: (direction: 1 | -1) => void; openPhoto: (at: BoxAt) => void; openElement: (element: string) => void;
}) {
  const { open: { spread, owner, caption }, target, summary, sheet, template, state } = shown, { page } = target;
  const { hostWindow } = host;
  const label = owner && (ownerDeclaration(view, spread, owner)?.label ?? owner.id);
  const boxOf = (box: string): BoxAt => ({ spread, ...(page ? { page } : {}), box });
  // A node with parameters of a photo box or element offers the box's or element's own editor.
  const box = !owner ? /^boxes\.([^.]+)\./.exec(target.edits[0] ?? '')?.[1] : undefined;
  const element = target.edits.map((path) => /^elements\.([^.]+)\./.exec(path)?.[1]).find(Boolean);
  const editor = element === undefined ? undefined : elementEditorOf(view, spread, element, page);
  const actions = box !== undefined && !cropBlocked(view, boxOf(box)) ? [{ id: 'adjust-crop', label: 'Adjust Crop', run: () => openPhoto(boxOf(box)) }]
    : editor && element !== undefined ? [{ id: 'open-editor', label: (editor.label ?? 'Open editor') + '…', run: () => openElement(element) }] : undefined;
  const at = owner && boxOf(owner.id);
  const change = (_update: unknown, notice: string, operation: Parameters<Popover['changeBox']>[1]) => popover.changeBox(notice, operation);
  return <EditPopover compact={owner?.type !== 'photo'} waits project={summary.project} spread={sheet} page={page} template={template}
    edits={target.edits} textFallback={target.textFallback} host={bars} finishRef={popover.finishRef}
    edit={(_change, notice, operations) => popover.save(operations, notice)} close={popover.close} step={step} title={label} actions={actions}
    source={owner?.type === 'markdown' ? textSource({ summary, spread: state, box: owner.id, label: label!, change, api: host,
      quickLook: hostWindow.quickLook, failure: (message) => hostWindow.notice(message, true),
      importText: () => hostWindow.chooseFiles('text', { spread, box: owner.id, ...(page ? { page } : {}) }) }) : undefined}>
    {owner?.type === 'photo' && at && <PhotoContent summary={summary} spread={state} box={owner.id} label={label!} change={change} setCrop={popover.setCrop}
      inspect={({ kind, id }) => hostWindow.show({ kind: kind === 'photo' ? 'photo' : 'text', id }, 'show-assets')} values={!!state.boxes[owner.id]?.photo}
      adjustCrop={cropBlocked(view, at) ? undefined : () => openPhoto(at)}
      caption={{ usage, done: popover.close, autoFocus: !!caption, printed: captionPrinted(view, at),
        save: (photo, text) => void queue.run({ label: 'Caption updated', caption: { photo, caption: text,
          before: queue.captionUnderWay(photo) ?? printedCaption(summary, photo), ...at, layout: state.definition, ofPhoto: true } }) }} />}
  </EditPopover>;
}
