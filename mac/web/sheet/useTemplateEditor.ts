// The editors a template brings, for an element or for parameters of the document (src/ElementEditor.tsx). They run the
// template's code, in a frame of the renderer's origin that says only which values it has: in place of what they edit
// where they ask for that and it fits (`presentation`), else in a panel over the sheet.
import { useCallback, useEffect, useRef, useState } from 'react';
import type { InlineEditing } from '../../../src/BookFrame';
import type { EditOperation } from '../../../src/desktop';
import { documentEditorFor, editorTargetGone } from '../../../src/editor-session';
import { targetKey } from '../../../src/edit-targets';
import type { EmbeddedFinishRef } from '../../../src/embedded-editor';
import { elementRect, hiddenOccurrence, inlinePlacement, presentationFor } from '../../../src/inline-editors';
import type { OpenEditor } from '../../../src/inline-editors';
import type { PageSide } from '../../../src/project';
import type { EditQueue } from './edits';
import { sheetOf } from './facts';
import { elementEditorOf } from './owner';
import { createParameterSaves, ownedPaths } from './parameters';
import { useNode } from './useNode';
import { stateOf, templateOf } from './view';
import type { SheetView, Target } from './view';

/** How long an editor that closed on the page stays at most, until the sheet shows what is under it again. */
const leavingMs = 800;
type Open = { session: number; editor: OpenEditor; leaving?: boolean };

export function useTemplateEditor(view: SheetView, queue: EditQueue) {
  const [open, setOpen] = useState<Open>();
  /** The editor shows in place of the artwork, which the sheet's frame then hides. */
  const [showing, setShowing] = useState(false);
  const finishRef: EmbeddedFinishRef = useRef<(() => Promise<void>) | null>(null);
  const sessions = useRef(0);
  const [save] = useState(() => createParameterSaves(queue.run));
  const editor = open?.editor, { summary } = view.facts;
  const at = editor?.kind === 'document' ? editor.at : undefined;
  const node = useNode(view, open && at ? { session: open.session, key: at, spread: open.editor.spread } : undefined);
  const isGone = !!editor && !!summary && (editor.spread !== view.spread || !sheetOf(view.facts, editor.spread) || editorTargetGone(summary.project, editor));
  useEffect(() => { if (isGone) setOpen(undefined); }, [isGone]);
  useEffect(() => {
    if (!open?.leaving) return undefined;
    const timer = setTimeout(() => setOpen(undefined), leavingMs);
    return () => clearTimeout(timer);
  }, [open?.leaving]);

  const isShowing = useRef(showing);
  isShowing.current = showing;
  const close = useCallback(() => setOpen((now) => now && (now.editor.presentation === 'inline' && isShowing.current ? { ...now, leaving: true } : undefined)), []);
  const start = (next: OpenEditor) => setOpen({ session: ++sessions.current, editor: next });
  const active = open && !open.leaving && !isGone ? open.editor : undefined;
  const sheet = editor && sheetOf(view.facts, editor.spread), template = editor && templateOf(view, editor.spread);
  const hidden: InlineEditing | undefined = active && showing ? hiddenOccurrence(active, node.target) : undefined;

  return {
    shown: open && editor && summary && sheet && template && !isGone
      ? { session: open.session, editor, summary, sheet, template, placement: inlinePlacement(view.geometry, editor, node.target) } : undefined,
    /** Open, and not on its way out. */
    active, isOpen: !!open, hidden, finishRef, setShowing, close,
    /** The sheet's frame shows the artwork again. */
    uncovered: () => setOpen((now) => now?.leaving ? undefined : now),
    /** Ends it at once, for an editor that opens in its place. */
    drop: () => setOpen(undefined),
    /** Where on the sheet what it edits is. */
    place: active && (active.kind === 'element' ? elementRect(view.geometry, active.spread, active.element, active.page) : node.target),
    /** Opens the editor of an element, whether the sheet draws the element or not; false where it has none. */
    startElement(spread: string, element: string, page?: PageSide): boolean {
      const declared = elementEditorOf(view, spread, element, page);
      if (!declared || !view.interactive) return false;
      start({ kind: 'element', spread, element, ...(page ? { page } : {}), presentation: presentationFor(declared.presentation, elementRect(view.geometry, spread, element, page)) });
      return true;
    },
    /** Opens an editor of the document by its name, as a dialog. */
    startDocument(id: string, spread: string, page?: PageSide): boolean {
      const layout = stateOf(view, spread, page)?.definition;
      if (!view.template?.editors || !Object.hasOwn(view.template.editors, id) || layout === undefined || !view.interactive) return false;
      start({ kind: 'document', spread, ...(page ? { page } : {}), layout, editor: id, presentation: 'dialog' });
      return true;
    },
    /** Opens the editor of the document that owns all a node marks; false where none does. `click`: where on the node it was clicked. */
    startAt(target: Target, click?: OpenEditor['click']): boolean {
      const id = view.template && documentEditorFor(view.template, target.edits), layout = stateOf(view, target.spread, target.page)?.definition;
      if (id === undefined || layout === undefined || !view.interactive) return false;
      const presentation = target.hidden ? 'dialog' : presentationFor(view.template?.editors?.[id]?.presentation, target);
      start({ kind: 'document', spread: target.spread, ...(target.page ? { page: target.page } : {}), layout, editor: id, presentation,
        ...(presentation === 'inline' ? { at: targetKey(target), ...(click ? { click } : {}) } : {}) });
      return true;
    },
    /** Saves values, as the editor says them: over all that it was opened to edit, as the page shows it. */
    save(operations: EditOperation[] | undefined, label = 'Settings updated'): Promise<boolean> {
      const layout = editor && stateOf(view, editor.spread, editor.page)?.definition;
      if (!editor || !operations || !summary || !sheet || !template || layout === undefined) return Promise.resolve(false);
      return save({ at: { spread: editor.spread, ...(editor.page ? { page: editor.page } : {}), layout }, project: summary.project, sheet,
        operations, label, also: ownedPaths(template, layout, editor) });
    },
  };
}
export type TemplateEditor = ReturnType<typeof useTemplateEditor>;
