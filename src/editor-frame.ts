import { useEffect, useEffectEvent, useRef, useState } from 'react';
import type { RefObject } from 'react';
import { isRenderOrigin, renderTarget } from './origins';

// The messages a template-supplied editor frame (an element editor or layout-family controls) posts to its host.
// Drafts and committed values are the frame's own report, so each host validates them before using them.
export type FrameMessage =
  | { type: 'editor-mounted' } | { type: 'editor-ready' } | { type: 'editor-draft'; values: unknown; spread?: unknown } | { type: 'editor-size'; height: number }
  | { type: 'editor-commit'; values: unknown; spread?: unknown } | { type: 'editor-flushed'; request: number; values: unknown; spread?: unknown }
  | { type: 'editor-cancel' }
  | { type: 'editor-step'; direction: 1 | -1; values: unknown }
  | { type: 'text-size'; height: number } | { type: 'text-marks'; marks: unknown }
  | { type: 'editor-import'; request: number; accept: unknown; mode?: unknown } | { type: 'editor-notice'; message: unknown }
  | { type: 'editor-warning'; message: unknown } | { state: 'error'; message: string };

/**
 * Done's round trips, by number. The number is noted before the request is posted, and not in React's state, which may not have it yet when the answer comes (#592): each request has
 * one answer, and one that comes again, or after the request was given up or followed by another, is none.
 */
export function flushRequests() {
  let last = 0, pending: number | undefined;
  return {
    begin: () => pending = ++last,
    /** Whether this is the answer that is waited for. */
    take(request: number) {
      if (pending === undefined || request !== pending) return false;
      pending = undefined;
      return true;
    },
    giveUp() { pending = undefined; },
  };
}

// The plumbing both editor dialogs share: listening to their own frame only, its readiness and height, a failure
// it reports, and Done's flush round trip. A frame that does not answer a flush in time saves nothing: the dialog
// stays open with its draft and Done can be tried again. A late answer to an earlier request is ignored.
export function useEditorFrame(frame: RefObject<HTMLIFrameElement | null>, handlers: {
  // `spread` is an element editor's draft of the layout parameters it edits; other frames leave it out.
  draft(values: unknown, spread?: unknown): void;
  // Done after a flush, or the frame's own commit(); both carry the frame's complete draft.
  done(values: unknown, spread?: unknown): void;
  cancel(): void;
  step?(direction: 1 | -1, values: unknown): void;
  textSize?(height: number): void;
  // The marks at the caret or of the whole selection.
  textMarks?(marks: string[]): void;
  warning?(message: unknown): void;
  import?(data: Extract<FrameMessage, { type: 'editor-import' }>): void;
},
// Shown when the frame does not answer a flush. Each host that flushes names its own way to try again or leave.
flushError = 'The editor did not respond, so nothing was saved. Try again.',
options: { initialHeight?: number; minimumHeight?: number; focusOnReady?: boolean } = {}) {
  const [height, setHeight] = useState(options.initialHeight ?? 240);
  const measured = useRef(false);
  const [ready, setReady] = useState(false);
  // Mounted, possibly still drawing before it is ready (an inline editor waiting for its first view).
  const [mounted, setMounted] = useState(false);
  const [generation, setGeneration] = useState(0);
  const [error, setError] = useState('');
  const [failed, setFailed] = useState(false);
  // Done waits for the frame to finish typing in progress: a field in the frame keeps typed text until it loses
  // focus, which clicking Done out here does not cause. The request being waited for, if any.
  const [flushing, setFlushing] = useState<number>();
  const [requests] = useState(flushRequests);
  const [flushTimedOut, setFlushTimedOut] = useState(false);

  useEffect(() => {
    if (flushing === undefined) return;
    const timeout = setTimeout(() => {
      requests.giveUp();
      setFlushing(undefined);
      setError(flushError);
      setFlushTimedOut(true);
    }, 5000);
    return () => clearTimeout(timeout);
  }, [flushing, flushError]);

  const receive = useEffectEvent((event: MessageEvent<FrameMessage>) => {
    if (!isRenderOrigin(event.origin) || event.source !== frame.current?.contentWindow || !event.data) return;
    const data = event.data;
    if ('state' in data) {
      if (data.state === 'error') {
        requests.giveUp();
        setFlushing(undefined);
        setFailed(true);
        setError(data.message);
      }
    } else if (data.type === 'editor-mounted') {
      setMounted(true);
    } else if (data.type === 'editor-ready') {
      setMounted(true);
      setReady(true);
      setGeneration((value) => value + 1);
      if (options.focusOnReady !== false) frame.current?.focus({ preventScroll: true });
    } else if (data.type === 'editor-draft') {
      if (!failed) setError('');
      handlers.draft(data.values, data.spread);
    } else if (data.type === 'editor-warning') {
      handlers.warning?.(data.message);
    } else if (data.type === 'editor-notice') {
      if (!failed && typeof data.message === 'string') setError(data.message);
    } else if (data.type === 'editor-import') {
      handlers.import?.(data);
    } else if (data.type === 'editor-size') {
      if (Number.isFinite(data.height) && data.height > 0 && !measured.current) {
        measured.current = true;
        setHeight(Math.max(options.minimumHeight ?? 120, Math.min(data.height, window.innerHeight * 0.7)));
      }
    } else if (data.type === 'editor-flushed') {
      if (!requests.take(data.request)) return;
      setFlushing(undefined);
      handlers.done(data.values, data.spread);
    } else if (data.type === 'editor-commit') handlers.done(data.values, data.spread);
    else if (data.type === 'editor-cancel') handlers.cancel();
    else if (data.type === 'editor-step') handlers.step?.(data.direction, data.values);
    else if (data.type === 'text-size' && Number.isFinite(data.height) && data.height > 0) handlers.textSize?.(data.height);
    else if (data.type === 'text-marks' && Array.isArray(data.marks)) handlers.textMarks?.(data.marks.filter((mark) => typeof mark === 'string'));
  });
  useEffect(() => {
    const listener = (event: MessageEvent) => receive(event);
    window.addEventListener('message', listener);
    return () => window.removeEventListener('message', listener);
  }, []);

  // Asks the frame to apply what is being typed and reply with its complete draft; only that reply saves. Returns
  // false when there is no frame to ask (one still loading has nothing typed to apply), so the caller saves at once.
  function flush() {
    const target = frame.current?.contentWindow;
    if (!ready || !target) return false;
    const request = requests.begin();
    setFlushing(request);
    setFlushTimedOut(false);
    setError('');
    target.postMessage({ type: 'editor-flush', request }, renderTarget());
    return true;
  }

  return { height, ready, mounted, generation, error, setError, failed, flushing, flushTimedOut, flush };
}
