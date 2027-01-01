import { useEffect, useEffectEvent, useRef, useState } from 'react';
import type { BookGeometry } from './book-geometry';
import type { ProjectSummary } from './book-summary';
import type { EditOperations, TypedDraft } from './edit-operations';
import { frameSandbox, renderOrigin, renderTarget } from './origins';
import type { TemplateInfo } from './template-info';
import { readEdit, resolveEditPath } from './editing';
import type { EditTarget, SourceUsage } from './editing';
import { useEditBar } from './edit-bar-host';
import type { BarState } from './edit-bar-host';
import { useEditorFrame } from './editor-frame';
import { captionElsewhere, captionPhoto, printedCaption } from './inline-caption';
import type { CaptionPlace } from './inline-caption';
import { captionKey, captionParameter, textEditorOwner, textField, textProblem } from './inline-text';
import { coverInstance, scopeSpread } from './project';
import type { Project, SpreadState } from './project';
import type { FinishRef } from './editor-session';

/** Bold, italic and strikethrough, for text that takes inline Markdown. */
const marks = [['bold', 'Bold', 'B'], ['italic', 'Italic', 'I'], ['strike', 'Strikethrough', 'S']] as const;

// The field as the operation `set_parameter` of mac/Sources/Agents/CommandSchemas.swift names it.
function fieldAddress(spread: string, { scope, page, owner }: EditTarget) {
  if (scope === 'document') return { scope };
  const cover = spread === coverInstance;
  return { scope: scope === 'spread' && cover ? 'cover' as const : scope, ...(cover ? scope === 'spread' ? {} : { cover: true as const } : { spread, ...(page ? { page } : {}) }), ...(owner ? { owner } : {}) };
}

// The text of a field or caption, typed in place of the text on the sheet. What is typed, the caret and a composition are the browser's. The app keeps a backup of it, offers
// one of an earlier time, asks before it is discarded and says why it was not saved (mac/Sources/LiveEditor/LivePage.swift): it hears of all this as the state of the bar.
//
// `caption` is what a photo's caption (a target with `caption`, from ctx.Caption) is read and saved with: the photos'
// own entries, and where each is placed, for the hint that the caption changes there too (UI-019).
export function InlineTextEditor({ projectId, book, project, spread, template, target, zoom, canvasReady, blocked,
  save, close, step, shown, notice, caption, finishRef }: {
  // `book` identifies the book across saves, reloads and launches (unlike `projectId`, a revision): backups are kept under it.
  projectId: string; book: string; project: Project; spread: SpreadState; template: TemplateInfo; target: BookGeometry['targets'][number];
  zoom: number; canvasReady: boolean; blocked?: string;
  // `draft` names the backup that goes once the book has the edit. Resolves to false where the app refused it or did not answer.
  save: (operations: EditOperations, label: string, draft: TypedDraft) => Promise<boolean>; close: () => void; step: (direction: 1 | -1) => void;
  shown: (showing: boolean) => void;
  notice: (message: string) => void;
  caption?: { summary: ProjectSummary; usage: SourceUsage };
  // For a page that finishes the editor itself: save as Done does and wait for its save.
  finishRef?: FinishRef;
}) {
  const layout = scopeSpread(spread, target.page)?.definition ?? '';
  // One stable frame and baseline per opening. Saves and unrelated book redraws never replace pending typing.
  const [opened] = useState(() => {
    const frameSource = (query: string) => renderOrigin() + '/render/' + projectId + '?view=inline-text&spread=' + encodeURIComponent(spread.id) +
      (target.page ? '&page=' + target.page : '') + query + '&occurrence=' + target.occurrence;
    if (target.caption !== undefined) {
      // A caption starts from the text the template printed, and belongs to the photo the box showed when it opened.
      const at: CaptionPlace = { spread: spread.id, ...(target.page ? { page: target.page } : {}), box: target.caption, layout };
      const photo = captionPhoto(project, at);
      return { key: captionKey, param: captionParameter, layout, caption: { at, photo }, before: photo && caption ? printedCaption(caption.summary, photo) : '',
        backup: textField(book, spread.id, target.page, captionKey, target.caption), source: frameSource('&caption=' + encodeURIComponent(target.caption)) };
    }
    const field = resolveEditPath(template, layout, target.edits[0], target.page, scopeSpread(spread, target.page))!;
    return { key: field.path, param: field.param, layout, field, before: String(readEdit(project, spread, field)),
      backup: textField(book, spread.id, target.page, field.path), source: frameSource('&parameter=' + encodeURIComponent(field.path)) };
  });
  const frame = useRef<HTMLIFrameElement>(null);
  const inlineBox = useRef<HTMLDivElement>(null);
  const draft = useRef(opened.before);
  const [typing, setTyping] = useState(opened.before);
  // Each opening has a backup of its own, so that two windows do not write over each other's.
  const [session] = useState(() => crypto.randomUUID());
  // Escape over unsaved typing: the app asks whether it is to go. Its Discard does not.
  const [confirming, setConfirming] = useState(false);
  const [active, setActive] = useState<string[]>([]);
  const [textHeight, setTextHeight] = useState(0);
  // Why the last attempt to save did not; typing on does not settle it, another attempt does.
  const [problem, setProblem] = useState<BarState['problem']>();
  const saving = useRef(false);
  const [finishing, setFinishing] = useState(false);
  const [saved, setSaved] = useState(false);
  const after = useRef<(() => void) | undefined>(undefined);
  const finishWait = useRef<{ resolve: () => void; reject: (error: Error) => void } | null>(null);
  const finishRun = useRef<Promise<void> | null>(null);
  const settleFinish = (error?: unknown) => {
    const waiting = finishWait.current;
    if (!waiting) return;
    finishWait.current = null;
    finishRun.current = null;
    if (error === undefined) waiting.resolve();
    else waiting.reject(error instanceof Error ? error : new Error(String(error)));
  };
  const latestStep = useRef(step);
  latestStep.current = step;
  // A caption is stale once its box shows another photo or layout, or its photo's caption changed elsewhere meanwhile.
  const stale = layout !== opened.layout || (opened.caption
    ? !opened.caption.photo || !caption || captionPhoto(project, opened.caption.at) !== opened.caption.photo ||
      (!saving.current && !saved && printedCaption(caption.summary, opened.caption.photo) !== opened.before)
    : !!textEditorOwner(template, layout, opened.field.path) ||
      JSON.stringify(resolveEditPath(template, layout, opened.field.path, target.page, scopeSpread(spread, target.page))) !== JSON.stringify(opened.field) ||
      (!saving.current && !saved && String(readEdit(project, spread, opened.field)) !== opened.before));
  const disabled = !!blocked || stale || finishing;
  const text = (reported: unknown) => {
    if (reported && typeof reported === 'object' && typeof (reported as Record<string, unknown>)[opened.key] === 'string') {
      if (draft.current === (reported as Record<string, string>)[opened.key]) return;
      draft.current = (reported as Record<string, string>)[opened.key];
      setTyping(draft.current);
      setConfirming(false);
    }
  };
  const { ready, error, failed, flush, flushing, flushTimedOut } = useEditorFrame(frame, {
    draft: text,
    done: (reported) => { text(reported); void apply(); },
    cancel: () => requestDiscard(),
    step: (direction, reported) => { text(reported); after.current = () => latestStep.current(direction); void apply(); },
    textSize: setTextHeight,
    textMarks: setActive,
  }, 'The text has not finished composing.', { focusOnReady: false });

  async function apply() {
    if (saving.current || saved) return;
    const invalid = textProblem(opened.param, draft.current);
    if (invalid || blocked || stale || failed) {
      setProblem(invalid ? { kind: 'invalid', detail: invalid } : undefined);
      after.current = undefined;
      settleFinish(new Error(invalid || 'This text cannot be saved right now.'));
      return;
    }
    if (draft.current === opened.before) { close(); after.current?.(); settleFinish(); return; }
    saving.current = true;
    setFinishing(true);
    setProblem(undefined);
    const saveAs = (value: string, before: string) => {
      const operations: EditOperations | undefined = opened.field ? [{ op: 'set_parameter', ...fieldAddress(spread.id, opened.field), key: opened.field.key, value }]
        : opened.caption?.photo ? { caption: { photo: opened.caption.photo, caption: value, before, ...opened.caption.at } } : undefined;
      return operations ? save(operations, opened.param.label + ' updated', { field: opened.backup, session }) : Promise.resolve(false);
    };
    // A key that was pressed just before the frame stopped taking them comes while the text before it is being saved: it is saved too before the editor closes.
    let before = opened.before, isSaved: boolean;
    do {
      const value = draft.current;
      isSaved = await saveAs(value, before);
      before = value;
    } while (isSaved && draft.current !== before);
    if (isSaved) {
      setSaved(true);
      if (finishWait.current) close();
      settleFinish();
    } else {
      saving.current = false;
      setFinishing(false);
      setProblem({ kind: 'not-saved' });
      after.current = undefined;
      settleFinish(new Error('The text could not be saved.'));
    }
  }
  // Goes the same way as Done, waiting until the frame reports its draft and the save commits.
  function finishNow() {
    if (finishRun.current) return finishRun.current;
    if (saved) { close(); return Promise.resolve(); }
    // A frame that already failed reported why. Flushing it would clear that message (`flush` resets the error)
    // and wait out a reply a failed frame never sends, so its own error is reported at once.
    if (failed) return Promise.reject(new Error(error || 'The text editor did not respond.'));
    const promise = new Promise<void>((resolve, reject) => { finishWait.current = { resolve, reject }; });
    finishRun.current = promise;
    requestClose();
    return promise;
  }
  useEffect(() => {
    if (!finishWait.current) return;
    if (failed || flushTimedOut) settleFinish(new Error(error || 'The text editor did not respond.'));
  }, [failed, flushTimedOut, error]);
  const finishLatest = useRef(finishNow);
  finishLatest.current = finishNow;
  useEffect(() => {
    if (!finishRef) return;
    const finish = () => finishLatest.current();
    finishRef.current = finish;
    return () => {
      if (finishRef.current === finish) finishRef.current = null;
      settleFinish(new Error('The text editor closed before finishing.'));
    };
  }, [finishRef]);
  // Keep the replacement visible until the confirmed artwork has rendered, including a click that opens another field.
  useEffect(() => {
    if (!saved || !canvasReady) return;
    close();
    after.current?.();
  }, [saved, canvasReady, close]);
  function requestDiscard() {
    if (saving.current) return;
    if (draft.current === opened.before) close();
    // Escape once more goes on with the typing.
    else if (confirming) keepEditing();
    else setConfirming(true);
  }
  function keepEditing() {
    setConfirming(false);
    takeKeys();
  }
  function takeKeys() {
    frame.current?.focus({ preventScroll: true });
    frame.current?.contentWindow?.postMessage({ type: 'text-focus' }, renderTarget());
  }
  // A frame with a sandbox does not get the keys by asking for them in itself.
  useEffect(() => { if (ready) takeKeys(); }, [ready]);
  function requestClose(action?: () => void) {
    if (action) after.current = action;
    if (saving.current || saved || flushing !== undefined) return;
    if (!flush()) void apply();
  }
  const latestRequestClose = useRef(requestClose);
  latestRequestClose.current = requestClose;
  const latestNotice = useRef(notice);
  latestNotice.current = notice;
  useEffect(() => {
    let replaying = false;
    const inside = (target: EventTarget | null) => inlineBox.current?.contains(target as Node);
    const pointer = (event: Event) => {
      if (inside(event.target)) return;
      // Hold the whole gesture until typing settles. In particular, do not start a photo drag underneath it.
      event.preventDefault();
      event.stopImmediatePropagation();
    };
    const outside = (event: MouseEvent) => {
      if (replaying || inside(event.target)) return;
      const clicked = event.target;
      if (!(clicked instanceof Element)) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      latestRequestClose.current(() => {
        if (!clicked.isConnected) return;
        // Browser file inputs, links and explicitly marked actions need a fresh, trusted activation. Never pretend
        // that a synthetic event grants one: finish the edit and ask for the actual action on the next click.
        if (clicked.closest('a[href], input[type="file"], [data-requires-user-activation]')) {
          latestNotice.current('Text saved. Click again to continue.');
          return;
        }
        clicked.closest<HTMLElement>('input, textarea, select, button, [tabindex]')?.focus({ preventScroll: true });
        replaying = true;
        try { clicked.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window,
          clientX: event.clientX, clientY: event.clientY, detail: event.detail, button: event.button,
          metaKey: event.metaKey, ctrlKey: event.ctrlKey, altKey: event.altKey, shiftKey: event.shiftKey })); }
        finally { replaying = false; }
      });
    };
    document.addEventListener('pointerdown', pointer, true);
    document.addEventListener('mousedown', pointer, true);
    document.addEventListener('click', outside, true);
    return () => {
      document.removeEventListener('pointerdown', pointer, true);
      document.removeEventListener('mousedown', pointer, true);
      document.removeEventListener('click', outside, true);
    };
  }, []);
  useEffect(() => {
    if (ready) frame.current?.contentWindow?.postMessage({ type: 'text-disabled', disabled }, renderTarget());
  }, [ready, disabled]);
  const onShown = useEffectEvent(shown);
  useEffect(() => { onShown(ready && !failed); return () => onShown(false); }, [ready, failed]);
  // A caption belongs to the photo, so typing it here changes it wherever else the photo is placed: say where.
  const elsewhere = opened.caption?.photo && caption ? captionElsewhere(caption.usage, opened.caption.photo, spread.id) : undefined;
  const formatting = opened.param.type === 'string' && opened.param.markdown === 'inline';
  // After Done the editor stays open until its own save has rendered. That render pauses the held editor, but it is this
  // editor's save, not a change to warn about.
  const shownProblem: BarState['problem'] = problem ?? (stale ? { kind: 'changed' } : blocked && !finishing ? { kind: 'paused', detail: blocked }
    : flushTimedOut ? { kind: 'no-answer' } : failed || error ? { kind: 'failed', detail: error } : undefined);
  useEditBar({
    kind: 'text', label: opened.param.label,
    draft: { field: opened.backup, session, text: typing, before: opened.before },
    buttons: formatting ? marks.map(([id, label, symbol]) => ({ id, label, symbol, active: active.includes(id), disabled: disabled || !ready })) : [],
    ...(confirming && !finishing ? { asksToDiscard: true } : {}), ...(shownProblem ? { problem: shownProblem } : {}),
    takesText: ready && !disabled, ...(elsewhere ? { elsewhere } : {}),
  }, (action) => {
    switch (action.name) {
      case 'format':
        if (!formatting || disabled || !ready || !marks.some(([id]) => id === action.mark)) return false;
        frame.current?.contentWindow?.postMessage({ type: 'text-format', mark: action.mark }, renderTarget());
        return true;
      case 'replace':
        if (disabled || !ready) return false;
        frame.current?.contentWindow?.postMessage({ type: 'text-replace', value: action.text }, renderTarget());
        return true;
      case 'keep':
        keepEditing();
        return true;
      case 'done':
        if (finishing || flushing !== undefined) return false;
        requestClose();
        return true;
      case 'discard':
        if (finishing) return false;
        close();
        return true;
      default: return false;
    }
  });
  return (
    <div ref={inlineBox} className={'inline-editor inline-text-editor' + (ready && !failed ? ' showing' : '')}
      style={{ left: target.x, top: target.y, width: target.width / zoom, height: Math.max(target.height / zoom, textHeight),
        transform: 'scale(' + zoom + ')', '--inline-zoom': zoom } as React.CSSProperties}
      onPointerDown={(event) => event.stopPropagation()} onClick={(event) => event.stopPropagation()}
      onDoubleClick={(event) => event.stopPropagation()} onMouseMove={(event) => event.stopPropagation()}>
      <iframe ref={frame} sandbox={frameSandbox} title={'Edit ' + opened.param.label + ' on page'} className="inline-editor-frame"
        src={opened.source} inert={!ready || finishing} />
    </div>
  );
}
