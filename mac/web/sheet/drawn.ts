// When the sheet is on the screen. Its frame has a process of its own, which draws a heavy sheet long after the frame has said that it is ready and after the page around it is
// painted. The app asks here before it shows the page in place of the sheet's preview (`kIFPaintScript` in mac/Sources/Editor/CEF/Surface.inc): until then the frame is empty.
import { renderTarget } from '../../../src/origins';

/** Less than the 2 s after which the app asks the page to paint anew. */
export const drawnMs = 1_500;

/** Resolves once the frame has drawn what it shows, or has not said so in time; at once without a frame that is ready. */
export function sheetDrawn(frame: Pick<HTMLIFrameElement, 'contentWindow'> | null, ms = drawnMs): Promise<void> {
  const target = frame?.contentWindow;
  if (!target) return Promise.resolve();
  return new Promise((resolve) => {
    const { port1, port2 } = new MessageChannel();
    const done = () => { clearTimeout(timer); port1.close(); resolve(); };
    const timer = setTimeout(done, ms);
    port1.onmessage = done;
    target.postMessage({ type: 'sheet-drawn' }, renderTarget(), [port2]);
  });
}

declare global { interface Window { __imageflowSheetDrawn?: () => Promise<void> } }
/** For the app's script. The frames of a sheet are of another origin and cannot reach it. */
export function installSheetDrawn() {
  window.__imageflowSheetDrawn = () => sheetDrawn(document.querySelector<HTMLIFrameElement>('iframe.canvas-live-frame[data-ready]'));
}
