import { appliesOnReturn, composingKey } from './editor-keys';
import { useContext, useEffect, useLayoutEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import type { ImportMode } from './source-locations';
import type { BookGeometry, Rect } from './book-geometry';
import type { EditOperation } from './edit-operations';
import { renderOrigin, renderTarget } from './origins';
import type { TemplateInfo } from './template-info';
import { isParameterValue, resolveParams } from './parameters';
import type { ParameterValue } from './parameters';
import { scopeSpread } from './project';
import type { Project, SpreadState, Values } from './project';
import { visibleControls } from './controls';
import { Field, ModelFields, ModelList, ProjectFilesContext } from './Fields';
import { editableSpread } from './page-editor';
import { editorFallback, fieldIsOn, sheetOfField, writeField, writeFieldIn } from './inspector-model';
import type { FieldNode } from './inspector-model';
import type { HostSurface } from './runtime-exports';
import { usePanelModel } from './panel-model';
import { CloseButton } from './EditingBar';
import { elementBar, resolveEditBarAction } from './edit-bar';
import type { EditBarAction } from './edit-bar';
import { EditBar, useBarRevision, useNativeBar } from './EditBar';
import { useEditorFrame } from './editor-frame';
import { applyEditorChanges, changedValues, editingContext, editorOperations, queuedEditorSave } from './editor-session';
import type { EditorState, EditorTarget } from './editor-session';
import type { FinishRef } from './editor-session';
import type { Edit } from './editing';

// Template components report values from an isolated frame. Apply each valid change through the app's save
// queue, keeping the frame mounted while the book renders. Closing flushes any field still being typed.
// The same panel runs an element's editor and a document editor (`target`). `params` are the document's saved
// parameters; `project` names the current render session, which the frame reads its context from.
//
// Inline (`presentation: 'inline'`), the same frame sits on the page instead, in the rectangle of the element or
// marked node it edits (`placement`, in the stage's coordinates), at its printed size scaled like the page, and the
// app hides that occurrence's artwork once the editor is ready (`shown`). The frame stays mounted while the book
// redraws, scrolls or zooms around it; only its position and scale follow. The element's other parameters, and
// moving the editor to the panel, sit in a toolbar under the canvas, so no panel covers the artwork.
export type InlinePlacement = Rect & { zoom: number };
export function ElementEditorDialog({ project, book, template, spread: sheet, params, target, blocked, canvasReady, edit, close, importFile, prepare, network = '', host, inspectorHost, geometry,
  presentation = 'dialog', without = [], placement, stage, shown, click, finishRef }: {
  // `project` is the render session the frame reads; `book` the saved book, which the generated controls are described from.
  project: string; book: Project; template: TemplateInfo; spread: SpreadState; params: Values; target: EditorTarget;
  blocked?: string; canvasReady: boolean; host?: HTMLElement | null; inspectorHost?: HTMLElement | null;
  geometry?: BookGeometry;
  presentation?: 'dialog' | 'inline';
  // The panel surfaces the host lacks (`hostSurfaces`): without `panel-editors` a dialog has no frame and draws the editor's
  // generated controls instead (ADR 0016). An inline editor stays on the page either way.
  without?: readonly HostSurface[];
  // Inline only: where the frame goes (undefined while the node is not on the page), the stage it is drawn in, whether
  // the frame is showing in place of the artwork, and moving this editor to the panel.
  placement?: InlinePlacement; stage?: HTMLElement | null; shown?: (showing: boolean) => void;
  click?: { x: number; y: number; alt: boolean };
  edit: (change: Edit, notice?: string, operations?: EditOperation[]) => Promise<boolean>; close: () => void;
  importFile?: (accept: string[], mode?: ImportMode) => Promise<{ id: string; project: string } | undefined>;
  // Settles once the frame may load: the network origins its policy allows are decided before it is served.
  prepare?: () => Promise<string | void>;
  // The network origins the book may reach now; when they change, the frame loads again under the new policy.
  network?: string;
  // For a page that finishes the editor itself: flush the frame, wait for its save and report failure or completion.
  finishRef?: FinishRef;
}) {
  const spread = scopeSpread(sheet, target.page) ?? sheet;
  const element = target.kind === 'element' ? target.element : '';
  const layout = template.spreads[spread.definition];
  const definition = target.kind === 'element' ? layout?.elements[element] : undefined;
  const documentEditor = target.kind === 'document' ? template.editors?.[target.editor] : undefined;
  const editor = documentEditor ?? definition?.editor;
  // The parameters the editor's `set` writes: the element's, or the document's.
  const declared = target.kind === 'document' ? template.parameters : definition?.parameters;
  const state: EditorState = { spread: sheet, params };
  const inline = presentation === 'inline';
  const noFrame = !inline && without.includes('panel-editors');
  // The layout the editor was opened for: the generated controls write nothing once the sheet has another.
  const openedLayout = useRef(spread.definition);
  const panel = useRef<HTMLDivElement>(null);
  const inspector = useRef<HTMLElement>(null);
  const inlineBox = useRef<HTMLDivElement>(null);
  const loadingBox = useRef<HTMLDivElement>(null);
  const frame = useRef<HTMLIFrameElement>(null);
  const draft = useRef<Values>({});
  const spreadDraft = useRef<Values>({});
  // The editor's draft as last reported, and the generated controls' own draft, for showing conditional controls.
  const [frameDraft, setFrameDraft] = useState<Values>({});
  const [local, setLocal] = useState<Values>({});
  const [saveRejected, setSaveRejected] = useState(false);
  const rejected = useRef(false);
  const lastSave = useRef(Promise.resolve(true));
  const savedState = useRef({ state, template });
  savedState.current = { state, template };
  const [closing, setClosing] = useState(false);
  const outsideAction = useRef<(() => void) | undefined>(undefined);
  const finishWait = useRef<{ resolve: () => void; reject: (error: Error) => void } | null>(null);
  const finishRun = useRef<Promise<void> | null>(null);
  const lastFailure = useRef<string | undefined>(undefined);
  const settleFinish = (error?: unknown) => {
    const waiting = finishWait.current;
    finishWait.current = null;
    finishRun.current = null;
    if (!waiting) return;
    if (error === undefined) waiting.resolve();
    else waiting.reject(error instanceof Error ? error : new Error(String(error)));
  };
  const replaying = useRef(false);
  const [warnings, setWarnings] = useState<string[]>([]);
  // Recognize our queued saves without accepting unrelated changes (Reload, Undo, or template edits).
  const expected = useRef(state);
  const contexts = useRef([editingContext(template, state, target)]);
  const context = editingContext(template, state, target);
  const changed = !contexts.current.includes(context);
  useLayoutEffect(() => {
    const index = contexts.current.indexOf(context);
    if (index > 0) contexts.current.splice(0, index);
  }, [context]);
  // The frame keeps the project state it opened with; saving starts a new render elsewhere, not here. Preparing may
  // render the book again (newly allowed network origins), so the frame opens on the project as it is then.
  const address = (id: string) => renderOrigin() + '/render/' + id + '?view=editor&spread=' + encodeURIComponent(spread.id) +
    (target.kind === 'document' ? '&editor=' + encodeURIComponent(target.editor) : '&element=' + encodeURIComponent(element)) +
    (target.page ? '&page=' + target.page : '') + (inline ? '&presentation=inline' : '');
  const latestProject = useRef(project);
  latestProject.current = project;
  const [source, setSource] = useState(() => address(project));
  const subject = target.kind === 'document' ? editor?.parameters.map((key) => template.parameters[key]?.label ?? key).join(', ') ?? target.editor
    : definition?.label ?? element;
  const title = editor?.label ?? 'Edit ' + subject;
  const [prepared, setPrepared] = useState(!prepare || noFrame);
  useEffect(() => {
    if (!prepare || noFrame) return;
    let current = true;
    void prepare().catch(() => undefined).then((id) => {
      if (!current) return;
      setSource(address(typeof id === 'string' ? id : latestProject.current));
      setPrepared(true);
    });
    return () => { current = false; };
  }, []);
  // A frame keeps the content security policy it loaded with, so when network access is allowed or withdrawn while
  // the editor is open (in Settings, or by a change to the template), it loads again on the book as it is now.
  const openedNetwork = useRef(network);
  useEffect(() => {
    if (network === openedNetwork.current) return;
    openedNetwork.current = network;
    setSource(address(latestProject.current));
  }, [network]);
  const values = (reported: unknown): Values => reported && typeof reported === 'object' ? reported as Values : {};
  const { height, ready, mounted, generation, error, setError, failed, flushing, flushTimedOut, flush } = useEditorFrame(frame, {
    draft(reported, reportedSpread) {
      draft.current = { ...draft.current, ...values(reported) };
      spreadDraft.current = { ...spreadDraft.current, ...values(reportedSpread) };
      setFrameDraft(draft.current);
      void apply(draft.current, spreadDraft.current, local);
    },
    done: (reported, reportedSpread) => { void done(values(reported), values(reportedSpread)); },
    cancel: close,
    warning(reported) {
      const message = typeof reported === 'string' ? reported.slice(0, 500) : '';
      if (message) setWarnings((previous) => previous.includes(message) || previous.length >= 5 ? previous : [...previous, message]);
    },
    import(data) {
      const accept = Array.isArray(data.accept) ? data.accept.filter((value): value is string => typeof value === 'string') : [];
      // The import starts a new render session; the frame reads the new file from it.
      const reply = (imported?: { id: string; project: string }) => frame.current?.contentWindow?.postMessage(
        { type: 'editor-imported', request: data.request, ...imported }, renderTarget());
      if (failed || stale || blocked || rejected.current || !importFile || !accept.length) reply();
      else void importFile(accept, data.mode === 'copy' || data.mode === 'link' ? data.mode : undefined).then(reply, () => reply());
    },
  }, 'The editor has not finished the current field. Click ' + (presentation === 'inline' ? 'Done' : '×') + ' again to close without the unfinished typing.');

  // The panel draws the editor's generated controls where its frame is absent or has failed (a dialog only: on the page the
  // template's own editing stays). They write the project directly, so the frame's saves are not what the book changes by.
  const fallback = !inline && (noFrame || failed);
  const stale = changed && !fallback;

  const latestClose = useRef(requestClose);
  latestClose.current = requestClose;
  useEffect(() => {
    const outside = (event: MouseEvent) => {
      if (replaying.current || inspector.current?.contains(event.target as Node) || panel.current?.contains(event.target as Node) || inlineBox.current?.contains(event.target as Node)) return;
      // A click on the element while its inline editor is still loading belongs to that editor: it must neither close
      // it nor, through the page, open it again from the start.
      if (loadingBox.current?.contains(event.target as Node)) {
        event.preventDefault();
        event.stopImmediatePropagation();
        return;
      }
      const target = event.target;
      if (!(target instanceof Element)) return;
      // Complete the active field and its save first, then perform this same click once. Pointer gestures and
      // scrolling remain available; a click on Undo must undo the field we just finished, not the previous edit.
      event.preventDefault();
      event.stopImmediatePropagation();
      latestClose.current(() => {
        if (!target.isConnected) return;
        replaying.current = true;
        try {
          target.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window,
            clientX: event.clientX, clientY: event.clientY, button: event.button, detail: event.detail,
            altKey: event.altKey, ctrlKey: event.ctrlKey, metaKey: event.metaKey, shiftKey: event.shiftKey }));
        } finally { replaying.current = false; }
      });
    };
    document.addEventListener('click', outside, true);
    return () => document.removeEventListener('click', outside, true);
  }, []);
  useEffect(() => {
    if (!closing || (outsideAction.current && !canvasReady && !blocked && !failed && !fallback && !stale && !saveRejected)) return;
    const action = outsideAction.current;
    outsideAction.current = undefined;
    close();
    action?.();
    settleFinish();
  }, [closing, canvasReady, blocked, failed, fallback, stale, saveRejected, close]);

  // The book the frame's context comes from follows each new render session, so a reorder or another photo shows
  // in the open editor; the editor's draft is kept.
  const rects = JSON.stringify(Object.fromEntries((canvasReady ? geometry?.boxes ?? [] : [])
    .filter((box) => box.spread === spread.id && box.page === target.page && box.type === 'element' && box.rect).map((box) => [box.id, box.rect])));
  useEffect(() => {
    if (mounted) frame.current?.contentWindow?.postMessage({ type: 'editor-context', project, elementRects: JSON.parse(rects) }, renderTarget());
  }, [mounted, generation, project, rects]);

  const owned = editor?.parameters ?? [];
  const saved = resolveParams(definition?.parameters ?? {}, spread.elements[element]?.params ?? {});
  const current = { ...saved, ...frameDraft, ...local };
  // The controls for the element's parameters the editor does not own (a document editor's other document parameters
  // stay in template controls), as the model describes them; which show is decided here by `current`, the saved
  // values with the frame's and these controls' own drafts laid over them.
  const model = usePanelModel(definition || fallback ? template : undefined, book, { sheet: sheet.id, ...(target.page ? { page: target.page } : {}), ...(definition ? { owner: { type: 'element' as const, id: element } } : {}) });
  const elementSection = definition ? model?.sections.find(({ id }) => id === 'element:' + element) : undefined;
  const generated = visibleControls(elementSection?.nodes ?? [], current);
  // The controls of the parameters the editor owns, from the same model, for a dialog without its frame.
  const ownedSection = fallback ? editorFallback(model, target.kind === 'document' ? { kind: 'document', id: target.editor } : { kind: 'element', id: element }) : undefined;

  async function apply(reported: Values, reportedSpread: Values, generatedValues: Values) {
    if (rejected.current) {
      lastFailure.current = 'The last change could not be saved. Reopen the editor to retry.';
      return false;
    }
    if (failed) {
      lastFailure.current = error || 'The editor failed.';
      return false;
    }
    if (stale) {
      lastFailure.current = subject + ' changed. Reopen the editor to continue.';
      return false;
    }
    if (blocked) {
      lastFailure.current = blocked;
      return false;
    }
    if (!editor || !declared || !layout) {
      lastFailure.current = 'The editor is not ready.';
      return false;
    }
    const changes = [...Object.entries(reported), ...Object.entries(generatedValues)];
    const spreadChanges = Object.entries(reportedSpread);
    const invalid = changes.filter(([key, value]) => !Object.hasOwn(declared, key) ||
      owned.includes(key) !== Object.hasOwn(reported, key) || !isParameterValue(declared[key], value))
      .map(([key]) => declared[key]?.label ?? key);
    const ownedSpread = definition?.editor?.spread ?? [];
    invalid.push(...spreadChanges.filter(([key, value]) => !ownedSpread.includes(key) || !Object.hasOwn(layout.parameters, key) ||
      !isParameterValue(layout.parameters[key], value)).map(([key]) => layout.parameters[key]?.label ?? key));
    if (invalid.length) {
      const message = 'The editor produced values the template does not allow: ' + invalid.join(', ') + '.';
      lastFailure.current = message;
      setError(message);
      return false;
    }
    const previous = expected.current;
    const changed = changedValues(template, previous, target, { values: Object.fromEntries(changes), spread: Object.fromEntries(spreadChanges) });
    if (!changed) return lastSave.current;
    const next = structuredClone(previous);
    applyEditorChanges(next, target, changed);
    expected.current = next;
    contexts.current.push(editingContext(template, next, target));
    const before = editingContext(template, previous, target);
    // Checked again when this queued edit runs, so an external change cannot be overwritten by an old frame.
    const saving = edit(({ project: files }) => rejected.current ? false : queuedEditorSave(template, files, target, before, changed) && undefined,
      subject + ' updated', editorOperations(target, changed));
    lastSave.current = saving;
    const applied = await saving;
    if (!applied) {
      // An edit can be skipped during reload/lease changes or fail on disk. Never treat its optimistic state
      // as saved: stop this frame, reset the baseline, and make the recovery visible instead of dropping later edits.
      rejected.current = true;
      lastFailure.current = 'The last change could not be saved. Reopen the editor to retry.';
      const latest = savedState.current;
      expected.current = latest.state;
      contexts.current = [editingContext(latest.template, latest.state, target)];
      setSaveRejected(true);
    }
    return applied;
  }

  async function done(latest: Values, latestSpread: Values) {
    draft.current = { ...draft.current, ...latest };
    spreadDraft.current = { ...spreadDraft.current, ...latestSpread };
    if (await apply(draft.current, spreadDraft.current, local)) setClosing(true);
    else settleFinish(new Error(lastFailure.current || error || 'The editor could not be saved.'));
  }
  function finishNow() {
    if (finishRun.current) return finishRun.current;
    if (failed) return Promise.reject(new Error(error || 'The editor failed.'));
    if (stale) return Promise.reject(new Error(subject + ' changed. Reopen the editor to continue.'));
    if (blocked) return Promise.reject(new Error(blocked));
    if (flushTimedOut) return Promise.reject(new Error(error || 'The editor did not finish the current field.'));
    if (rejected.current || saveRejected) return Promise.reject(new Error('The last change could not be saved. Reopen the editor to retry.'));
    // The editor is already closing (Done was pressed, or the frame committed): only a save that committed, or one
    // of the failures rejected above, sets `closing`. Joining that close settles at once; starting another would
    // hang on a close that already ran and reject when the unmounting editor reports itself closed.
    if (closing) return Promise.resolve();
    const promise = new Promise<void>((resolve, reject) => { finishWait.current = { resolve, reject }; });
    finishRun.current = promise;
    requestClose();
    return promise;
  }
  useEffect(() => {
    if (!finishWait.current) return;
    if (failed || flushTimedOut) settleFinish(new Error(error || 'The editor did not finish the current field.'));
    else if (saveRejected) settleFinish(new Error('The last change could not be saved. Reopen the editor to retry.'));
    else if (stale) settleFinish(new Error(subject + ' changed. Reopen the editor to continue.'));
    else if (blocked) settleFinish(new Error(blocked));
  }, [failed, flushTimedOut, error, saveRejected, stale, blocked, subject]);
  const finishLatest = useRef(finishNow);
  finishLatest.current = finishNow;
  useEffect(() => {
    if (!finishRef) return;
    const finish = () => finishLatest.current();
    finishRef.current = finish;
    return () => {
      if (finishRef.current === finish) finishRef.current = null;
      settleFinish(new Error('The editor closed before finishing.'));
    };
  }, [finishRef]);

  function requestClose(action?: () => void) {
    outsideAction.current = action;
    if (failed || fallback || stale || blocked || flushTimedOut || rejected.current) { setClosing(true); return; }
    if (flushing !== undefined) return;
    if (!flush()) void done({}, {});
  }

  // The generated controls' values reach the frame, so the editor previews the whole draft (such as a calendar
  // drawn from the week start chosen below it). The frame shows them but never sends them back.
  useEffect(() => {
    if (ready && Object.keys(local).length) frame.current?.contentWindow?.postMessage({ type: 'editor-values', values: local }, renderTarget());
  }, [ready, local]);

  // Inline: the frame keeps its last place while the node is briefly off the page (a layout switch re-rendering),
  // hidden, instead of unmounting and losing the editor's state. The page's scale reaches the frame for its own UI.
  const lastPlacement = useRef(placement);
  if (placement) lastPlacement.current = placement;
  const at = placement ?? lastPlacement.current;
  const showing = inline && ready && !!placement && !failed;
  const latestShown = useRef(shown);
  latestShown.current = shown;
  useEffect(() => {
    latestShown.current?.(showing);
  }, [showing]);
  useEffect(() => () => latestShown.current?.(false), []);
  // The frame takes focus once it shows (it is inert while loading), without scrolling the canvas to it.
  useEffect(() => {
    if (showing) frame.current?.focus({ preventScroll: true });
  }, [showing]);
  // The click on the page that opened the editor acts in it too, at the same place, once it shows.
  const clicked = useRef(false);
  useEffect(() => {
    if (!showing || !click || clicked.current || !at) return;
    clicked.current = true;
    // The same point of the node, in the frame's own (printed) size, wherever the page has moved since.
    frame.current?.contentWindow?.postMessage({ type: 'editor-click', x: click.x * at.width / at.zoom, y: click.y * at.height / at.zoom, altKey: click.alt }, renderTarget());
  }, [showing]);
  const zoom = at?.zoom;
  useEffect(() => {
    if (inline && ready && zoom) frame.current?.contentWindow?.postMessage({ type: 'editor-scale', scale: zoom }, renderTarget());
  }, [inline, ready, zoom]);

  // Events inside the editor stay there: the canvas below neither selects, moves nor drops onto what is under it.
  const contain = {
    onPointerDown: (event: React.PointerEvent) => event.stopPropagation(), onClick: (event: React.MouseEvent) => event.stopPropagation(),
    onDoubleClick: (event: React.MouseEvent) => event.stopPropagation(),
    onMouseMove: (event: React.MouseEvent) => event.stopPropagation(), onMouseLeave: (event: React.MouseEvent) => event.stopPropagation(),
    onDragOver: (event: React.DragEvent) => { event.preventDefault(); event.stopPropagation(); },
    onDragLeave: (event: React.DragEvent) => event.stopPropagation(),
    onDrop: (event: React.DragEvent) => { event.preventDefault(); event.stopPropagation(); },
    onKeyDown: (event: React.KeyboardEvent) => {
      if (composingKey(event.nativeEvent)) return;
      if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); close(); }
      else if (appliesOnReturn(event, true)) { event.preventDefault(); requestClose(); }
    },
  };
  const disabled = failed || stale || !!blocked || saveRejected;
  // A file the generated controls import (such as a new GPX track) reaches the editor's frame too, which reads its
  // files from the render session the import started.
  const projectFiles = useContext(ProjectFilesContext);
  const filesForFields = {
    ...projectFiles,
    importFile: importFile && (async (accept: string[], mode?: ImportMode) => {
      const imported = await importFile(accept, mode);
      const target = frame.current?.contentWindow;
      if (imported && target) {
        // The new value reaches the editor only once its frame has the file, so it draws it at once.
        await new Promise<void>((resolve) => {
          const loaded = (event: MessageEvent) => {
            if (event.source !== target || event.data?.type !== 'editor-files-loaded') return;
            window.removeEventListener('message', loaded); clearTimeout(timeout); resolve();
          };
          const timeout = setTimeout(() => { window.removeEventListener('message', loaded); resolve(); }, 5000);
          window.addEventListener('message', loaded);
          target.postMessage({ type: 'editor-files', project: imported.project }, renderTarget());
        });
      }
      return imported?.id;
    }),
  };
  // The generated controls of a dialog without its frame write the project directly, by the address the model gives each field:
  // a layout setting or parameter only of the sheet and page the editor is on (`fieldIsOn`), and only while the sheet has the
  // layout it was opened for, checked again when the queued edit runs.
  const writeFallback = ({ target: field, label }: FieldNode, value: Values[string]) => {
    if (field.scope !== 'document' && !fieldIsOn(field, sheet.id, target.page)) return;
    void edit(({ project }) => {
      if (field.scope === 'document') { writeField(project, field, value); return; }
      const state = editableSpread(sheetOfField(project, field), field.page);
      if (state?.definition !== openedLayout.current) return;
      writeFieldIn(state, field, value);
    }, label + ' updated', [{ op: 'set_parameter', ...field, value }]);
  };
  const fallbackFields = fallback && <ProjectFilesContext.Provider value={filesForFields}>
    {ownedSection && <ModelFields nodes={ownedSection.nodes} values={ownedSection.values} update={writeFallback} />}
    {elementSection && <ModelFields nodes={elementSection.nodes} values={elementSection.values} update={writeFallback} />}
  </ProjectFilesContext.Provider>;
  // Keep list flyouts beside the artwork. Move the remaining controls as whole groups so
  // conditional fields and the template's ordering stay together, with one draft per field.
  const hasList = (node: typeof generated[number]): boolean =>
    node.kind === 'field' ? node.param.type === 'list' : node.kind === 'group' && node.children.some(hasList);
  const inInspector = (node: typeof generated[number]) => inline && !!inspectorHost && !hasList(node);
  const side = generated.filter(inInspector);
  const change = (key: string, value: Values[string]) => {
    const updated = { ...local, [key]: value };
    setLocal(updated);
    void apply(draft.current, spreadDraft.current, updated);
  };
  const fieldsFor = (nodes: typeof generated) => nodes.length > 0 && <ProjectFilesContext.Provider value={filesForFields}><ModelList nodes={nodes} field={(node, param) => <Field key={node.target.key} param={param} value={current[node.target.key]}
    description={node.description} change={(next) => change(node.target.key, next)} />} /></ProjectFilesContext.Provider>;

  // On the page: one line at most, above the toolbar, so a problem never moves the toolbar or the page.
  const problem = saveRejected ? 'The last change could not be saved. Reopen the editor to retry.'
    : stale ? subject + ' changed. Reopen the editor to continue.'
      : error || (blocked ?? '') || (warnings.length ? warnings.length + ' editor warnings: ' + warnings.join(' ') : '');
  // The bar on the page, as `elementBar` describes it, showing the drafts over the saved values.
  const drafted = (nodes: typeof generated): typeof generated => nodes.map((node) => node.kind === 'field'
    ? { ...node, value: current[node.target.key] as ParameterValue } : { ...node, children: drafted(node.children) });
  const described = (off: boolean) => elementBar({
    element: target.kind === 'element' ? element : target.editor, subject, revision: 0, title: editor?.label, nodes: drafted(generated),
    inspectorHosted: !!inspectorHost, disabled: off, flushing: flushing !== undefined,
    status: problem ? { message: problem, error: !!(error || stale || saveRejected) } : undefined,
  });
  const bar = useBarRevision(described(disabled));
  function act(action: EditBarAction) {
    // A field being typed in as editing stops still sends what was typed as it loses the focus. It stays in these
    // controls' draft, to be saved once editing goes on (`apply` saves nothing meanwhile).
    const result = resolveEditBarAction(disabled ? { ...described(false), revision: bar.revision } : bar, action);
    if (!result.ok) return;
    if ('target' in result) change(result.target.key, result.value);
    else if (result.itemId === 'done') requestClose();
  }
  useNativeBar(inline && host ? bar : undefined, act, close);
  if (inline) {
    return <>
      {inspectorHost && side.length > 0 && createPortal(<section ref={inspector} className="inspector selection-editor" aria-label={title} {...contain}>
        <div className="ep-head"><span>{subject}</span>
          <button type="button" className="primary" disabled={flushing !== undefined} onClick={() => requestClose()}>Done</button>
        </div>
        <fieldset disabled={disabled}>{fieldsFor(side)}</fieldset>
      </section>, inspectorHost)}
      {stage && at && createPortal(<div ref={inlineBox} className={'inline-editor' + (showing ? ' showing' : '')} aria-hidden={!showing || undefined} {...contain}
        style={{ left: at.x, top: at.y, width: at.width / at.zoom, height: at.height / at.zoom, transform: 'scale(' + at.zoom + ')',
          '--inline-zoom': at.zoom } as React.CSSProperties}>
        {prepared && <iframe ref={frame} className="element-editor-frame inline-editor-frame" inert={!!blocked || saveRejected || !showing} title={title} src={source} />}
      </div>, stage)}
      {/* Until the editor shows, the element says it is loading and keeps the pointer: pressing or dragging on it
          meanwhile does nothing rather than reaching the page underneath. */}
      {stage && at && !showing && !failed && createPortal(<div ref={loadingBox} className="inline-editor-loading" {...contain}
        style={{ left: at.x, top: at.y, width: at.width, height: at.height }}>
        <span className="inline-editor-loading-label" role="status"><span className="status-spinner" aria-hidden="true" />Loading {subject}…</span>
      </div>, stage)}
      {host && createPortal(<ProjectFilesContext.Provider value={filesForFields}>
        <EditBar ref={panel} className="item-controls editing-bar inline-editor-bar" bar={bar} onAction={act} {...contain} />
      </ProjectFilesContext.Provider>, host)}
    </>;
  }

  if (!host) return null;
  return createPortal(<div ref={panel} className="item-controls element-editor" role="dialog" aria-label={title} {...contain}>
    <header className="ee-header">
      <h2>{title}</h2>
      <CloseButton title="Close (Esc cancels typing)" disabled={flushing !== undefined} close={() => requestClose()} />
    </header>
    <div className="ee-status-row" aria-live="polite">
      {(saveRejected || stale || error) ? <p className="ee-status error-text" role="alert">
        {saveRejected ? 'The last change could not be saved. Reopen the editor to retry.' : stale ? subject + ' changed. Reopen the editor to continue.' : error}
      </p> : blocked ? <p className="ee-status muted" role="status">{blocked}</p>
        : !ready && !noFrame && <p className="ee-status muted">Loading…</p>}
      {warnings.length > 0 && <details className="ee-warnings"><summary>{warnings.length} editor warnings</summary>
        <ul>{warnings.map((warning) => <li key={warning}>{warning}</li>)}</ul></details>}
    </div>
    <div className="ee-body">
    {/* A failed frame keeps its error line above; its controls are the generated ones, not an empty frame. */}
    {prepared && !noFrame && <iframe ref={frame} className="element-editor-frame" inert={!!blocked || saveRejected} title={title} src={source}
      style={failed && ownedSection ? { display: 'none' } : { height }} />}
    {fallback ? (ownedSection || elementSection) && <fieldset className="ee-fields" disabled={!!blocked}>{fallbackFields}</fieldset>
      : generated.length > 0 && <fieldset className="ee-fields" disabled={disabled}>{fieldsFor(generated)}</fieldset>}
    </div>
  </div>, host);
}
