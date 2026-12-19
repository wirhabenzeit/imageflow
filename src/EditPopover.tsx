import { adjustsInspector } from './panels';
import { appliesOnReturn, composingKey } from './editor-keys';
import { compactParameter } from './compact-controls';
import { visibleControls } from './controls';
import { CloseButton, DiscardPrompt, DoneButton } from './EditingBar';
import { createPortal } from 'react-dom';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { KeyboardEvent, ReactNode } from 'react';
import type { TemplateInfo } from './desktop';
import { readEdit, resolveEditPath, writeEdit } from './editing';
import type { EditTarget } from './editing';
import type { Edit } from './Inspector';
import { CompactRow, Field, ParamControl } from './Fields';
import { isParameterValue, sameValue } from './parameters';
import type { ParameterValue } from './parameters';
import { coverInstance, scopeSpread } from './project';
import { boxDeclaration } from './photo-sets';
import type { PageSide, Project, SpreadState, Values } from './project';
import { editBlocks, editorOwns, fieldPath, fieldsOf, parameterAddress, plainFields, withDrafts, writeField } from './inspector-model';
import type { InspectorNode } from './inspector-model';
import { usePanelModel } from './panel-model';

type Value = Values[string];
const scopeLabel = { spread: '', cover: '', document: 'Book', element: '', box: '' } as const;

type MarkedOn = { page?: PageSide; project: Project; spread: SpreadState; template: TemplateInfo; edits: string[] };

const markedTargets = ({ spread, template, edits, page }: MarkedOn) =>
  edits.map((path) => resolveEditPath(template, scopeSpread(spread, page)?.definition ?? '', path, page, scopeSpread(spread, page))).filter((target): target is EditTarget => !!target);

// Parameters marked on a node, as plain fields for places that show them beside another editor (the selected photo's
// Inspector and toolbar). Not drawn from the model's `marked` section: that leaves out a parameter an element editor owns
// and puts another box's or element's parameters in a section of its own, in its `controls` order and with its labels,
// whereas every path named here is one plain field, which is what these have always shown.
export const markedNodes = (on: MarkedOn) => plainFields(markedTargets(on).map((target) => ({ param: target.param,
  target: parameterAddress({ id: on.spread.id, page: on.page, cover: on.spread.id === coverInstance }, target),
  value: readEdit(on.project, on.spread, target) as ParameterValue })));

// Those fields in a panel, saved as each is applied.
export function MarkedFields({ edit, ...on }: MarkedOn & { edit: (change: Edit, notice?: string) => void }) {
  return markedTargets(on).map((target) => <Field key={target.path} param={target.param} value={readEdit(on.project, on.spread, target)}
    change={(value) => edit(({ project: files }) => writeEdit(files, on.spread.id, target, value), target.param.label + ' updated')} />);
}

// Edits the selected item in the inspector or, when hidden, at the bottom of the canvas: a node the template marked with `ctx.edit(...)` or
// `ctx.Text`, or a box or element. For a box, `children` is the platform's part (its photo or text) and `title`
// names the box. `compact` draws it as a bar in the same place.
export function EditPopover({ project, spread, template, edits, host, blocked, edit, close, step, actions, title, children, textFallback, docked = false, compact = false, page }: {
  page?: PageSide; project: Project; spread: SpreadState; template: TemplateInfo; edits: string[]; host?: HTMLElement | null;
  blocked?: string; edit: (change: Edit, notice?: string) => void; close: () => void; step: (direction: 1 | -1) => void;
  // One row, as a toolbar like the photo's: a Markdown box's text and settings (EditingBar).
  docked?: boolean; compact?: boolean; actions?: ReactNode; title?: string; children?: ReactNode;
  textFallback?: { parameter: string; text: string; label: string };
}) {
  const panel = useRef<HTMLDivElement>(null);
  const [drafts, setDrafts] = useState<Record<string, Value>>({});
  // Parameters owned by a template-supplied element editor are edited there; the popover offers it as an action.
  const editors = template.spreads[scopeSpread(spread, page)?.definition ?? '']?.elements ?? {};
  const targets = edits.map((path) => resolveEditPath(template, scopeSpread(spread, page)?.definition ?? '', path, page, scopeSpread(spread, page))).filter((target): target is EditTarget =>
    !!target && !editorOwns(editors, target));
  // What the node edits, as the model describes it (blocks in the order of the node's paths), shown by the conditions of
  // each block's values with the unsaved drafts laid over them: one draft changes what shows, never the model.
  const model = usePanelModel(template, project, { sheet: spread.id, ...(page ? { page } : {}), edits }, undefined);
  const blocks = model ? editBlocks(model, targets) : [];
  const shown = blocks.flatMap((block) => visibleControls(block.nodes, withDrafts(block, drafts)));
  const visible = fieldsOf(shown);
  // Every field the node can show: what a draft, a pending value or an applied edit is looked up in, by its path.
  const fields = new Map(blocks.flatMap(({ nodes }) => fieldsOf(nodes)).map((field) => [fieldPath(field.target), field]));

  // Values handed to `edit` that the saved project does not show yet. They are not applied again: Return applies a
  // field as it leaves it and then applies the bar, and so does Done after the press that took the focus. The second
  // edit would change nothing and clear the notice of the first.
  const sent = useRef<Record<string, Value>>({});
  function apply(changes: Record<string, Value>) {
    // In the order of the node's paths, which the notice names them in.
    const valid = targets.flatMap(({ path }) => {
      const field = fields.get(path);
      return field && path in changes && isParameterValue(field.param, changes[path]) && !sameValue(changes[path], field.value) &&
        !(path in sent.current && sameValue(sent.current[path], changes[path])) ? [{ path, field }] : [];
    });
    if (!valid.length || blocked) return;
    for (const { path } of valid) { typed.current.delete(path); sent.current[path] = changes[path]; }
    // Each value is written where its field's address says: the one `set_parameter` takes.
    edit(({ project: files }) => { for (const { path, field } of valid) writeField(files, field.target, changes[path]); },
      valid.map(({ field }) => field.param.label).join(', ') + ' updated');
    setDrafts((previous) => ({ ...previous, ...Object.fromEntries(valid.map(({ path }) => [path, changes[path]])) }));
  }
  // Applied values stay shown until the saved project catches up, then the project is the source again.
  useEffect(() => {
    sent.current = {};
    setDrafts((previous) => {
      const pending = Object.entries(previous).filter(([path, value]) => {
        const field = fields.get(path);
        return field && !sameValue(field.value, value);
      });
      return pending.length === Object.keys(previous).length ? previous : Object.fromEntries(pending);
    });
  }, [project]);
  // Text and numbers that were typed and not applied yet. Escape asks before it discards them, as in the text bar;
  // choices apply at once and have nothing to lose. While the question is open, the field losing focus to it does not
  // apply the typing (`held`); Done, Return and a click outside still do.
  const typed = useRef(new Set<string>());
  const held = useRef<string[]>([]);
  const [asking, setAsking] = useState<{ subject: string; focus: HTMLElement | null }>();
  const pendingTyping = () => targets.flatMap(({ path }) => {
    const field = fields.get(path);
    return field && typed.current.has(path) && path in drafts && !sameValue(drafts[path], field.value) ? [{ path, field }] : [];
  });
  function keepEditing() {
    const focus = asking?.focus;
    held.current = [];
    setAsking(undefined);
    if (focus?.isConnected) focus.focus({ preventScroll: true });
  }
  // Asks before typed values are discarded; with none, closes.
  function leave() {
    const pending = pendingTyping();
    if (!pending.length) { close(); return; }
    held.current = pending.map(({ path }) => path);
    setAsking({ subject: pending.map(({ path, field }) => visible.find(({ target }) => fieldPath(target) === path)?.label ?? field.param.label).join(', '),
      focus: document.activeElement instanceof HTMLElement ? document.activeElement : null });
  }
  const commit = () => apply(drafts);
  // Done and Close apply what was typed. While editing is paused nothing can be applied, so they ask as Escape does.
  const finish = () => { if (blocked) leave(); else { commit(); close(); } };
  const latest = useRef(commit);
  latest.current = commit;
  const paused = useRef(blocked);
  paused.current = blocked;

  // Clicking outside applies typed values and closes.
  useEffect(() => {
    function outside(event: PointerEvent) {
      if (paused.current || adjustsInspector(event.target) || panel.current?.contains(event.target as Node)) return;
      latest.current();
      close();
    }
    document.addEventListener('pointerdown', outside, true);
    return () => document.removeEventListener('pointerdown', outside, true);
  }, [close]);

  // Focus the selected item's first control without scrolling the book to the floating panel.
  useLayoutEffect(() => {
    if (!host) return;
    (panel.current?.querySelector<HTMLElement>('[data-autofocus]') ??
      panel.current?.querySelector<HTMLElement>('fieldset :is(select, input, textarea, button):not(:disabled)'))?.focus({ preventScroll: true });
  }, [host]);

  // Going on to another control answers the question: keep editing.
  function resume(target: EventTarget) {
    if (!asking || (target as Element).closest?.('[role="alertdialog"]')) return;
    held.current = [];
    setAsking(undefined);
  }

  function keys(event: KeyboardEvent) {
    if (composingKey(event.nativeEvent)) return;
    const multiline = (event.target as HTMLElement).tagName === 'TEXTAREA';
    if (event.key === 'Escape') {
      event.preventDefault();
      if (asking) { keepEditing(); return; }
      leave();
    } else if (blocked) return;
    else if (appliesOnReturn(event, multiline)) {
      // Plain Return on a button, a menu or a link presses it, as anywhere else.
      if (!event.metaKey && !event.ctrlKey && (event.target as HTMLElement).closest('button, select, summary, a[href]')) return;
      event.preventDefault();
      commit();
      close();
    } else if (event.key === 'Tab' && visible.length === 1) {
      event.preventDefault();
      commit();
      step(event.shiftKey ? -1 : 1);
    }
  }

  // A box or element target is titled after the box or element, such as "Story" or "Calendar grid".
  function ownerLabel() {
    const owner = visible.map(({ target }) => target).find(({ scope }) => scope === 'element' || scope === 'box');
    const layout = template.spreads[spread.definition];
    if (!owner || !layout) return undefined;
    // A set item is titled as its set names it, such as "Phone photos 3" (boxDeclaration).
    return owner.scope === 'element' ? layout.elements[owner.owner!]?.label : boxDeclaration(layout, spread, owner.owner!, { beyondMax: true })?.label;
  }
  if (!host || (!visible.length && !actions && !children)) return null;
  const [only] = visible;
  const heading: ReactNode = title ?? (visible.length === 1
    ? <>{only.label}{scopeLabel[only.target.scope] && <span className="muted"> · {scopeLabel[only.target.scope]}</span>}</>
    : ownerLabel() ?? 'Edit');
  let index = 0;
  const render = (items: readonly InspectorNode[], inline = false): ReactNode => items.map((item, i) => {
    if (item.kind === 'group') {
      return <fieldset key={'group ' + i + ' ' + item.label} className="control-group">
        <legend>{item.label}</legend>
        {item.description && <p className="control-description">{item.description}</p>}
        {render(item.children)}
      </fieldset>;
    }
    const { target, label, description, param, value } = item;
    const path = fieldPath(target);
    const first = index++ === 0;
    return <div className={inline ? 'ep-field compact-field' : 'ep-field'} title={inline ? label : undefined} key={path}>
      {!inline && (visible.length > 1 || (docked && title)) && param.type !== 'boolean' && <span className="ep-label">{label}
        {scopeLabel[target.scope] && <span className="muted"> · {scopeLabel[target.scope]}</span>}</span>}
      <ParamControl param={label === param.label ? param : { ...param, label }} value={value}
        draft={drafts[path]} autoFocus={first} compact={inline} commitOnBlur
        setDraft={(next) => {
          if (param.type === 'string' || param.type === 'number' || param.type === 'integer') typed.current.add(path);
          // Typing on answers the question: keep editing.
          if (asking) { held.current = []; setAsking(undefined); }
          delete sent.current[path];
          setDrafts((previous) => ({ ...previous, [path]: next }));
        }}
        apply={(next) => { if (!held.current.includes(path)) apply({ [path]: next }); }} />
      {description && <small className="field-description">{description}</small>}
      {textFallback?.parameter === path && <small className="field-description">
        {String(drafts[path] ?? value).trim() ? 'Leave empty to use ' : 'Using '}
        {textFallback.label}: {textFallback.text}
      </small>}
    </div>;
  });
  return createPortal(<div ref={panel} className={(docked ? 'inspector selection-editor edit-popover' : 'item-controls edit-popover') + (compact ? ' editing-bar edit-popover-compact' : '')} role={compact ? 'toolbar' : 'dialog'} aria-label={'Edit ' + (title ?? visible.map(({ label }) => label).join(', '))} title={blocked || undefined}
    onKeyDown={keys} onPointerDown={(event) => { event.stopPropagation(); resume(event.target); }} onFocus={(event) => resume(event.target)}
    onClick={(event) => event.stopPropagation()} onDoubleClick={(event) => event.stopPropagation()}
    onMouseMove={(event) => event.stopPropagation()} onMouseLeave={(event) => event.stopPropagation()}
    onDragOver={(event) => { event.preventDefault(); event.stopPropagation(); }}
    onDragLeave={(event) => event.stopPropagation()}
    onDrop={(event) => { event.preventDefault(); event.stopPropagation(); }}>
    {!compact && <div className="ep-head">
      <span>{heading}</span>
      {docked ? <button type="button" className="primary" onClick={finish}>{title ? 'Done' : 'Close'}</button> : <CloseButton close={finish} />}
    </div>}
    {docked && blocked && <p role="status">{blocked}</p>}
    <fieldset className={compact ? 'ep-compact-row' : undefined} disabled={!!blocked}>
      {children}
      {compact ? <CompactRow items={shown} fits={(item) => item.kind === 'field' && item.compact} draw={render}
        typing={(items) => { const paths = fieldsOf(items).map(({ target }) => fieldPath(target)); return pendingTyping().some(({ path }) => paths.includes(path)); }} /> : render(shown)}
    </fieldset>
    {asking && <DiscardPrompt inline={!compact} subject={asking.subject} keep={keepEditing} discard={close} />}
    {compact && <DoneButton shortcut="↩" done={finish} />}
    {actions && !blocked && <div className="ep-actions">{actions}</div>}
  </div>, host);
}
