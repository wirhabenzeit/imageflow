import { adjustsInspector } from './panels';
import { appliesOnReturn, composingKey } from './editor-keys';
import { visibleControls } from './controls';
import type { TextSource } from './BoxContent';
import { popoverBar, resolveEditBarAction } from './edit-bar';
import type { EditBarAction } from './edit-bar';
import { drawMenu, EditBar, editBarHost, parametersOf, useBarRevision, useNativeBar } from './EditBar';
import { CloseButton, DiscardPrompt } from './EditingBar';
import { createPortal } from 'react-dom';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { KeyboardEvent, ReactNode } from 'react';
import type { EditOperations, TemplateInfo } from './desktop';
import { readEdit, resolveEditPath, writeEdit } from './editing';
import type { EditTarget } from './editing';
import type { Edit } from './Inspector';
import { Field, ParamControl } from './Fields';
import { isParameterValue, sameValue } from './parameters';
import type { ParameterValue } from './parameters';
import { coverInstance, scopeSpread } from './project';
import { boxDeclaration } from './photo-sets';
import type { PageSide, Project, SpreadState, Values } from './project';
import { editBlocks, editorOwns, fieldPath, fieldsOf, parameterAddress, plainFields, withDrafts, writeField } from './inspector-model';
import type { FieldNode, InspectorNode } from './inspector-model';
import { usePanelModel } from './panel-model';
import type { EmbeddedFinishRef } from './embedded-editor';

type Value = Values[string];
const scopeLabel = { spread: '', cover: '', document: 'Book', element: '', box: '' } as const;

type MarkedOn = { page?: PageSide; project: Project; spread: SpreadState; template: TemplateInfo; edits: string[] };

const addressOn = (on: Pick<MarkedOn, 'page' | 'spread'>, target: EditTarget) =>
  parameterAddress({ id: on.spread.id, page: on.page, cover: on.spread.id === coverInstance }, target);
const markedTargets = ({ spread, template, edits, page }: MarkedOn) =>
  edits.map((path) => resolveEditPath(template, scopeSpread(spread, page)?.definition ?? '', path, page, scopeSpread(spread, page))).filter((target): target is EditTarget => !!target);

// Parameters marked on a node, as plain fields for places that show them beside another editor (the selected photo's
// Inspector and toolbar). Not drawn from the model's `marked` section: that leaves out a parameter an element editor owns
// and puts another box's or element's parameters in a section of its own, in its `controls` order and with its labels,
// whereas every path named here is one plain field, which is what these have always shown.
export const markedNodes = (on: MarkedOn) => plainFields(markedTargets(on).map((target) => ({ param: target.param,
  target: addressOn(on, target),
  value: readEdit(on.project, on.spread, target) as ParameterValue })));

// Those fields in a panel, saved as each is applied.
export function MarkedFields({ edit, ...on }: MarkedOn & { edit: (change: Edit, notice: string, operations: EditOperations) => void }) {
  return markedTargets(on).map((target) => <Field key={target.path} param={target.param} value={readEdit(on.project, on.spread, target)}
    change={(value) => edit(({ project: files }) => writeEdit(files, on.spread.id, target, value), target.param.label + ' updated',
      [{ op: 'set_parameter', ...addressOn(on, target), value }])} />);
}

// Edits the selected item in the inspector or, when hidden, at the bottom of the canvas: a node the template marked with `ctx.edit(...)` or
// `ctx.Text`, or a box or element. For a box, `children` is the platform's part (its photo or text) and `title`
// names the box. `compact` draws it as a bar in the same place.
export function EditPopover({ project, spread, template, edits, host, blocked, edit, close, step, actions, title, source, children, textFallback, docked = false, compact = false, page, finishRef, waits = false }: {
  page?: PageSide; project: Project; spread: SpreadState; template: TemplateInfo; edits: string[]; host?: HTMLElement | null;
  blocked?: string; edit: (change: Edit, notice?: string, operations?: EditOperations) => void | boolean | Promise<boolean>; close: () => void; step: (direction: 1 | -1) => void;
  // The host may refuse an edit: what was typed stays, with the popover, until it is accepted.
  waits?: boolean;
  // One row, as a toolbar like the photo's: a Markdown box's text and settings (EditingBar).
  docked?: boolean; compact?: boolean; title?: string; children?: ReactNode;
  // Other things to do with what is edited, after the controls, and a Markdown box's text source, before them.
  actions?: { id: string; label: string; run: () => void }[]; source?: TextSource;
  textFallback?: { parameter: string; text: string; label: string };
  // Embedded editor lifecycle: apply the drafts, close only after the save commits, and report failures.
  finishRef?: EmbeddedFinishRef;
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
  // edit would change nothing and clear the notice of the first. A value whose save failed is taken back out, so
  // applying the drafts again retries it instead of closing without saving it.
  const sent = useRef<Record<string, Value>>({});
  // The applies still saving, so finishing waits for a save that a blur just started before it closes.
  const applying = useRef<Promise<boolean>[]>([]);
  function apply(changes: Record<string, Value>): Promise<boolean> {
    // In the order of the node's paths, which the notice names them in.
    const valid = targets.flatMap(({ path }) => {
      const field = fields.get(path);
      return field && path in changes && isParameterValue(field.param, changes[path]) && !sameValue(changes[path], field.value) &&
        !(path in sent.current && sameValue(sent.current[path], changes[path])) ? [{ path, field }] : [];
    });
    if (!valid.length) return Promise.resolve(true);
    if (blocked) return Promise.resolve(false);
    for (const { path } of valid) { typed.current.delete(path); sent.current[path] = changes[path]; }
    // Each value is written where its field's address says: the one `set_parameter` takes.
    const saving = edit(({ project: files }) => { for (const { path, field } of valid) writeField(files, field.target, changes[path]); },
      valid.map(({ field }) => field.param.label).join(', ') + ' updated',
      valid.map(({ path, field }) => ({ op: 'set_parameter', ...field.target, value: changes[path] })));
    setDrafts((previous) => ({ ...previous, ...Object.fromEntries(valid.map(({ path }) => [path, changes[path]])) }));
    // Only the value this save carried is taken back: a later apply may have replaced it.
    const unsent = () => {
      for (const { path } of valid) {
        if (path in sent.current && sameValue(sent.current[path], changes[path])) delete sent.current[path];
        if (waits) typed.current.add(path);
      }
    };
    const tracked = Promise.resolve(saving).then((applied) => {
      if (applied === false) unsent();
      return applied !== false;
    }, () => { unsent(); return false; });
    applying.current.push(tracked);
    const done = () => { applying.current = applying.current.filter((entry) => entry !== tracked); };
    tracked.then(done, done);
    return tracked;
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
  // Applies what was typed and goes on: at once, or, where the edit may be refused, when it was not.
  const mounted = useRef(true);
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  function applyThen(next: () => void) {
    const saving = commit();
    if (!waits) { next(); return; }
    void Promise.all([saving, ...applying.current]).then((applied) => { if (mounted.current && applied.every(Boolean)) next(); });
  }
  // Done and Close apply what was typed. While editing is paused nothing can be applied, so they ask as Escape does.
  const finish = () => { if (blocked) leave(); else applyThen(close); };
  // Embedded lifecycle: apply drafts and close only when the queued save committed; keep the popover open on failure.
  const finishEmbedded = async () => {
    if (blocked) throw new Error(blocked);
    held.current = [];
    setAsking(undefined);
    // A hosted field (a caption, or one that applies on leaving) commits when it loses focus: blur it before the
    // panel can unmount, so its draft is applied rather than dropped.
    const focused = document.activeElement;
    if (focused instanceof HTMLElement && panel.current?.contains(focused)) focused.blur();
    // A save the blur just started, or one still running from before, must settle first: finish neither reports
    // success nor closes while it can still fail. Its failed value is unsent again, so the commit below retries it.
    const running = [...applying.current];
    if (running.length) await Promise.all(running);
    const saving = commit();
    const applied = await saving;
    if (!applied) throw new Error('The edit could not be saved.');
    close();
  };
  const latest = useRef(applyThen);
  latest.current = applyThen;
  const finishLatest = useRef(finishEmbedded);
  finishLatest.current = finishEmbedded;
  useEffect(() => {
    if (!finishRef) return;
    const finish = () => finishLatest.current();
    finishRef.current = finish;
    return () => { if (finishRef.current === finish) finishRef.current = null; };
  }, [finishRef]);
  const paused = useRef(blocked);
  paused.current = blocked;

  // Clicking outside applies typed values and closes.
  useEffect(() => {
    function outside(event: PointerEvent) {
      if (paused.current || adjustsInspector(event.target) || panel.current?.contains(event.target as Node)) return;
      latest.current(close);
    }
    document.addEventListener('pointerdown', outside, true);
    return () => document.removeEventListener('pointerdown', outside, true);
  }, [close]);

  // Focus the selected item's first control without scrolling the book to the floating panel.
  useLayoutEffect(() => {
    if (!host) return;
    // The native app draws the compact bar; this one is not seen, and only takes the keys.
    if (compact && editBarHost()) { panel.current?.focus({ preventScroll: true }); return; }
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
      applyThen(close);
    } else if (event.key === 'Tab' && visible.length === 1) {
      event.preventDefault();
      const direction = event.shiftKey ? -1 : 1;
      applyThen(() => step(direction));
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
  // The compact popover is the bar `popoverBar` describes, showing what is typed and not saved yet.
  const drafted = (nodes: readonly InspectorNode[]): InspectorNode[] => nodes.map((node) => node.kind === 'group' ? { ...node, children: drafted(node.children) }
    : fieldPath(node.target) in drafts ? { ...node, value: drafts[fieldPath(node.target)] as ParameterValue } : node);
  const bar = useBarRevision(popoverBar({
    id: edits[0] ?? '', revision: 0, title, nodes: drafted(shown), blocked, textFallback, content: source && [source.menu],
    actions: actions?.map(({ id, label }) => ({ kind: 'button', id, label, enabled: true })),
  }));
  function act(action: EditBarAction) {
    const result = resolveEditBarAction(bar, action);
    if (!result.ok) return;
    if ('target' in result) apply({ [fieldPath(result.target)]: result.value });
    else if (result.itemId === 'done') finish();
    else if (result.itemId === 'text-source') source?.choose(result.value as string);
    else actions?.find(({ id }) => id === result.itemId)?.run();
  }
  useNativeBar(compact && host ? bar : undefined, act, leave);
  if (!host) return null;
  const [only] = visible;
  const heading: ReactNode = title ?? (visible.length === 1
    ? <>{only.label}{scopeLabel[only.target.scope] && <span className="muted"> · {scopeLabel[only.target.scope]}</span>}</>
    : ownerLabel() ?? 'Edit');
  // One control. What is typed stays in `drafts` until it is applied; `named` writes its name above it.
  function control({ target, label, description, param, value }: FieldNode, { inline = false, autoFocus, named, send, note }: {
    inline?: boolean; autoFocus: boolean; named: boolean; send: (value: Value) => void; note?: string;
  }) {
    const path = fieldPath(target);
    return <div className={inline ? 'ep-field compact-field' : 'ep-field'} title={inline ? label : undefined} key={path}>
      {named && <span className="ep-label">{label}
        {scopeLabel[target.scope] && <span className="muted"> · {scopeLabel[target.scope]}</span>}</span>}
      <ParamControl param={label === param.label ? param : { ...param, label }} value={value}
        draft={drafts[path]} autoFocus={autoFocus} compact={inline} commitOnBlur
        setDraft={(next) => {
          if (param.type === 'string' || param.type === 'number' || param.type === 'integer') typed.current.add(path);
          // Typing on answers the question: keep editing.
          if (asking) { held.current = []; setAsking(undefined); }
          delete sent.current[path];
          setDrafts((previous) => ({ ...previous, [path]: next }));
        }}
        apply={(next) => { if (!held.current.includes(path)) send(next); }} />
      {description && <small className="field-description">{description}</small>}
      {note && <small className="field-description">{note}</small>}
    </div>;
  }
  const typing = (paths: string[]) => pendingTyping().some(({ path }) => paths.includes(path));
  const asked = asking && <DiscardPrompt inline={!compact} subject={asking.subject} keep={keepEditing} discard={close} />;
  // What the panel and the bar do with events: keys, and nothing reaching the canvas below.
  const contain = {
    onKeyDown: keys, onPointerDown: (event: React.PointerEvent) => { event.stopPropagation(); resume(event.target); }, onFocus: (event: React.FocusEvent) => resume(event.target),
    onClick: (event: React.MouseEvent) => event.stopPropagation(), onDoubleClick: (event: React.MouseEvent) => event.stopPropagation(),
    onMouseMove: (event: React.MouseEvent) => event.stopPropagation(), onMouseLeave: (event: React.MouseEvent) => event.stopPropagation(),
    onDragOver: (event: React.DragEvent) => { event.preventDefault(); event.stopPropagation(); },
    onDragLeave: (event: React.DragEvent) => event.stopPropagation(),
    onDrop: (event: React.DragEvent) => { event.preventDefault(); event.stopPropagation(); },
  };
  const place = docked ? 'inspector selection-editor edit-popover' : 'item-controls edit-popover';

  if (compact) {
    const first = bar.groups.flatMap(({ items }) => parametersOf(items))[0]?.id;
    return createPortal(<EditBar ref={panel} className={place + ' editing-bar edit-popover-compact'} bar={bar} onAction={act} tabIndex={-1} {...contain}
      surfaces={{ done: asked }} typing={(items) => typing(parametersOf(items).map(({ field }) => fieldPath(field.target)))}
      // The control shows the saved value and its draft apart.
      parameter={(item, send, note) => control({ ...item.field, value: fields.get(fieldPath(item.field.target))?.value ?? item.field.value },
        { inline: item.presentation === 'inline', autoFocus: item.id === first, named: item.label !== undefined, send, note: note?.label })} />, host);
  }

  let index = 0;
  const render = (items: readonly InspectorNode[]): ReactNode => items.map((item, i) => {
    if (item.kind === 'group') {
      return <fieldset key={'group ' + i + ' ' + item.label} className="control-group">
        <legend>{item.label}</legend>
        {item.description && <p className="control-description">{item.description}</p>}
        {render(item.children)}
      </fieldset>;
    }
    const path = fieldPath(item.target);
    return control(item, {
      autoFocus: index++ === 0, named: (visible.length > 1 || (docked && !!title)) && item.param.type !== 'boolean',
      send: (next) => apply({ [path]: next }),
      note: textFallback?.parameter !== path ? undefined
        : (String(drafts[path] ?? item.value).trim() ? 'Leave empty to use ' : 'Using ') + textFallback.label + ': ' + textFallback.text,
    });
  });
  return createPortal(<div ref={panel} className={place} role="dialog" aria-label={'Edit ' + (title ?? visible.map(({ label }) => label).join(', '))} title={blocked || undefined} {...contain}>
    <div className="ep-head">
      <span>{heading}</span>
      {docked ? <button type="button" className="primary" onClick={finish}>{title ? 'Done' : 'Close'}</button> : <CloseButton close={finish} />}
    </div>
    {docked && blocked && <p role="status">{blocked}</p>}
    <fieldset disabled={!!blocked}>
      {source && drawMenu(source.menu, source.choose)}
      {children}
      {render(shown)}
    </fieldset>
    {asked}
    {!!actions?.length && !blocked && <div className="ep-actions">{actions.map(({ id, label, run }) => <button key={id} type="button" onClick={run}>{label}</button>)}</div>}
  </div>, host);
}
