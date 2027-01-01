// The text editor on the sheet: the shared InlineTextEditor in place of the text it edits, which the sheet's frame
// hides meanwhile. The app draws its bar (editBar.ts), and asks and says there what the editor has to.
import { useEffect, useRef } from 'react';
import { InlineTextEditor } from '../../../src/InlineTextEditor';
import type { SourceUsage } from '../../../src/editing';
import type { Text } from './useText';
import type { SheetView } from './view';

export function TextLayer({ view, text, shown, usage, step, notice }: {
  view: SheetView; text: Text; shown: NonNullable<Text['shown']>; usage: SourceUsage;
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
    <InlineTextEditor projectId={summary.id} book={summary.viewKey} project={shown.project} spread={shown.spread}
      template={shown.template} target={shown.target} zoom={view.geometry?.sheets.find(({ spread }) => spread === shown.target.spread)?.zoom ?? 1}
      canvasReady={view.interactive} blocked={shown.blocked} save={text.save}
      close={text.close} step={step} shown={text.setShowing} notice={notice} caption={{ summary, usage }} finishRef={text.finishRef} />
  </div>;
}
