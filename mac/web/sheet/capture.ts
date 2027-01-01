// The picture that the app takes of the sheet as it leaves the editor, for its canvas (`prepareCapture` and `endCapture` of src/page-protocol.ts). The app has the
// pixels; only the page knows when the sheet is drawn of which revision, where it is, and what its editors draw over it. It hides those until the app is done,
// and says then whether the sheet stayed as it was: a picture of anything else is not kept.
import { renderTarget } from '../../../src/origins';
import type { PageAsks } from '../../../src/page-protocol';

type Prepared = PageAsks['prepareCapture']['result'];
/** The frame that draws the sheet, of a revision. */
export type CaptureFrame = { frame: HTMLIFrameElement; spread: string; revision: string };
export type CaptureView = {
  /** The sheet as it is on the screen, ready to be edited; undefined while it is being drawn or an editor is open on it. */
  shown(): CaptureFrame | undefined;
  /** Waits until `check` holds, which is looked at with every render; rejects after `ms`. */
  waitFor(check: () => boolean, ms: number, label: string): Promise<void>;
  /** Hides what the editors draw over the sheet, or shows it again. */
  hideOverlays(hidden: boolean): void;
};

/** How long the sheet may take to be drawn, its frame to say whether it has its pictures, and the app to take the picture. The app gives up after the first two together,
 * and after the last at the latest (`SheetCapture` of mac/Sources/LiveEditor). */
export const captureLimits = { drawnMs: 8_000, picturesMs: 1_000, takenMs: 15_000 };

/** The next time the page is painted. A page that is not seen paints nothing, and goes on after a moment. */
export const nextPaint = () => new Promise<void>((resolve) => {
  const timer = setTimeout(resolve, 120);
  requestAnimationFrame(() => { clearTimeout(timer); resolve(); });
});

/** Whether the frame has all it draws. It has another origin, so it is asked; one that does not answer in time may still be drawing. */
function picturesOf(frame: HTMLIFrameElement): Promise<Prepared['pictures']> {
  return new Promise((resolve) => {
    const { port1, port2 } = new MessageChannel();
    const done = (pictures: Prepared['pictures']) => { clearTimeout(timer); port1.close(); resolve(pictures); };
    const timer = setTimeout(() => done('drawing'), captureLimits.picturesMs);
    port1.onmessage = ({ data }) => done(data === 'drawn' || data === 'failed' ? data : 'drawing');
    frame.contentWindow!.postMessage({ type: 'sheet-pictures' }, renderTarget(), [port2]);
  });
}

export function createCapture(view: CaptureView, ask = { picturesOf, nextPaint }) {
  let current: { id: string; of?: CaptureFrame; isValid: boolean; timer: ReturnType<typeof setTimeout> } | undefined;
  const isSame = (a: CaptureFrame | undefined, b: CaptureFrame) => a?.frame === b.frame && a.spread === b.spread && a.revision === b.revision;

  function restore() {
    if (!current) return;
    clearTimeout(current.timer);
    current = undefined;
    view.hideOverlays(false);
  }
  /** After each render: the sheet is another now, or an editor is open on it. */
  function look() { if (current?.of && !isSame(view.shown(), current.of)) current.isValid = false; }

  return {
    look,
    async prepare({ capture, spread, revision }: PageAsks['prepareCapture']['params']): Promise<Prepared> {
      // The one before is over: its picture comes too late, if it ever comes.
      restore();
      const mine: NonNullable<typeof current> = current = { id: capture, isValid: true, timer: setTimeout(() => { if (current === mine) restore(); }, captureLimits.takenMs) };
      const isOver = () => { if (current !== mine) throw new Error('Another picture of the sheet was asked for.'); };
      try {
        const wanted = () => { const shown = view.shown(); return shown?.spread === spread && (!revision || shown.revision === revision) ? shown : undefined; };
        await view.waitFor(() => current !== mine || !!wanted(), captureLimits.drawnMs, 'the sheet to be drawn');
        isOver();
        const of = mine.of = wanted()!;
        view.hideOverlays(true);
        const pictures = await ask.picturesOf(of.frame);
        isOver();
        // What was hidden is off the screen with the second one.
        await ask.nextPaint();
        await ask.nextPaint();
        isOver();
        look();
        if (!mine.isValid) throw new Error('The sheet changed while its picture was prepared.');
        const { left: x, top: y, width, height } = of.frame.getBoundingClientRect();
        if (width < 1 || height < 1) throw new Error('The sheet is not on the page.');
        return { x, y, width, height, pictures };
      } catch (error) {
        if (current === mine) restore();
        throw error;
      }
    },
    end({ capture }: PageAsks['endCapture']['params']): PageAsks['endCapture']['result'] {
      if (current?.id !== capture) return { valid: false };
      look();
      const valid = current.isValid && !!current.of;
      restore();
      return { valid };
    },
  };
}
export type SheetCapture = ReturnType<typeof createCapture>;
