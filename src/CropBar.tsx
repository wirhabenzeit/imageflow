// The toolbar of a selected photo (CropEditor): the crop bar as `cropBar` describes it, drawn by `EditBar`, with the
// panels the description does not hold (Replace Photo, Crop Values, Caption) and what each of its actions does.

import { useEffect, useState } from 'react';
import type { ComponentPropsWithRef } from 'react';
import { CropPhotoPanel } from './BoxContent';
import type { BoxPhoto } from './BoxContent';
import { CaptionPanel } from './CaptionField';
import type { ProjectSummary } from './book-summary';
import { cropBar, idsOf, resolveEditBarAction } from './edit-bar';
import type { CropBarInput, EditBarAction } from './edit-bar';
import { EditBar, useBarRevision } from './EditBar';
import type { SourceUsage } from './editing';
import type { FieldNode, InspectorNode } from './inspector-model';
import type { ParameterValue } from './parameters';
import type { Turn } from './spread';

/** A row of settings of the crop toolbar, and how a value of one of its fields is saved. */
export type CropSettingsRow = { id: string; nodes: readonly InspectorNode[]; write: (field: FieldNode, value: ParameterValue) => void };

/** What the toolbar shows of the selected box besides its crop. */
export type CropBarContent = {
  summary: ProjectSummary;
  // The box's photo, where the box has saved state: the photo actions menu.
  photo?: BoxPhoto;
  turn?: (by: Turn) => void;
  // The box's own settings and the ones marked on it, unless the Inspector is docked and shows them.
  settings?: readonly CropSettingsRow[];
  // The caption of the box's photo. `printed` false: the layout never prints it, so the toolbar has no button, and only
  // Edit Caption… (`request`, a new number asks again) opens the panel.
  caption?: { photo: string; usage: SourceUsage; save: (caption: string) => void; printed?: boolean; request?: number;
    /** Told when typing in the field begins. */
    typing?: () => void };
};

type Props = CropBarContent & Pick<CropBarInput, 'box' | 'label' | 'zoom' | 'maxZoom' | 'ppi'> & {
  ref: ComponentPropsWithRef<'div'>['ref'];
  // The zoom slider: each step shows at once and saves after a pause; letting go saves it.
  slide: (value: number) => void; commit: () => void;
  zoomBy: (factor: number) => void; reset: () => void; done: () => void;
};

export function CropBar({ ref, box, label, zoom, maxZoom, ppi, summary, photo, turn, settings, caption, slide, commit, zoomBy, reset, done }: Props) {
  const [view, setView] = useState<'photos' | 'values'>();
  // The caption panel is open for one photo: another one starts closed, or open when asked for.
  const [shown, setShown] = useState(() => ({ photo: caption?.photo, open: caption?.request !== undefined }));
  if (shown.photo !== caption?.photo) setShown({ photo: caption?.photo, open: caption?.request !== undefined });
  const captionOpen = !!caption && (shown.photo === caption.photo ? shown.open : caption.request !== undefined);
  useEffect(() => { if (caption?.request !== undefined) setShown({ photo: caption.photo, open: true }); }, [caption?.request]);

  const bar = useBarRevision(cropBar({
    box, label, revision: 0, zoom, maxZoom, ppi,
    photoActions: !!photo, assigned: !!photo?.assigned, cropValues: true, canTurn: !!turn,
    settings, caption: caption && caption.printed !== false ? { open: captionOpen } : undefined,
  }));

  function act(action: EditBarAction) {
    const result = resolveEditBarAction(bar, action);
    if (!result.ok) return;
    if ('target' in result) {
      // The row is found by its group, not by the field object: a builder may hand on a copy of the field.
      const group = bar.groups.find(({ items }) => idsOf(items).includes(result.item.id))?.id;
      settings?.find((row) => 'settings:' + row.id === group)?.write(result.item.field, result.value);
      return;
    }
    switch (result.itemId) {
      case 'zoom-out': zoomBy(1 / 1.25); break;
      case 'zoom-in': zoomBy(1.25); break;
      case 'zoom': if (result.phase === 'commit') commit(); else slide(result.value as number); break;
      case 'reset-crop': reset(); break;
      case 'caption': setShown({ photo: caption?.photo, open: !captionOpen }); break;
      case 'done': done(); break;
      case 'photo-actions':
        if (result.value === 'replace-photo') setView('photos');
        else if (result.value === 'crop-values') setView('values');
        else if (result.value === 'remove-photo') photo?.remove();
        else if (result.value === 'rotate-left') turn?.('left');
        else if (result.value === 'rotate-right') turn?.('right');
        else turn?.(result.value as Turn);
    }
  }

  const photoPanel = view && photo && <CropPhotoPanel summary={summary} photo={photo} label={label} view={view} setView={setView} />;
  const captionPanel = caption && captionOpen && <CaptionPanel key={caption.photo} summary={summary} photo={caption.photo} usage={caption.usage}
    save={caption.save} typing={caption.typing} printed={caption.printed} hide={() => setShown((now) => ({ ...now, open: false }))} />;
  return <EditBar ref={ref} className="item-controls editing-bar crop-toolbar" onPointerDown={(event) => event.stopPropagation()}
    bar={bar} onAction={act}
    panels={{ [view === 'values' ? 'crop-values' : 'replace-photo']: photoPanel, caption: captionPanel }}
    // A box that prints no caption has no button, but Edit Caption… still opens the panel, before Done as the button is.
    surfaces={{ done: caption?.printed === false && captionPanel ? <div className="crop-actions">{captionPanel}</div> : undefined }} />;
}
