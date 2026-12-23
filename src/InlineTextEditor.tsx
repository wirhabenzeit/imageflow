import { composingKey } from './editor-keys';
import { useEffect, useEffectEvent, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { renderOrigin } from './desktop';
import type { BookGeometry, ProjectSummary, TemplateInfo } from './desktop';
import { readEdit, resolveEditPath } from './editing';
import type { EditTarget, SourceUsage } from './editing';
import type { EditOperation, EditOperations } from './desktop';
import { resolveEditBarAction, textBar } from './edit-bar';
import type { EditBarAction } from './edit-bar';
import { EditBar, useBarRevision } from './EditBar';
import { DiscardPrompt } from './EditingBar';
import { useEditorFrame } from './editor-frame';
import { captionElsewhere, captionPhoto, printedCaption, saveInlineCaption } from './inline-caption';
import type { CaptionPlace } from './inline-caption';
import { backUpInlineDraft, forgetInlineDraft, inlineDraftField, recoverableInlineDraft } from './inline-draft';
import { captionKey, captionParameter, saveInlineText, textEditorOwner, textProblem } from './inline-text';
import type { Edit } from './Inspector';
import { coverInstance, scopeSpread } from './project';
import { boxDeclaration } from './photo-sets';
import type { Project, SpreadState } from './project';
import type { EmbeddedFinishRef } from './embedded-editor';

// The native shell's edit bar (installed on `window` by mac/service/live-editor.mjs; absent in the standalone app).
type EditBarHost = { publish(kind: string, state: object, run: (name: string, payload: Record<string, unknown>) => boolean): void; retract(kind: string, run: unknown): void };

// The field as the operation `set_parameter` of src/project-commands.ts names it.
function fieldAddress(spread: string, { scope, page, owner }: EditTarget) {
  if (scope === 'document') return { scope };
  const cover = spread === coverInstance;
  return { scope: scope === 'spread' && cover ? 'cover' : scope, ...(cover ? scope === 'spread' ? {} : { cover: true } : { spread, ...(page ? { page } : {}) }), ...(owner ? { owner } : {}) };
}

// `caption` is what a photo's caption (a target with `caption`, from ctx.Caption) is read and saved with: the photos'
// own entries, and where each is placed, for the hint that the caption changes there too (UI-019).
export function InlineTextEditor({ projectId, book, project, spread, template, target, zoom, host, canvasReady, blocked,
  edit, close, step, shown, notice, caption, finishRef }: {
  // `book` identifies the book across saves, reloads and launches (unlike `projectId`, a revision): drafts are backed up under it.
  projectId: string; book: string; project: Project; spread: SpreadState; template: TemplateInfo; target: BookGeometry['targets'][number];
  zoom: number; host: HTMLElement | null; canvasReady: boolean; blocked?: string;
  edit: (change: Edit, notice?: string, operations?: EditOperations) => Promise<boolean>; close: () => void; step: (direction: 1 | -1) => void;
  shown: (showing: boolean) => void;
  notice: (message: string) => void;
  caption?: { summary: ProjectSummary; usage: SourceUsage };
  // Embedded editor lifecycle: finish this editor explicitly and wait for its save, instead of clicking Done.
  finishRef?: EmbeddedFinishRef;
}) {
  const layout = scopeSpread(spread, target.page)?.definition ?? '';
  // One stable frame and baseline per opening. Saves and unrelated book redraws never replace pending typing.
  const [opened] = useState(() => {
    const frameSource = (query: string) => renderOrigin + '/render/' + projectId + '?view=inline-text&spread=' + encodeURIComponent(spread.id) +
      (target.page ? '&page=' + target.page : '') + query + '&occurrence=' + target.occurrence;
    if (target.caption !== undefined) {
      // A caption starts from the text the template printed, and belongs to the photo the box showed when it opened.
      const at: CaptionPlace = { spread: spread.id, ...(target.page ? { page: target.page } : {}), box: target.caption, layout };
      const photo = captionPhoto(project, at);
      return { key: captionKey, param: captionParameter, layout, caption: { at, photo }, before: photo && caption ? printedCaption(caption.summary, photo) : '',
        backup: inlineDraftField(book, spread.id, target.page, captionKey, target.caption), source: frameSource('&caption=' + encodeURIComponent(target.caption)) };
    }
    const field = resolveEditPath(template, layout, target.edits[0], target.page, scopeSpread(spread, target.page))!;
    return { key: field.path, param: field.param, layout, field, before: String(readEdit(project, spread, field)),
      backup: inlineDraftField(book, spread.id, target.page, field.path), source: frameSource('&parameter=' + encodeURIComponent(field.path)) };
  });
  // Return adds a line in multi-line text, so saving from the keyboard takes ⌘Return there.
  const saveKey = opened.param.type === 'string' && opened.param.multiline ? '⌘↩' : '↩';
  const frame = useRef<HTMLIFrameElement>(null);
  const panel = useRef<HTMLDivElement>(null);
  const inlineBox = useRef<HTMLDivElement>(null);
  const draft = useRef(opened.before);
  const [typing, setTyping] = useState(opened.before);
  // Typing is backed up as it changes, so that no way of closing the editor loses it: opening the field again offers
  // the newest draft an earlier session left unsaved (see inline-draft).
  const [session] = useState(() => crypto.randomUUID());
  const [recovered, setRecovered] = useState(() => recoverableInlineDraft(opened.backup, session, opened.before));
  // Escape with unsaved typing asks first; the Discard button does not.
  const [confirming, setConfirming] = useState(false);
  const [textHeight, setTextHeight] = useState(0);
  const [problem, setProblem] = useState('');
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
      backUpInlineDraft(opened.backup, { session, text: draft.current, before: opened.before, at: Date.now() });
    }
  };
  const { ready, error, failed, flush, flushing, flushTimedOut } = useEditorFrame(frame, {
    draft: text,
    done: (reported) => { text(reported); void apply(); },
    cancel: () => requestDiscard(),
    step: (direction, reported) => { text(reported); after.current = () => latestStep.current(direction); void apply(); },
    textSize: setTextHeight,
  }, 'The text has not finished composing. Your typing is kept. Finish the input and try Done again, or choose Discard to continue.', { focusOnReady: false });

  async function apply() {
    if (saving.current || saved) return;
    const invalid = textProblem(opened.param, draft.current);
    if (invalid || blocked || stale || failed) {
      const message = invalid ? invalid + ' Fix the text or choose Discard to continue.' : 'This text cannot be saved right now. Copy your typing below, then choose Discard to continue.';
      setProblem(message);
      after.current = undefined;
      settleFinish(new Error(message));
      return;
    }
    if (draft.current === opened.before) { close(); after.current?.(); settleFinish(); return; }
    saving.current = true;
    setFinishing(true);
    setProblem('');
    const value = draft.current;
    // A caption saves as Edit Caption… does, switching on Show caption for a photo's first caption (UI-014).
    const captioned = opened.caption?.photo && caption && { ...opened.caption, photo: opened.caption.photo, summary: caption.summary };
    const captionOperations: EditOperation[] = [];
    const applied = await edit((files) => (captioned
      ? saveInlineCaption(files, captioned.summary, captioned.at, boxDeclaration(template.spreads[captioned.at.layout], scopeSpread(spread, target.page), captioned.at.box, { beyondMax: true })?.parameters, captioned.photo, opened.before, value, captionOperations)
      : opened.field && saveInlineText(files.project, template, spread.id, opened.layout, opened.field, opened.before, value)) ? undefined : false,
    opened.param.label + ' updated', opened.field ? [{ op: 'set_parameter', ...fieldAddress(spread.id, opened.field), key: opened.field.key, value }] : () => captionOperations);
    if (applied) {
      forgetInlineDraft(opened.backup);
      setSaved(true);
      if (finishWait.current) close();
      settleFinish();
    }
    else {
      saving.current = false;
      setFinishing(false);
      const message = 'The text could not be saved. Your typing is kept. Try Done again, or copy it below and choose Discard to continue.';
      setProblem(message);
      after.current = undefined;
      settleFinish(new Error(message));
    }
  }
  // The embedded lifecycle flushes the same Done path, waiting until the frame reports its draft and the save commits.
  function finishEmbedded() {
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
  const finishLatest = useRef(finishEmbedded);
  finishLatest.current = finishEmbedded;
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
    else setConfirming(true);
  }
  function keepEditing() {
    setConfirming(false);
    frame.current?.focus({ preventScroll: true });
    frame.current?.contentWindow?.postMessage({ type: 'text-focus' }, renderOrigin);
  }
  function restore(draft: NonNullable<typeof recovered>) {
    frame.current?.contentWindow?.postMessage({ type: 'text-replace', value: draft.text }, renderOrigin);
    forgetInlineDraft(opened.backup, draft.session);
    setRecovered(undefined);
  }
  function dismissRestore(draft: NonNullable<typeof recovered>) {
    forgetInlineDraft(opened.backup, draft.session);
    setRecovered(undefined);
    keepEditing();
  }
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
    const inside = (target: EventTarget | null) => panel.current?.contains(target as Node) || inlineBox.current?.contains(target as Node);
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
    if (ready) frame.current?.contentWindow?.postMessage({ type: 'text-disabled', disabled }, renderOrigin);
  }, [ready, disabled]);
  const onShown = useEffectEvent(shown);
  useEffect(() => { onShown(ready && !failed); return () => onShown(false); }, [ready, failed]);
  // A caption belongs to the photo, so typing it here changes it wherever else the photo is placed: say where.
  const elsewhere = opened.caption?.photo && caption ? captionElsewhere(caption.usage, opened.caption.photo, spread.id) : undefined;
  // After Done the editor stays open until its own save has rendered. That render pauses the held editor in App,
  // but it is this editor's save, not a change to warn about, so no recovery message shows meanwhile.
  const message = problem || (stale ? (opened.caption ? 'This caption' : 'This field') + ' changed while you were typing. Copy your text below, then choose Discard to continue.'
    : blocked && !finishing ? blocked + ' Your typing is kept. Wait, or copy it below and choose Discard to continue.' : '') || error;
  // The bar as `textBar` describes it; the question and messages above its actions are the app's own surfaces.
  const bar = useBarRevision(textBar({
    field: opened.key, label: opened.param.label, revision: 0, formatting: opened.param.type === 'string' && opened.param.markdown === 'inline',
    ready, blocked: !!blocked, stale, finishing, flushing: flushing !== undefined, saveKey, elsewhere,
  }));
  function act(action: EditBarAction) {
    const result = resolveEditBarAction(bar, action);
    if (!result.ok || !('itemId' in result)) return;
    if (result.itemId === 'discard') close();
    else if (result.itemId === 'done') requestClose();
    else frame.current?.contentWindow?.postMessage({ type: 'text-format', mark: result.itemId }, renderOrigin);
  }
  // The native Mac shell draws this bar itself (window.__imageflowEditBar); in the standalone app nothing listens.
  // The frame does not report which marks are active at the caret, so formatting buttons never show as pressed.
  const formatting = opened.param.type === 'string' && opened.param.markdown === 'inline';
  const barRun = useRef<(name: string, payload: Record<string, unknown>) => boolean>(() => false);
  barRun.current = (name, payload) => {
    if (name === 'format' && formatting && typeof payload.id === 'string' && ['bold', 'italic', 'strike'].includes(payload.id)) {
      if (disabled || !ready) return false;
      frame.current?.contentWindow?.postMessage({ type: 'text-format', mark: payload.id }, renderOrigin);
    } else if (name === 'done') {
      if (finishing || flushing !== undefined) return false;
      requestClose();
    } else if (name === 'discard') {
      if (finishing) return false;
      close();
    } else return false;
    return true;
  };
  // `draft` is for the native shell alone: it keeps what is typed, since this page's own backup (localStorage of a
  // loopback origin) does not survive the shell starting its document service again. Nothing in Electron reads it.
  const barState = {
    kind: 'text' as const, label: opened.param.label,
    draft: { field: opened.backup, session, text: typing, before: opened.before },
    buttons: formatting ? ([['bold', 'Bold', 'B'], ['italic', 'Italic', 'I'], ['strike', 'Strikethrough', 'S']] as const)
      .map(([id, name, symbol]) => ({ id, label: name, symbol, active: false, disabled: disabled || !ready })) : [],
  };
  const barKey = JSON.stringify(barState);
  useEffect(() => {
    const bar = (window as unknown as { __imageflowEditBar?: EditBarHost }).__imageflowEditBar;
    if (!bar) return;
    const run = (name: string, payload: Record<string, unknown>) => barRun.current(name, payload);
    bar.publish('text', barState, run);
    return () => bar.retract('text', run);
  }, [barKey]);
  const above = confirming && !finishing ? <DiscardPrompt subject={opened.param.label} keep={keepEditing} discard={close} />
    : message ? <div className="bar-flyout inline-text-recovery" role="alert"><p>{message}</p>
      <textarea aria-label="Unsaved text — copy before discarding" readOnly value={typing} /></div>
    : recovered && !finishing && <div className="bar-flyout inline-text-note inline-text-restore" role="status">
      <p>Unsaved text from {draftTime(recovered.at)}{recovered.before !== opened.before ? ', typed before this field last changed' : ''}:</p>
      <blockquote>{recovered.text.length > 160 ? recovered.text.slice(0, 160) + '…' : recovered.text || '(empty)'}</blockquote>
      <div className="inline-text-actions">
        <button type="button" disabled={disabled || !ready} onClick={() => restore(recovered)}>Restore</button>
        <button type="button" onClick={() => dismissRestore(recovered)}>Dismiss</button>
      </div></div>;
  const toolbar = host && createPortal(<EditBar className="item-controls editing-bar inline-editor-bar inline-text-bar" ref={panel}
    bar={bar} onAction={act} surfaces={{ actions: above }} onPointerDown={(event) => event.stopPropagation()}
    onClick={(event) => event.stopPropagation()} onKeyDown={(event) => {
      event.stopPropagation();
      if (event.key !== 'Escape' || composingKey(event.nativeEvent)) return;
      event.preventDefault();
      if (confirming) keepEditing(); else requestDiscard();
    }} />, host);
  return <>
    <div ref={inlineBox} className={'inline-editor inline-text-editor' + (ready && !failed ? ' showing' : '')}
      style={{ left: target.x, top: target.y, width: target.width / zoom, height: Math.max(target.height / zoom, textHeight),
        transform: 'scale(' + zoom + ')', '--inline-zoom': zoom } as React.CSSProperties}
      onPointerDown={(event) => event.stopPropagation()} onClick={(event) => event.stopPropagation()}
      onDoubleClick={(event) => event.stopPropagation()} onMouseMove={(event) => event.stopPropagation()}>
      <iframe ref={frame} title={'Edit ' + opened.param.label + ' on page'} className="inline-editor-frame"
        src={opened.source} inert={!ready || finishing} />
    </div>
    {toolbar}
  </>;
}

// When a backed-up draft was typed: the time today, else the date and time.
function draftTime(at: number) {
  const date = new Date(at);
  return date.toDateString() === new Date().toDateString()
    ? date.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
    : date.toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' });
}
