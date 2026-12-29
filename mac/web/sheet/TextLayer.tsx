// The text editor on the sheet: the shared InlineTextEditor in place of the text it edits, which the sheet's frame
// hides meanwhile. The app draws its bar (editBar.ts); what the editor has to ask or say itself (a discarded text, a
// draft of an earlier session, a save that failed) opens above the bar's place in `host`.
import { useEffect, useRef } from 'react';
import { InlineTextEditor } from '../../../src/InlineTextEditor';
import type { SourceUsage } from '../../../src/editing';
import type { Text } from './useText';
import type { SheetView } from './view';

export function TextLayer({ view, text, shown, usage, host, step, notice }: {
  view: SheetView; text: Text; shown: NonNullable<Text['shown']>; usage: SourceUsage; host: HTMLElement | null;
  step: (direction: 1 | -1) => void; notice: (message: string) => void;
}) {
  const layer = useRef<HTMLDivElement>(null);
  const { summary } = view.facts;
  useEffect(() => {
    const box = layer.current?.querySelector<HTMLElement>('.inline-text-editor');
    if (!box) return undefined;
    const observer = new ResizeObserver(() => text.setHeight(box.offsetHeight));
    observer.observe(box);
    return () => observer.disconnect();
  }, []);
  if (!summary) return null;
  return <div ref={layer} className="text-layer">
    <InlineTextEditor projectId={summary.id} book={summary.viewKey ?? summary.folder} project={shown.project} spread={shown.spread}
      template={shown.template} target={shown.target} zoom={view.geometry?.sheets.find(({ spread }) => spread === shown.target.spread)?.zoom ?? 1} host={host}
      canvasReady={view.interactive} blocked={shown.blocked} edit={(_change, label, operations) => text.save(operations, label)}
      close={text.close} step={step} shown={text.setShowing} notice={notice} caption={{ summary, usage }} finishRef={text.finishRef} />
  </div>;
}
